/// How the picture fills the screen. The chrome button cycles Fit, Fill,
/// Stretch, as in `mobile/lib/player-presentation.ts`.
public enum PlayerVideoFit: CaseIterable, Sendable {
    case fit
    case fill
    case stretch

    public var label: String {
        switch self {
        case .fit: "Fit"
        case .fill: "Fill"
        case .stretch: "Stretch"
        }
    }

    public var next: PlayerVideoFit {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}
