import Flutter
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask BunoFlix: Apple's on-device language model behind a method channel.
///
/// The model never browses on its own. Dart hands it the titles BunoFlix
/// already has (its recommendation rows, the library and Seerr), and the
/// model does two small jobs a 3B model is good at: it turns a request into
/// filters, then picks and explains from a short list. Nothing leaves the
/// device.
///
/// Methods:
/// - `availability` → "available" | "needsAppleIntelligence" | "preparing" | "unsupported"
/// - `parse` {question} → {languages, genres, maxMinutes, kind, unwatchedOnly, mood, titleQuery}
/// - `pick` {question, candidates:[{id,line}]} → {reply, picks:[{id, why}]}
/// - `answer` {question, context} → {reply}   (facts about the title on screen)
final class BunoAskChannel: NSObject {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "bunoflix/ask", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "availability":
      result(Self.availability())
    case "parse", "pick", "answer":
      #if canImport(FoundationModels)
      if #available(iOS 26.0, *) {
        Task {
          do {
            let value: Any
            switch call.method {
            case "parse": value = try await BunoAskModel.parse(args["question"] as? String ?? "")
            case "pick": value = try await BunoAskModel.pick(
                args["question"] as? String ?? "",
                candidates: args["candidates"] as? [[String: Any]] ?? [])
            default: value = try await BunoAskModel.answer(
                args["question"] as? String ?? "",
                context: args["context"] as? String ?? "")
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

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct BunoAskFilters {
  @Guide(description: "Languages asked for, lowercase English names such as hindi, english, japanese, korean. Empty if none.")
  var languages: [String]
  @Guide(description: "Genres asked for, such as comedy, thriller, romance, horror, drama, action, anime, documentary, family. Empty if none.")
  var genres: [String]
  @Guide(description: "Longest runtime wanted in minutes, or 0 when no limit was given.")
  var maxMinutes: Int
  @Guide(description: "movie, show, or any")
  var kind: String
  @Guide(description: "True when the person wants something they haven't seen.")
  var unwatchedOnly: Bool
  @Guide(description: "A few words for the mood or feel asked for, such as light, dark, cozy, intense. Empty if none.")
  var mood: String
  @Guide(description: "A specific title, actor or director named in the request, or empty.")
  var titleQuery: String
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
enum BunoAskModel {
  static let instructions = """
    You are Ask BunoFlix, the assistant inside a personal streaming app. \
    You help one person choose what to watch from titles the app gives you. \
    Never invent titles, facts or ids. Keep replies short and warm.
    """

  static func session() -> LanguageModelSession {
    LanguageModelSession(model: .default, instructions: instructions)
  }

  static func parse(_ question: String) async throws -> [String: Any] {
    let response = try await session().respond(
      to: "Turn this request into filters: \(question)",
      generating: BunoAskFilters.self,
      options: GenerationOptions(temperature: 0)
    )
    let f = response.content
    return [
      "languages": f.languages,
      "genres": f.genres,
      "maxMinutes": f.maxMinutes,
      "kind": f.kind,
      "unwatchedOnly": f.unwatchedOnly,
      "mood": f.mood,
      "titleQuery": f.titleQuery,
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

  static func answer(_ question: String, context: String) async throws -> [String: Any] {
    let prompt = """
      Facts about the title on screen:
      \(context)

      Answer from these facts only, in one or two sentences. If they don't \
      say, say you don't know. Question: \(question)
      """
    let response = try await session().respond(to: prompt, options: GenerationOptions(temperature: 0.2))
    return ["reply": response.content]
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
