import SwiftUI

/// One step in the directory-browser navigation stack. Each push of a
/// directory (or jump from the remote list / favorites) appends one of these
/// to the owning NavigationStack's path, so edge-swipe-back pops exactly one
/// directory at a time.
struct BrowserStep: Hashable, Codable {
    let remote: String
    /// "" for the remote root.
    let path: String
}

/// Closure injected into the environment by whichever NavigationStack owns
/// the current navigation path. FileBrowserView calls this from its toolbar
/// home button to jump straight back to the stack's root.
private struct PopToRootKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var popToRoot: () -> Void {
        get { self[PopToRootKey.self] }
        set { self[PopToRootKey.self] = newValue }
    }
}
