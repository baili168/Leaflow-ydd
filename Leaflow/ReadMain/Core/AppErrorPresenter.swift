import SwiftUI
import Combine

// MARK: - Toast 等级 & 消息

/// Toast 显示级别
enum ToastLevel {
    case success
    case info
    case warning
    case error
    
    var icon: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .info:    "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error:   "xmark.circle.fill"
        }
    }
    
    var tintColor: Color {
        switch self {
        case .success: .green
        case .info:    .blue
        case .warning: .orange
        case .error:   .red
        }
    }
}

/// 单条 Toast 消息
struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let level: ToastLevel
    /// 自动消失的时长（秒）
    let duration: TimeInterval
    
    static func == (lhs: ToastItem, rhs: ToastItem) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - AppErrorPresenter

/// 全局错误/提示展示器
///
/// 在 App 入口通过 `.environment()` 注入，任何 View / Service 都可以发出 toast：
/// ```swift
/// @EnvironmentObject private var presenter: AppErrorPresenter
/// presenter.show("操作成功", level: .success)
/// ```
@MainActor
class AppErrorPresenter: ObservableObject {
    static let shared = AppErrorPresenter()
    
    /// 当前正在显示的 toast（nil = 无 toast）
    @Published private(set) var current: ToastItem?
    
    /// 等待队列
    @Published private var queue: [ToastItem] = []
    
    /// 正在等待 dismiss 的定时器
    @Published private var dismissTask: Task<Void, Never>?
    
    // MARK: - Public API
    
    /// 显示一条 toast
    func show(_ message: String, level: ToastLevel = .info, duration: TimeInterval = 2.0) {
        let item = ToastItem(message: message, level: level, duration: duration)
        
        if current == nil {
            present(item)
        } else {
            // 同类型消息去重：如果队列尾项和新消息文本相同，跳过
            if queue.last?.message == message && queue.last?.level.icon == level.icon {
                return
            }
            queue.append(item)
        }
    }
    
    /// 快捷 — 成功
    func success(_ message: String, duration: TimeInterval = 1.5) {
        show(message, level: .success, duration: duration)
    }
    
    /// 快捷 — 错误
    func error(_ message: String, duration: TimeInterval = 3.0) {
        show(message, level: .error, duration: duration)
    }
    
    /// 快捷 — 警告
    func warning(_ message: String, duration: TimeInterval = 2.5) {
        show(message, level: .warning, duration: duration)
    }
    
    /// 快捷 — 从 AppError 展示
    func present(_ appError: AppError) {
        error(appError.localizedDescription)
    }
    
    /// 手动关闭当前 toast
    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        withAnimation(.easeOut(duration: 0.25)) {
            current = nil
        }
        // 延迟一帧后展示下一条（避免动画冲突）
        if !queue.isEmpty {
            let next = queue.removeFirst()
            Task { @MainActor in
                try? await RuntimeSleep.sleep(for: .milliseconds(300))
                present(next)
            }
        }
    }
    
    // MARK: - Private
    
    private func present(_ item: ToastItem) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            current = item
        }
        scheduleDismiss(after: item.duration)
    }
    
    private func scheduleDismiss(after seconds: TimeInterval) {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await RuntimeSleep.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}
