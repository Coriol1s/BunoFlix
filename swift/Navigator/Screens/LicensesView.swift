import NavigatorKit
import SwiftUI

/// A tab's own large heading: 30-point semibold with tight tracking, as the
/// mobile Search and Settings screens draw it. The system navigation bar
/// stays hidden on these roots.
struct ScreenHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .navigatorFont(.largeTitle)
            .foregroundStyle(Palette.foreground)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The groups of the Open source licenses list, in the order and with the
/// titles of `mobile/lib/open-source-licenses.ts`. Swift packages stand where
/// mobile lists its JavaScript packages. Data and services credits the
/// online services Navigator reads, which have no license file.
enum LicenseGroup: String, CaseIterable, Sendable {
    case app
    case playback
    case images
    case design
    case packages
    case services

    var title: String {
        switch self {
        case .app: "Navigator"
        case .playback: "Playback"
        case .images: "Images"
        case .design: "Fonts and components"
        case .packages: "Swift packages"
        case .services: "Data and services"
        }
    }
}

/// Open source software in the native app, with its license text from
/// `DesignSystem/Licenses`, and the online services it uses. List only what
/// the app target links, bundles or calls, and update versions with
/// `Package.resolved`. The playback entries follow
/// `FFmpegBuild/LICENSES/README.md`; AetherEngine's line-art scaler is
/// generated from Anime4K. SMBClient, swift-system and LibTrueHD resolve
/// but are not linked. Each logo's source is in `CreditLogos-NOTICE.txt`.
struct BundledLicense: Identifiable, Sendable {
    enum Kind: Sendable {
        /// Software with a license and license files.
        case software
        /// An online service. It has no license file; `use` says what
        /// Navigator uses it for.
        case service
    }

    let id: String
    let name: String
    let kind: Kind
    var version: String?
    /// The license of software, such as "MIT", or of a service's data,
    /// such as "ODbL 1.0".
    var license: String?
    /// What Navigator uses a service for, such as "Ratings".
    var use: String?
    var url: URL?
    /// Where a service publishes the license of its data.
    var licenseURL: URL?
    let group: LicenseGroup
    let logo: CreditLogo
    /// Text resources in display order, without the `.txt` extension.
    var resources: [String] = []
    /// A short notice under the details, such as an attribution a service
    /// requires.
    var note: String?

    static func software(_ id: String, _ name: String, version: String? = nil, license: String, url: String? = nil,
                         group: LicenseGroup, logo: CreditLogo, resources: [String]) -> BundledLicense {
        BundledLicense(id: id, name: name, kind: .software, version: version, license: license,
                       url: url.flatMap(URL.init(string:)), group: group, logo: logo, resources: resources)
    }

    static func service(_ id: String, _ name: String, use: String, url: String, dataLicense: String? = nil,
                        licenseURL: String? = nil, logo: CreditLogo, note: String) -> BundledLicense {
        BundledLicense(id: id, name: name, kind: .service, license: dataLicense, use: use, url: URL(string: url),
                       licenseURL: licenseURL.flatMap(URL.init(string:)), group: .services, logo: logo, note: note)
    }

