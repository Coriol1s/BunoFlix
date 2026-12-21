#if os(iOS)
import NavigatorKit
import SwiftUI
import UIKit

// parity: downloads.network-policy
// parity: downloads.storage
/// Storage for downloads, as in the iOS Settings app: the space the files
/// use and the space left on the device, with the network rule below.
struct DownloadsSettingsSection: View {
    @Environment(AppModel.self) private var app
    @Environment(DownloadManager.self) private var downloads
    @State private var availableBytes: Int64?

    var body: some View {
        let saved = downloads.records(for: app.downloadAccount)
        Section {
            LabeledContent("Used by downloads", value: DownloadDisplay.bytes(Self.used(saved)))
                .monospacedDigit()
                .accessibilityIdentifier("settings-downloads-used")
            if let availableBytes {
                LabeledContent("Available on \(UIDevice.current.model)", value: DownloadDisplay.bytes(availableBytes))
                    .monospacedDigit()
                    .accessibilityIdentifier("settings-downloads-available")
            }
        } header: {
            ListHeader("Downloads")
        } footer: {
            ListFooter("Downloads use Wi-Fi and pause on a low data connection.")
        }
        .groupedRows()
        .task(id: saved.count) { availableBytes = Self.availableCapacity() }
    }

    private static func used(_ records: [DownloadRecord]) -> Int64 {
        records.reduce(Int64(0)) { total, record in
            let (sum, overflow) = total.addingReportingOverflow(max(0, record.receivedBytes))
            return overflow ? Int64.max : sum
        }
    }

    private static func availableCapacity() -> Int64? {
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
#endif
