#if os(iOS)
import NavigatorKit
import SwiftUI

/// The Seerr mark and heading over the connect fields, in the sheet
/// `SignInView` uses for Jellyfin: the same glass capsule fields, error
/// line and full-width action pill. A missing value turns its field red and
/// shakes it once; a failed request shows its message above the button.
struct SeerrConnectView: View {
    @Environment(SeerrAccount.self) private var account
    @Environment(AppModel.self) private var app
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentHeight: CGFloat = 0

    enum Method: Hashable {
        case account, key
    }

    enum Field: Hashable {
        case address, username, password, key
    }

    @State private var method = Method.account
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var apiKey = ""
    @State private var error: String?
    @State private var working = false
    @State private var missing: Field?
    @State private var shakes = 0
    @FocusState private var focus: Field?

    private var isDialog: Bool { sizeClass == .regular }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .padding(.top, isDialog ? 28 : 44)
                        .padding(.bottom, isDialog ? 24 : 20)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .environment(\.formScrollProxy, proxy)
            }
            .scrollBounceBehavior(.basedOnSize)
            .ignoresSafeArea(.container, edges: .top)
            .background {
                if usesLiquidGlass {
                    Palette.card.opacity(0.4).ignoresSafeArea()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetCloseButton { dismiss() }
                        .accessibilityIdentifier("seerr-connect-close")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .frame(idealHeight: contentHeight > 0 ? contentHeight : nil)
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .presentationDetents(contentHeight > 0 ? [.height(contentHeight)] : [.medium])
        .presentationDragIndicator(.hidden)
        .presentationBackground {
            if !usesLiquidGlass { Palette.card }
        }
        .onAppear {
            // the Seerr account is usually the Jellyfin one
            if username.isEmpty, let name = app.service?.session.userName { username = name }
        }
    }

    private var content: some View {
        VStack(spacing: Spacing.xxxl) {
            VStack(spacing: Spacing.l) {
                CreditLogoView(logo: .color("credit-seerr"), size: 44)
                Text("Connect Seerr")
                    .navigatorFont(.sheetHeading)
                    .modifier(TextBoxTrim(role: .sheetHeading, edges: .bottom))
                    .foregroundStyle(Palette.foreground)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            form
        }
        .padding(.horizontal, isDialog ? Spacing.xxxl : 20)
        .frame(maxWidth: isDialog ? .infinity : 440)
        .frame(maxWidth: .infinity)
    }

    private var form: some View {
        VStack(spacing: 24) {
            // Seerr takes its own account or an API key, so the choice leads the form
            Picker("Connect with", selection: $method) {
                Text("Sign in").tag(Method.account)
                Text("API key").tag(Method.key)
            }
            .pickerStyle(.segmented)
            .disabled(working)
            .onChange(of: method) {
                error = nil
                missing = nil
            }
            .accessibilityIdentifier("seerr-connect-method")

            VStack(spacing: Spacing.m) {
                textField("Server address", icon: .server, text: $address, field: .address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                if method == .account {
                    textField("Username or email", icon: .user, text: $username, field: .username)
                        .textContentType(.username)
                    secureField("Password", text: $password, field: .password)
                        .textContentType(.password)
                } else {
                    secureField("API key", text: $apiKey, field: .key)
                    Text("In Seerr, open Settings, General. Requests come from the key’s owner, usually the admin.")
                        .navigatorFont(.caption)
                        // the same small-text color as the Quick Connect hint
                        .foregroundStyle(Palette.glassMutedForeground)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.xs)
                        .accessibilityIdentifier("seerr-connect-key-hint")
                }
            }

            if let error {
                Text(error)
                    .navigatorFont(.notice)
                    .foregroundStyle(Palette.destructive)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("seerr-connect-error")
            }

            Button(action: submit) {
                HStack(spacing: Spacing.s) {
                    if working { ProgressView() }
                    Text("Connect")
                }
                .frame(maxWidth: .infinity, minHeight: 52)
            }
            .pillButton(.action)
            .disabled(working)
            .accessibilityIdentifier("seerr-connect-submit")
        }
        .onChange(of: focus) { _, field in
            guard let field, let scrollProxy else { return }
            // let the keyboard inset land first, then bring the field above it
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                withAnimation(reduceMotion ? nil : .smooth) { scrollProxy.scrollTo(field, anchor: .center) }
            }
        }
    }

    @Environment(\.formScrollProxy) private var scrollProxy

    private func textField(_ title: String, icon: Lucide, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: Spacing.m) {
            fieldIcon(icon, field: field)
            TextField(title, text: text, prompt: prompt(title, field: field))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: field)
                .submitLabel(.next)
                .onSubmit { focus = field == .address ? .username : .password }
                .onChange(of: text.wrappedValue) { edited(field) }
                .accessibilityIdentifier("seerr-connect-\(field)")
        }
        .modifier(SignInFieldShell(focused: focus == field, invalid: missing == field, shakes: missing == field ? shakes : 0))
        .disabled(working)
        .id(field)
    }

    private func secureField(_ title: String, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: Spacing.m) {
            fieldIcon(.lock, field: field)
            SecureField(title, text: text, prompt: prompt(title, field: field))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: field)
                .submitLabel(.go)
                .onSubmit(submit)
                .onChange(of: text.wrappedValue) { edited(field) }
                .accessibilityIdentifier("seerr-connect-\(field)")
        }
        .modifier(SignInFieldShell(focused: focus == field, invalid: missing == field, shakes: missing == field ? shakes : 0))
        .disabled(working)
        .id(field)
    }

    private func fieldIcon(_ icon: Lucide, field: Field) -> some View {
        LucideIcon(icon, size: 18, strokeWidth: 2)
            .foregroundStyle(missing == field ? Palette.destructive : focus == field ? Palette.foreground : Palette.mutedForeground)
    }

    private func prompt(_ title: String, field: Field) -> Text {
        Text(title).foregroundStyle(missing == field ? Palette.destructive : Palette.mutedForeground)
    }

    private func edited(_ field: Field) {
        error = nil
        if missing == field { missing = nil }
    }

    private func flagMissing(_ field: Field, message: String) {
        error = nil
        missing = field
        shakes += 1
        haptics.play(.failure)
        focus = field
        AccessibilityNotification.Announcement(message).post()
    }

    private func submit() {
        guard !working else { return }
        let server = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if server.isEmpty {
            flagMissing(.address, message: "Enter your Seerr server address")
            return
        }
        let input: SeerrConnectInput
        if method == .key {
            if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flagMissing(.key, message: "Enter your API key")
                return
            }
            input = .key(server: server, apiKey: apiKey)
        } else {
            if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flagMissing(.username, message: "Enter your username or email")
                return
            }
            input = .account(server: server, username: username, password: password)
        }
        haptics.play(.impact)
        working = true
        error = nil
        missing = nil
        focus = nil
        Task {
            defer { working = false }
            do {
                try await account.connect(input)
                haptics.play(.success)
                // a password or key is not kept in the form once it is saved
                password = ""
                apiKey = ""
                dismiss()
            } catch let failure as SeerrError {
                haptics.play(.failure)
                error = failure.message
            } catch {
                haptics.play(.failure)
                self.error = "Could not save the connection securely. Try again."
            }
        }
    }
}
#endif
