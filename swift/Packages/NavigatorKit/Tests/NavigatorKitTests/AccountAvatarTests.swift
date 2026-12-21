import Testing
@testable import NavigatorKit

struct GeneratedAvatarTests {
    @Test func theSeedIsTheLowercasedIDWithoutDashes() {
        #expect(GeneratedAvatar.seed(userID: "F00D-BEEF") == "f00dbeef")
        #expect(GeneratedAvatar.seed(userID: "0123456789abcdef0123456789abcdef") == "0123456789abcdef0123456789abcdef")
        #expect(GeneratedAvatar.seed(userID: "") == "")
    }

    @Test func theHashIsFNV1aOverTheSeed() {
        #expect(GeneratedAvatar.hash("0123456789abcdef0123456789abcdef") == 2_261_798_325)
        #expect(GeneratedAvatar.hash("f00dbeef") == 1_343_525_613)
        #expect(GeneratedAvatar.hash("") == 2_166_136_261)
        #expect(GeneratedAvatar.hash("abc") == 440_920_331)
    }

    @Test func theColorsFollowTheHash() {
        #expect(GeneratedAvatar.paletteIndex(userID: "0123456789abcdef0123456789abcdef") == 5)
        #expect(GeneratedAvatar.paletteIndex(userID: "F00D-BEEF") == 5)
        #expect(GeneratedAvatar.paletteIndex(userID: "") == 5)
        #expect(GeneratedAvatar.paletteIndex(userID: "abc") == 3)
        #expect(GeneratedAvatar.paletteIndex(userID: "00000000-0000-0000-0000-000000000001") == 2)
        // dashes and case do not change the colors.
        #expect(GeneratedAvatar.paletteIndex(userID: "f00dbeef") == GeneratedAvatar.paletteIndex(userID: "F00D-BEEF"))
        #expect(GeneratedAvatar.colors(userID: "abc") == GeneratedAvatar.Colors(top: 0xA266E0, bottom: 0x5E2AA6))
        #expect(GeneratedAvatar.palette.count == 8)
    }

    @Test func theInitialIsTheFirstCharacterOfTheTrimmedName() {
        #expect(GeneratedAvatar.initial(of: "ayaan") == "A")
        #expect(GeneratedAvatar.initial(of: "  zoë ") == "Z")
        #expect(GeneratedAvatar.initial(of: "élodie") == "É")
        #expect(GeneratedAvatar.initial(of: "7even") == "7")
        #expect(GeneratedAvatar.initial(of: "   ") == nil)
        #expect(GeneratedAvatar.initial(of: "") == nil)
        #expect(GeneratedAvatar.initial(of: nil) == nil)
    }
}
