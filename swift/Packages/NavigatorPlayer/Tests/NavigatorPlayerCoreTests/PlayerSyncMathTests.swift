import NavigatorPlayerCore
import Testing

@Suite struct PlayerSyncMathTests {
    @Test func normalizeClampsRoundsAndFoldsNegativeZero() {
        #expect(PlayerSyncMath.normalize(0.30000000000000004) == 0.3)
        #expect(PlayerSyncMath.normalize(45) == 30)
        #expect(PlayerSyncMath.normalize(-45) == -30)
        #expect(PlayerSyncMath.normalize(-0.04) == 0)
        #expect(PlayerSyncMath.normalize(.nan) == 0)
        #expect(PlayerSyncMath.normalize(.infinity) == 0)
    }

    @Test func smallStepsDoNotDrift() {
        var value = 0.0
        for _ in 0..<7 { value = PlayerSyncMath.stepped(value, direction: 1) }
        #expect(value == 0.7)
        for _ in 0..<10 { value = PlayerSyncMath.stepped(value, direction: -1) }
        #expect(value == -0.3)
    }

    @Test func largeStepsLandOnWholeSeconds() {
        #expect(PlayerSyncMath.stepped(0.3, direction: 1, large: true) == 1)
        #expect(PlayerSyncMath.stepped(1, direction: 1, large: true) == 2)
        #expect(PlayerSyncMath.stepped(-0.3, direction: -1, large: true) == -1)
        #expect(PlayerSyncMath.stepped(0.3, direction: -1, large: true) == 0)
    }

    @Test func stepsStopAtTheLimit() {
        #expect(PlayerSyncMath.stepped(29.95, direction: 1) == 30)
        #expect(!PlayerSyncMath.canStep(30, direction: 1))
        #expect(PlayerSyncMath.canStep(30, direction: -1))
        #expect(!PlayerSyncMath.canStep(-30, direction: -1))
    }

    @Test func labelsUseSignsAndOneDecimal() {
        #expect(PlayerSyncMath.label(0) == "0.0 s")
        #expect(PlayerSyncMath.label(0.5) == "+0.5 s")
        #expect(PlayerSyncMath.label(-1.2) == "\u{2212}1.2 s")
        #expect(PlayerSyncMath.spokenValue(0, audio: false) == "Original timing")
        #expect(PlayerSyncMath.spokenValue(-0.5, audio: false) == "Subtitles appear 0.5 seconds earlier")
        #expect(PlayerSyncMath.spokenValue(2, audio: true) == "Audio plays 2.0 seconds later")
    }

    @Test func cueReachFollowsTheOffsetDirection() {
        #expect(PlayerSyncMath.cueReach(for: 0) == (0, 0))
        #expect(PlayerSyncMath.cueReach(for: 2.5) == (3.5, 0))
        #expect(PlayerSyncMath.cueReach(for: -4) == (0, 5))
    }
}
