import NavigatorKit
import SwiftUI

// parity: account.password-sign-in
/// The Jellyfin mark and heading over `SignInForm`, from
/// `mobile/components/details/jellyfin-sign-in.tsx`.
struct SignInView: View {
    enum Presentation {
        /// The phone drawer: a glass sheet sized to the form.
        case sheet
        /// The wide-window dialog: a form sheet sized to the form.
        case dialog
        /// A whole screen (tvOS while signed out).
        case page
    }

    var presentation: Presentation = .page

    // parity: account.quick-connect
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass
    @State private var contentHeight: CGFloat = 0
    /// True on the Quick Connect step. A sheet then shows Back in place of
    /// Close, as the HIG asks for the later steps of a multi-step sheet.
    @State private var usingQuickConnect = false

    var body: some View {
        switch presentation {
        case .page:
            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .padding(.vertical, LayoutMetrics.isTV ? 80 : 48)
                }
                .environment(\.formScrollProxy, proxy)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Palette.background)
        case .sheet, .dialog:
            sheet
        }
    }

    /// As in Apple's own sheets, a single-view sheet closes from the leading
    /// edge of its toolbar and has no grabber, since it does not resize. The
    /// material is mobile's sign-in surface: Liquid Glass under a 40% theme
    /// tint, so small text stays readable over a busy hero, and a solid card
    /// when Liquid Glass is off in Settings or Reduce Transparency is on.
    private var sheet: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    // No bar above the form: the mark sits about as far from
                    // the top edge as the button sits from the bottom edge
                    // (the drawer's bottom includes the home indicator area).
                    content
                        .padding(.top, presentation == .dialog ? 28 : 44)
                        // A drawer ending on the code step's thin status line,
                        // not a button, sits 8 points lower so the line does
                        // not float above the home indicator area. A dialog
                        // (iPad) has no home indicator below it, so its code
                        // step ends 32 points under the status line: the
                        // same gap as inside the step, so the line does not
                        // press on the card's edge.
                        .padding(.bottom, presentation == .dialog ? (usingQuickConnect ? Spacing.xxxl : 24) : usingQuickConnect ? 12 : 20)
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
                #if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    Group {
                        if usingQuickConnect {
                            SheetBackButton {
                                withAnimation(Motion.easeOut(0.3)) { usingQuickConnect = false }
                            }
                            .accessibilityIdentifier("quick-connect-back")
                        } else {
                            SheetCloseButton { dismiss() }
                                .accessibilityIdentifier("sign-in-close")
                        }
                    }
                }
                #endif
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(iOS)
        // The dialog fits the form as well, on windows wide enough for one.
        .frame(idealHeight: contentHeight > 0 ? contentHeight : nil)
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        // The drawer fits the form; very large text scrolls inside it.
        .presentationDetents(contentHeight > 0 ? [.height(contentHeight)] : [.medium])
        .presentationDragIndicator(.hidden)
        .presentationBackground {
            if !usesLiquidGlass { Palette.card }
        }
        #endif
    }

    private var headingRole: TypeRole {
        presentation == .page ? .pageHeading : .sheetHeading
    }

    private var content: some View {
        // The heading ends at its baseline, so this spacing is the visible
        // gap to the code's top or the address field's top.
        VStack(spacing: Spacing.xxxl) {
            VStack(spacing: Spacing.l) {
                JellyfinMark(size: LayoutMetrics.isTV ? 72 : presentation == .page ? 52 : 44)
                    .foregroundStyle(Palette.foreground)
                Text("Sign in to Jellyfin")
                    .navigatorFont(headingRole)
                    .modifier(TextBoxTrim(role: headingRole, edges: .bottom))
                    .foregroundStyle(Palette.foreground)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }

            // A page has no toolbar, so its code step keeps a way back in
            // the form itself.
            SignInForm(usingQuickConnect: $usingQuickConnect, backInBody: presentation == .page)
        }
        // The dialog's form fills the form sheet inside 32-point margins,
        // as the fields do in the system's own sign-in sheets on iPad. A
        // 440-point cap left wide empty bands beside the fields there.
        .padding(.horizontal, presentation == .dialog ? Spacing.xxxl : 20)
        .frame(maxWidth: maxContentWidth)
        .frame(maxWidth: .infinity)
    }

    private var maxContentWidth: CGFloat {
        if LayoutMetrics.isTV { return 760 }
        return presentation == .dialog ? .infinity : 440
    }
}

