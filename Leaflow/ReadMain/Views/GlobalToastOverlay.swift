import SwiftUI

// MARK: - Toast Overlay View

/// 全局 Toast 浮层，配合 `AppErrorPresenter` 使用
///
/// 在 MainTabView 层通过 `.globalToastOverlay()` 一次挂载即可。
struct GlobalToastOverlay: View {
    @EnvironmentObject private var presenter: AppErrorPresenter
    
    var body: some View {
        ZStack(alignment: .top) {
            // 透明底层（不拦截触摸）
            Color.clear
                .allowsHitTesting(false)
            
            if let item = presenter.current {
                toastCard(item)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 8)
                    .onTapGesture {
                        presenter.dismiss()
                    }
                    .id(item.id) // 让 SwiftUI 区分不同 toast
            }
        }
        .animation(.lfSpring(duration: 0.35, bounce: 0.2), value: presenter.current)
    }
    
    @ViewBuilder
    private func toastCard(_ item: ToastItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.level.icon)
                .foregroundStyle(item.level.tintColor)
                .font(.body.weight(.semibold))
            
            Text(item.message)
                .font(.subheadline)
                .foregroundStyle(.white)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
    }
}

// MARK: - ViewModifier 便捷挂载

extension View {
    /// 在视图树顶层挂载全局 toast overlay
    func globalToastOverlay() -> some View {
        self.overlay(alignment: .top) {
            GlobalToastOverlay()
        }
    }
}

// MARK: - Global JS Toast Modifier

private struct OverlayToastItem: Equatable {
    let message: String
    let duration: TimeInterval
}

/// 全局监听 java.toast / java.longToast 通知，在底部显示 toast
struct GlobalJSToastModifier: ViewModifier {
    @State private var toastMessages: [OverlayToastItem] = []
    @State private var currentToast: OverlayToastItem?
    @State private var toastTask: Task<Void, Never>?
    
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = currentToast {
                    Text(toast.message)
                        .font(.footnote)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                        .padding(.bottom, 100)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onTapGesture {
                            toastTask?.cancel()
                            withAnimation { currentToast = nil }
                            if !toastMessages.isEmpty {
                                showNextToast()
                            }
                        }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: currentToast)
            .onDisappear {
                toastTask?.cancel()
                toastTask = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: JSToastBridge.notificationName)) { notification in
                guard let msg = notification.userInfo?["message"] as? String,
                      !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let isLong = notification.userInfo?["isLong"] as? Bool ?? false
                enqueueToast(msg, duration: isLong ? 4.0 : 2.5)
            }
    }
    
    private func enqueueToast(_ message: String, duration: TimeInterval = 2.5) {
        toastMessages.append(OverlayToastItem(message: message, duration: duration))
        if currentToast == nil {
            showNextToast()
        }
    }
    
    private func showNextToast() {
        toastTask?.cancel()
        guard !toastMessages.isEmpty else {
            currentToast = nil
            toastTask = nil
            return
        }
        let toast = toastMessages.removeFirst()
        withAnimation { currentToast = toast }
        toastTask = Task { @MainActor in
            let durationNs = UInt64(max(0.1, toast.duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            withAnimation { currentToast = nil }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            showNextToast()
        }
    }
}
