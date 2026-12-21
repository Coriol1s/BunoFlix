import Foundation

/// A track as the drawer shows it.
public struct PlayerTrackDisplay: Equatable, Sendable {
    /// The full language name (`English`), or the track's own name when the language is unknown.
    public var label: String
    /// The track's own name and a readable codec, never a repeat of the language.
    public var detail: String?
    /// The canonical language tag (`en`, `pt-BR`), when known.
    public var language: String?
    /// The circle flag's country code (`GB`, `BR`), when the language has one.
    public var flag: String?
    /// The audio format logo (`dd+`, `dd`, `truehd`, `atmos`, `dts-x`), as
    /// the stream filters name it, when the track has one.
    public var format: String?
    /// The detail without the codec words the format logo stands for. The
    /// drawer shows it beside the logo; `detail` stays the spoken text.
    public var formatDetail: String?

    public init(label: String, detail: String? = nil, language: String? = nil, flag: String? = nil,
                format: String? = nil, formatDetail: String? = nil) {
        self.label = label
        self.detail = detail
        self.language = language
        self.flag = flag
        self.format = format
        self.formatDetail = formatDetail
    }
}

/// Track labels, flags and order, ported from `mobile/lib/player-track-language.ts`.
public enum PlayerTrackLanguage {
    static let unknownCodes: Set<String> = ["unknown", "und", "mul", "zxx"]
    static let aliases = ["pob": "pt-BR", "pb": "pt-BR", "scc": "sr", "scr": "hr"]
    static let iso6392 = [
        "ara": "ar", "ben": "bn", "bos": "bs", "bul": "bg", "cat": "ca", "chi": "zh", "zho": "zh",
        "hrv": "hr", "ces": "cs", "cze": "cs", "dan": "da", "dut": "nl", "nld": "nl", "eng": "en",
        "est": "et", "fin": "fi", "fra": "fr", "fre": "fr", "deu": "de", "ger": "de", "ell": "el",
        "gre": "el", "heb": "he", "hin": "hi", "hun": "hu", "isl": "is", "ice": "is", "ind": "id",
        "ita": "it", "jpn": "ja", "kor": "ko", "lav": "lv", "lit": "lt", "msa": "ms", "may": "ms",
        "nor": "no", "nob": "nb", "nno": "nn", "fas": "fa", "per": "fa", "pol": "pl", "por": "pt",
        "ron": "ro", "rum": "ro", "rus": "ru", "srp": "sr", "slk": "sk", "slo": "sk", "slv": "sl",
        "spa": "es", "swe": "sv", "tgl": "tl", "tam": "ta", "tel": "te", "tha": "th", "tur": "tr",
        "ukr": "uk", "urd": "ur", "vie": "vi",
    ]

    /// Each language's representative country and English name, from the
    /// mobile app's `assets/track-flags/flags.json`.
    static let representatives: [String: (country: String, name: String)] = [
        "en": ("GB", "English"), "ar": ("SA", "Arabic"), "bn": ("BD", "Bangla"), "bs": ("BA", "Bosnian"),
        "bg": ("BG", "Bulgarian"), "ca": ("ES-CT", "Catalan"), "zh": ("CN", "Chinese"), "hr": ("HR", "Croatian"),
        "cs": ("CZ", "Czech"), "da": ("DK", "Danish"), "nl": ("NL", "Dutch"), "et": ("EE", "Estonian"),
        "fi": ("FI", "Finnish"), "fr": ("FR", "French"), "de": ("DE", "German"), "el": ("GR", "Greek"),
        "he": ("IL", "Hebrew"), "hi": ("IN", "Hindi"), "hu": ("HU", "Hungarian"), "is": ("IS", "Icelandic"),
        "id": ("ID", "Indonesian"), "it": ("IT", "Italian"), "ja": ("JP", "Japanese"), "ko": ("KR", "Korean"),
        "lv": ("LV", "Latvian"), "lt": ("LT", "Lithuanian"), "ms": ("MY", "Malay"), "no": ("NO", "Norwegian"),
        "nb": ("NO", "Norwegian Bokmål"), "nn": ("NO", "Norwegian Nynorsk"), "fa": ("IR", "Persian"),
        "pl": ("PL", "Polish"), "pt": ("PT", "Portuguese"), "ro": ("RO", "Romanian"), "ru": ("RU", "Russian"),
        "sr": ("RS", "Serbian"), "sk": ("SK", "Slovak"), "sl": ("SI", "Slovenian"), "es": ("ES", "Spanish"),
        "sv": ("SE", "Swedish"), "tl": ("PH", "Filipino"), "fil": ("PH", "Filipino"), "ta": ("IN", "Tamil"),
        "te": ("IN", "Telugu"), "th": ("TH", "Thai"), "tr": ("TR", "Turkish"), "uk": ("UA", "Ukrainian"),
        "ur": ("PK", "Urdu"), "vi": ("VN", "Vietnamese"),
    ]

