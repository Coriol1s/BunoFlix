import NavigatorKit
import SwiftUI

// parity: account.authorize-device
/// Approves another device's Quick Connect code for the signed-in user
/// (`Route.authorizeDevice`, from the Jellyfin section of Settings). A
/// grouped form: the code field, then the Authorize button. The footer
/// explains the field, or shows the result.
struct AuthorizeDeviceView: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @State private var code = ""
    @State private var working = false
    @State private var outcome: Outcome?
    @FocusState private var editing: Bool

    private enum Outcome: Equatable {
        case authorized
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                TextField("Code", text: $code, prompt: Text("6-digit code"))
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .autocorrectionDisabled()
                    .monospacedDigit()
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .onChange(of: code) { _, typed in
                        let digits = QuickConnect.normalizedCode(typed)
                        if digits != typed { code = digits }
                        if outcome != nil, typed != "" { outcome = nil }
                    }
                    .disabled(working)
                    .accessibilityLabel("Quick Connect code")
                    .accessibilityIdentifier("authorize-code")
            } header: {
                ListHeader("Quick Connect")
            } footer: {
                footer
            }
            .groupedRows()

            Section {
                Button(action: submit) {
                    HStack(spacing: Spacing.s) {
                        if working { ProgressView() }
                        Text("Authorize")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(working)
                .accessibilityValue(working ? "In progress" : "")
                .accessibilityIdentifier("authorize-submit")
            }
            .groupedRows()
        }
        .groupedList()
        #if os(iOS)
        .listPageHeader("Authorize a device")
        #else
        .navigationTitle("Authorize a device")
        #endif
        .onAppear { editing = true }
    }

    @ViewBuilder
    private var footer: some View {
        switch outcome {
        case .authorized:
            ListFooter("Device authorized. It signs in to your account now.")
                .accessibilityIdentifier("authorize-success")
        case let .failed(message):
            ListFooter(message, isError: true)
                .accessibilityIdentifier("authorize-error")
        case nil:
            ListFooter("Enter the code that the other device shows. That device then signs in as you.")
        }
    }

    private func submit() {
        guard !working, let service = model.service else { return }
        guard QuickConnect.isComplete(code) else {
            haptics.play(.failure)
            outcome = .failed(QuickConnectError.incompleteCode.localizedDescription)
            return
        }
        haptics.play(.impact)
        working = true
        outcome = nil
        let submitted = code
        Task {
            defer { working = false }
            do {
                try await service.authorizeQuickConnect(code: submitted)
                code = ""
                outcome = .authorized
                haptics.play(.success)
                AccessibilityNotification.Announcement("Device authorized").post()
            } catch is CancellationError {
                return
            } catch {
                haptics.play(.failure)
                outcome = .failed(error.localizedDescription)
                AccessibilityNotification.Announcement(error.localizedDescription).post()
            }
        }
    }
}
