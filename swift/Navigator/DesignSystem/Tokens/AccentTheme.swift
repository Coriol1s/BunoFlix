import NavigatorKit
import SwiftUI

/// The accent colour in use. `Palette.primary` reads it, so a view that
/// draws an accent redraws when the setting changes.
@Observable
final class AccentTheme: @unchecked Sendable {
    static let shared = AccentTheme()
    /// Set on the main thread, by the app, from `AppSettings.accent`.
    var accent: AccentPreference

    private init() {
        accent = UserDefaults.standard.string(forKey: AppSettings.Key.accent).flatMap(AccentPreference.init(rawValue:)) ?? .blue
    }
}