/// The Jellyfin sign-in fields and button, from
/// `mobile/components/details/jellyfin-sign-in.tsx`. A missing address or
/// username turns its field red and shakes it once instead of showing a
/// message; a failed request shows its message above the button. Each field is
/// its own glass capsule. Inline (in Settings) the form sits closer together.
struct SignInForm: View {
    var inline = false
    /// True while the Quick Connect code shows in place of the fields.
    @Binding var usingQuickConnect: Bool
    /// Whether the code step shows its own way back. A sheet shows Back in
    /// its toolbar instead.
    var backInBody = true

    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Environment(\.formScrollProxy) private var scrollProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false
    @State private var missing: Field?
    @State private var shakes = 0
    /// The server behind the typed address, when it offers Quick Connect.
    @State private var quickConnectServer: ResolvedServer?
    @FocusState private var focus: Field?

    enum Field: Hashable {
        case address, username, password
    }

    var body: some View {
        // One place for both, so the outgoing view fades where it stands
        // while the incoming one rises in, and the drawer resizes once.
        ZStack(alignment: .top) {
            if usingQuickConnect, let quickConnectServer {
                QuickConnectPanel(server: quickConnectServer, back: backInBody ? {
                    withAnimation(Motion.easeOut(0.3)) { usingQuickConnect = false }
                } : nil)
                .transition(.reveal(reduceMotion: reduceMotion))
            } else {
                passwordForm
                    .transition(.reveal(reduceMotion: reduceMotion))
            }
        }
        .task(id: address) { await findQuickConnect() }
    }

    private var passwordForm: some View {
        VStack(spacing: inline ? Spacing.l : 24) {
            VStack(spacing: Spacing.m) {
                field("Server address", icon: .server, text: $address, field: .address)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    #endif
                field("Username", icon: .user, text: $username, field: .username)
                    .textContentType(.username)
                secureField
            }

            if let error {
                Text(error)
                    .navigatorFont(.notice)
                    .foregroundStyle(Palette.destructive)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("sign-in-error")
            }

            VStack(spacing: Spacing.m) {
                Button(action: submit) {
                    HStack(spacing: Spacing.s) {
                        if working { ProgressView() }
                        Text("Sign in")
                    }
                    .frame(maxWidth: .infinity, minHeight: LayoutMetrics.isTV ? nil : 52)
                }
                .pillButton(.action)
                .disabled(working)
                .accessibilityIdentifier("sign-in-submit")

                if quickConnectServer != nil {
                    Button {
                        haptics.play(.selection)
                        error = nil
                        missing = nil
                        focus = nil
                        withAnimation(Motion.easeOut(0.3)) { usingQuickConnect = true }
                    } label: {
                        Text("Use Quick Connect")
                            .frame(maxWidth: .infinity, minHeight: LayoutMetrics.isTV ? nil : 52)
                    }
                    .pillButton(.secondary)
                    .disabled(working)
                    .accessibilityHint("Sign in with a code from a device that is already signed in.")
                    .accessibilityIdentifier("sign-in-quick-connect")
                }
            }
        }
        .onChange(of: focus) { _, field in
            guard let field, let scrollProxy else { return }
            // Let the keyboard inset land first, then bring the field above it.
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                withAnimation(reduceMotion ? nil : .smooth) { scrollProxy.scrollTo(field, anchor: .center) }
            }
        }
    }

    private func field(_ title: String, icon: Lucide, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: Spacing.m) {
            fieldIcon(icon, field: field)
            TextField(title, text: text, prompt: prompt(title, field: field))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: field)
                .submitLabel(.next)
                .onSubmit { focus = field == .address ? .username : .password }
                .onChange(of: text.wrappedValue) { edited(field) }
                .accessibilityIdentifier("sign-in-\(field)")
        }
        .modifier(SignInFieldShell(focused: focus == field, invalid: missing == field, shakes: missing == field ? shakes : 0))
        .id(field)
    }

    private var secureField: some View {
        HStack(spacing: Spacing.m) {
            fieldIcon(.lock, field: .password)
            SecureField("Password", text: $password, prompt: prompt("Password", field: .password))
                .textContentType(.password)
                .focused($focus, equals: .password)
                .submitLabel(.go)
                .onSubmit(submit)
                .onChange(of: password) { edited(.password) }
                .accessibilityIdentifier("sign-in-password")
        }
        .modifier(SignInFieldShell(focused: focus == .password, invalid: false, shakes: 0))
        .id(Field.password)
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

    /// Looks up the server a moment after the address stops changing, and
    /// offers Quick Connect when it is turned on there. A new address cancels
    /// the lookup.
    private func findQuickConnect() async {
        quickConnectServer = nil
        guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(600))
            let server = try await model.resolveServer(address: address)
            guard await model.isQuickConnectEnabled(on: server) else { return }
            try Task.checkCancellation()
            quickConnectServer = server
        } catch {
            // Password sign-in reports an unreachable server itself.
        }
    }

    private func submit() {
        guard !working else { return }
        if address.trimmingCharacters(in: .whitespaces).isEmpty {
            flagMissing(.address, message: "Enter your server address")
            return
        }
        if username.trimmingCharacters(in: .whitespaces).isEmpty {
            flagMissing(.username, message: "Enter your username")
            return
        }
        haptics.play(.impact)
        working = true
        error = nil
        missing = nil
        focus = nil
        Task {
            defer { working = false }
            do {
                try await model.signIn(address: address, username: username, password: password)
                haptics.play(.success)
            } catch {
                haptics.play(.failure)
                self.error = error.localizedDescription
            }
        }
    }
}

