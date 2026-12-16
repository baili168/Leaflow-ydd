import Darwin
import Foundation
import Network

nonisolated struct McpHttpRequest: Sendable {
    let method: String
    let path: String
    let query: String?
    let headers: [String: String]
    let body: Data
}

nonisolated struct McpHttpResponse: Sendable {
    let statusCode: Int
    let statusText: String
    let contentType: String
    let body: Data

    static func json(_ data: Data, statusCode: Int = 200, statusText: String = "OK") -> McpHttpResponse {
        McpHttpResponse(statusCode: statusCode, statusText: statusText, contentType: "application/json; charset=utf-8", body: data)
    }

    static func jsonString(_ string: String, statusCode: Int = 200, statusText: String = "OK") -> McpHttpResponse {
        json(Data(string.utf8), statusCode: statusCode, statusText: statusText)
    }

    static func empty(statusCode: Int, statusText: String) -> McpHttpResponse {
        McpHttpResponse(statusCode: statusCode, statusText: statusText, contentType: "text/plain; charset=utf-8", body: Data())
    }
}

/// Lightweight iOS-native HTTP/1.1 server built on `Network.framework` (`NWListener`).
/// Binds `0.0.0.0:<port>` (or ephemeral port when `port == 0`), zero third-party dependencies.
nonisolated final class McpHttpServer: @unchecked Sendable {
    private static let maxHeaderBytes = 64 * 1024
    private static let maxBodyBytes = 16 * 1024 * 1024

    private let requestedPort: UInt16
    private let handler: @Sendable (McpHttpRequest) async -> McpHttpResponse
    private let onStateFailure: (@Sendable (String) -> Void)?
    private let queue = DispatchQueue(label: "com.leaflow.mcp.http", qos: .userInitiated, attributes: .concurrent)

    private let lock = NSLock()
    private var listener: NWListener?
    private var actualPort: UInt16 = 0

    var boundPort: UInt16 {
        lock.withRuntimeLock { actualPort }
    }

    init(
        port: UInt16,
        handler: @escaping @Sendable (McpHttpRequest) async -> McpHttpResponse,
        onStateFailure: (@Sendable (String) -> Void)? = nil
    ) {
        self.requestedPort = port
        self.handler = handler
        self.onStateFailure = onStateFailure
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.acceptLocalOnly = false

        let listener: NWListener
        if requestedPort == 0 {
            listener = try NWListener(using: params)
        } else {
            guard let nwPort = NWEndpoint.Port(rawValue: requestedPort) else {
                throw NSError(domain: "McpHttpServer", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效端口: \(requestedPort)"])
            }
            listener = try NWListener(using: params, on: nwPort)
        }

        lock.withRuntimeLock { self.listener = listener }

        return try await withCheckedThrowingContinuation { continuation in
            let resumed = LockedState(false)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let bound = listener.port?.rawValue ?? self?.requestedPort ?? 0
                    self?.lock.withRuntimeLock { self?.actualPort = bound }
                    let shouldResume = resumed.withValue { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: bound)
                    }
                case .failed(let error):
                    let shouldResume = resumed.withValue { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: error)
                    } else {
                        self?.onStateFailure?(error.localizedDescription)
                    }
                case .cancelled:
                    let shouldResume = resumed.withValue { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.acceptConnection(connection)
            }

            listener.start(queue: queue)
        }
    }

    func stop() {
        let existing: NWListener? = lock.withRuntimeLock {
            let l = listener
            listener = nil
            actualPort = 0
            return l
        }
        existing?.stateUpdateHandler = nil
        existing?.newConnectionHandler = nil
        existing?.cancel()
    }

    // MARK: - Connection Framing

    private func acceptConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveNextChunk(connection: connection, buffer: Data())
    }

    private func receiveNextChunk(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            switch Self.parseHttpRequest(from: accumulated) {
            case .incomplete:
                if accumulated.count > Self.maxHeaderBytes + Self.maxBodyBytes {
                    self.sendResponse(.jsonString(#"{"error":"Payload Too Large"}"#, statusCode: 413, statusText: "Payload Too Large"), on: connection)
                    return
                }
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveNextChunk(connection: connection, buffer: accumulated)
                }
            case .invalid(let code, let text):
                self.sendResponse(.jsonString(#"{"error":"\#(text)"}"#, statusCode: code, statusText: text), on: connection)
            case .complete(let request):
                Task {
                    let response: McpHttpResponse
                    if request.method == "OPTIONS" {
                        response = .empty(statusCode: 204, statusText: "No Content")
                    } else {
                        response = await self.handler(request)
                    }
                    self.sendResponse(response, on: connection)
                }
            }
        }
    }

    private func sendResponse(_ response: McpHttpResponse, on connection: NWConnection) {
        var headerLines = "HTTP/1.1 \(response.statusCode) \(response.statusText)\r\n"
        headerLines += "Content-Type: \(response.contentType)\r\n"
        headerLines += "Content-Length: \(response.body.count)\r\n"
        headerLines += "Access-Control-Allow-Origin: *\r\n"
        headerLines += "Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\n"
        headerLines += "Access-Control-Allow-Headers: Content-Type, Accept, Mcp-Session-Id, Last-Event-ID\r\n"
        headerLines += "Connection: close\r\n"
        headerLines += "\r\n"

        var payload = Data(headerLines.utf8)
        payload.append(response.body)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - HTTP/1.1 Parser

    private enum ParseResult {
        case incomplete
        case invalid(Int, String)
        case complete(McpHttpRequest)
    }

    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])

    private static func parseHttpRequest(from data: Data) -> ParseResult {
        guard let delimiterRange = data.range(of: headerDelimiter) else {
            if data.count > maxHeaderBytes {
                return .invalid(431, "Request Header Fields Too Large")
            }
            return .incomplete
        }

        let headerData = data[data.startIndex..<delimiterRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .invalid(400, "Bad Request")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .invalid(400, "Bad Request")
        }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else {
            return .invalid(400, "Bad Request")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path: String
        let query: String?
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            query = String(rawTarget[rawTarget.index(after: qIdx)...])
        } else {
            path = rawTarget
            query = nil
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let bodySlice = data[delimiterRange.upperBound...]

        if let te = headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
            guard let decoded = decodeChunkedBody(bodySlice) else {
                return .incomplete
            }
            return .complete(McpHttpRequest(method: method, path: path, query: query, headers: headers, body: decoded))
        }

        let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
        if contentLength < 0 || contentLength > maxBodyBytes {
            return .invalid(413, "Payload Too Large")
        }
        if bodySlice.count < contentLength {
            return .incomplete
        }

        let bodyData = Data(bodySlice.prefix(contentLength))
        return .complete(McpHttpRequest(method: method, path: path, query: query, headers: headers, body: bodyData))
    }

    private static func decodeChunkedBody(_ slice: Data.SubSequence) -> Data? {
        let crlf = Data([0x0D, 0x0A])
        var cursor = slice.startIndex
        var output = Data()

        while cursor < slice.endIndex {
            guard let lineEnd = slice[cursor...].range(of: crlf) else { return nil }
            let sizeStr = String(data: slice[cursor..<lineEnd.lowerBound], encoding: .utf8)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(sizeStr, radix: 16), chunkSize >= 0 else { return nil }

            let chunkStart = lineEnd.upperBound
            if chunkSize == 0 {
                // Require trailing CRLF after 0-chunk
                guard slice.distance(from: chunkStart, to: slice.endIndex) >= 2 else { return nil }
                return output
            }
            guard slice.distance(from: chunkStart, to: slice.endIndex) >= chunkSize + 2 else { return nil }
            let chunkEnd = slice.index(chunkStart, offsetBy: chunkSize)
            output.append(slice[chunkStart..<chunkEnd])
            cursor = slice.index(chunkEnd, offsetBy: 2)
        }
        return nil
    }

    // MARK: - Local Network IP Discovery

    static func localIPv4Addresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var wifiIPs: [String] = []
        var otherIPs: [String] = []

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback, let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" {
                        if !wifiIPs.contains(ip) { wifiIPs.append(ip) }
                    } else if !ip.hasPrefix("169.254.") {
                        if !otherIPs.contains(ip) { otherIPs.append(ip) }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return wifiIPs + otherIPs
    }
}
