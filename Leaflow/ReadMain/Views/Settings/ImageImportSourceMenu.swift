import SwiftUI

struct ImageImportSourceMenu: View {
    let title: String
    let importFromPhotos: () -> Void
    let importFromFiles: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeManager = AppThemeManager.shared

    private var themeAccentColor: Color {
        themeManager.accentColor(for: themeManager.effectiveColorScheme(for: colorScheme))
    }

    var body: some View {
        Menu {
            Button {
                importFromPhotos()
            } label: {
                Label("从相册导入", systemImage: "photo.on.rectangle")
            }

            Button {
                importFromFiles()
            } label: {
                Label("从文件导入", systemImage: "folder")
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(themeAccentColor)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                Capsule()
                    .fill(themeAccentColor.opacity(0.12))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: true)
    }
}
