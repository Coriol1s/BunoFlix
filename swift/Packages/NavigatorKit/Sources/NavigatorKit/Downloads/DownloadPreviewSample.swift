import Foundation

/// One sample download for `DownloadManager.showPreview(_:)`.
public struct DownloadPreviewSample: Sendable {
    /// The account every sample belongs to. It points nowhere.
    static let account = DownloadAccount(server: URL(string: "https://preview.invalid")!, userID: "preview")

    public var item: MediaItem
    public var state: DownloadState
    public var expectedBytes: Int64
    /// The fraction of the file received, from 0 to 1.
    public var received: Double
    public var bytesPerSecond: Double
    public var durationSeconds: Double?
    /// The fraction watched, from 0 to 1.
    public var watched: Double
    public var isPlayed: Bool
    public var versionTitle: String?
    public var technicalLine: String?
    public var artwork: [DownloadArtwork: URL]

    public init(item: MediaItem, state: DownloadState = .ready, expectedBytes: Int64, received: Double = 1,
                bytesPerSecond: Double = 0, durationSeconds: Double? = nil, watched: Double = 0,
                isPlayed: Bool = false, versionTitle: String? = nil, technicalLine: String? = nil,
                artwork: [DownloadArtwork: URL] = [:]) {
        self.item = item
        self.state = state
        self.expectedBytes = expectedBytes
        self.received = received
        self.bytesPerSecond = bytesPerSecond
        self.durationSeconds = durationSeconds
        self.watched = watched
        self.isPlayed = isPlayed
        self.versionTitle = versionTitle
        self.technicalLine = technicalLine
        self.artwork = artwork
    }
}
