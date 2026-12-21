import Foundation

/// A manifest and media files share a durable, backup-excluded directory.
struct DownloadStorage {
    let root: URL

    private var manifest: URL { root.appending(path: "manifest-v1.json") }

    func prepare() throws {
        try makeDirectory(root)
        #if os(iOS) || os(macOS)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #endif
    }

    func load() throws -> [DownloadRecord] {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        return try JSONDecoder().decode([DownloadRecord].self, from: Data(contentsOf: manifest))
    }

    func save(_ records: [DownloadRecord]) throws {
        try write(JSONEncoder().encode(records), to: manifest)
    }

    func folder(for id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }

    func mediaURL(_ record: DownloadRecord) -> URL {
        folder(for: record.id).appending(path: record.mediaFileName)
    }

    func posterURL(_ record: DownloadRecord) -> URL {
        folder(for: record.id).appending(path: "poster")
    }

    func artworkURL(_ record: DownloadRecord, kind: DownloadArtwork) -> URL {
        kind == .poster ? posterURL(record) : folder(for: record.id).appending(path: kind.rawValue)
    }

    func subtitleURL(_ record: DownloadRecord, index: Int) -> URL {
        folder(for: record.id).appending(path: "subtitle-\(index).vtt")
    }

    func resumeURL(_ record: DownloadRecord) -> URL {
        folder(for: record.id).appending(path: "resume.bin")
    }

    func fileSize(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize else { return nil }
        return Int64(size)
    }

    func loadResume(_ record: DownloadRecord) -> Data? {
        try? Data(contentsOf: resumeURL(record))
    }

    func storeResume(_ data: Data?, for record: DownloadRecord) throws {
        let url = resumeURL(record)
        if let data, !data.isEmpty {
            try write(data, to: url)
        } else {
            try removeFile(url)
        }
    }

    func removeFile(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func prepareRecord(_ id: UUID) throws {
        try makeDirectory(folder(for: id))
    }

    func publish(_ source: URL, to destination: URL) throws {
        try removeFile(destination)
        try FileManager.default.moveItem(at: source, to: destination)
        do {
            try protect(destination)
        } catch {
            try? removeFile(destination)
            throw error
        }
    }

    func storeSidecar(_ data: Data, at url: URL) throws {
        try write(data, to: url)
    }

    func removeOrphans(keeping ids: Set<UUID>) throws {
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent), !ids.contains(id),
                  (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            try? removeFile(entry)
        }
    }

    func removeRecord(_ id: UUID) throws {
        try removeFile(folder(for: id))
    }

    func capacity() -> Int64? {
        #if os(iOS) || os(macOS)
        if let capacity = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        #endif
        return (try? FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try protect(url)
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    private func protect(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: url.path)
        #endif
    }
}

/// A successful HTTP status alone does not make a downloaded file valid.
enum DownloadValidation {
    static func validate(response: URLResponse?, fileSize: Int64, expectedBytes: Int64?,
                         delivery: DownloadDelivery = .serverFile) throws {
        guard let response = response as? HTTPURLResponse else { throw DownloadError.invalidResponse }
        if response.statusCode == 401 || response.statusCode == 403 { throw DownloadError.unauthorized }
        guard response.statusCode == 200 || response.statusCode == 206 else {
            throw DownloadError.serverStatus(response.statusCode)
        }
        guard fileSize > 0 else { throw DownloadError.emptyFile }
        let type = response.mimeType?.lowercased() ?? ""
        guard !type.contains("html"), !type.contains("json"), !type.contains("xml"), !type.hasPrefix("text/") else {
            throw DownloadError.invalidResponse
        }
        if delivery == .authorizedRemote {
            // Unlike known server files, the authorized provider's HEAD
            // contract guarantees a finite binary resource of known size.
            guard let expectedBytes, expectedBytes > 0,
                  !type.contains("mpegurl"), !type.contains("playlist"),
                  type.hasPrefix("video/") || [
                      "application/octet-stream", "binary/octet-stream", "application/x-matroska", "application/mp4"
                  ].contains(type),
                  response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
                throw DownloadError.invalidResponse
            }
        }
        if let expectedBytes, expectedBytes != fileSize { throw DownloadError.wrongSize }
        if response.statusCode == 206 {
            // The temporary file from a resumed task is the complete resource.
            // Its final response can describe only the suffix sent by the server.
            guard let range = response.value(forHTTPHeaderField: "Content-Range"),
                  let parts = rangeComponents(range),
                  parts.total == fileSize, parts.end == parts.total - 1 else {
                throw DownloadError.wrongSize
            }
        } else if response.expectedContentLength > 0, response.expectedContentLength != fileSize {
            throw DownloadError.wrongSize
        }
    }