/// Quick Connect sign-in: shows a code to enter on a device that is already
/// signed in, polls until that device approves it, then signs in. Leaving
/// the panel (Cancel, or the sheet closing) cancels the task and stops
/// polling. An expired code or a failure shows its message and a way to get
/// a new code.
private struct QuickConnectPanel: View {
    let server: ResolvedServer
    /// Returns to the password form, when the panel shows its own way back.
    let back: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var code: QuickConnectCode?
    @State private var error: String?
    /// Bumped by "Get a new code" to start the task again.
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 24) {
            // The code block keeps its height from the first frame, so the
            // drawer does not shrink and grow again. An error takes its place.
            ZStack {
                codeView(code?.code ?? "000000", shown: code != nil && error == nil, failed: error != nil)

                if let error {
                    Text(error)
                        .navigatorFont(.notice)
                        .foregroundStyle(Palette.destructive)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("quick-connect-error")
                        .transition(.reveal(reduceMotion: reduceMotion))
                }
            }

            if error != nil || back != nil {
                VStack(spacing: Spacing.m) {
                    if error != nil {
                        Button {
                            haptics.play(.impact)
                            attempt += 1
                        } label: {
                            Text("Get a new code")
                                .frame(maxWidth: .infinity, minHeight: LayoutMetrics.isTV ? nil : 52)
                        }
                        .pillButton(.action)
                        .accessibilityIdentifier("quick-connect-retry")
                        .transition(.reveal(reduceMotion: reduceMotion))
                    }

                    if let back {
                        Button {
                            haptics.play(.selection)
                            back()
                        } label: {
                            Text("Sign in with a password")
                                .frame(maxWidth: .infinity, minHeight: LayoutMetrics.isTV ? nil : 52)
                        }
                        .pillButton(.secondary)
                        .accessibilityIdentifier("quick-connect-back")
                    }
                }
                .transition(.reveal(reduceMotion: reduceMotion))
            }
        }
        .task(id: attempt) { await run() }
    }

    /// The code, the hint and the status line. Laid out before the code
    /// arrives to hold the drawer's height. The status line and its spinner
    /// stay in one place from the first frame ("Getting a code", then
    /// "Waiting for approval"); the code and hint rise in above it.
    ///
    /// Each line is trimmed to its cap top and baseline, so the paddings are
    /// the visible gaps: 32 points from the heading to the code, 24 from the
    /// code to its hint, and 32 from the hint to the status line. The hint
    /// sits closer to the code because it explains the code. The spinner
    /// rises above the status text, so the status gap needs the full 32.
    private func codeView(_ digits: String, shown: Bool, failed: Bool) -> some View {
        VStack(spacing: 0) {
            Text(digits)
                .navigatorFont(.code)
                .monospacedDigit()
                // Hug the digits, so the code sits as far below the heading
                // as the address field does in the password form.
                .modifier(TextBoxTrim(role: .code))
                .foregroundStyle(Palette.foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Quick Connect code")
                .accessibilityValue(QuickConnect.spokenCode(digits))
                .accessibilityIdentifier("quick-connect-code")
                .accessibilityHidden(!shown)
                .modifier(Reveal(shown: shown, delay: 0))

            Text("Enter this code in Jellyfin on a signed-in device.")
                .navigatorFont(.caption)
                // The system's vibrant secondary style measured about 3.2:1
                // over the glass. This token keeps small text at 4.5:1.
                .foregroundStyle(Palette.glassMutedForeground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(TextBoxTrim(role: .caption))
                .padding(.top, Spacing.xxl)
                .accessibilityHidden(!shown)
                .modifier(Reveal(shown: shown, delay: 0.1))

            HStack(spacing: Spacing.s) {
                // A zero-height frame keeps the spinner out of the line's
                // height and centers it on the text's cap height.
                ProgressView()
                    .frame(height: 0)
                Text(shown ? "Waiting for approval" : "Getting a code")
                    .navigatorFont(.caption)
                    .modifier(TextBoxTrim(role: .caption))
                    .foregroundStyle(Palette.glassMutedForeground)
                    .contentTransition(.opacity)
                    .animation(Motion.easeOut(0.2), value: shown)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("quick-connect-status")
            .padding(.top, Spacing.xxxl)
            .opacity(failed ? 0 : 1)
            .animation(Motion.easeOut(0.15), value: failed)
            .accessibilityHidden(failed)
        }
        .frame(maxWidth: .infinity)
    }

    private func run() async {
        withAnimation(Motion.easeOut(0.15)) {
            error = nil
            code = nil
        }
        do {
            let issued = try await model.initiateQuickConnect(on: server)
            code = issued
            AccessibilityNotification.Announcement("Quick Connect code \(QuickConnect.spokenCode(issued.code))").post()
            try await model.signIn(with: issued, on: server)
            haptics.play(.success)
        } catch is CancellationError {
            // Cancel or the view going away stopped polling.
        } catch {
            guard !Task.isCancelled else { return }
            haptics.play(.failure)
            withAnimation(Motion.easeOut(0.3)) {
                code = nil
                self.error = error.localizedDescription
            }
            AccessibilityNotification.Announcement(error.localizedDescription).post()
        }
    }
}

/// The sign-in sheet's entrance for content that arrives late: opacity, a
/// 4-point blur and a 12-point rise over 300 ms, ease-out. It leaves with a
/// 150 ms fade. Under Reduce Motion it only fades.
private struct Reveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let shown: Bool
    let delay: Double

    func body(content: Content) -> some View {
        content
            .modifier(RevealEffect(hidden: !shown, reduceMotion: reduceMotion))
            .animation(shown ? Motion.easeOut(0.3).delay(delay) : Motion.easeOut(0.15), value: shown)
    }
}

private struct RevealEffect: ViewModifier {
    let hidden: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let move = hidden && !reduceMotion
        content
            .opacity(hidden ? 0 : 1)
            .blur(radius: move ? 4 : 0)
            .offset(y: move ? 12 : 0)
    }
}

