#if os(iOS)
import SwiftUI
import UIKit

/// Keeps the edge swipe back on a page that hides the navigation bar, as the
/// title page does. UIKit's own delegate refuses the swipe once the bar is
/// hidden. `isEnabled` turns it off while something on the page, such as
/// the stream page, owns the edge pan.
struct InteractivePopGesture: UIViewControllerRepresentable {
    var isEnabled: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> Host {
        Host(coordinator: context.coordinator)
    }

    func updateUIViewController(_ host: Host, context: Context) {
        context.coordinator.isEnabled = isEnabled
        host.attach()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true
        weak var navigation: UINavigationController?
        /// iOS 26's swipe-anywhere pop. Here it only starts near the leading
        /// edge, so the page's horizontal rails keep their swipes.
        weak var contentPop: UIGestureRecognizer?

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let navigation, isEnabled, navigation.viewControllers.count > 1, navigation.transitionCoordinator == nil else { return false }
            guard recognizer === contentPop else { return true }
            let x = recognizer.location(in: navigation.view).x
            let leading = navigation.view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? navigation.view.bounds.width - x : x
            return leading <= 44
        }
    }

    /// Takes over the pop gesture's delegate while the page is on screen and
    /// hands the original back when it leaves.
    final class Host: UIViewController {
        private let coordinator: Coordinator
        private weak var original: UIGestureRecognizerDelegate?
        private weak var originalContent: UIGestureRecognizerDelegate?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attach()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let navigation = navigationController else { return }
            if let pop = navigation.interactivePopGestureRecognizer, pop.delegate === coordinator {
                pop.delegate = original
            }
            if #available(iOS 26, *), let pop = navigation.interactiveContentPopGestureRecognizer, pop.delegate === coordinator {
                pop.delegate = originalContent
            }
        }

        func attach() {
            guard let navigation = navigationController else { return }
            coordinator.navigation = navigation
            if let pop = navigation.interactivePopGestureRecognizer {
                if pop.delegate !== coordinator {
                    original = pop.delegate
                    pop.delegate = coordinator
                }
                pop.isEnabled = true
            }
            // iOS 26 also pops from a swipe anywhere in the content.
            if #available(iOS 26, *), let pop = navigation.interactiveContentPopGestureRecognizer {
                coordinator.contentPop = pop
                if pop.delegate !== coordinator {
                    originalContent = pop.delegate
                    pop.delegate = coordinator
                }
                pop.isEnabled = true
            }
        }
    }
}
#endif
