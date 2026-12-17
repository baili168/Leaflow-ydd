// Standalone macOS Foundation host. Compile with the actual BookSource.swift;
// never copy its decoding implementation here. This does not run an iOS app/UI.
import Foundation
import Darwin

// These dependencies are needed to compile the production model, not to decode
// numbers. Fail loudly if a numeric test accidentally enters persistence code.
final class LegadoStateStore: Sendable {
    static let shared = LegadoStateStore()

    func getSourceVariable(sourceKey: String) -> String? {
        fatalError("MODEL-ONLY: unused persistence stub invoked")
    }

    func putSourceVariable(sourceKey: String, value: String?) {
        fatalError("MODEL-ONLY: unused persistence stub invoked")
    }
}

enum Logger {
    enum Module { case sourceParser }

    static func warning(_ message: String, module: Module) {
        FileHandle.standardError.write(Data("MODEL-ONLY warning: \(message)\n".utf8))
    }
}

private struct NumericCase {
    let name: String
    let members: [String]
    // Absent expectations mean the real model's documented default: source
    // type 0; other numeric fields nil. No conversion implementation is copied.
    let expected: [String: Int64]
    let overflow: Bool

    var json: String {
        (["\"bookSourceUrl\":\"https://model-only.invalid/source\"",
          "\"bookSourceName\":\"numeric-model-regression\""] + members)
            .joined(separator: ",").applyingJSONBraces
    }
}

private extension String {
    var applyingJSONBraces: String { "{" + self + "}" }
}

private enum HarnessFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

private let numericFields = ["bookSourceType", "customOrder", "weight", "providerType", "respondTime"]

private func allFields(_ name: String, token: String, expected: Int64?) -> NumericCase {
    NumericCase(
        name: name,
        members: numericFields.map { "\"\($0)\":\(token)" },
        expected: expected.map { value in
            Dictionary(uniqueKeysWithValues: numericFields.map { ($0, value) })
        } ?? [:],
        overflow: false
    )
}

private func makeCases() -> [NumericCase] {
    var cases = [
        NumericCase(name: "defaults", members: [], expected: [:], overflow: false),
        allFields("integer-small", token: "42", expected: 42),
        // Keep the raw JSON integer spelling. Routing this through Double first
        // loses precision and rounds Int64.max to the unrepresentable 2^63.
        allFields("exactInteger-Int64max", token: "9223372036854775807", expected: .max),
        allFields("exactInteger-Int64min", token: "-9223372036854775808", expected: .min),
        allFields("fraction-positive-towardZero", token: "42.75", expected: 42),
        allFields("fraction-negative-towardZero", token: "-42.75", expected: -42),
        allFields("fraction-negative-nearZero", token: "-0.75", expected: 0),
        allFields("fraction-positive-nearZero", token: "0.75", expected: 0),
        allFields("string-integer", token: "\"42\"", expected: 42),
        // Raw Swift spelling keeps JSON backslash escapes, not literal control characters.
        allFields("string-whitespace", token: #"" \t-42\n ""#, expected: -42),
        allFields("string-Int64max", token: "\"9223372036854775807\"", expected: .max),
        allFields("string-Int64min", token: "\"-9223372036854775808\"", expected: .min),
        allFields("string-outOfRange-positive", token: "\"9223372036854775808\"", expected: nil),
        allFields("string-outOfRange-negative", token: "\"-9223372036854775809\"", expected: nil),
        allFields("string-fraction-invalid", token: "\"42.75\"", expected: nil),
        allFields("string-invalid", token: "\"not-a-number\"", expected: nil),
        allFields("string-empty", token: "\"\"", expected: nil),
        allFields("null-defaults", token: "null", expected: nil),
        allFields("bool-true-defaults", token: "true", expected: nil),
        allFields("bool-false-defaults", token: "false", expected: nil),
    ]
    // One process per field/value: an early Int trap must not mask respondTime's
    // separate Int64 path (or the other real Int fields).
    let overflows = [
        ("2pow63", "9223372036854775808"),
        ("roundedDouble", "9223372036854776000"),
        ("positive-1e100", "1e100"),
        ("negative-1e100", "-1e100"),
    ]
    for field in numericFields {
        for (label, token) in overflows {
            cases.append(NumericCase(
                name: "\(field)-overflow-\(label)",
                members: ["\"\(field)\":\(token)"],
                expected: [:],
                overflow: true
            ))
        }
    }
    return cases
}

private func actualNumbers(_ source: BookSource) -> [String: Int64] {
    var values: [String: Int64] = [:]
    values["bookSourceType"] = source.bookSourceType.map { Int64($0) }
    values["customOrder"] = source.customOrder.map { Int64($0) }
    values["weight"] = source.weight.map { Int64($0) }
    values["providerType"] = source.providerType.map { Int64($0) }
    values["respondTime"] = source.respondTime
    return values
}

private func run(_ test: NumericCase) throws {
    guard MemoryLayout<Int>.size == 8 else {
        throw HarnessFailure.failed("requires a 64-bit macOS host, like arm64 iOS Int")
    }
    // FileHandle writes immediately, so this marker survives a runtime trap and
    // proves the selected process reached real model decoding.
    FileHandle.standardOutput.write(Data("MODEL-ONLY BEGIN \(test.name)\n".utf8))
    let source = try JSONDecoder().decode(BookSource.self, from: Data(test.json.utf8))
    let actual = actualNumbers(source)
    for field in numericFields {
        let wanted: Int64? = test.expected[field] ?? (field == "bookSourceType" ? 0 : nil)
        guard actual[field] == wanted else {
            throw HarnessFailure.failed(
                "\(test.name): \(field) expected \(String(describing: wanted)), got \(String(describing: actual[field]))"
            )
        }
    }
    guard source.bookSourceUrl == "https://model-only.invalid/source",
          source.bookSourceName == "numeric-model-regression",
          source.enabled == true, source.enabledExplore == true,
          source.enabledCookieJar == true, source.customButton == nil,
          source.eventListener == nil else {
        throw HarnessFailure.failed("\(test.name): unrelated identity/boolean defaults changed")
    }
    FileHandle.standardOutput.write(Data("MODEL-ONLY PASS \(test.name)\n".utf8))
}

@main
private struct BookSourceNumbersMain {
    @MainActor
    static func main() {
        let cases = makeCases()
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--list-cases"] {
            for test in cases {
                print("\(test.name)\t\(test.overflow ? "overflow" : "control")")
            }
            return
        }
        guard args.count == 1, let test = cases.first(where: { $0.name == args[0] }) else {
            FileHandle.standardError.write(Data("Usage: BookSourceNumbersFoundationHost --list-cases | CASE\n".utf8))
            exit(2)
        }
        do {
            try run(test)
        } catch {
            FileHandle.standardError.write(Data("MODEL-ONLY FAIL \(test.name): \(error)\n".utf8))
            exit(1)
        }
    }
}
