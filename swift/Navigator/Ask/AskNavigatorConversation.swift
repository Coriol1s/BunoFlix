#if os(iOS)
import FoundationModels
import NavigatorKit
import SwiftUI

/// Whether Ask Navigator can run here. It uses Apple's on-device model,
/// which needs iOS 26 and Apple Intelligence.
enum AskAvailability: Equatable {
    case available
    /// Apple Intelligence is off in Settings.
    case needsAppleIntelligence
    /// The model is still downloading or is not ready yet.
    case preparing
    /// The device or system cannot run the model. The launcher stays hidden.
    case unsupported

    @MainActor
    static var current: AskAvailability {
        guard #available(iOS 26, *) else { return .unsupported }
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(.appleIntelligenceNotEnabled): return .needsAppleIntelligence
        case .unavailable(.modelNotReady): return .preparing
        case .unavailable: return .unsupported
        }
    }
}

/// One line of the transcript.
struct AskMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case person
        case navigator
    }

    let id = UUID()
    let role: Role
    var text: String
    /// The titles the reply used, shown under it as result rows. A tap
    /// opens the title's page.
    var results: [CatalogEntry] = []
}

/// One Ask Navigator conversation with the on-device model. The overlay owns
/// it, so each opening starts fresh with the screen it opened over.
@available(iOS 26, *)
@MainActor
@Observable
final class AskNavigatorConversation {
    private(set) var messages: [AskMessage] = []
    private(set) var isResponding = false
    /// What a tool is doing right now, such as "Finding “Dune”".
    private(set) var activity: String?
    /// Set once a request plays or opens something. The overlay closes and
    /// the presenter goes there.
    private(set) var destination: AskDestination?

    @ObservationIgnored let actions: AskNavigatorActions
    /// Plays the outcome haptics: success when a tool opens a page or
    /// starts playback, failure when an error reaches the reply.
    @ObservationIgnored var haptics: HapticsService?
    @ObservationIgnored private var session: LanguageModelSession
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The reply being written, which picked titles attach to.
    @ObservationIgnored private var replyID: UUID?

    init(actions: AskNavigatorActions) {
        self.actions = actions
        session = Self.makeSession(actions: actions)
        actions.onActivity = { [weak self] in self?.activity = $0 }
        actions.onPicked = { [weak self] entry in
            guard let self, let id = self.replyID else { return }
            self.update(id) { reply in
                if !reply.results.contains(where: { $0.id == entry.id }) { reply.results.append(entry) }
            }
        }
        actions.onDestination = { [weak self] destination in
            guard let self, self.destination == nil else { return }
            self.destination = destination
            // only a tool the model ran counts; a tapped result row opens
            // a page while no reply is being written
            if self.isResponding { self.haptics?.play(.success) }
            // the overlay is closing; the model's closing sentence would go unseen
            self.task?.cancel()
        }
    }

    /// Loads the model before the first question, so the first reply is
    /// not also paying for the load.
    func prewarm() {
        session.prewarm()
    }

    func send(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isResponding else { return }
        messages.append(AskMessage(role: .person, text: prompt))
        actions.personWords = prompt
        respond(to: prompt, retryOnOverflow: true)
    }

    func stop() {
        task?.cancel()
    }

    /// Opens a result row's title page, as its tap on the web does.
    func open(_ entry: CatalogEntry) {
        actions.open(entry)
    }

    // MARK: Responding

    private func respond(to prompt: String, retryOnOverflow: Bool) {
        isResponding = true
        task = Task {
            defer { finish() }
            await stream(prompt: prompt, retryOnOverflow: retryOnOverflow)
        }
    }

    private func stream(prompt: String, retryOnOverflow: Bool) async {
        let reply = AskMessage(role: .navigator, text: "")
        messages.append(reply)
        replyID = reply.id
        defer { replyID = nil }
        do {
            // greedy decoding keeps tool choices repeatable; sampling made
            // a question about a scene sometimes seek instead
            // a cancelled reply may have left titles behind
            _ = actions.takePicked()
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 300)
            for try await snapshot in session.streamResponse(to: prompt, options: options) {
                update(reply.id) { $0.text = snapshot.content }
            }
            // the titles attached as the tools picked them
            _ = actions.takePicked()
        } catch is CancellationError {
            removeIfEmpty(reply.id)
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error, retryOnOverflow {
                // the on-device model holds about 8k tokens; start over
                // with the same screen rather than fail the question
                messages.removeAll { $0.id == reply.id }
                session = Self.makeSession(actions: actions)
                await stream(prompt: prompt, retryOnOverflow: false)
                return
            }
            haptics?.play(.failure)
            update(reply.id) { $0.text = Self.message(for: error) }
        } catch {
            if Task.isCancelled { return removeIfEmpty(reply.id) }
            haptics?.play(.failure)
            update(reply.id) { $0.text = "Ask Buno could not answer. Try again." }
        }
    }

    private func finish() {
        isResponding = false
        activity = nil
    }

    private func update(_ id: UUID, _ change: (inout AskMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    private func removeIfEmpty(_ id: UUID) {
        messages.removeAll { $0.id == id && $0.text.isEmpty && $0.results.isEmpty }
    }

    private static func message(for error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .guardrailViolation, .refusal:
            "I can’t help with that. Try asking to play or open a title."
        case .unsupportedLanguageOrLocale:
            "Ask Buno does not support this language yet. Ask in a language that Apple Intelligence supports."
        case .rateLimited, .concurrentRequests:
            "Ask Buno is busy. Try again in a moment."
        case .assetsUnavailable:
            "Apple Intelligence is not ready yet. Try again later."
        default:
            "Ask Buno could not answer. Try again."
        }
    }

    // MARK: Session

    private static func makeSession(actions: AskNavigatorActions) -> LanguageModelSession {
        // the tools and rules live in NavigatorKit, so the on-device eval
        // measures the same prompt the app ships
        LanguageModelSession(model: .default, tools: AskNavigatorModel.tools(actions),
                             instructions: AskNavigatorModel.instructions(onScreen: actions.context.label))
    }
}
#endif
