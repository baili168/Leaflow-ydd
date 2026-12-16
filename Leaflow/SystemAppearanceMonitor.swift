import SwiftUI
import UIKit

struct SystemAppearanceEventGate {
    private(set) var lastStyle: UIUserInterfaceStyle?

    mutating func accepts(_ style: UIUserInterfaceStyle) -> Bool {
        guard Self.specifiedStyle(style) != nil else { return false }
        guard lastStyle != style else { return false }
        lastStyle = style
        return true
    }

    static func specifiedStyle(_ style: UIUserInterfaceStyle) -> UIUserInterfaceStyle? {
        switch style {
        case .light, .dark:
            return style
        default:
            return nil
        }
    }
}

@MainActor
final class SystemAppearanceDispatcher {
    static let shared = SystemAppearanceDispatcher()

    /// Thread-safe snapshot readable from background Java IO threads without touching UIKit.
    nonisolated static let latestIsDark = LockedState<Bool>(false)

    private var eventGate = SystemAppearanceEventGate()

    @discardableResult
    func dispatch(_ style: UIUserInterfaceStyle, source: String) -> Bool {
        guard eventGate.accepts(style) else {
            Logger.debug("[SystemAppearance] skip duplicate/unspecified source=\(source)", module: .general)
            return false
        }

        Self.latestIsDark.value = (style == .dark)
        LegadoCoreEngineRuntime.pushRuntimeConfigIfBooted()

        Logger.debug(
            "[SystemAppearance] observed style=\(style == .dark ? "dark" : "light") source=\(source)",
            module: .general
        )
        AppThemeManager.shared.applyObservedSystemAppearance(style, source: source)
        ThemeManager.shared.applyObservedSystemAppearance(style, source: source)
        return true
    }

    func syncCurrentAppearance(source: String) {
        guard let style = Self.resolvedSystemUserInterfaceStyle() else {
            Logger.debug("[SystemAppearance] sync skipped no system style source=\(source)", module: .general)
            return
        }
        dispatch(style, source: source)
    }

    func syncAppearance(from scene: UIWindowScene, source: String) {
        guard let style = Self.specifiedStyle(scene.screen.traitCollection.userInterfaceStyle) else {
            syncCurrentAppearance(source: source)
            return
        }
        dispatch(style, source: source)
    }

    private static func specifiedStyle(_ style: UIUserInterfaceStyle) -> UIUserInterfaceStyle? {
        SystemAppearanceEventGate.specifiedStyle(style)
    }

    private static func resolvedSystemUserInterfaceStyle() -> UIUserInterfaceStyle? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState != .unattached }
        let preferredStates: [UIScene.ActivationState] = [
            .foregroundActive,
            .foregroundInactive,
            .background
        ]

        for state in preferredStates {
            if let style = scenes
                .filter({ $0.activationState == state })
                .compactMap({ specifiedStyle($0.screen.traitCollection.userInterfaceStyle) })
                .first {
                return style
            }
        }

        return nil
    }
}

@MainActor
private struct SystemAppearanceMonitorModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                SystemAppearanceProbe()
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
            .task {
                await Task.yield()
                SystemAppearanceDispatcher.shared.syncCurrentAppearance(source: "app.root.task")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                SystemAppearanceDispatcher.shared.syncCurrentAppearance(source: "app.didBecomeActive")
            }
    }
}

extension View {
    @MainActor
    func systemAppearanceMonitor() -> some View {
        modifier(SystemAppearanceMonitorModifier())
    }
}

private struct SystemAppearanceProbe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SystemAppearanceProbeViewController {
        SystemAppearanceProbeViewController()
    }

    func updateUIViewController(_ controller: SystemAppearanceProbeViewController, context: Context) {
        Task { @MainActor in
            controller.refreshSceneRegistration(source: "probe.update")
        }
    }
}

@MainActor
private final class SystemAppearanceProbeViewController: UIViewController {
    private weak var registeredScene: UIWindowScene?
    private var unregisterTraits: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshSceneRegistration(source: "probe.didAppear")
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refreshSceneRegistration(source: "probe.layout")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0) {
            // Read the screen's traits, so an app-specific appearance override
            // does not become the observed system appearance.
            refreshSceneRegistration(source: "probe.legacyTraitChange")
        }
    }

    func refreshSceneRegistration(source: String) {
        guard let scene = view.window?.windowScene else { return }

        if registeredScene !== scene {
            unregisterTraits?()
            unregisterTraits = nil
            if #available(iOS 17.0, *) {
                let registration = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                    (scene: UIWindowScene, _: UITraitCollection) in
                    Task { @MainActor in
                        SystemAppearanceDispatcher.shared.syncAppearance(from: scene, source: "scene.traitChange")
                    }
                }
                unregisterTraits = { [weak scene] in scene?.unregisterForTraitChanges(registration) }
            }
            registeredScene = scene
        }

        SystemAppearanceDispatcher.shared.syncAppearance(from: scene, source: source)
    }
}
