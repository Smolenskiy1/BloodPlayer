import CryptoKit
import Foundation

/// Fast LRCLIB client with YouTube title cleaning, streaming early-abort,
/// and persistent offline disk caching (`Application Support/bloodPlayer/lyrics_cache`).
actor LyricsClient {
    static let shared = LyricsClient()

    private let baseURL = "https://lrclib.net"
    private let userAgent = "bloodPlayer/1.0 (iOS)"
    private let session: URLSession
    private let cacheDir: URL

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 12
        config.httpAdditionalHeaders = ["User-Agent": "bloodPlayer/1.0 (iOS)"]
        self.session = URLSession(configuration: config)

        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        var dir = appSupport.appendingPathComponent("bloodPlayer/lyrics_cache", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var resValues = URLResourceValues()
        resValues.isExcludedFromBackup = true
        try? dir.setResourceValues(resValues)
        self.cacheDir = dir
    }

    // MARK: - Persistent Offline Cache

    private func cacheFileURL(artist: String, title: String) -> URL {
        let key = "\(artist.lowercased())|\(title.lowercased())"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hex).json")
    }

    private func loadCached(artist: String, title: String) -> LyricsResult? {
        let url = cacheFileURL(artist: artist, title: title)
        guard let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode(LyricsResult.self, from: data),
              !result.isEmpty else {
            return nil
        }
        return result
    }

    private func saveCached(_ result: LyricsResult, artist: String, title: String) {
        guard !result.isEmpty else { return }
        let url = cacheFileURL(artist: artist, title: title)
        if let data = try? JSONEncoder().encode(result) {
            try? data.write(to: url, options: [.atomic])
        }
    }

    // MARK: - Public API

    func fetchLyrics(rawTitle: String, rawArtist: String, offlineOnly: Bool = false) async -> LyricsResult? {
        let (cleanArtist, cleanTitle) = Self.cleanMetadata(rawTitle: rawTitle, rawArtist: rawArtist)
        let primaryArtist = Self.extractPrimaryArtist(cleanArtist)

        // 1. Instant offline disk cache hit
        if let cached = loadCached(artist: cleanArtist, title: cleanTitle)
            ?? loadCached(artist: primaryArtist, title: cleanTitle) {
            return cached
        }
        if offlineOnly {
            return nil
        }

        let queries = Self.buildCascadeURLs(
            baseURL: baseURL,
            artist: cleanArtist,
            primaryArtist: primaryArtist,
            title: cleanTitle
        )

        var fallbackPlain: String?
        for url in queries {
            guard !Task.isCancelled else { return nil }
            if let result = await streamFetchAndAbortEarly(url: url) {
                if result.hasSynced {
                    saveCached(result, artist: cleanArtist, title: cleanTitle)
                    if primaryArtist != cleanArtist {
                        saveCached(result, artist: primaryArtist, title: cleanTitle)
                    }
                    return result
                }
                if fallbackPlain == nil, let plain = result.plainText, !plain.isEmpty {
                    fallbackPlain = plain
                }
            }
        }

        if let fallbackPlain {
            let plainResult = LyricsResult(syncedLines: [], plainText: fallbackPlain)
            saveCached(plainResult, artist: cleanArtist, title: cleanTitle)
            if primaryArtist != cleanArtist {
                saveCached(plainResult, artist: primaryArtist, title: cleanTitle)
            }
            return plainResult
        }
        return nil
    }

    // MARK: - Title Cleanup & Cascade

    static func cleanMetadata(rawTitle: String, rawArtist: String) -> (artist: String, title: String) {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Cut everything after " | "
        if let pipeRange = title.range(of: " | ") {
            title = String(title[..<pipeRange.lowerBound])
        }

        // Remove (...) and [...] noise like (Mood Video), (Official Video), [Lyrics]
        let patterns = [
            #"\([^)]*\)"#,
            #"\[[^\]]*\]"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let nsRange = NSRange(title.startIndex..., in: title)
                title = regex.stringByReplacingMatches(in: title, range: nsRange, withTemplate: "")
            }
        }
        title = title.replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 2. Split "Artist — Title" / "Artist – Title" / "Artist - Title"
        for separator in [" — ", " – ", " - "] {
            if let range = title.range(of: separator) {
                let left = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    if artist.isEmpty || artist.lowercased().contains("youtube") || artist.lowercased() == "unknown" {
                        artist = left
                    }
                    title = right
                    break
                }
            }
        }

        return (artist, title)
    }

    static func extractPrimaryArtist(_ artist: String) -> String {
        var result = artist
        let delimiters = [",", ";", " feat.", " ft.", " Feat.", " Ft.", " x ", " X ", " × "]
        for delim in delimiters {
            if let range = result.range(of: delim) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildCascadeURLs(
        baseURL: String,
        artist: String,
        primaryArtist: String,
        title: String
    ) -> [URL] {
        var urls: [URL] = []

        func makeURL(_ path: String, items: [URLQueryItem]) -> URL? {
            var comps = URLComponents(string: baseURL + path)
            comps?.queryItems = items.filter { !($0.value ?? "").isEmpty }
            return comps?.url
        }

        if !artist.isEmpty && !title.isEmpty {
            if let u = makeURL("/api/get", items: [
                .init(name: "artist_name", value: artist),
                .init(name: "track_name", value: title)
            ]) { urls.append(u) }

            if let u = makeURL("/api/search", items: [
                .init(name: "artist_name", value: artist),
                .init(name: "track_name", value: title)
            ]) { urls.append(u) }
        }

        if !primaryArtist.isEmpty && primaryArtist != artist && !title.isEmpty {
            if let u = makeURL("/api/get", items: [
                .init(name: "artist_name", value: primaryArtist),
                .init(name: "track_name", value: title)
            ]) { urls.append(u) }
        }

        let q1 = [primaryArtist, title].filter { !$0.isEmpty }.joined(separator: " ")
        if !q1.isEmpty, let u = makeURL("/api/search", items: [.init(name: "q", value: q1)]) {
            urls.append(u)
        }

        if !title.isEmpty, let u = makeURL("/api/search", items: [.init(name: "q", value: title)]) {
            urls.append(u)
        }

        return urls
    }

    // MARK: - Streaming Early-Abort Fetcher

    private func streamFetchAndAbortEarly(url: URL) async -> LyricsResult? {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let start = Date()
        var rawData = Data()
        rawData.reserveCapacity(8192)
        var foundPlain: String?
        var plainFoundAt: Date?

        func currentUTF8String() -> String {
            String(decoding: rawData, as: UTF8.self)
        }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }

            for try await byte in bytes {
                if Task.isCancelled { return nil }
                rawData.append(byte)

                // Periodically inspect only after closing quotes / braces to stay super fast
                if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: ",") {
                    let textSoFar = currentUTF8String()
                    if let synced = Self.extractJSONStringField("syncedLyrics", from: textSoFar), !synced.isEmpty {
                        // Early abort! Cancel remaining stream immediately.
                        bytes.task.cancel()
                        let lines = Self.parseLRC(synced)
                        let plain = Self.extractJSONStringField("plainLyrics", from: textSoFar)
                        return LyricsResult(syncedLines: lines, plainText: plain)
                    }

                    if foundPlain == nil,
                       let plain = Self.extractJSONStringField("plainLyrics", from: textSoFar),
                       !plain.isEmpty {
                        foundPlain = plain
                        plainFoundAt = Date()
                    }
                }

                // If plainLyrics was found and no syncedLyrics arrived within ~1.2s, abort early
                if let plain = foundPlain,
                   let foundAt = plainFoundAt,
                   Date().timeIntervalSince(foundAt) >= 1.2 {
                    bytes.task.cancel()
                    return LyricsResult(syncedLines: [], plainText: plain)
                }

                // Hard guard against huge trailing word-sync payloads
                if rawData.count > 262_144 || Date().timeIntervalSince(start) > 5.0 {
                    bytes.task.cancel()
                    break
                }
            }
        } catch {
            // Canceled or network error — fall back to whatever we extracted so far
        }

        let finalBuffer = currentUTF8String()
        if let synced = Self.extractJSONStringField("syncedLyrics", from: finalBuffer), !synced.isEmpty {
            return LyricsResult(syncedLines: Self.parseLRC(synced), plainText: foundPlain)
        }
        if let plain = foundPlain ?? Self.extractJSONStringField("plainLyrics", from: finalBuffer), !plain.isEmpty {
            return LyricsResult(syncedLines: [], plainText: plain)
        }
        return nil
    }

    // MARK: - Lightweight JSON String Extractor (handles escapes inside streaming prefix)

    static func extractJSONStringField(_ field: String, from json: String) -> String? {
        let needle = "\"\(field)\""
        var searchStart = json.startIndex

        while let keyRange = json.range(of: needle, range: searchStart..<json.endIndex) {
            var idx = keyRange.upperBound
            // Skip whitespace
            while idx < json.endIndex && (json[idx] == " " || json[idx] == "\t" || json[idx] == "\n" || json[idx] == "\r") {
                idx = json.index(after: idx)
            }
            guard idx < json.endIndex, json[idx] == ":" else {
                searchStart = keyRange.upperBound
                continue
            }
            idx = json.index(after: idx)
            while idx < json.endIndex && (json[idx] == " " || json[idx] == "\t" || json[idx] == "\n" || json[idx] == "\r") {
                idx = json.index(after: idx)
            }
            guard idx < json.endIndex else { return nil }

            // Skip null values and continue searching next object in array
            if json[idx] == "n" {
                searchStart = idx
                continue
            }

            guard json[idx] == "\"" else {
                searchStart = idx
                continue
            }

            // Scan until unescaped closing quote
            let valueStart = json.index(after: idx)
            var cursor = valueStart
            var escaped = false
            while cursor < json.endIndex {
                let ch = json[cursor]
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    let rawFragment = "\"\(json[valueStart..<cursor])\""
                    if let data = rawFragment.data(using: .utf8),
                       let decoded = try? JSONDecoder().decode(String.self, from: data) {
                        return decoded
                    }
                    return String(json[valueStart..<cursor])
                }
                cursor = json.index(after: cursor)
            }
            // String still incomplete in stream
            return nil
        }

        return nil
    }

    // MARK: - LRC Parser

    static func parseLRC(_ lrc: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        let pattern = #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\](.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for (idx, rawLine) in lrc.components(separatedBy: .newlines).enumerated() {
            let nsRange = NSRange(rawLine.startIndex..., in: rawLine)
            guard let match = regex.firstMatch(in: rawLine, range: nsRange),
                  let minRange = Range(match.range(at: 1), in: rawLine),
                  let secRange = Range(match.range(at: 2), in: rawLine),
                  let textRange = Range(match.range(at: 4), in: rawLine) else {
                continue
            }
            let minutes = Int(rawLine[minRange]) ?? 0
            let seconds = Int(rawLine[secRange]) ?? 0
            var millis = 0
            if match.range(at: 3).location != NSNotFound,
               let msRange = Range(match.range(at: 3), in: rawLine) {
                let msStr = String(rawLine[msRange])
                switch msStr.count {
                case 1: millis = (Int(msStr) ?? 0) * 100
                case 2: millis = (Int(msStr) ?? 0) * 10
                default: millis = Int(msStr.prefix(3)) ?? 0
                }
            }
            let text = String(rawLine[textRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let timeMs = minutes * 60_000 + seconds * 1000 + millis
                lines.append(LyricLine(id: idx, timeMs: timeMs, text: text))
            }
        }
        return lines.sorted { $0.timeMs < $1.timeMs }
    }
}
