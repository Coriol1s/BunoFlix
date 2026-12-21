import AVFoundation
import Flutter
import Foundation
import Speech
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask Buno: Apple's on-device language model behind a method channel.
///
/// The model never browses on its own. Dart hands it what BunoFlix already
/// knows (its rows, the library, Seerr, a film's subtitles), and the model
/// does the small jobs a 3B model is good at: turning a request into an
/// action, picking from a short list, and answering from given facts.
/// Nothing leaves the device.
///
/// Methods:
/// - `availability` → "available" | "needsAppleIntelligence" | "preparing" | "unsupported"
/// - `prewarm`
/// - `route` {question, onScreen?} → {action, title, quote, scene, languages,
///     genres, maxMinutes, kind, unwatchedOnly, mood}
/// - `pick` {question, candidates:[{id,line}]} → {reply, picks:[{id, why}]}
/// - `pickScene` {question, moments:[{index,line}]} → {index}
/// - `answer` {question, context, token} → {reply}; streams `askPartial`
///     {token, text} back while it writes
/// - `listenStart` / `listenStop`: on-device dictation; sends `askHeard`
///     {text, final}
final class BunoAskChannel: NSObject {
  private let channel: FlutterMethodChannel
  private let listener = BunoAskListener()

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "bunoflix/ask", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    listener.onText = { [weak self] text, isFinal in
      self?.channel.invokeMethod("askHeard", arguments: ["text": text, "final": isFinal])
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "availability":
      result(Self.availability())
    case "listenStart":
      listener.start { ok in result(ok) }
    case "listenStop":
      listener.stop()
      result(nil)
    case "prewarm", "route", "pick", "pickScene", "planScene", "rateChunk", "answer":
      #if canImport(FoundationModels)
      if #available(iOS 26.0, *) {
        if call.method == "prewarm" {
          BunoAskModel.prewarm()
          result(nil)
          return
        }
        Task {
          do {
            let value: Any
            switch call.method {
            case "route":
              value = try await BunoAskModel.route(
                args["question"] as? String ?? "",
                onScreen: args["onScreen"] as? String)
            case "pick":
              value = try await BunoAskModel.pick(
                args["question"] as? String ?? "",
                candidates: args["candidates"] as? [[String: Any]] ?? [])
            case "pickScene":
              value = try await BunoAskModel.pickScene(
                args["question"] as? String ?? "",
                moments: args["moments"] as? [[String: Any]] ?? [],
                plot: args["plot"] as? String ?? "")
            case "rateChunk":
              value = try await BunoAskModel.rateChunk(
                args["question"] as? String ?? "",
                plot: args["plot"] as? String ?? "",
                text: args["text"] as? String ?? "")
            case "planScene":
              value = try await BunoAskModel.planScene(
                args["question"] as? String ?? "",
                title: args["title"] as? String ?? "",
                cast: args["cast"] as? String ?? "",
                plot: args["plot"] as? [String] ?? [])
            default:
              let token = args["token"] as? Int ?? 0
              value = try await BunoAskModel.answer(
                args["question"] as? String ?? "",
                context: args["context"] as? String ?? ""
              ) { [weak self] text in
                DispatchQueue.main.async {
                  self?.channel.invokeMethod("askPartial", arguments: ["token": token, "text": text])
                }
              }
            }
            await MainActor.run { result(value) }
          } catch {
            await MainActor.run {
              result(FlutterError(code: "ask_failed", message: BunoAskModel.describe(error), details: nil))
            }
          }
        }
        return
      }
      #endif
      result(FlutterError(code: "unsupported", message: "Apple Intelligence isn't available on this device.", details: nil))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func availability() -> String {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      switch SystemLanguageModel.default.availability {
      case .available: return "available"
      case .unavailable(.appleIntelligenceNotEnabled): return "needsAppleIntelligence"
      case .unavailable(.modelNotReady): return "preparing"
      case .unavailable: return "unsupported"
      }
    }
    #endif
    return "unsupported"
  }
}

// MARK: - Dictation

/// On-device speech to text for Ask Buno's microphone.
final class BunoAskListener {
  var onText: ((String, Bool) -> Void)?
  private let engine = AVAudioEngine()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
    ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