    static let all: [BundledLicense] = [
        .software("navigator", "Navigator", license: "GPL-3.0-only", url: "https://github.com/AyaanZaveri/navigator", group: .app, logo: .appIcon("credit-navigator"), resources: ["Navigator-LICENSE"]),
        .software("aetherengine", "AetherEngine", version: "7.79.1", license: "LGPL-3.0 with App Store exception", url: "https://github.com/superuser404notfound/AetherEngine/tree/7.79.1", group: .playback, logo: .color("credit-aetherengine"), resources: ["AetherEngine-LICENSE", "Navigator-LICENSE"]),
        .software("anime4k", "Anime4K", license: "MIT", url: "https://github.com/bloc97/Anime4K", group: .playback, logo: .monogram("A"), resources: ["Anime4K-LICENSE"]),
        .software("dav1d", "dav1d", version: "1.5.5", license: "BSD-2-Clause", url: "https://github.com/superuser404notfound/FFmpegBuild/tree/4.0.1", group: .playback, logo: .color("credit-dav1d"), resources: ["dav1d-LICENSE"]),
        .software("ffmpeg", "FFmpeg", version: "n9.1 (FFmpegBuild 4.0.1)", license: "LGPL-2.1-or-later", url: "https://github.com/superuser404notfound/FFmpegBuild/tree/4.0.1", group: .playback, logo: .color("credit-ffmpeg"), resources: ["FFmpeg-LGPL-2.1"]),
        .software("libdovi", "libdovi (dovi_tool)", version: "LibDovi 2.2.0", license: "MIT", url: "https://github.com/quietvoid/dovi_tool", group: .playback, logo: .monogram("D"), resources: ["dovi_tool-LICENSE", "LibDovi-LICENSE"]),
        .software("libzvbi", "libzvbi", version: "0.2.46", license: "LGPL-2.0-or-later and MIT", url: "https://github.com/superuser404notfound/FFmpegBuild/tree/4.0.1", group: .playback, logo: .monogram("Z"), resources: ["FFmpeg-LGPL-2.1", "libzvbi-ure-LICENSE"]),
        .software("zimg", "zimg", version: "3.0.6", license: "WTFPL", url: "https://github.com/superuser404notfound/FFmpegBuild/tree/4.0.1", group: .playback, logo: .monogram("Z"), resources: ["zimg-LICENSE"]),
        .software("network-logos", "Network logos", license: "Public domain and CC0-1.0", group: .images, logo: .symbol(.tv), resources: ["NetworkLogos-NOTICE"]),
        .software("subtitle-preview", "Subtitle preview photograph", license: "Pexels License", url: "https://www.pexels.com/photo/silhouette-of-mountains-1323550/", group: .images, logo: .symbol(.camera), resources: ["SubtitlePreview-LICENSE"]),
        .software("credit-logos", "Credit logos", license: "Trademarks of their owners", group: .images, logo: .symbol(.palette), resources: ["CreditLogos-NOTICE"]),
        .software("lucide", "Lucide", version: "1.82.0", license: "ISC", url: "https://github.com/lucide-icons/lucide", group: .design, logo: .color("credit-lucide"), resources: ["Lucide-LICENSE"]),
        .software("sunghyun-sans", "Sunghyun Sans", license: "OFL-1.1", url: "https://github.com/anaclumos/sunghyun-sans", group: .design, logo: .monogram("Aa"), resources: ["SunghyunSans-LICENSE"]),
        .software("cryptoswift", "CryptoSwift", version: "1.10.0", license: "zlib", url: "https://github.com/krzyzanowskim/CryptoSwift", group: .packages, logo: .monogram("C"), resources: ["CryptoSwift-LICENSE"]),
        .software("nuvio-mobile", "Nuvio (plugin runtime)", license: "GPL-3.0", url: "https://github.com/NuvioMedia/NuvioMobile", group: .packages, logo: .monogram("N"), resources: ["Navigator-LICENSE"]),
        .software("quickjs-ng", "QuickJS-ng", version: "0.19.0", license: "MIT", url: "https://github.com/quickjs-ng/quickjs", group: .packages, logo: .monogram("Q"), resources: ["QuickJS-LICENSE"]),
        .software("swiftsoup", "SwiftSoup", version: "2.15.1", license: "MIT", url: "https://github.com/scinfu/SwiftSoup", group: .packages, logo: .monogram("S"), resources: ["SwiftSoup-LICENSE"]),
        .software("get", "Get", version: "2.2.1", license: "MIT", url: "https://github.com/kean/Get", group: .packages, logo: .color("credit-get"), resources: ["Get-LICENSE"]),
        .software("jellyfin-sdk-swift", "jellyfin-sdk-swift", version: "3.4.0", license: "MPL-2.0", url: "https://github.com/jellyfin/jellyfin-sdk-swift", group: .packages, logo: .color("credit-jellyfin"), resources: ["JellyfinSDKSwift-LICENSE"]),
        .software("swift-atomics", "swift-atomics", version: "1.3.1", license: "Apache-2.0 WITH Swift-exception", url: "https://github.com/apple/swift-atomics", group: .packages, logo: .color("credit-swift"), resources: ["SwiftAtomics-LICENSE"]),
        .software("swift-collections", "swift-collections", version: "1.7.7", license: "Apache-2.0 WITH Swift-exception", url: "https://github.com/apple/swift-collections", group: .packages, logo: .color("credit-swift"), resources: ["SwiftCollections-LICENSE"]),
        .software("swift-nio", "swift-nio", version: "2.105.3", license: "Apache-2.0", url: "https://github.com/apple/swift-nio", group: .packages, logo: .color("credit-swift"), resources: ["SwiftNIO-LICENSE", "SwiftNIO-NOTICE"]),
        .software("swift-nio-transport-services", "swift-nio-transport-services", version: "1.28.0", license: "Apache-2.0", url: "https://github.com/apple/swift-nio-transport-services", group: .packages, logo: .color("credit-swift"), resources: ["SwiftNIOTransportServices-LICENSE"]),
        .service("jellyfin", "Jellyfin", use: "Media server", url: "https://jellyfin.org", logo: .color("credit-jellyfin"),
                 note: "Navigator plays your library from the Jellyfin server you sign in to. The Jellyfin logo is licensed under CC BY-SA 4.0 by the Jellyfin contributors."),
        .service("tmdb", "TMDB", use: "Title details and artwork", url: "https://www.themoviedb.org", logo: .color("credit-tmdb"),
                 note: "Navigator gets title details, artwork and logos from TMDB when you add a TMDB read access token. This product uses the TMDB API but is not endorsed or certified by TMDB."),
        .service("cinemeta", "Cinemeta", use: "Title details and artwork", url: "https://www.stremio.com", logo: .color("credit-cinemeta"),
                 note: "Cinemeta is the catalog service from Stremio. Depending on your metadata source, Navigator gets title details and artwork from it."),
        .service("mdblist", "MDBList", use: "Ratings", url: "https://mdblist.com", logo: .color("credit-mdblist"),
                 note: "Navigator gets Rotten Tomatoes scores from MDBList when you add an MDBList API key."),
        .service("imdb", "IMDb", use: "Ratings", url: "https://www.imdb.com", logo: .color("credit-imdb"),
                 note: "Navigator shows IMDb ratings from your Jellyfin server or Cinemeta. IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates."),
        .service("rotten-tomatoes", "Rotten Tomatoes", use: "Ratings", url: "https://www.rottentomatoes.com", logo: .color("tomatometer-fresh"),
                 note: "Navigator shows Tomatometer scores from Rotten Tomatoes, which MDBList provides. Rotten Tomatoes and the Tomatometer logos are trademarks of Fandango."),
        .service("seerr", "Seerr", use: "Title requests", url: "https://github.com/seerr-team/seerr", logo: .color("credit-seerr"),
                 note: "When you connect a Seerr, Jellyseerr or Overseerr server, Navigator sends your title requests to it. The Seerr icon is licensed under the MIT License by the Seerr contributors."),
        .service("theintrodb", "TheIntroDB", use: "Skip timings", url: "https://theintrodb.org",
                 dataLicense: "Non-commercial use", licenseURL: "https://theintrodb.org/docs/terms", logo: .color("credit-theintrodb"),
                 note: "When online skip timings are on, Navigator gets skip timings from TheIntroDB. TheIntroDB licenses its data for non-commercial use in apps that run on your device. Its logo is licensed under CC BY-SA 4.0 by TheIntroDB."),
        .service("skipdb", "SkipDB", use: "Skip timings", url: "https://skipdb.tv",
                 dataLicense: "ODbL 1.0", licenseURL: "https://skipdb.tv/license", logo: .appIcon("credit-skipdb"),
                 note: "When online skip timings are on, Navigator gets skip timings from SkipDB. SkipDB data is available under the ODbL 1.0 with SkipDB's service provider reciprocity terms. Navigator only shows the timings. It does not add them to a skip database."),
        .service("introdb", "IntroDB", use: "Skip timings", url: "https://introdb.app",
                 dataLicense: "ODbL", licenseURL: "https://introdb.app/docs/terms", logo: .color("credit-introdb"),
                 note: "When online skip timings are on, Navigator gets skip timings from IntroDB. Contains data from IntroDB (introdb.app), available under the ODbL."),
    ]

