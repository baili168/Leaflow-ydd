import SwiftUI

struct SourceCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: SourceCheckViewModel
    @State private var isConfigExpanded = false
    @State private var debugSourceSheet: BookSource?
    @State private var showDeleteConfirm = false
    @State private var feedbackMessage: String?

    init(sources: [BookSource]) {
        _viewModel = StateObject(wrappedValue: SourceCheckViewModel(sources: sources))
    }

    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                headerControls
                filterPillsBar
                Divider()
                resultsList
            }
            .navigationTitle("书源校验 (\(viewModel.totalCount))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        viewModel.stopCheck()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            viewModel.retestInvalid()
                        } label: {
                            Label("重测失效源 (\(viewModel.targetInvalidUrlsForCurrentFilter.count))", systemImage: "arrow.clockwise")
                        }
                        .disabled(viewModel.isRunning || viewModel.targetInvalidUrlsForCurrentFilter.isEmpty)

                        Button {
                            let count = viewModel.disableFilteredInvalidSources()
                            showFeedback("已禁用 \(count) 个失效书源")
                        } label: {
                            Label("批量禁用失效源", systemImage: "pause.circle")
                        }
                        .disabled(viewModel.targetInvalidUrlsForCurrentFilter.isEmpty)

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("批量删除失效源", systemImage: "trash")
                        }
                        .disabled(viewModel.isRunning || viewModel.targetInvalidUrlsForCurrentFilter.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(item: $debugSourceSheet) { source in
                let latest = SourceService.shared.getSource(byUrl: source.bookSourceUrl) ?? source
                SourceDebugView(source: latest)
            }
            .alert("批量删除失效书源", isPresented: $showDeleteConfirm) {
                Button("删除", role: .destructive) {
                    Task {
                        let removed = await viewModel.deleteFilteredInvalidSources()
                        showFeedback("已删除 \(removed) 个失效书源")
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将永久删除当前筛选范围内的 \(viewModel.targetInvalidUrlsForCurrentFilter.count) 个失效书源及其缓存状态，确定继续吗？")
            }
            .onDisappear {
                viewModel.stopCheck()
            }
        }
    }

    // MARK: - 顶部配置与控制栏

    private var headerControls: some View {
        VStack(spacing: 10) {
            DisclosureGroup(isExpanded: $isConfigExpanded) {
                configPanel
                    .padding(.top, 8)
            } label: {
                HStack(spacing: 6) {
                    Label("校验配置", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(viewModel.config.keyword) · \(viewModel.config.timeoutSeconds)s · \(min(viewModel.config.concurrentCount, viewModel.maxAllowedConcurrency))线程")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 6) {
                ProgressView(
                    value: Double(viewModel.completedCount),
                    total: Double(max(viewModel.totalCount, 1))
                )
                .tint(viewModel.invalidCount > 0 && !viewModel.isRunning ? .orange : .accentColor)

                HStack(spacing: 10) {
                    Text("\(viewModel.completedCount)/\(viewModel.totalCount)")
                        .font(.caption.monospacedDigit().weight(.medium))
                    Label("\(viewModel.passedCount)", systemImage: "checkmark.circle.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.green)
                    Label("\(viewModel.invalidCount)", systemImage: "xmark.circle.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.red)
                    if viewModel.isRunning {
                        Text(viewModel.isPaused ? "已暂停" : "进行中 \(viewModel.runningCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    actionButtons
                }
            }

            if let feedbackMessage {
                Text(feedbackMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if viewModel.isRunning {
                Button {
                    viewModel.togglePause()
                } label: {
                    Label(viewModel.isPaused ? "继续" : "暂停", systemImage: viewModel.isPaused ? "play.fill" : "pause.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    viewModel.stopCheck()
                } label: {
                    Label("停止", systemImage: "stop.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            } else {
                Button {
                    viewModel.startCheck()
                } label: {
                    Label(viewModel.completedCount > 0 ? "重新校验" : "开始校验", systemImage: "play.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.totalCount == 0)
            }
        }
    }

    private var configPanel: some View {
        VStack(spacing: 8) {
            HStack {
                Text("校验关键字")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("我的", text: $viewModel.config.keyword)
                    .font(.caption)
                    .textFieldStyle(.roundedBorder)
                    .disabled(viewModel.isRunning)
            }

            HStack(spacing: 12) {
                Stepper(
                    "超时 \(viewModel.config.timeoutSeconds)s",
                    value: $viewModel.config.timeoutSeconds,
                    in: 10...300,
                    step: 10
                )
                .font(.caption)
                .disabled(viewModel.isRunning)
            }

            Stepper(
                "并发数 \(min(viewModel.config.concurrentCount, viewModel.maxAllowedConcurrency)) (上限 \(viewModel.maxAllowedConcurrency))",
                value: $viewModel.config.concurrentCount,
                in: 1...viewModel.maxAllowedConcurrency
            )
            .font(.caption)
            .disabled(viewModel.isRunning)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                Toggle("校验域名", isOn: $viewModel.config.checkDomain)
                Toggle("校验搜索", isOn: $viewModel.config.checkSearch)
                Toggle("校验发现", isOn: $viewModel.config.checkDiscovery)
                Toggle("校验详情", isOn: $viewModel.config.checkInfo)
                Toggle("校验目录", isOn: $viewModel.config.checkCategory)
                Toggle("校验正文", isOn: $viewModel.config.checkContent)
                Toggle("写入错误注释", isOn: $viewModel.config.wSourceComment)
                Toggle("自动禁用失效源", isOn: $viewModel.config.autoDisableInvalid)
            }
            .font(.caption)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(viewModel.isRunning)
        }
    }

    // MARK: - 失效分组筛选条

    private var filterPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill("全部 \(viewModel.totalCount)", filter: .all)
                filterPill("有效 \(viewModel.passedCount)", filter: .passed, tint: .green)
                filterPill("失效 \(viewModel.invalidCount)", filter: .invalid, tint: .red)
                ForEach(viewModel.invalidGroupCounts, id: \.name) { entry in
                    filterPill("\(entry.name) \(entry.count)", filter: .invalidGroup(entry.name), tint: .orange)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func filterPill(_ title: String, filter: SourceCheckViewModel.ResultFilter, tint: Color = .accentColor) -> some View {
        let selected = viewModel.filter == filter
        return Button {
            viewModel.filter = filter
        } label: {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? tint.opacity(0.18) : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(selected ? tint : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 实时结果列表

    private var resultsList: some View {
        List(viewModel.filteredItems) { item in
            Button {
                debugSourceSheet = item.source
            } label: {
                resultRow(item)
            }
            .buttonStyle(.plain)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    debugSourceSheet = item.source
                } label: {
                    Label("调试", systemImage: "terminal")
                }
                .tint(.blue)

                if !viewModel.isRunning {
                    Button {
                        viewModel.retestSingle(item.source)
                    } label: {
                        Label("重测", systemImage: "arrow.clockwise")
                    }
                    .tint(.orange)
                }
            }
        }
        .listStyle(.plain)
    }

    private func resultRow(_ item: SourceCheckViewModel.CheckItem) -> some View {
        HStack(spacing: 10) {
            statusIcon(item.status)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.source.bookSourceName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if item.source.enabled != true {
                        Text("已禁用")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let ms = item.status.respondTime {
                        Text(Self.formatRespondTime(ms))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Text(item.status.statusText)
                    .font(.caption)
                    .foregroundStyle(item.status.isInvalid ? .red : .secondary)
                    .lineLimit(1)

                if !item.status.invalidGroups.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(item.status.invalidGroups, id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.red.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusIcon(_ status: SourceCheckViewModel.ItemStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(.tertiary)
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed, .error:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private func showFeedback(_ message: String) {
        feedbackMessage = message
        Task {
            try? await RuntimeSleep.sleep(for: .seconds(2.5))
            if feedbackMessage == message { feedbackMessage = nil }
        }
    }

    private static func formatRespondTime(_ ms: Int64) -> String {
        if ms >= 1000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        }
        return "\(ms)ms"
    }
}
