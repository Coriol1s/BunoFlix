import CoreGraphics
import Foundation
import Testing
@testable import NavigatorKit

struct NetworkMarkSizingTests {
    private let maximum = CGSize(width: 88, height: 32)

    private var marks: [(key: String, logo: NetworkLogo, mark: MeasuredNetworkMark)] {
        NetworkLogo.keys.compactMap { key in
            guard let logo = NetworkLogo.named(key), let mark = MeasuredNetworkMark.named(key) else { return nil }
            return (key, logo, mark)
        }
    }

    @Test func everyBundledMarkMeasures() {
        #expect(marks.count == NetworkLogo.keys.count)
        for entry in marks {
            #expect(entry.mark.bounds.width > 0 && entry.mark.bounds.height > 0, "\(entry.key) bounds")
            #expect((0.05 ... 0.95).contains(entry.mark.coverage), "\(entry.key) coverage \(entry.mark.coverage)")
            let size = entry.mark.size(fitting: maximum)
            #expect(size.width <= maximum.width + 0.001 && size.height <= maximum.height + 0.001, "\(entry.key) size")
            #expect(abs(size.width / size.height - entry.mark.aspect) < 0.001, "\(entry.key) aspect")
        }
    }

    @Test func referenceCoverageMatchesTheBundledMedian() {
        let sorted = marks.map(\.mark.coverage).sorted()
        let median = sorted[sorted.count / 2]
        #expect(abs(median - MeasuredNetworkMark.Sizing.referenceCoverage) < 0.08, "median \(median)")
    }

    @Test func trimsEmptyCanvas() throws {
        let hbo = try #require(MeasuredNetworkMark.named("hbo"))
        #expect(hbo.bounds.width * hbo.bounds.height < hbo.drawing.viewBox.width * hbo.drawing.viewBox.height * 0.97)
    }

    /// Balanced sizing narrows the gap between the heaviest and lightest
    /// marks compared with the old rule (34 points tall, 88 points wide at most).
    @Test func balancedSizingEvensOutInk() {
        func spread(_ values: [Double]) -> Double { (values.max() ?? 1) / max(values.min() ?? 1, 1) }
        let old = marks.map { entry -> Double in
            let width = min(88, 34 * entry.logo.aspect)
            let scale = width / entry.mark.drawing.viewBox.width
            return entry.mark.coverage * entry.mark.bounds.width * scale * entry.mark.bounds.height * scale
        }
        let balanced = marks.map { entry -> Double in
            let size = entry.mark.size(fitting: maximum)
            return entry.mark.coverage * size.width * size.height
        }
        #expect(spread(balanced) < spread(old) * 0.8, "old \(spread(old)), balanced \(spread(balanced))")
    }

    @Test func cachesMarks() throws {
        let first = try #require(MeasuredNetworkMark.matching("Netflix"))
        let second = try #require(MeasuredNetworkMark.matching("netflix"))
        #expect(first.bounds == second.bounds)
        #expect(MeasuredNetworkMark.matching("Not A Network") == nil)
    }
}

struct NetworkNameMatchingTests {
    @Test func matchKeyFoldsCaseAccentsAndPunctuation() {
        #expect(TitleCompany.matchKey(for: "Ici Radio-Canada Télé") == "iciradiocanadatele")
        #expect(TitleCompany.matchKey(for: "Disney+") == "disney+")
        #expect(TitleCompany.matchKey(for: "日本放送協会").isEmpty)
    }

    @Test func namesWithoutLatinLettersMatchNothing() {
        #expect(TitleCompany.logoMark(for: "日本放送協会") == nil)
        #expect(TitleCompany.logoMark(for: "   ") == nil)
    }

    @Test func handPickedAliasesStillMatch() {
        #expect(TitleCompany.logoMark(for: "Apple TV+") == "appletv")
        #expect(TitleCompany.logoMark(for: "BBC One") == "bbc")
    }

    @Test func channelMarksFromDataWinOverTheGenericBBCMark() {
        #expect(TitleCompany.logoMark(for: "BBC Two") == "bbctwo")
        #expect(TitleCompany.logoMark(for: "CBC Gem") == "cbcgem")
        #expect(TitleCompany.logoMark(for: "SBS") == "sbskr")
        #expect(TitleCompany.logoMark(for: "ABC") == "abc")
    }

    @Test(arguments: ["Comedy Central", "Comedy Central Netherlands", "Comedy Central Latinoamérica"])
    func comedyCentralCreditsUseTheBundledMark(name: String) {
        let credit = TitleCompany(id: "network", name: name)
        #expect(credit.logoMark == "comedycentral")
        #expect(credit.measuredNetworkMark != nil)
    }

    @Test func everyListedNameFindsItsMark() {
        for key in NetworkLogo.keys {
            for name in NetworkLogo.named(key)?.names ?? [] {
                let found = TitleCompany.logoMark(for: name)
                #expect(found != nil, "\(name) for \(key) found nothing")
            }
        }
    }
}