  func start(_ done: @escaping (Bool) -> Void) {
    SFSpeechRecognizer.requestAuthorization { status in
      guard status == .authorized else { DispatchQueue.main.async { done(false) }; return }
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          guard granted else { done(false); return }
          done(self.begin())
        }
      }
    }
  }

  private func begin() -> Bool {
    stop()
    guard let recognizer, recognizer.isAvailable else { return false }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
    self.request = request
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
      try session.setActive(true, options: .notifyOthersOnDeactivation)
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      input.removeTap(onBus: 0)
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
        self?.request?.append(buffer)
      }
      engine.prepare()
      try engine.start()
    } catch {
      stop()
      return false
    }
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      guard let self else { return }
      if let result {
        let text = result.bestTranscription.formattedString
        let isFinal = result.isFinal
        DispatchQueue.main.async { self.onText?(text, isFinal) }
        if isFinal { DispatchQueue.main.async { self.stop() } }
      } else if error != nil {
        DispatchQueue.main.async { self.stop() }
      }
    }
    return true
  }

  func stop() {
    if engine.isRunning {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
    }
    request?.endAudio()
    request = nil
    task?.cancel()
    task = nil
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
  }
}

// MARK: - The model

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct BunoAskRoute {
  @Guide(description: "What the person wants: recommend (suggest something to watch), play (start or resume a title), next (play the next episode of what they were watching), open (show a title's page), request (ask the server to get a title), watchlist (add to watchlist), scene (play a particular moment or line inside a title), question (a fact about a title).")
  var action: String
  @Guide(description: "The movie or show named, as written, or empty.")
  var title: String
  @Guide(description: "For a scene: the exact words a character says, without quotation marks, or empty.")
  var quote: String
  @Guide(description: "For a scene with no quote: a few words describing what happens, or empty.")
  var scene: String
  @Guide(description: "Languages asked for, lowercase English names such as hindi, english, japanese. Empty if none.")
  var languages: [String]
  @Guide(description: "Genres asked for, such as comedy, thriller, romance, horror, drama, action, anime. Empty if none.")
  var genres: [String]
  @Guide(description: "Longest runtime wanted in minutes, or 0.")
  var maxMinutes: Int
  @Guide(description: "movie, show, or any")
  var kind: String
  @Guide(description: "True when they want something they haven't seen.")
  var unwatchedOnly: Bool
  @Guide(description: "A few words for the mood asked for, or empty.")
  var mood: String
}

@available(iOS 26.0, *)
@Generable
struct BunoAskPick {
  @Guide(description: "The id of a candidate, copied exactly.")
  var id: String
  @Guide(description: "Why it fits, in at most 8 words.")
  var why: String
}

@available(iOS 26.0, *)
@Generable
struct BunoAskPicks {
  @Guide(description: "One or two friendly sentences answering the person.")
  var reply: String
  @Guide(description: "The best matches, best first, at most four.")
  var picks: [BunoAskPick]
}

@available(iOS 26.0, *)
@Generable
struct BunoAskMoment {
  @Guide(description: "The number of the moment that best matches, copied exactly.")
  var index: Int
}

@available(iOS 26.0, *)
@Generable
struct BunoChunkRating {
  @Guide(description: "How likely it is that the moment happens in this stretch of dialogue, from 0 (not at all) to 10 (certainly).", .range(0...10))
  var score: Int
}

@available(iOS 26.0, *)
@Generable
struct BunoScenePlan {
  @Guide(description: "The number of the plot sentence that describes the moment the person wants, copied exactly. -1 if no sentence fits.")
  var sentence: Int
  @Guide(description: "Where in the film the moment falls, from 0 (the start) to 100 (the end). Use the plot's order.")
  var percent: Int
  @Guide(description: "Up to 8 single words likely to be spoken in the dialogue at that moment: character names, places, objects, cries like no or help. Lowercase.", .maximumCount(8))
  var keywords: [String]
  @Guide(description: "Up to 3 lines characters probably say at that moment, if the film is well known. Empty if unsure.", .maximumCount(3))
  var lines: [String]
}

@available(iOS 26.0, *)
enum BunoAskModel {
  static let instructions = """
    You are Ask Buno, the assistant inside a personal streaming app called \
    BunoFlix. You help one person find and play what they want from their \
    own library. Never invent titles, facts or ids. Keep replies short and warm.
    """

  private static var warm: LanguageModelSession?

  static func session() -> LanguageModelSession {
    if let s = warm { warm = nil; return s }
    return LanguageModelSession(model: .default, instructions: instructions)
  }

  static func prewarm() {
    let s = LanguageModelSession(model: .default, instructions: instructions)
    s.prewarm()
    warm = s
  }

  static func route(_ question: String, onScreen: String?) async throws -> [String: Any] {
    var prompt = "Work out what this request wants: \(question)"
    if let onScreen, !onScreen.isEmpty {
      prompt += "\nThe title on screen right now is: \(onScreen). Use it when the request says this, it, or names no title."
    }
    let r = try await session().respond(
      to: prompt,
      generating: BunoAskRoute.self,
      options: GenerationOptions(temperature: 0)
    ).content
    return [
      "action": r.action, "title": r.title, "quote": r.quote, "scene": r.scene,
      "languages": r.languages, "genres": r.genres, "maxMinutes": r.maxMinutes,
      "kind": r.kind, "unwatchedOnly": r.unwatchedOnly, "mood": r.mood,
    ]
  }

