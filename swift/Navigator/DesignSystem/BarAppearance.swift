#if os(iOS)
import UIKit

/// Sunghyun Sans in the UIKit bars SwiftUI draws: navigation titles, large
/// titles, bar button text and tab bar labels. `NavigatorApp` applies it once
/// at launch, before the first bar exists.
///
/// tvOS keeps the system tab bar font for now. Its top tab bar sizes labels
/// for focus, and it is not verified on a TV simulator yet.
enum BarAppearance {
    @MainActor static func apply() {
        let navigationBar = UINavigationBar.appearance()
        navigationBar.titleTextAttributes = [.font: TypeRole.navigationTitle.uiFont]
        let large = TypeRole.largeTitle
        navigationBar.largeTitleTextAttributes = [.font: large.uiFont, .kern: large.tracking * large.uiFont.pointSize]

        let barButton = UIBarButtonItem.appearance()
        let buttonFont = TypeRole.body.size(17).uiFont
        for state: UIControl.State in [.normal, .highlighted, .disabled] {
            barButton.setTitleTextAttributes([.font: buttonFont], for: state)
        }

        // Tab labels keep a fixed size, as the system's do. Large text sizes
        // use the large content viewer instead. The Liquid Glass tab bar
        // ignores the `UITabBarItem` proxy and reads fonts from the bar's
        // appearance, so set them on every item layout.
        let tabFont = TypeRole.tabLabel.uiFont(scaled: false)
        let tabs = UITabBarAppearance()
        tabs.configureWithDefaultBackground()
        for layout in [tabs.stackedLayoutAppearance, tabs.inlineLayoutAppearance, tabs.compactInlineLayoutAppearance] {
            layout.normal.titleTextAttributes = [.font: tabFont]
            layout.selected.titleTextAttributes = [.font: tabFont]
        }
        let tabBar = UITabBar.appearance()
        tabBar.standardAppearance = tabs
        tabBar.scrollEdgeAppearance = tabs
    }
}
#endif