    /// The circle flags the app bundles: every representative country and the
    /// regions that subtitle tags name most often. A region without a flag
    /// here falls back to the language's representative country.
    public static let flagCountries: Set<String> = Set(representatives.values.map(\.country)).union([
        "US", "CA", "AU", "NZ", "IE", "ZA", "BR", "MX", "AR", "CL", "CO", "PE", "VE", "BE", "CH", "AT",
        "LU", "TW", "HK", "SG", "MO", "EG", "AE", "MA", "IQ", "LB", "JO", "ME", "XK", "CY", "PR", "EU",
    ])

    static let codecNames = [
        "aac": "AAC", "ac3": "Dolby Digital", "eac3": "Dolby Digital Plus", "e-ac-3": "Dolby Digital Plus",
        "truehd": "Dolby TrueHD", "dts": "DTS", "flac": "FLAC", "opus": "Opus", "vorbis": "Vorbis", "mp3": "MP3",
        "alac": "ALAC", "subrip": "SRT", "srt": "SRT", "ass": "ASS", "ssa": "SSA", "webvtt": "WebVTT", "vtt": "WebVTT",
        "hdmv_pgs_subtitle": "PGS", "pgs": "PGS", "pgssub": "PGS", "dvd_subtitle": "VobSub", "dvdsub": "VobSub",
        "mov_text": "Timed Text", "tx3g": "Timed Text",
    ]

