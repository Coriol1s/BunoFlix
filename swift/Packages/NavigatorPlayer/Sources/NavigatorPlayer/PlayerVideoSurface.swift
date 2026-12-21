#if canImport(UIKit)
import SwiftUI
import UIKit

/// Shows an engine's picture. The engine owns its view, so swapping engines
/// (the AVPlayer fallback) swaps the hosted view.
public struct PlayerVideoSurface: UIViewRepresentable {
    let engine: any PlayerEngine

    public init(engine: any PlayerEngine) {
        self.engine = engine
    }

    public func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        container.clipsToBounds = true
        // Touches belong to the SwiftUI chrome and gesture plane above.
        container.isUserInteractionEnabled = false
        host(engine.makeVideoView(), in: container)
        return container
    }

    public func updateUIView(_ container: UIView, context: Context) {
        let video = engine.makeVideoView()
        if video.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            host(video, in: container)
        }
    }

    private func host(_ video: UIView, in container: UIView) {
        video.frame = container.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(video)
    }
}
#endif
