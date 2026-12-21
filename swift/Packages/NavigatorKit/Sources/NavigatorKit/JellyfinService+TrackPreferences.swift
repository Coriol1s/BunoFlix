import Foundation
import JellyfinAPI

/// Serialize read-modify-write operations so two settings rows cannot
/// overwrite each other's changes on the server.
actor UserConfigurationWriter {
    private var pending: Task<Void, Error>?

    func update(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        let previous = pending
        let task = Task {
            _ = try? await previous?.value
            try await operation()
        }
        pending = task
        try await task.value
    }
}

public enum TrackPreferenceChange: Sendable {
    case audioLanguage(String?)
    case subtitleLanguage(String?)
    case subtitleMode(SubtitleMode)
    case remember(Bool)

    public func applying(to preferences: TrackPreferences) -> TrackPreferences {
        var value = preferences
        switch self {
        case .audioLanguage(let language):
            value.audioLanguage = language
            value.playDefaultAudio = language == nil
        case .subtitleLanguage(let language): value.subtitleLanguage = language
        case .subtitleMode(let mode): value.subtitleMode = mode
        case .remember(let enabled):
            value.rememberAudio = enabled
            value.rememberSubtitles = enabled
        }
        return value
    }
}

extension JellyfinService {
    public func trackPreferences() async throws -> TrackPreferences {
        let user = try await client.send(Paths.getCurrentUser).value
        guard let configuration = user.configuration else { throw URLError(.cannotParseResponse) }
        return Self.trackPreferences(configuration)
    }

    static func trackPreferences(_ configuration: UserConfiguration) -> TrackPreferences {
        TrackPreferences(
            audioLanguage: configuration.audioLanguagePreference,
            playDefaultAudio: configuration.isPlayDefaultAudioTrack ?? true,
            subtitleLanguage: configuration.subtitleLanguagePreference,
            subtitleMode: configuration.subtitleMode.flatMap { SubtitleMode(rawValue: $0.rawValue) } ?? .default,
            rememberAudio: configuration.isRememberAudioSelections ?? true,
            rememberSubtitles: configuration.isRememberSubtitleSelections ?? true
        )
    }

    public func setTrackPreference(_ change: TrackPreferenceChange) async throws {
        try await updateUserConfiguration { configuration in
            // change only the field(s) represented by the edited row.
            switch change {
            case .audioLanguage(let language):
                configuration.audioLanguagePreference = TrackLanguage.serverCode(language) ?? ""
                configuration.isPlayDefaultAudioTrack = language == nil
            case .subtitleLanguage(let language):
                configuration.subtitleLanguagePreference = TrackLanguage.serverCode(language) ?? ""
            case .subtitleMode(let mode):
                configuration.subtitleMode = SubtitlePlaybackMode(rawValue: mode.rawValue)
            case .remember(let enabled):
                configuration.isRememberAudioSelections = enabled
                configuration.isRememberSubtitleSelections = enabled
            }
        }
    }

    func updateUserConfiguration(_ change: @escaping @Sendable (inout UserConfiguration) -> Void) async throws {
        try await userConfigurationWriter.update { [self] in
            let user = try await client.send(Paths.getCurrentUser).value
            guard var configuration = user.configuration else { throw URLError(.cannotParseResponse) }
            change(&configuration)
            try await client.send(Paths.updateUserConfiguration(userID: session.userID, configuration))
        }
    }
}
