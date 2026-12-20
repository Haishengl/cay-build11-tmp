import SwiftUI

extension View {
    /// Hide/show persistent system overlays (e.g. Home Indicator).
    /// - Parameter hidden: When true, tries to hide system overlays for a more immersive experience.
    @ViewBuilder
    func immersiveSystemOverlays(hidden: Bool) -> some View {
        persistentSystemOverlays(hidden ? .hidden : .visible)
    }
}
