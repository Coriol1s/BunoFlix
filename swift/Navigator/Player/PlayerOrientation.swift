import NavigatorKit
import SwiftUI
import UIKit

// parity: player.orientation
/// The app's orientation rule: an iPhone stays in portrait except in the
/// player, which turns it to landscape, as the mobile app does. iPad follows
/// the device. Apple TV has no orientation.
@MainActor
enum PlayerOrientation {
    #if os(iOS)
    private(set) static var mask: UIInterfaceOrientationMask = defaultMask
    private(set) static var isLocked = false

    private static var defaultMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .all
    }
    #endif

    static func enterPlayer() {
        #if os(iOS)
        isLocked = false
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        apply(.landscape)
        #endif
    }

    static func leavePlayer() {
        #if os(iOS)
        isLocked = false
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        apply(defaultMask)
        #endif
    }

    @discardableResult
    static func toggleLock() -> Bool {
        #if os(iOS)
        if isLocked {
            isLocked = false
            apply(UIDevice.current.userInterfaceIdiom == .phone ? .landscape : .all)
        } else {
            isLocked = true
            let current: UIInterfaceOrientation? = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.effectiveGeometry.interfaceOrientation
            let lockedMask: UIInterfaceOrientationMask = switch current {
            case .landscapeLeft: .landscapeLeft
            case .landscapeRight: .landscapeRight
            case .portraitUpsideDown: .portraitUpsideDown
            case .portrait: .portrait
            default: UIDevice.current.userInterfaceIdiom == .phone ? .landscape : .all
            }
            apply(lockedMask)
        }
        return isLocked
        #else
        return false
        #endif
    }

    #if os(iOS)
    private static func apply(_ next: UIInterfaceOrientationMask) {
        mask = next
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: next)) { _ in }
        }
    }
    #endif
}

/// Supplies the orientation rule to UIKit, which asks the app delegate.
final class NavigatorAppDelegate: NSObject, UIApplicationDelegate {
    #if os(iOS)
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        DownloadManager.shared.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        PlayerOrientation.mask
    }
    #endif
}

#if os(iOS)
/// Reports the window scene's interface orientation, which tells which side
/// of a landscape iPhone holds the sensor housing.
struct InterfaceOrientationReader: UIViewRepresentable {
    let onChange: (UIInterfaceOrientation) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((UIInterfaceOrientation) -> Void)?
        private var last: UIInterfaceOrientation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        private func report() {
            guard let orientation = window?.windowScene?.effectiveGeometry.interfaceOrientation, orientation != last else { return }
            last = orientation
            let onChange = onChange
            // Report after this layout pass, not during it.
            Task { @MainActor in onChange?(orientation) }
        }
    }
}
#endif
