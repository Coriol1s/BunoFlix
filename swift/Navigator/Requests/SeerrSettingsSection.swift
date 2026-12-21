#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: settings.seerr-requests
/// Connects a Seerr (Jellyseerr, Overseerr) server so title pages can
/// request what the library lacks. Not connected, one row opens the connect
/// sheet. Connected, the row names the user and server, and Disconnect
/// follows in red.
struct SeerrSettingsSection: View {
    @Environment(SeerrAccount.self) private var account
    @Environment(HapticsService.self) private var haptics
    /// Owned by Settings, which presents the sheet from a row that stays put
    /// when the connection flips this section's rows.
    @Binding var showsConnect: Bool
    @State private var error: String?

    var body: some View {
        Section {
            if let session = account.session {
                connected(session)
            } else {
                Button {
                    haptics.play(.selection)
                    showsConnect = true
                } label: {
                    HStack(spacing: Spacing.m) {
                        CreditLogoView(logo: .color("credit-seerr"), size: 30)
                        Text("Connect Seerr")
                    }
                }
                .accessibilityIdentifier("seerr-connect")
            }
        } header: {
            ListHeader("Requests")
        } footer: {
            if let error {
                ListFooter(error, isError: true)
                    .accessibilityIdentifier("seerr-disconnect-error")
            } else if account.session == nil {
                ListFooter("Request movies and shows your server doesn’t have")
            }
        }
        .groupedRows()
    }

    @ViewBuilder
    private func connected(_ session: SeerrSession) -> some View {
        let detail = "\(session.method == .key ? "API key" : "Signed in") · \(account.host ?? session.server)"
        HStack(spacing: Spacing.m) {
            CreditLogoView(logo: .color("credit-seerr"), size: 30)
            SubtitleRow(title: session.userName, subtitle: detail)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("seerr-account")

        Button(role: .destructive) {
            haptics.play(.selection)
            do {
                try account.disconnect()
                error = nil
                haptics.play(.remove)
            } catch {
                haptics.play(.failure)
                self.error = "Could not disconnect Seerr on this device. Try again."
            }
        } label: {
            Text("Disconnect")
                .frame(maxWidth: .infinity)
        }
        .accessibilityLabel("Disconnect Seerr")
        .accessibilityIdentifier("seerr-disconnect")
    }
}
#endif
