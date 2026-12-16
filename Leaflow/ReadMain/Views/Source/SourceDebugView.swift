import SwiftUI
import UIKit

struct SourceDebugView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: SourceDebugViewModel
    @State private var activeStageSheet: DebugStageSource?
    @State private var showExplorePicker = false
    @State private var showLoginSheet = false
    @State private var copiedHint = false

    init(source: BookSource) {
        _viewModel = StateObject(wrappedValue: SourceDebugViewModel(source: source))
    }

    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                inputBar
                quickChipsBar
                stagePillsBar
                Divider()
                logStreamView
            }
            .navigationTitle(viewModel.source.bookSourceName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        viewModel.cancelDebug()
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !viewModel.logs.isEmpty {
                        Button {
                            UIPasteboard.general.string = viewModel.formattedLogsForCopy()
                            copiedHint = true
                            Task {
                                try? await RuntimeSleep.sleep(for: .seconds(1.5))
                                copiedHint = false
                            }
                        } label: {
                            Image(systemName: copiedHint ? "checkmark" : "doc.on.doc")
                        }
                        .accessibilityLabel("复制日志")
                    }
                    if !viewModel.isRunning && !viewModel.logs.isEmpty {
                        Button {
                            viewModel.clearLogs()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("清空日志")
                    }
                }
            }
            .sheet(item: $activeStageSheet) { stage in
                SourceRawTextViewerSheet(
                    title: stage.title,
                    text: viewModel.stageSources[stage] ?? ""
                )
            }
            .sheet(isPresented: $showExplorePicker) {
                explorePickerSheet
            }
            .sheet(isPresented: $showLoginSheet) {
                SourceLoginView(source: viewModel.source)
            }
            .onDisappear {
                viewModel.cancelDebug()
            }
        }
    }

    // MARK: - 顶部输入与快捷路由

    private var inputBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
                TextField("关键字 / 详情URL / 标题::发现URL / ++目录 / --正文", text: $viewModel.inputKey)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .submitLabel(.go)
                    .onSubmit {
                        viewModel.startDebug()
                    }
                if !viewModel.inputKey.isEmpty {
                    Button {
                        viewModel.inputKey = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

            Button {
                if viewModel.isRunning {
                    viewModel.cancelDebug()
                } else {
                    viewModel.startDebug()
                }
            } label: {
                HStack(spacing: 4) {
                    if viewModel.isRunning {
                        ProgressView()
                            .controlSize(.mini)
                        Text("停止")
                    } else {
                        Image(systemName: "play.fill")
                            .font(.caption)
                        Text("调试")
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(viewModel.isRunning ? .red : .accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var quickChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                let defaultKw = SourceDebugViewModel.defaultKeyword(for: viewModel.source)
                chipButton("默认: \(defaultKw)", systemImage: "magnifyingglass") {
                    viewModel.startDebug(key: defaultKw)
                }

                if viewModel.hasExploreUrl {
                    chipButton("发现分类", systemImage: "safari") {
                        viewModel.loadExploreKindsIfNeeded()
                        showExplorePicker = true
                    }
                }

                chipButton("++目录", systemImage: "list.bullet") {
                    viewModel.applyPrefix("++")
                }

                chipButton("--正文", systemImage: "doc.text") {
                    viewModel.applyPrefix("--")
                }

                if viewModel.hasLoginConfig {
                    chipButton("登录", systemImage: "person.badge.key") {
                        showLoginSheet = true
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
    }

    private var stagePillsBar: some View {
        HStack(spacing: 8) {
            ForEach(DebugStageSource.allCases) { stage in
                let raw = viewModel.stageSources[stage]
                Button {
                    if raw != nil { activeStageSheet = stage }
                } label: {
                    VStack(spacing: 2) {
                        Text(stage.title)
                            .font(.caption2.weight(.medium))
                        Text(raw.map { Self.formatCharCount($0.count) } ?? "—")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(raw == nil ? .tertiary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        raw == nil
                            ? Color(.tertiarySystemFill).opacity(0.5)
                            : Color.accentColor.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .foregroundStyle(raw == nil ? .secondary : .primary)
                }
                .buttonStyle(.plain)
                .disabled(raw == nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 实时流式日志

    private var logStreamView: some View {
        Group {
            if viewModel.logs.isEmpty && !viewModel.isRunning {
                LFContentUnavailableView(
                    "准备调试",
                    systemImage: "terminal",
                    description: Text("输入关键字、详情链接、标题::发现链接、++目录链接或 --正文链接，点击「调试」查看 1:1 Legado 解析日志。")
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(viewModel.logs) { entry in
                                logRow(entry)
                                    .id(entry.id)
                            }
                            if !viewModel.isRunning, let ok = viewModel.lastRunSucceeded {
                                HStack(spacing: 6) {
                                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    Text(ok ? "调试完成" : "调试失败")
                                    Spacer()
                                    Text(String(format: "%.2fs", Double(viewModel.totalElapsedMs) / 1000.0))
                                        .font(.caption.monospacedDigit())
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ok ? .green : .red)
                                .padding(.top, 8)
                                .id("debug_footer")
                            }
                        }
                        .padding(12)
                        .textSelection(.enabled)
                    }
                    .lfOnChange(of: viewModel.logs.count) {
                        guard viewModel.isRunning, let lastId = viewModel.logs.last?.id else { return }
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func logRow(_ entry: DebugLogEntry) -> some View {
        let color = Self.color(for: entry)
        let isHeading = entry.msg.hasPrefix("⇒") || entry.msg.hasPrefix("︾") || entry.msg.hasPrefix("︽")
        return Text(entry.displayLine)
            .font(.system(.caption, design: .monospaced).weight(isHeading ? .semibold : .regular))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chipButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.secondarySystemBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 发现分类选择 Sheet

    private var explorePickerSheet: some View {
        LFNavigationStack {
            Group {
                if viewModel.isLoadingExploreKinds {
                    ProgressView("正在解析发现分类...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.exploreKinds.isEmpty {
                    LFContentUnavailableView(
                        "无可用发现分类",
                        systemImage: "safari",
                        description: Text(viewModel.exploreKindsError ?? "未从 exploreUrl 解析出包含链接的分类")
                    )
                } else {
                    List(Array(viewModel.exploreKinds.enumerated()), id: \.offset) { _, kind in
                        let title = kind.title ?? "发现"
                        let url = kind.url ?? ""
                        Button {
                            showExplorePicker = false
                            viewModel.startDebug(key: "\(title)::\(url)")
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Text(url)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择发现分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showExplorePicker = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        viewModel.loadExploreKindsIfNeeded(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
    }

    private static func color(for entry: DebugLogEntry) -> Color {
        if entry.state == -1 { return .red }
        if entry.state == 1000 { return .green }
        if entry.msg.hasPrefix("⇒") || entry.msg.hasPrefix("︾") || entry.msg.hasPrefix("︽") {
            return .accentColor
        }
        if entry.msg.hasPrefix("┌") || entry.msg.hasPrefix("├") || entry.msg.hasPrefix("└") || entry.msg.hasPrefix("◇") {
            return .secondary
        }
        return .primary
    }

    private static func formatCharCount(_ count: Int) -> String {
        if count >= 1000 {
            return String(format: "%.1fK", Double(count) / 1000.0)
        }
        return "\(count)字"
    }
}

// MARK: - 轻量 UITextView 只读源码查看器（承载 100KB+ HTML 不卡顿）

private struct SourceRawTextViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String
    @State private var copied = false

    var body: some View {
        LFNavigationStack {
            ReadOnlyMonospacedTextView(text: text)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("\(title) (\(text.count) 字)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            UIPasteboard.general.string = text
                            copied = true
                            Task {
                                try? await RuntimeSleep.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        } label: {
                            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    }
                }
        }
    }
}

private struct ReadOnlyMonospacedTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.alwaysBounceVertical = true
        tv.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.backgroundColor = .systemBackground
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 16, right: 10)
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }
}
