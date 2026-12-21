import AVKit
import NavigatorPlayer
import Observation

// parity: player.pip
/// Picture in Picture for the engine's current picture. AetherEngine swaps
/// between its native layer and its software source as the route changes,
/// so the controller is rebuilt whenever the engine's source changes. The
/// player also goes into Picture in Picture on its own when the app leaves
/// the foreground during playback.
@MainActor
@Observable
final class PlayerPictureInPicture: NSObject {
    private(set) var isPossible = false
    private(set) var isActive = false

    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var possibleObservation: NSKeyValueObservation?
    @ObservationIgnored private var sourceID: Int?
    @ObservationIgnored private weak var engine: (any PlayerEngine)?

    /// Rebuilds the controller when the engine or its picture source changed.
    func sync(engine: any PlayerEngine) {
        guard self.engine !== engine || sourceID != engine.pictureInPictureSourceID else { return }
        guard !isActive else { return }
        self.engine = engine
        sourceID = engine.pictureInPictureSourceID
        possibleObservation = nil
        controller?.delegate = nil
        controller = nil
        isPossible = false

        guard let controller = engine.makePictureInPictureController() else { return }
        controller.delegate = self
        #if os(iOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        self.controller = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue == true
            MainActor.assumeIsolated { self?.isPossible = possible }
        }
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func stop() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        possibleObservation = nil
        controller?.delegate = nil
        controller = nil
        isPossible = false
    }
}

extension PlayerPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = true
            engine?.setPictureInPictureActive(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = false
            engine?.setPictureInPictureActive(false)
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        MainActor.assumeIsolated {
            isActive = false
            engine?.setPictureInPictureActive(false)
        }
    }

    /// The player stays presented while the picture floats, so returning to
    /// it needs no navigation.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}
