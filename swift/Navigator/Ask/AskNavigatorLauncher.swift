#if os(iOS)
import NavigatorKit
import SwiftUI

extension EnvironmentValues {
    /// Opens Ask Navigator over the shell, about the title on screen. Nil
    /// when Ask is off in Settings or the device cannot run it, so the
    /// buttons that call it hide.
    @Entry var openAskNavigator: (@MainActor () -> Void)? = nil
}

/// The account control on a title page, across from Back. On iOS it is the
/// account pill the tab roots show (Ask and the profile picture, or the
/// picture alone), so the account is one tap away from a title too.
struct TitleAccountControl: View {
    var body: some View {
        #if os(iOS)
        AccountPill()
        #else
        AccountButton()
        #endif
    }
}

/// The titles on screen that Ask Navigator can talk about, newest first.
/// Each title page reports itself while it is visible, so Navigator knows
/// "play this" means the page under it.
@MainActor @Observable
final class AskContextTracker {
    private struct Entry {
        let id: UUID
        var context: AskContext
    }

    private var entries: [Entry] = []

    var current: AskContext { entries.last?.context ?? .none }

    func report(_ context: AskContext, for id: UUID) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].context = context
        } else {
            entries.append(Entry(id: id, context: context))
        }
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }
}

extension View {
    /// Tells Ask Navigator which title this screen shows.
    func askContext(_ context: AskContext) -> some View {
        modifier(AskContextReporter(context: context))
    }

    /// Presents Ask Navigator over the whole shell, with `context` as the
    /// title it talks about.
    func askNavigatorCover(isPresented: Binding<Bool>, context: AskContext) -> some View {
        modifier(AskNavigatorCover(presented: isPresented, context: context))
    }
}

private struct AskContextReporter: ViewModifier {
    let context: AskContext

    @Environment(AskContextTracker.self) private var tracker: AskContextTracker?
    @State private var id = UUID()
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                visible = true
                tracker?.report(context, for: id)
            }
            // details load after the page opens; a hidden page must not
            // put itself back on top
            .onChange(of: context) { _, context in
                if visible { tracker?.report(context, for: id) }
            }
            .onDisappear {
                visible = false
                tracker?.remove(id)
            }
    }
}

private struct AskNavigatorCover: ViewModifier {
    @Binding var presented: Bool
    let context: AskContext

    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @State private var destination: AskDestination?

    func body(content: Content) -> some View {
        content
            // a cover over everything, so the composer floats above the
            // tab bar and the keyboard; it fades itself in and out instead
            // of the system slide
            .fullScreenCover(isPresented: $presented, onDismiss: { go() }) {
                AskNavigatorOverlay(actions: AskNavigatorActions(app: app, settings: settings, context: context)) { place in
                    destination = place
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { presented = false }
                }
                .presentationBackground(.clear)
            }
    }

    // the player is a full-screen cover on the root view; it can only
    // open once this cover has finished closing
    private func go() {
        guard let destination else { return }
        self.destination = nil
        switch destination {
        case let .route(route, artwork):
            router.open(route, artwork: artwork)
        case let .playAt(item, seconds, others, artwork):
            router.playback.play(item, mediaSourceID: nil, artwork: artwork, startSeconds: seconds, sceneMatches: [seconds] + others)
        }
    }
}
#endif
