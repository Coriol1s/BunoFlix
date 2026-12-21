import Foundation

/// The avatar drawn for an account with no Jellyfin profile picture.
/// Jellyfin has no default avatar, and a web avatar service would send the
/// name to a third party, so it is drawn on the device: a two-color
/// gradient chosen from the user ID, with the name's first letter.
/// Android draws the same one in `core/AccountAvatar.kt`.
public enum GeneratedAvatar {
    /// A gradient from the top leading corner to the bottom trailing one,
    /// as 24-bit sRGB hex values.
    public struct Colors: Hashable, Sendable {
        public let top: UInt32
        public let bottom: UInt32
    }

    /// Teal, sky, indigo, violet, rose, coral, amber and slate.
    public static let palette: [Colors] = [
        Colors(top: 0x1FA394, bottom: 0x0B5F59),
        Colors(top: 0x3A8EE6, bottom: 0x1B4FA8),
        Colors(top: 0x6E6FE8, bottom: 0x3A32A8),
        Colors(top: 0xA266E0, bottom: 0x5E2AA6),
        Colors(top: 0xE0607F, bottom: 0xA12A4E),
        Colors(top: 0xE0784A, bottom: 0xA8411E),
        Colors(top: 0xC4841A, bottom: 0x8A5208),
        Colors(top: 0x7A8BA3, bottom: 0x3F4B5E),
    ]

    /// The user ID as the seed: lowercased with dashes removed, so the
    /// dashed and plain forms Jellyfin uses give the same colors.
    public static func seed(userID: String) -> String {
        userID.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// FNV-1a, 32 bits, over the UTF-8 bytes. A fixed hash, not
    /// `Hasher`, which changes every launch.
    public static func hash(_ text: String) -> UInt32 {
        var hash: UInt32 = 0x811C_9DC5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return hash
    }

    /// Which of the eight color pairs a user gets.
    public static func paletteIndex(userID: String) -> Int {
        Int(hash(seed(userID: userID)) % UInt32(palette.count))
    }

    public static func colors(userID: String) -> Colors {
        palette[paletteIndex(userID: userID)]
    }

    /// The first character of the trimmed name, uppercased, or nil when
    /// there is no name to take one from (the avatar shows a person icon).
    public static func initial(of name: String?) -> String? {
        guard let first = name?.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        return String(first).uppercased()
    }
}
