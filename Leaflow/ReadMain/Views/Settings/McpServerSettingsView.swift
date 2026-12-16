import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct McpServerSettingsView: View {
    @StateObject private var manager = McpServerManager.shared
    @State private var portText: String = "\(McpServerManager.shared.port)"
    @State private var showTools = false
    @State private var showDocs = false

    private var activePort: Int {
        manager.listeningPort > 0 ? Int(manager.listeningPort) : manager.port
    }

    private var parsedPort: Int? {
        guard let value = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1024...65535).contains(value) else {
            return nil
        }
        return value
    }

    private var clientConfigSnippet: String {
        """
        {
          "mcpServers": {
            "leaflow": {
              "url": "\(manager.primaryEndpoint)"
            }
          }
        }
        """
    }

    var body: some View {
        List {
            // MARK: - 服务控制
            Section {
                Toggle(
                    isOn: Binding(
                        get: { manager.isEnabled },
                        set: { manager.setEnabled($0) }
                    )
                ) {
                    AppThemeSettingsLabel("启用 MCP 服务", systemImage: "server.rack")
                }

                HStack {
                    Text("运行状态")
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(manager.isRunning ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 8, height: 8)
                        Text(manager.isRunning ? "运行中 (:\(manager.listeningPort))" : "已停止")
                            .appThemeText(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Text("监听端口")
                    Spacer()
                    TextField("1122", text: $portText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 84)
                        .onSubmit {
                            applyPort()
                        }

                    Button("应用") {
                        applyPort()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(parsedPort == nil || parsedPort == manager.port)
                }

                if let error = manager.lastError, !error.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                Text("服务控制")
            } footer: {
                Text("开启后在整个 App 内保持运行，离开此页面不会断开，下次启动自动开启。默认监听 0.0.0.0:\(activePort) 局域网直连。")
            }
            .glassListMultiRowSection()

            // MARK: - 连接地址
            Section {
                if manager.endpoints.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.slash")
                            .appThemeText(.secondary)
                        Text("未检测到局域网 Wi-Fi IP，请连接 Wi-Fi 后刷新")
                            .font(.footnote)
                            .appThemeText(.secondary)
                    }
                } else {
                    ForEach(manager.endpoints, id: \.self) { endpoint in
                        endpointRow(title: "局域网地址", url: endpoint)
                    }
                }

                endpointRow(title: "本机回环", url: "http://127.0.0.1:\(activePort)/mcp")

                Button {
                    copyToClipboard(clientConfigSnippet, label: "MCP 客户端配置 JSON")
                } label: {
                    HStack {
                        AppThemeSettingsLabel("复制 MCP 客户端配置 JSON", systemImage: "curlybraces")
                        Spacer()
                        Image(systemName: "doc.on.doc")
                            .font(.footnote)
                            .appThemeText(.secondary)
                    }
                }

                Button {
                    manager.refreshLanAddresses()
                } label: {
                    HStack {
                        AppThemeSettingsLabel("刷新局域网地址", systemImage: "arrow.clockwise")
                        Spacer()
                    }
                }
            } header: {
                Text("连接地址")
            } footer: {
                Text("支持标准 MCP Streamable HTTP（POST /mcp）及健康检查（GET /health）。")
            }
            .glassListMultiRowSection()

            // MARK: - 内置能力
            Section {
                DisclosureGroup(
                    "书源工具（\(BookSourceMcpHandler.toolDescriptors.count) 个）",
                    isExpanded: $showTools
                ) {
                    ForEach(BookSourceMcpHandler.toolDescriptors, id: \.name) { tool in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tool.name)
                                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            Text(tool.description)
                                .font(.caption)
                                .appThemeText(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }

                DisclosureGroup(
                    "内置 Legado 帮助文档（\(BookSourceMcpHandler.helpDocs.count) 篇）",
                    isExpanded: $showDocs
                ) {
                    ForEach(BookSourceMcpHandler.helpDocs, id: \.id) { doc in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(doc.title)
                                    .font(.subheadline)
                                Text(doc.uri)
                                    .font(.system(.caption, design: .monospaced))
                                    .appThemeText(.secondary)
                            }
                            Spacer()
                            Image(
                                systemName: BookSourceMcpHandler.loadHelpDoc(id: doc.id) != nil
                                    ? "checkmark.circle.fill"
                                    : "xmark.circle.fill"
                            )
                            .foregroundStyle(
                                BookSourceMcpHandler.loadHelpDoc(id: doc.id) != nil ? .green : .red
                            )
                            .font(.caption)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("内置能力")
            }
            .glassListMultiRowSection()

            // MARK: - 最近调用日志
            Section {
                if manager.recentLogs.isEmpty {
                    Text("暂无调用记录")
                        .font(.footnote)
                        .appThemeText(.secondary)
                } else {
                    ForEach(manager.recentLogs) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: entry.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.ok ? .green : .red)
                                .font(.caption)
                                .padding(.top, 3)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(entry.method)
                                        .font(.system(.subheadline, design: .monospaced).weight(.medium))
                                    Spacer()
                                    Text("\(entry.durationMs) ms")
                                        .font(.system(.caption2, design: .monospaced))
                                        .appThemeText(.tertiary)
                                }
                                HStack {
                                    if !entry.detail.isEmpty {
                                        Text(entry.detail)
                                            .font(.caption)
                                            .appThemeText(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(Self.timeFormatter.string(from: entry.timestamp))
                                        .font(.system(.caption2, design: .monospaced))
                                        .appThemeText(.tertiary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Button(role: .destructive) {
                        manager.clearLogs()
                    } label: {
                        HStack {
                            Label("清空调用日志", systemImage: "trash")
                            Spacer()
                        }
                    }
                }
            } header: {
                Text("最近调用日志（\(manager.recentLogs.count)）")
            }
            .glassListMultiRowSection()
        }
        .glassSettingsListStyle()
        .navigationTitle("MCP 服务")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            portText = "\(manager.port)"
            manager.refreshLanAddresses()
        }
    }

    @ViewBuilder
    private func endpointRow(title: String, url: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .appThemeText(.secondary)
                Text(url)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button {
                copyToClipboard(url, label: "地址")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.footnote)
            }
            .buttonStyle(.borderless)
        }
    }

    private func applyPort() {
        guard let port = parsedPort else { return }
        manager.updatePort(port)
        portText = "\(manager.port)"
    }

    private func copyToClipboard(_ value: String, label: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #endif
        AppErrorPresenter.shared.success("已复制\(label)")
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