    /// The muted line under a name, for example "1.82.0 · ISC" or "Ratings".
    /// A service shows what Navigator uses it for, not its data license.
    var summary: String {
        [version, kind == .service ? use : license ?? use].compactMap(\.self).joined(separator: " · ")
    }

    /// The license texts from the app bundle, as written, so line breaks
    /// match mobile.
    var texts: [String] {
        resources.compactMap { resource in
            guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
                  let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return raw.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// License files wrap at about 80 characters. Joins the lines of each
    /// paragraph so the text wraps to the screen instead, keeping blank
    /// lines between paragraphs and starting list items on their own line.
    static func reflow(_ text: String) -> String {
        let marker = /^([-*•]|\(?[0-9a-zA-Z]{1,3}[.)])\s/
        return text.components(separatedBy: "\n\n").map { paragraph in
            var result = ""
            for raw in paragraph.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                if result.isEmpty {
                    result = line
                } else if line.contains(marker) {
                    result += "\n" + line
                } else {
                    result += " " + line
                }
            }
            return result
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// The list sections: groups in order, entries sorted by name inside a group.
    static var sections: [(group: LicenseGroup, entries: [BundledLicense])] {
        LicenseGroup.allCases.compactMap { group in
            let entries = all.filter { $0.group == group }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return entries.isEmpty ? nil : (group, entries)
        }
    }
}

// parity: settings.licenses
/// The open source list as a grouped list: one section per group and a row
/// per item with its logo, version and license. Pushed with `Route.licenses`.
struct LicensesView: View {
    /// The logo column, in points. Every row draws its logo in this square,
    /// so the names line up.
    static let logoSize: CGFloat = 24

    var body: some View {
        Form {
            ForEach(BundledLicense.sections, id: \.group) { section in
                Section {
                    ForEach(section.entries) { license in
                        NavigationLink(value: RoutePush(route: .license(id: license.id))) {
                            HStack(spacing: Spacing.m) {
                                CreditLogoView(logo: license.logo, size: Self.logoSize)
                                SubtitleRow(title: license.name, subtitle: license.summary)
                                    #if os(iOS)
                                    // A letter tile is text too: start the separator at the name.
                                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                                    #endif
                            }
                        }
                        .accessibilityLabel("\(license.name), \(license.summary)")
                        .accessibilityHint(license.kind == .service ? "Shows how Navigator uses this service" : "Shows the license text")
                        .accessibilityIdentifier("license-\(license.id)")
                    }
                } header: {
                    ListHeader(section.group.title)
                        .accessibilityIdentifier("license-group-\(section.group.rawValue)")
                } footer: {
                    switch section.group {
                    case .packages:
                        ListFooter("Navigator uses this open source software. Select an item to read its license.")
                    case .services:
                        ListFooter("Navigator gets data from these services. Their names and logos are trademarks of their owners.")
                    default:
                        EmptyView()
                    }
                }
                .groupedRows()
            }
        }
        .groupedList()
        #if os(iOS)
        .listPageHeader("Open source licenses")
        #else
        .navigationTitle("Open source licenses")
        #endif
        .accessibilityIdentifier("licenses")
    }
}

/// One entry, under its logo. Software shows its version, license and
/// source link, then each license file in its own section. A service shows
/// what Navigator uses it for, a link to its website and its notice.
/// Pushed with `Route.license(id:)`.
struct LicenseView: View {
    @Environment(\.openURL) private var openURL
    @Environment(HapticsService.self) private var haptics
    @State private var openFailed = false

    let id: String

    var body: some View {
        let license = BundledLicense.all.first { $0.id == id }
        Group {
            if let license {
                content(license)
            } else {
                Text("This license is not available.")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.xl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.groupedBackground)
            }
        }
        #if os(iOS)
        .listPageHeader(license?.name ?? "License")
        #else
        .navigationTitle(license?.name ?? "License")
        #endif
        .alert("Could not open the link", isPresented: $openFailed) {}
        .accessibilityIdentifier("license")
    }

    private func content(_ license: BundledLicense) -> some View {
        let texts = license.texts
        return Form {
            Section {
                if let version = license.version {
                    LabeledContent("Version", value: version)
                }
                if let value = license.license {
                    LabeledContent(license.kind == .service ? "Data license" : "License", value: value)
                }
                if let use = license.use {
                    LabeledContent("Used for", value: use)
                }
                if let url = license.url {
                    linkRow(license.kind == .service ? .website : .source, url: url)
                }
                if let url = license.licenseURL {
                    linkRow(.dataLicense, url: url)
                }
            } header: {
                CreditLogoView(logo: license.logo, size: 56)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, Spacing.s)
            } footer: {
                if license.kind == .software, texts.isEmpty, let value = license.license {
                    ListFooter("This package does not include a license file. Its package details list the \(value) license.")
                } else if let note = license.note {
                    ListFooter(note)
                }
            }
            .groupedRows()

            ForEach(texts.indices, id: \.self) { index in
                Section {
                    Text(verbatim: BundledLicense.reflow(texts[index]))
                        .font(TypeRole.listNote.font)
                        .foregroundStyle(Palette.foreground)
                        #if os(iOS)
                        .textSelection(.enabled)
                        #endif
                        .padding(.vertical, Spacing.xs)
                } header: {
                    if texts.count > 1 {
                        ListHeader("License file \(index + 1) of \(texts.count)")
                    }
                }
                .groupedRows()
            }
        }
        .groupedList()
    }

    private enum LinkKind {
        case source, website, dataLicense

        var title: String {
            switch self {
            case .source: "View source code"
            case .website: "Visit website"
            case .dataLicense: "View data license"
            }
        }

        var hint: String {
            switch self {
            case .source: "Opens the source code in your browser"
            case .website: "Opens the website in your browser"
            case .dataLicense: "Opens the data license in your browser"
            }
        }

        var identifier: String {
            switch self {
            case .source: "license-source"
            case .website: "license-website"
            case .dataLicense: "license-data-license"
            }
        }
    }

    /// A row that opens the source code, the website or the data license
    /// in the browser.
    private func linkRow(_ kind: LinkKind, url: URL) -> some View {
        Button {
            haptics.play(.selection)
            openURL(url) { accepted in openFailed = !accepted }
        } label: {
            HStack {
                Text(kind.title)
                Spacer(minLength: Spacing.s)
                LucideIcon(.externalLink, size: 17)
                    .foregroundStyle(Palette.mutedForeground)
            }
        }
        .accessibilityHint(kind.hint)
        .accessibilityIdentifier(kind.identifier)
    }
}