  static func pick(_ question: String, candidates: [[String: Any]]) async throws -> [String: Any] {
    let list = candidates.compactMap { c -> String? in
      guard let id = c["id"] as? String, let line = c["line"] as? String else { return nil }
      return "[\(id)] \(line)"
    }.joined(separator: "\n")
    let prompt = """
      The person asked: \(question)

      Candidates (id, then facts):
      \(list)

      Choose the candidates that best answer the request. Prefer ones marked \
      "in library". Use only ids from the list.
      """
    let response = try await session().respond(
      to: prompt,
      generating: BunoAskPicks.self,
      options: GenerationOptions(temperature: 0.3)
    )
    let valid = Set(candidates.compactMap { $0["id"] as? String })
    let picks = response.content.picks
      .prefix(4)
      .filter { valid.contains($0.id) }
      .map { ["id": $0.id, "why": $0.why] }
    return ["reply": response.content.reply, "picks": picks]
  }

  static func rateChunk(_ question: String, plot: String, text: String) async throws -> [String: Any] {
    let plotLine = plot.isEmpty ? "" : "From the plot, what happens then: " + plot + "\n"
    let prompt = """
      The person wants this moment in a film: \(question)
      \(plotLine)
      Here is about ten minutes of the film's dialogue, in order:
      \(text)

      How likely is it that the moment happens during this stretch?
      """
    let r = try await LanguageModelSession(model: .default, instructions: instructions).respond(
      to: prompt,
      generating: BunoChunkRating.self,
      options: GenerationOptions(temperature: 0)
    ).content
    return ["score": r.score]
  }

  static func planScene(
    _ question: String,
    title: String,
    cast: String,
    plot: [String]
  ) async throws -> [String: Any] {
    let numbered = plot.enumerated().map { "\($0.offset): \($0.element)" }.joined(separator: "\n")
    let prompt = """
      Film: \(title)
      Characters and cast: \(cast)

      The plot, one numbered sentence per line, in the order things happen:
      \(numbered)

      The person wants to jump to this moment: \(question)

      Pick the plot sentence for that moment, say how far into the film it is, \
      and list words and lines likely spoken there.
      """
    let r = try await session().respond(
      to: prompt,
      generating: BunoScenePlan.self,
      options: GenerationOptions(temperature: 0)
    ).content
    return [
      "sentence": r.sentence, "percent": r.percent,
      "keywords": r.keywords, "lines": r.lines,
    ]
  }

  static func pickScene(_ question: String, moments: [[String: Any]], plot: String = "") async throws -> [String: Any] {
    let list = moments.compactMap { m -> String? in
      guard let i = m["index"] as? Int, let line = m["line"] as? String else { return nil }
      return "\(i): \(line)"
    }.joined(separator: "\n")
    let plotLine = plot.isEmpty ? "" : "What happens then, from the plot: " + plot
    let prompt = """
      The person wants this moment: \(question)
      \(plotLine)

      Numbered moments, each a few lines of dialogue from the film:
      \(list)

      Which number matches best?
      """
    let r = try await session().respond(
      to: prompt,
      generating: BunoAskMoment.self,
      options: GenerationOptions(temperature: 0)
    ).content
    return ["index": r.index]
  }

  static func answer(
    _ question: String,
    context: String,
    partial: @escaping (String) -> Void
  ) async throws -> [String: Any] {
    let prompt = """
      Facts:
      \(context)

      Answer from these facts only, in one or two sentences. If they don't \
      say, say you don't know. Question: \(question)
      """
    var text = ""
    let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 200)
    for try await snapshot in session().streamResponse(to: prompt, options: options) {
      text = snapshot.content
      partial(text)
    }
    return ["reply": text]
  }

  static func describe(_ error: Error) -> String {
    if let e = error as? LanguageModelSession.GenerationError {
      switch e {
      case .exceededContextWindowSize: return "That was too much to think about at once. Try a shorter request."
      case .guardrailViolation, .refusal: return "I can't help with that one."
      case .unsupportedLanguageOrLocale: return "Ask in English for now."
      case .assetsUnavailable: return "Apple Intelligence is still getting ready. Try again in a bit."
      case .rateLimited, .concurrentRequests: return "One moment, then try again."
      default: return "Something went wrong. Try asking another way."
      }
    }
    return error.localizedDescription
  }
}
#endif
