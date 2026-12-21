import Foundation

public struct NetworkLogo: Decodable, Equatable, Sendable {
    public let aspect: Double
    private let xml: String
    /// Credited names that use this mark, as TMDB and Jellyfin write them.
    public let names: [String]?

    public func svg(ink: String, surface: String) -> String {
        xml.replacingOccurrences(of: "__INK__", with: ink)
            .replacingOccurrences(of: "__SURFACE__", with: surface)
    }

    public static func matching(_ companyName: String) -> NetworkLogo? {
        TitleCompany.logoMark(for: companyName).flatMap { marks[$0] }
    }

    /// The bundled mark with this key, such as `netflix`.
    public static func named(_ key: String) -> NetworkLogo? { marks[key] }

    /// Every bundled mark key.
    public static var keys: [String] { marks.keys.sorted() }

    /// The mark key whose listed `names` include this match key
    /// (`TitleCompany.matchKey(for:)`).
    static func markKey(matching matchKey: String) -> String? { nameIndex[matchKey] }

    private static let nameIndex: [String: String] = {
        var index: [String: String] = [:]
        for key in marks.keys.sorted() {
            for name in marks[key]?.names ?? [] {
                let match = TitleCompany.matchKey(for: name)
                if !match.isEmpty, index[match] == nil { index[match] = key }
            }
        }
        return index
    }()

    // Sources and licenses: Navigator/DesignSystem/Licenses/NetworkLogos-NOTICE.txt.
    // To add marks, see apple/scripts/network-marks/README.md.
    private static let marks: [String: NetworkLogo] = {
        guard let url = Bundle.module.url(forResource: "NetworkMarks", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: NetworkLogo].self, from: data)) ?? [:]
    }()
}
