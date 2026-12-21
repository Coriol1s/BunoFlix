import Foundation
import NavigatorKit
import NavigatorPlayer
import Observation

// parity: player.subtitle-secondary
/// The second subtitle track of one playback. The engines decode a single
/// subtitle track, so this one is fetched as WebVTT from Jellyfin and drawn
/// by the host, which works the same on every engine. The choice lasts for
/// this playback only: a new item gets a new player model and starts Off.
@MainActor
@Observable
final class PlayerSecondarySubtitle {
    /// The Jellyfin stream index of the chosen track, or nil for Off.
    private(set) var selectedIndex: Int?
    private(set) var cues: [PlayerTextCue] = []
    /// The file could not be fetched or held no cues.
    private(set) var failed = false

    @ObservationIgnored private var task: Task<Void, Never>?
    // cues by stream index, so flipping back to a track does not fetch again
    @ObservationIgnored private var cache: [Int: [PlayerTextCue]] = [:]

    func select(_ option: SecondarySubtitleOption?) {
        task?.cancel()
        task = nil
        failed = false
        guard let option else {
            selectedIndex = nil
            cues = []
            return
        }
        selectedIndex = option.streamIndex
        if let cached = cache[option.streamIndex] {
            cues = cached
            return
        }
        cues = []
        let index = option.streamIndex
        task = Task { [weak self] in
            let parsed = await Self.fetchCues(from: option.url)
            guard let self, !Task.isCancelled, self.selectedIndex == index else { return }
            if let parsed {
                cache[index] = parsed
                cues = parsed
            } else {
                failed = true
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// The line showing now. Follows the main subtitle's delay, so a viewer
    /// who retimes one file keeps both lines together.
    func text(clock: Double, delay: Double) -> String {
        guard selectedIndex != nil, !cues.isEmpty else { return "" }
        return WebVTT.activeText(cues, clock: clock, delay: delay)
    }

    private nonisolated static func fetchCues(from url: URL) async -> [PlayerTextCue]? {
        do {
            // URLSession reads a downloaded file:// subtitle the same way
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            let cues = WebVTT.parse(text)
            return cues.isEmpty ? nil : cues
        } catch {
            return nil
        }
    }
}