private extension AnyTransition {
    /// `Reveal` as an insertion, with a 150 ms fade as the removal.
    static func reveal(reduceMotion: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: RevealEffect(hidden: true, reduceMotion: reduceMotion),
                identity: RevealEffect(hidden: false, reduceMotion: reduceMotion)
            ).animation(Motion.easeOut(0.3)),
            removal: .opacity.animation(Motion.easeOut(0.15))
        )
    }
}

/// Trims a text's empty space above its cap height and below its baseline,
/// as CSS `text-box-trim` does, so a padding next to it is the visible gap
/// between ink, not between the font's ascender and descender.
struct TextBoxTrim: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let role: TypeRole
    var edges: VerticalEdge.Set = .all

    func body(content: Content) -> some View {
        #if canImport(UIKit)
        let font = role.uiFont
        let leading = role.metrics(at: dynamicTypeSize).leading / 2
        content
            .padding(.top, edges.contains(.top) ? -(leading + max(0, font.ascender - font.capHeight)) : 0)
            .padding(.bottom, edges.contains(.bottom) ? -(leading + max(0, -font.descender)) : 0)
        #else
        content
        #endif
    }
}

/// The surface behind one sign-in field: an interactive glass capsule (a
/// translucent fill without glass) that a missing value tints red, as in the
/// iOS 27 Apple Account sheet. tvOS keeps the ordinary focusable field. A
/// missing value shakes it once.
struct SignInFieldShell: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let focused: Bool
    let invalid: Bool
    let shakes: Int

    func body(content: Content) -> some View {
        shell(content)
            .keyframeAnimator(initialValue: CGFloat.zero, trigger: reduceMotion ? 0 : shakes) { view, offset in
                view.offset(x: offset)
            } keyframes: { _ in
                // A short, damped shake: the iOS cue for a field that needs input.
                for x: CGFloat in [-8, 7, -5, 3, 0] {
                    CubicKeyframe(x, duration: 0.055)
                }
            }
    }

    @ViewBuilder
    private func shell(_ content: Content) -> some View {
        if !LayoutMetrics.isTV {
            content.glassField(invalid: invalid)
        } else {
            content.navigatorField(focused: focused)
        }
    }
}

extension EnvironmentValues {
    /// The scroll view that holds a form, so a focused field can scroll above
    /// the keyboard as mobile's `automaticallyAdjustKeyboardInsets` does.
    @Entry var formScrollProxy: ScrollViewProxy?
}
