import SwiftUI

struct ChangeSourceListContent: View {
    @Environment(\.colorScheme) private var colorScheme

    let searchResults: [Book]
    let isSearching: Bool
    let isChanging: Bool
    let searchedCount: Int
    let totalCount: Int
    let sourceNameCache: [String: String]
    let isCurrentSource: (Book) -> Bool
    let selectSource: (Book) -> Void

    var body: some View {
        if searchResults.isEmpty && !isSearching {
            emptyContent
        } else {
            resultsSection
        }
    }

    private var emptyContent: some View {
        LFContentUnavailableView(
            "暂无配置",
            systemImage: "text.book.closed",
            description: Text("未找到其他可用配置，可点击刷新重试")
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var resultsSection: some View {
        Section {
            ForEach(searchResults, id: \.id) { result in
                resultRow(result)
            }
        } header: {
            sectionHeader
        }
    }

    private func resultRow(_ result: Book) -> some View {
        let isCurrent = isCurrentSource(result)
        return SourceOptionRow(
            book: result,
            isCurrentSource: isCurrent,
            sourceName: sourceNameCache[result.bookSourceUrl ?? ""] ?? "未知",
            isChanging: isChanging
        ) {
            selectSource(result)
        }
        .listRowBackground(rowBackground(isCurrent: isCurrent))
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowSeparatorTint(Color(.separator))
    }

    private var sectionHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                searchingIndicator
                Text(headerTitle)
                    .font(.footnote)
                    .appThemeText(.secondary)
                    .textCase(nil)
                Spacer()
                countText
            }
            if isSearching {
                ProgressView(value: Double(searchedCount), total: Double(max(totalCount, 1)))
                    .progressViewStyle(.linear)
            }
        }
    }

    @ViewBuilder
    private var searchingIndicator: some View {
        if isSearching {
            ProgressView()
                .scaleEffect(0.65)
                .frame(width: 14, height: 14)
        }
    }

    private var headerTitle: String {
        if isSearching {
            return "已找到 \(searchResults.count) 个，搜索中…"
        }
        return "共 \(searchResults.count) 个配置"
    }

    @ViewBuilder
    private var countText: some View {
        if totalCount > 0 {
            Text("\(searchedCount)/\(totalCount)")
                .font(.caption2)
                .appThemeText(.tertiary)
                .monospacedDigit()
                .textCase(nil)
        }
    }

    private func rowBackground(isCurrent: Bool) -> Color {
        guard isCurrent else { return .clear }
        return Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06)
    }
}
