import SwiftUI

extension View {
    /// Hide/show persistent system overlays (e.g. Home Indicator).
    /// - Parameter hidden: When true, tries to hide system overlays for a more immersive experience.
    @ViewBuilder
    func immersiveSystemOverlays(hidden: Bool) -> some View {
        if #available(iOS 16.0, *) {
            persistentSystemOverlays(hidden ? .hidden : .visible)
        } else {
            self
        }
    }

    @ViewBuilder
    func browserBarsHidden() -> some View {
        if #available(iOS 16.0, *) {
            toolbar(.hidden, for: .tabBar, .navigationBar)
        } else {
            navigationBarHidden(true)
        }
    }
}
