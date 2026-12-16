import SwiftUI

struct AboutSettingsView: View {
    private let groupURL = URL(string: "https://t.me/+PeskoXCZDwg2ODNh")!

    var body: some View {
        List {
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                HStack(spacing: 12) {
                    AppThemeSettingsLabel("版本号", systemImage: "number.circle")

                    Spacer(minLength: 8)

                    Text(AppInfo.displayVersion)
                        .appThemeText(.secondary)
                        .textSelection(.enabled)
                }
            }

            settingsCardRow {
                Link(destination: groupURL) {
                    HStack(spacing: 12) {
                        AppThemeSettingsLabel("Telegram 群组", systemImage: "paperplane")

                        Spacer(minLength: 8)

                        Image(systemName: "arrow.up.right")
                            .font(.caption)
                            .appThemeAccent()
                    }
                }
            }
        }
        .settingsCardListStyle()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    LFNavigationStack {
        AboutSettingsView()
    }
}
