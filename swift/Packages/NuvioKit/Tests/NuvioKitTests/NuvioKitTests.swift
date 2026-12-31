import Foundation
@testable import NuvioKit
import Testing

struct AddonTests {
    @Test func addresses() {
        #expect(AddonAddress("stremio://a.b/cfg/manifest.json")?.manifest == "https://a.b/cfg/manifest.json")
        #expect(AddonAddress(" a.b/x/ ")?.manifest == "https://a.b/x/manifest.json")
        #expect(AddonAddress("https://a.b/x/configure")?.manifest == "https://a.b/x/manifest.json")
        #expect(AddonAddress("https://a.b/manifest.json?key=1")?.manifest == "https://a.b/manifest.json?key=1")
        #expect(AddonAddress("ftp://a.b") == nil)
        #expect(AddonAddress("hello there") == nil)
        let a = AddonAddress("https://a.b/manifest.json?key=1")!
        #expect(a.resource("stream", type: "series", id: "tt1:1:2")?.absoluteString == "https://a.b/stream/series/tt1%3A1%3A2.json?key=1")
        #expect(a.resource("catalog", type: "movie", id: "top", extra: [("search", "a b&c")])?.absoluteString
            == "https://a.b/catalog/movie/top/search=a%20b%26c.json?key=1")
    }

    @Test func manifest() throws {
        let m = try #require(AddonManifest(JSONValue(text: #"""
        {"id":"x","name":"X","version":"1","types":["movie","series"],"idPrefixes":["tt"],
         "resources":["catalog",{"name":"stream","types":["movie"],"idPrefixes":["tt","kitsu:"]}],
         "catalogs":[{"type":"movie","id":"a","name":"A"},
           {"type":"movie","id":"s","name":"S","extra":[{"name":"search","isRequired":true}]},
           {"type":"movie","id":"g","name":"G","extra":[{"name":"genre","isRequired":true,"options":["Drama","War"]}]}],
         "behaviorHints":{"configurable":true}}
        """#)!))
        #expect(m.supports("stream", type: "movie", id: "kitsu:1"))
        #expect(!m.supports("stream", type: "series", id: "tt1"))
        #expect(m.homeCatalogs.map(\.id) == ["a", "g"])
        #expect(m.homeCatalogs[1].defaults == ["genre": "Drama"])
        #expect(m.searchCatalogs.map(\.id) == ["s"])
    }

    @Test func sortsTheList() throws {
        func stream(_ name: String, _ addon: String = "A", _ position: Int = 0) -> AddonStream {
            AddonStream(JSONValue(text: #"{"name":"\#(name)","url":"https://h/\#(position)\#(addon)"}"#)!, addon: addon, position: position)!
        }
        var picker = StreamPicker(language: "hi")
        picker.maxResolution = 720
        picker.played(stream("x", "B"))
        let all = [stream("480p Hindi", "A", 0), stream("Film", "A", 1), stream("2160p CAM", "A", 2), stream("1080p Hindi", "A", 3),
                   stream("1080p English", "B", 4), stream("1080p English", "A", 5), stream("4K English 60 GB", "A", 6),
                   stream("4K English 10 GB", "A", 7), stream("720p Hindi", "A", 8), stream("1440p", "A", 9)]
        for streams in [all, all.reversed()] {
            #expect(picker.listed(streams).map(\.position) == [7, 6, 9, 4, 3, 5, 8, 0, 1, 2])
        }
        picker.sorts = [.language, .resolution, .plays]
        #expect(picker.listed(all).map(\.position) == [3, 8, 0, 9, 1, 7, 6, 4, 5, 2])
        picker.sorts = [.plays, .language, .resolution]
        #expect(picker.listed(all).map(\.position) == [4, 3, 8, 0, 9, 1, 7, 5, 6, 2])
        // saved with the order, and before there was one.
        #expect(try JSONDecoder().decode(StreamPicker.self, from: JSONEncoder().encode(picker)).sorts == picker.sorts)
        let old = try JSONDecoder().decode(StreamPicker.self, from: Data(#"{"language":"en","maxResolution":1080,"record":{"A":3}}"#.utf8))
        #expect(old.sorts == [.resolution, .plays, .language] && old.language == "en" && old.record["A"] == 3)
        #expect(stream("Film 1080p UHD BluRay").facts.resolution == 1080)
        #expect(stream("Film UHD").facts.resolution == 2160)
        #expect(stream("Film DTS-HD MA").facts.resolution == nil)
        #expect(stream("Film HD").facts.resolution == 720)
    }

    @Test func streams() throws {
        func stream(_ text: String, _ position: Int = 0) -> AddonStream { AddonStream(JSONValue(text: text)!, addon: "A", position: position)! }
        let hindi = stream(#"{"name":"A 1080p","description":"Film.2024.1080p.WEB-DL.HEVC Hindi English\n💾 6.2 GB","url":"https://h/x.mkv","behaviorHints":{"proxyHeaders":{"request":{"Referer":"https://r"}},"bingeGroup":"g"}}"#, 3)
        let english = stream(#"{"name":"A 4K","title":"Film 2160p HDR English 18 GB","url":"https://h/y.mkv"}"#, 0)
        let cam = stream(#"{"name":"A 1080p","title":"Film HDCAM Hindi","url":"https://h/z.mp4"}"#, 1)
        let torrent = stream(#"{"name":"T","title":"x","infoHash":"abc"}"#)
        #expect(hindi.facts.resolution == 1080 && hindi.facts.codec == "HEVC" && hindi.facts.source == "WEB-DL")
        #expect(hindi.facts.languages == ["hi", "en"])
        #expect(hindi.facts.sizeLabel == "6.2 GB")
        #expect(hindi.headers == ["Referer": "https://r"])
        #expect(torrent.kind == .torrent)
        var picker = StreamPicker(language: "hi")
        #expect(picker.ranked([english, cam, hindi, torrent]).map(\.url?.lastPathComponent) == ["x.mkv", "y.mkv", "z.mp4"])
        picker.language = nil
        #expect(picker.ranked([hindi, english]).first == english)
        picker.maxResolution = 1080
        #expect(picker.ranked([hindi, english]).first == hindi)
        #expect(picker.ranked([english, hindi], bingeGroup: "g").first == hindi)
    }
}

struct PluginTests {
    private func run(_ code: String, seconds: Double = 5) async throws -> [AddonStream] {
        try await PluginRunner.streams(code: code, scraperID: "s", name: "P", request: .init(tmdbID: "603", isMovie: false, season: 1, episode: 2),
                                       net: .shared, seconds: seconds)
    }

    @Test func results() async throws {
        let found = try await run(#"""
        async function getStreams(id, type, season, episode) {
            await new Promise(function(r) { setTimeout(r, 20); });
            return [{ name: "Src", title: id + type + season + episode, url: "https://x/a.m3u8", quality: "1080p", headers: { Referer: "r" } },
                    { name: "bad" }];
        }
        module.exports = { getStreams };
        """#)
        #expect(found.count == 1)
        #expect(found[0].detail == "603tv12\n1080p")
        #expect(found[0].headers == ["Referer": "r"])
        #expect(found[0].facts.resolution == 1080)
    }

    @Test func helpers() async throws {
        // cheerio, crypto-js, crypto.subtle, URL, base64 and text encoding, all at once.
        let found = try await run(#"""
        var cheerio = require("cheerio"), CryptoJS = require("crypto-js");
        module.exports.getStreams = async function() {
            var $ = cheerio.load('<div class="a"><a href="/one">One</a><a href="/two">Two</a></div>');
            var links = [];
            $(".a a").each(function(i, el) { links.push($(el).attr("href") + $(el).text()); });
            var hash = CryptoJS.MD5("abc").toString();
            var digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode("abc")));
            var key = CryptoJS.enc.Utf8.parse("0123456789abcdef"), iv = CryptoJS.enc.Utf8.parse("abcdef9876543210");
            var secret = CryptoJS.AES.encrypt("héllo", key, { iv: iv }).toString();
            var plain = CryptoJS.AES.decrypt(secret, key, { iv: iv }).toString(CryptoJS.enc.Utf8);
            var u = new URL("https://h.com:8443/p/q?x=1#z");
            return [{ url: "https://x/a", name: links.join("|"), title: [hash, digest[0], plain, u.host, u.pathname, u.search, atob(btoa("ok"))].join(",") }];
        };
        """#)
        let s = try #require(found.first)
        #expect(s.name == "/oneOne|/twoTwo")
        #expect(s.detail == "900150983cd24fb0d6963f7d28e17f72,186,héllo,h.com:8443,/p/q,?x=1,ok")
    }

    @Test func stopsRunaways() async throws {
        await #expect(throws: PluginRunner.Failure.timedOut) { try await run("while (true) {}", seconds: 0.3) }
        await #expect(throws: PluginRunner.Failure.timedOut) {
            try await run("module.exports.getStreams = function() { return new Promise(function() {}); };", seconds: 0.3)
        }
        let deep = try await run("module.exports.getStreams = function f() { return f(); };")
        #expect(deep.isEmpty)
        await #expect(throws: PluginRunner.Failure.self) { try await run("this is not js") }
        #expect(try await run("module.exports.getStreams = function() { return typeof __host === 'undefined' ? [] : [{url:'https://x/y'}]; };").isEmpty)
    }

    @Test func onlyPublicAddresses() {
        for bad in ["http://localhost:8096", "http://bhopalka-home:8096", "http://192.168.1.2", "http://10.0.0.1", "http://100.108.211.61", "http://127.1",
                    "http://2130706433", "http://0x7f.0.0.1", "http://[::1]/", "http://[fd00::1]/", "http://a.b.ts.net", "file:///etc/passwd",
                    "http://172.20.1.1", "http://169.254.1.1", "http://nas.local", "http://localhost.", "http://0177.0.0.1"] {
            #expect(!PluginNet.isPublic(URL(string: bad)!), "\(bad)")
        }
        for good in ["https://example.com/a", "http://8.8.8.8", "https://100.200.1.1", "https://172.32.0.1"] { #expect(PluginNet.isPublic(URL(string: good)!)) }
    }
}

struct TasteTests {
    static func examples(_ n: Int, noise: Int = 0) -> [TasteModel.Example] {
        (0..<n).map { i in
            let hindi = i % 3 != 0
            let liked = noise > 0 && i % noise == 0 ? !hindi : hindi
            return .init(key: "movie:\(i)", tokens: ["l:\(hindi ? "hi" : "en")", "g:\(i % 7)", "d:\(1990 + i % 4 * 10)"], liked: liked, weight: liked ? 1 : 2)
        }
    }

    @Test func learns() throws {
        let model = try #require(TasteModel.train(Self.examples(120, noise: 10), old: nil))
        #expect(model.loss < model.baseline)
        #expect(model.score(["l:hi", "g:1"]) > 0.7)
        #expect(model.score(["l:en", "g:1"]) < 0.3)
    }

    @Test func refusesNoise() {
        var seed: UInt64 = 42
        func next(_ n: UInt64) -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (seed >> 33) % n
        }
        let random = (0..<400).map { i in TasteModel.Example(key: "movie:\(i)", tokens: ["g:\(next(9))", "l:\(next(5))"], liked: next(2) == 0, weight: 1) }
        #expect(TasteModel.train(random, old: nil) == nil)
        #expect(TasteModel.train(Array(Self.examples(5)), old: nil) == nil)
    }

    @Test func repeatable() { #expect(TasteModel.train(Self.examples(90), old: nil, now: .distantPast) == TasteModel.train(Self.examples(90).reversed(), old: nil, now: .distantPast)) }
}
