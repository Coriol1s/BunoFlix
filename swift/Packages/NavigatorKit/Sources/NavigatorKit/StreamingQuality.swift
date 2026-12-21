import Foundation

/// The viewer's maximum streaming bitrate, in bits per second.
/// Original keeps the uncapped direct-play path.
public enum StreamingQuality: Int, CaseIterable, Sendable {
    case original = 0
    case mbps200 = 200_000_000
    case mbps120 = 120_000_000
    case mbps100 = 100_000_000
    case mbps80 = 80_000_000
    case mbps60 = 60_000_000
    case mbps40 = 40_000_000
    case mbps20 = 20_000_000
    case mbps15 = 15_000_000
    case mbps10 = 10_000_000
    case mbps8 = 8_000_000
    case mbps6 = 6_000_000
    case mbps4 = 4_000_000
    case mbps3 = 3_000_000
    case mbps2 = 2_000_000
    case mbps1_5 = 1_500_000
    case mbps1 = 1_000_000
    case mbps0_72 = 720_000
    case mbps0_42 = 420_000

    public var maxBitrate: Int? { self == .original ? nil : rawValue }

    public var title: String {
        guard let maxBitrate else { return "Original" }
        let megabits = Double(maxBitrate) / 1_000_000
        return "\(megabits.formatted(.number.precision(.fractionLength(0...2)))) Mbps"
    }
}
