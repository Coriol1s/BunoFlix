#if os(iOS)
import SwiftUI
import UIKit

/// Hides the tab bar while a pushed page is on screen, as the stream page
/// needs: it is a focused task with its own Back control.
///
/// SwiftUI's `toolbarVisibility(.hidden, for: .tabBar)` only brings the bar
/// back after a pop ends, so it snaps in late. This drives the tab bar
/// controller instead. The bar hides as the push starts. A full-screen cover
/// over the page (the player) leaves the bar alone.
///
/// The tab bar controller draws its bar above every page of the stack, so
/// a bar shown as the pop starts would sit on top of the leaving page. The
/// bar belongs to the page underneath: as the push starts, the host keeps a
/// picture of the bar over that page. As a pop starts (Back, back swipe,
/// swipe down or pinch), the picture goes into the transition between the
/// two pages, so the leaving page moves over it. The real bar replaces it
/// when the pop ends. A cancelled swipe removes it and keeps the bar hidden.
struct TabBarHiddenWhileShown: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ host: Host, context: Context) {}

    final class Host: UIViewController {
        /// Kept from the push, since a popped page no longer has them.
        private weak var tabs: UITabBarController?
        private weak var navigation: UINavigationController?
        private var picture: BarPicture?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            tabs = tabBarController
            navigation = navigationController
            if let tabs, let navigation, !tabs.isTabBarHidden {
                picture = BarPicture(tabs: tabs, content: navigation.view)
            }
            setTabBarHidden(true, animated: animated)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // Only a pop shows the bar, not a cover presented over the page.
            // SwiftUI's zoom pop leaves `isMovingFromParent` false, but the
            // stack drops the page as the pop starts.
            guard let page, let navigation, !navigation.viewControllers.contains(page) else { return }
            if let coordinator = transitionCoordinator, placePictureUnderPage(coordinator) { return }
            // No picture fits, for example after a rotation: show the bar now.
            setTabBarHidden(false, animated: animated)
            transitionCoordinator?.notifyWhenInteractionChanges { [weak self] context in
                if context.isCancelled { self?.setTabBarHidden(true, animated: true) }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // A safety net if a pop skipped the transition above.
            if page?.parent == nil { setTabBarHidden(false, animated: false) }
        }

        /// Puts the bar's picture just above the page the pop returns to,
        /// under the leaving page, and swaps in the real bar when it ends.
        /// The transition adds the returning page to its container only as
        /// the animation starts, so the picture goes in then.
        private func placePictureUnderPage(_ coordinator: UIViewControllerTransitionCoordinator) -> Bool {
            guard let tabs, let picture, picture.fits(tabs) else { return false }
            let image = UIImageView(image: picture.image)
            image.isUserInteractionEnabled = false
            // The bar is a capsule.
            image.layer.cornerRadius = min(picture.frame.width, picture.frame.height) / 2
            image.layer.masksToBounds = true
            var shownEarly = false
            coordinator.animate(alongsideTransition: { [weak self] context in
                let container = context.containerView
                // The returning page, or the view that holds it in the container.
                var below = context.viewController(forKey: .to)?.view
                while let view = below, view.superview !== container { below = view.superview }
                guard let below else {
                    // An unknown transition: show the bar as before.
                    shownEarly = true
                    self?.setTabBarHidden(false, animated: true)
                    return
                }
                // This runs inside the transition's animation; the picture
                // must not animate into place.
                UIView.performWithoutAnimation {
                    image.frame = container.convert(picture.frame, from: tabs.view)
                    container.insertSubview(image, aboveSubview: below)
                }
            }) { [weak self] context in
                image.removeFromSuperview()
                if !context.isCancelled { self?.setTabBarHidden(false, animated: false) }
                else if shownEarly { self?.setTabBarHidden(true, animated: true) }
            }
            return true
        }

        /// The controller the navigation stack pushed: this host's ancestor
        /// whose parent is the navigation controller.
        private var page: UIViewController? {
            var controller: UIViewController? = self
            while let current = controller, !(current.parent is UINavigationController) {
                controller = current.parent
            }
            return controller
        }

        private func setTabBarHidden(_ hidden: Bool, animated: Bool) {
            guard let tabs = tabs ?? tabBarController, tabs.isTabBarHidden != hidden else { return }
            tabs.setTabBarHidden(hidden, animated: animated)
        }
    }
}

/// The tab bar as it shows over a page, taken from the screen with the page
/// under its glass. The picture is the bar's capsule only: the page around
/// it can change before the pop (the header blur, for one), and a stale
/// rectangle around the bar would show.
@MainActor
private struct BarPicture {
    let image: UIImage
    /// In the tab bar controller's view.
    let frame: CGRect
    private let size: CGSize
    private let style: UIUserInterfaceStyle

    /// `content` is the view that holds the pages. The tab bar controller
    /// draws the bar in its other subviews.
    init?(tabs: UITabBarController, content: UIView) {
        let root = tabs.view!
        var bar = CGRect.null
        for layer in root.subviews where !content.isDescendant(of: layer) && Self.shows(layer) {
            bar = bar.union(Self.drawnFrame(in: layer, root: root, depth: 0))
        }
        let frame = bar.intersection(root.bounds)
        guard !frame.isNull, frame.width > 0, frame.height > 0, frame.height < root.bounds.height / 3 else { return nil }
        let format = UIGraphicsImageRendererFormat(for: tabs.traitCollection)
        format.opaque = false
        // The last frame on screen, before the push changes anything.
        image = UIGraphicsImageRenderer(bounds: frame, format: format).image { _ in
            root.drawHierarchy(in: root.bounds, afterScreenUpdates: false)
        }
        self.frame = frame
        size = root.bounds.size
        style = tabs.traitCollection.userInterfaceStyle
    }

    /// The picture still matches the bar the pop brings back.
    func fits(_ tabs: UITabBarController) -> Bool {
        tabs.view.bounds.size == size && tabs.traitCollection.userInterfaceStyle == style
    }

    private static func shows(_ view: UIView) -> Bool {
        !view.isHidden && view.alpha > 0.01
    }

    /// The union of the parts that draw something. A container as wide as
    /// its parent, like the full-width bar layer, only holds the drawn parts.
    private static func drawnFrame(in view: UIView, root: UIView, depth: Int) -> CGRect {
        var frame = CGRect.null
        for child in view.subviews where shows(child) {
            let childFrame = child.convert(child.bounds, to: root)
            if childFrame.width < view.bounds.width - 1 || depth >= 2 {
                frame = frame.union(childFrame)
            } else {
                frame = frame.union(drawnFrame(in: child, root: root, depth: depth + 1))
            }
        }
        return frame
    }
}
#endif
