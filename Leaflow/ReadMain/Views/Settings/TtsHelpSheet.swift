import SwiftUI

private enum TtsHelpRepository {
    static let htmlResourceName = "ttsSourceGuide"

    static var htmlURL: URL? {
        Bundle.main.url(forResource: htmlResourceName, withExtension: "html")
    }
}

struct TtsHelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var matchCount = 0

    private var searchKeyword: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasHTML: Bool {
        TtsHelpRepository.htmlURL != nil
    }

    var body: some View {
        LFNavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if !searchKeyword.isEmpty {
                    HStack {
                        Label(
                            matchCount > 0 ? "匹配 \(matchCount) 处" : "未找到匹配内容",
                            systemImage: matchCount > 0 ? "line.3.horizontal.decrease.circle" : "magnifyingglass"
                        )
                        Spacer()
                        Text("页内高亮")
                    }
                    .font(.caption)
                    .appThemeText(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppThemeSurface.subtleFill(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Group {
                    if hasHTML {
                        HTMLHelpWebView(
                            htmlURL: TtsHelpRepository.htmlURL,
                            searchText: searchKeyword,
                            logPrefix: "[TtsHelp]",
                            matchCount: $matchCount
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        }
                    } else {
                        LFContentUnavailableView {
                            Label("帮助文档不可用", systemImage: "doc.text.magnifyingglass")
                        } description: {
                            Text("未能读取内置 TTS 帮助资源，请稍后重试。")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(16)
            .background {
                ColorMixedBackground().ignoresSafeArea()
            }
            .navigationTitle("TTS 帮助")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索 TTS 帮助")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .lfPresentationDetents([.large])
    }
}