    /// `en`, `pt-BR` or `zh-Hant-TW` for a raw engine or server language tag.
    public static func canonical(_ language: String?) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-").lowercased(), !raw.isEmpty else { return nil }
        guard let base = raw.split(separator: "-").first, !unknownCodes.contains(String(base)) else { return nil }
        let normalized = (aliases[raw] ?? raw).lowercased()
        let parts = normalized.split(separator: "-").map(String.init)
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy(\.isLetter) else { return nil }
        var script: String?
        var region: String?
        for part in parts.dropFirst() {
            if script == nil, region == nil, part.count == 4, part.allSatisfy(\.isLetter) {
                script = part.prefix(1).uppercased() + part.dropFirst()
            } else if region == nil, (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber)) {
                region = part.uppercased()
            } else {
                return nil
            }
        }
        return [iso6392[first] ?? first, script, region].compactMap { $0 }.joined(separator: "-")
    }

    struct Info {
        var canonical: String
        var baseName: String?
        var label: String
        var flag: String?
    }

    static func info(_ language: String?, flags: Set<String> = flagCountries) -> Info? {
        guard let canonical = canonical(language) else { return nil }
        let parts = canonical.split(separator: "-").map(String.init)
        let base = parts[0]
        let region = parts.dropFirst().first { $0.count != 4 }
        let representative = representatives[base]
        let english = Locale(identifier: "en")
        var label: String?
        if let region {
            if let name = english.localizedString(forLanguageCode: base), name != base,
               let regionName = english.localizedString(forRegionCode: region), regionName != region {
                label = "\(name) (\(regionName))"
            }
        } else if let name = english.localizedString(forLanguageCode: base), name != base {
            label = name
        }
        label = label ?? representative.map { rep in region.map { "\(rep.name) (\($0))" } ?? rep.name }
        guard let label else { return nil }
        let country = region.flatMap { flags.contains($0) ? $0 : nil } ?? representative?.country
        return Info(canonical: canonical, baseName: representative?.name, label: label, flag: country.flatMap { flags.contains($0) ? $0 : nil })
    }

    /// `Dolby Digital Plus` for `eac3`, `SRT` for `subrip`.
    public static func codecName(_ codec: String?) -> String? {
        guard let value = codec?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return codecNames[value.lowercased()] ?? value.uppercased()
    }

    /// The format logo key for an audio track: Atmos and DTS:X from the
    /// track's name, then the Dolby codecs.
    public static func formatKey(codec: String?, name: String?) -> String? {
        let name = name?.lowercased() ?? ""
        let codec = codec?.trimmingCharacters(in: .whitespaces).lowercased()
        // engines report atmos and dts:x only in the track title, never as the codec
        if name.range(of: #"\batmos\b"#, options: .regularExpression) != nil { return "atmos" }
        if codec == nil || codec == "dts", name.range(of: #"\bdts[ :-]?x\b"#, options: .regularExpression) != nil { return "dts-x" }
        switch codec {
        case "eac3", "e-ac-3", "ec-3": return "dd+"
        case "ac3": return "dd"
        case "truehd": return "truehd"
        default: return nil
        }
    }

    /// The detail parts with the words a format logo already shows removed,
    /// such as `Dolby Digital Plus` beside the DD+ logo.
    static func formatDetail(_ details: [String], format: String?, codecLabel: String?) -> String? {
        guard let format else { return nil }
        var words: [String] = []
        switch format {
        case "atmos": words = ["Dolby Atmos", "Atmos"]
        case "dts-x": words = ["DTS:X", "DTS-X", "DTS X", "DTSX"]
        default: if let codecLabel { words = [codecLabel] }
        }
        let parts = details.compactMap { part -> String? in
            var text = part
            for word in words {
                text = text.replacingOccurrences(of: word, with: "", options: .caseInsensitive)
            }
            // a removed word can leave "5.1 -" or a double space behind
            text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -·,"))
            return text.isEmpty ? nil : text
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Language as the label, and the track's own name and codec as the detail.
    public static func display(name: String?, language: String?, codec: String?, index: Int, flags: Set<String> = flagCountries) -> PlayerTrackDisplay {
        let codecLabel = codecName(codec)
        guard let info = info(language, flags: flags) else {
            let plain = plainDisplay(name: name, language: language, index: index)
            let parts = [plain.detail, codecLabel].compactMap { $0 }
            let detail = parts.joined(separator: " · ")
            let format = formatKey(codec: codec, name: name)
            return PlayerTrackDisplay(label: plain.label, detail: detail.isEmpty ? nil : detail, format: format,
                                      formatDetail: formatDetail(parts, format: format, codecLabel: codecLabel))
        }

        let redundant = Set([language, info.canonical, String(info.canonical.split(separator: "-")[0]), info.label, info.baseName, "unknown"]
            .compactMap { $0?.lowercased() })
        var details: [String] = []
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            // Engines name untitled tracks "ENG (eac3)". The codec is shown separately.
            var base = name
            if let open = name.lastIndex(of: "("), name.hasSuffix(")") {
                let suffix = name[name.index(after: open)..<name.index(before: name.endIndex)].trimmingCharacters(in: .whitespaces).lowercased()
                if suffix == codec?.trimmingCharacters(in: .whitespaces).lowercased() || codecNames[suffix] != nil {
                    base = name[..<open].trimmingCharacters(in: .whitespaces)
                }
            }
            if !base.isEmpty, !redundant.contains(base.lowercased()) {
                // "English SDH" and similar labels already include the primary name.
                let prefix = [info.label, info.baseName].compactMap { $0 }
                    .first { base.lowercased().hasPrefix($0.lowercased() + " ") }
                let detail = prefix.map { base.dropFirst($0.count).trimmingCharacters(in: .whitespaces) } ?? base
                if !detail.isEmpty, !details.contains(where: { $0.lowercased() == detail.lowercased() }) {
                    details.append(detail)
                }
            }
        }
        if let codecLabel, !details.contains(where: { $0.uppercased().contains(codecLabel.uppercased()) }) {
            details.append(codecLabel)
        }
        let format = formatKey(codec: codec, name: name)
        return PlayerTrackDisplay(label: info.label, detail: details.isEmpty ? nil : details.joined(separator: " · "), language: info.canonical, flag: info.flag,
                                  format: format, formatDetail: formatDetail(details, format: format, codecLabel: codecLabel))
    }

    /// The fallback when the language is unknown: the track's name, or `Track 2`.
    static func plainDisplay(name: String?, language: String?, index: Int) -> (label: String, detail: String?) {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let primary = !trimmedName.isEmpty ? trimmedName : !trimmedLanguage.isEmpty ? trimmedLanguage : "Track \(index + 1)"
        var parts: [String] = []
        if !trimmedLanguage.isEmpty, trimmedLanguage.lowercased() != primary.lowercased() {
            parts.append(trimmedLanguage.uppercased())
        }
        return (primary, parts.isEmpty ? nil : parts.joined(separator: " · "))
    }

    /// The web order: known languages first, English first, then by name.
    public static func sorted<T>(_ tracks: [T], display: (T) -> PlayerTrackDisplay) -> [T] {
        let english = Locale(identifier: "en")
        return tracks.enumerated().map { (index: $0.offset, track: $0.element, display: display($0.element)) }
            .sorted { a, b in
                let aKnown = a.display.language != nil, bKnown = b.display.language != nil
                if aKnown != bKnown { return aKnown }
                let aEnglish = a.display.language?.split(separator: "-").first == "en"
                let bEnglish = b.display.language?.split(separator: "-").first == "en"
                if aEnglish != bEnglish { return aEnglish }
                let order = a.display.label.compare(b.display.label, options: [.caseInsensitive, .diacriticInsensitive], locale: english)
                if order != .orderedSame { return order == .orderedAscending }
                return a.index < b.index
            }
            .map(\.track)
    }
}