    private static func rangeComponents(_ header: String) -> (start: Int64, end: Int64, total: Int64)? {
        let fields = header.split(separator: " ")
        guard fields.count == 2, fields[0].lowercased() == "bytes" else { return nil }
        let rangeTotal = fields[1].split(separator: "/")
        guard rangeTotal.count == 2, let total = Int64(rangeTotal[1]), total > 0 else { return nil }
        let bounds = rangeTotal[0].split(separator: "-")
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start >= 0, end >= start, end < total else { return nil }
        return (start, end, total)
    }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard let a = URLComponents(url: first, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: second, resolvingAgainstBaseURL: false) else { return false }
        func port(_ components: URLComponents) -> Int? {
            components.port ?? (components.scheme?.lowercased() == "https" ? 443 : 80)
        }
        return a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased()
            && port(a) == port(b)
            && b.user == nil && b.password == nil
    }

    static func isValidRequest(_ request: URLRequest, account: DownloadAccount, sourceID: String,
                               delivery: DownloadDelivery) -> Bool {
        switch delivery {
        case .serverFile:
            isOriginalRequest(request, account: account, sourceID: sourceID)
        case .authorizedRemote:
            isAuthorizedRemoteRequest(request)
        }
    }

    static func isValidResponseURL(_ url: URL, account: DownloadAccount, delivery: DownloadDelivery) -> Bool {
        switch delivery {
        case .serverFile: sameOrigin(account.server, url)
        case .authorizedRemote: isHTTPSWithoutUserInfo(url)
        }
    }

    static func isAuthorizedRemoteRequest(_ request: URLRequest, allowRange: Bool = false) -> Bool {
        guard let url = request.url, isHTTPSWithoutUserInfo(url),
              request.httpMethod == nil || request.httpMethod == "GET",
              request.httpBody == nil, request.httpBodyStream == nil,
              allowRange || request.value(forHTTPHeaderField: "Range") == nil else { return false }
        // The signed URL is all authorization the remote host needs. Limit
        // caller-supplied headers rather than risking a Jellyfin credential
        // under a header name that we did not anticipate.
        let publicHeaders = Set(["accept", "accept-encoding", "user-agent", "cache-control"])
        let resumeHeaders = Set(["range", "if-range", "if-match", "if-unmodified-since"])
        return (request.allHTTPHeaderFields ?? [:]).keys.allSatisfy {
            let name = $0.lowercased()
            return publicHeaders.contains(name) || (allowRange && resumeHeaders.contains(name))
        }
    }

    private static func isHTTPSWithoutUserInfo(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else {
            return false
        }
        return true
    }

    static func isOriginalRequest(_ request: URLRequest, account: DownloadAccount, sourceID: String) -> Bool {
        guard let url = request.url, sameOrigin(account.server, url),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil,
              request.httpMethod == nil || request.httpMethod == "GET",
              request.value(forHTTPHeaderField: "Range") == nil else { return false }
        let expected = account.server.appending(path: "Items/\(sourceID)/Download")
        return expected.path == url.path
    }
}
