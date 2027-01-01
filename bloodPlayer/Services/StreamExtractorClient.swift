import CryptoKit
import Foundation

// MARK: - DTOs

struct BackendHealthResponse: Decodable, Sendable {
    let ok: Bool
    let yt_dlp_version: String
}

struct BackendPlaylistItem: Decodable, Sendable {
    let url: String
    let title: String
    let artist: String?
    let duration_ms: Int?
    let thumbnail_url: String?
}

struct BackendPlaylistResponse: Decodable, Sendable {
    let title: String
    let items: [BackendPlaylistItem]
}

struct BackendResolveResponse: Decodable, Sendable {
    let id: String
    let title: String
    let artist: String?
    let duration_ms: Int?
    let thumbnail_url: String?
    let audio_url: String
    let ext: String
}

struct ResolvedAudioStream: Sendable {
    let meta: BackendResolveResponse
    let audioURL: URL
    let headers: [String: String]
    let contentLength: Int64?
    let useYouTubeChunkedRange: Bool
}

enum StreamExtractorError: LocalizedError {
    case invalidURL
    case unsupportedSource
    case extractionFailed(String)
    case serverError(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Некорректная ссылка"
        case .unsupportedSource:
            return "Не удалось извлечь аудио из этой ссылки"
        case .extractionFailed(let reason):
            return reason
        case .serverError(let code, let detail):
            return "Ошибка сервера (\(code)): \(detail)"
        }
    }
}

/// Native iOS URL parser & downloader (YouTube videos/playlists/mixes, SoundCloud, direct audio, og:audio)
/// with optional fallback to the self-hosted FastAPI + yt-dlp backend when `baseURL` is configured.
actor StreamExtractorClient {
    static let shared = StreamExtractorClient()

    private let session: URLSession
    private let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
    private let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36"

    private var ytCache: [String: (stream: ResolvedAudioStream, cachedAt: Date)] = [:]
    private let ytCacheTTL: TimeInterval = 2 * 60 * 60
    private var cachedSoundCloudClientID: String?

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "caf", "ogg"
    ]

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: config)
    }

    func authHeaders() -> [String: String] {
        guard let token = KeychainStore.load(.backendAPIToken), !token.isEmpty else {
            return [:]
        }
        return ["Authorization": "Bearer \(token)"]
    }

    private func configuredBackendURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              url.scheme == "http" || url.scheme == "https" else {
            return nil
        }
        return url
    }

    // MARK: - Optional Backend Health

    func checkHealth(baseURL: String) async throws -> BackendHealthResponse {
        guard let base = configuredBackendURL(baseURL) else {
            throw StreamExtractorError.invalidURL
        }
        var req = URLRequest(url: base.appendingPathComponent("health"))
        req.timeoutInterval = 8
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw StreamExtractorError.serverError(http.statusCode, "health check failed")
        }
        return try JSONDecoder().decode(BackendHealthResponse.self, from: data)
    }

    // MARK: - Public API (Native by default, Backend when configured)

    static func normalizeInputURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let extracted = firstRegexCapture(pattern: #"(https?://\S+)"#, in: trimmed) {
            return extracted.trimmingCharacters(in: CharacterSet(charactersIn: ".,;)>]\"'"))
        }
        let lower = trimmed.lowercased()
        let bareDomains = ["youtu.be/", "youtube.com/", "www.youtube.com/", "music.youtube.com/", "m.youtube.com/", "soundcloud.com/", "www.soundcloud.com/", "m.soundcloud.com/", "on.soundcloud.com/", "music.yandex."]
        if bareDomains.contains(where: { lower.hasPrefix($0) }) {
            return "https://" + trimmed
        }
        return trimmed
    }

    func fetchPlaylist(baseURL: String, targetURL: String) async throws -> BackendPlaylistResponse {
        let clean = Self.normalizeInputURL(targetURL)
        guard let url = URL(string: clean), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw StreamExtractorError.invalidURL
        }

        if let backend = configuredBackendURL(baseURL) {
            return try await fetchPlaylistFromBackend(base: backend, targetURL: clean)
        }

        // 1. YouTube (single video, playlist, or Mix RD...)
        if let yt = Self.parseYouTubeURL(url) {
            if let playlistId = yt.playlistId {
                if yt.videoId != nil {
                    if let resp = try? await fetchYouTubePlaylist(playlistId: playlistId, videoId: yt.videoId),
                       !resp.items.isEmpty {
                        return resp
                    }
                } else {
                    let resp = try await fetchYouTubePlaylist(playlistId: playlistId, videoId: nil)
                    if !resp.items.isEmpty {
                        return resp
                    }
                }
            }
            if let videoId = yt.videoId {
                let resolved = try await resolveYouTubeVideo(videoId: videoId)
                return BackendPlaylistResponse(
                    title: resolved.meta.title,
                    items: [
                        BackendPlaylistItem(
                            url: "https://www.youtube.com/watch?v=\(videoId)",
                            title: resolved.meta.title,
                            artist: resolved.meta.artist,
                            duration_ms: resolved.meta.duration_ms,
                            thumbnail_url: resolved.meta.thumbnail_url
                        )
                    ]
                )
            }
            throw StreamExtractorError.extractionFailed("Не удалось определить видео или плейлист YouTube")
        }

        // 2. SoundCloud (track or playlist)
        if Self.isSoundCloudURL(url) {
            return try await fetchSoundCloudPlaylist(url: url)
        }

        // 3. Direct audio file link
        if let ext = Self.audioExtension(from: url) {
            let name = url.deletingPathExtension().lastPathComponent
                .removingPercentEncoding ?? "Аудио"
            _ = ext
            return BackendPlaylistResponse(
                title: name.isEmpty ? "Аудио" : name,
                items: [
                    BackendPlaylistItem(
                        url: clean,
                        title: name.isEmpty ? "Аудио" : name,
                        artist: url.host ?? "По ссылке",
                        duration_ms: nil,
                        thumbnail_url: nil
                    )
                ]
            )
        }

        // 4. HEAD check for direct audio content-type
        if await isDirectAudioContentType(url: url) {
            let rawName = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
            let title = rawName.isEmpty ? (url.host ?? "Аудио") : rawName
            return BackendPlaylistResponse(
                title: title,
                items: [
                    BackendPlaylistItem(
                        url: clean,
                        title: title,
                        artist: url.host ?? "По ссылке",
                        duration_ms: nil,
                        thumbnail_url: nil
                    )
                ]
            )
        }

        // 5. Generic web page (`og:audio` / `<audio>` / `<source>`)
        let page = try await extractAudioFromWebPage(url: url)
        return BackendPlaylistResponse(
            title: page.meta.title,
            items: [
                BackendPlaylistItem(
                    url: clean,
                    title: page.meta.title,
                    artist: page.meta.artist,
                    duration_ms: page.meta.duration_ms,
                    thumbnail_url: page.meta.thumbnail_url
                )
            ]
        )
    }

    func resolveStream(baseURL: String, targetURL: String, mode: String = "stream") async throws -> ResolvedAudioStream {
        let clean = Self.normalizeInputURL(targetURL)
        guard let url = URL(string: clean), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw StreamExtractorError.invalidURL
        }

        if let backend = configuredBackendURL(baseURL) {
            let (meta, audioURL) = try await resolveFromBackend(base: backend, targetURL: clean, mode: mode)
            return ResolvedAudioStream(
                meta: meta,
                audioURL: audioURL,
                headers: authHeaders(),
                contentLength: nil,
                useYouTubeChunkedRange: false
            )
        }

        // 1. YouTube
        if let yt = Self.parseYouTubeURL(url), let videoId = yt.videoId {
            return try await resolveYouTubeVideo(videoId: videoId)
        }

        // 2. SoundCloud
        if Self.isSoundCloudURL(url) {
            return try await resolveSoundCloudTrack(url: url)
        }

        // 3. Direct audio link
        if let ext = Self.audioExtension(from: url) {
            let title = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? "Аудио"
            let meta = BackendResolveResponse(
                id: Self.shortHash(clean),
                title: title.isEmpty ? "Аудио" : title,
                artist: url.host ?? "По ссылке",
                duration_ms: nil,
                thumbnail_url: nil,
                audio_url: clean,
                ext: ext
            )
            return ResolvedAudioStream(
                meta: meta,
                audioURL: url,
                headers: ["User-Agent": browserUA],
                contentLength: nil,
                useYouTubeChunkedRange: false
            )
        }

        // 4. Direct audio via Content-Type
        if let ctExt = await detectDirectAudioExtension(url: url) {
            let rawName = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
            let title = rawName.isEmpty ? (url.host ?? "Аудио") : rawName
            let meta = BackendResolveResponse(
                id: Self.shortHash(clean),
                title: title,
                artist: url.host ?? "По ссылке",
                duration_ms: nil,
                thumbnail_url: nil,
                audio_url: clean,
                ext: ctExt
            )
            return ResolvedAudioStream(
                meta: meta,
                audioURL: url,
                headers: ["User-Agent": browserUA],
                contentLength: nil,
                useYouTubeChunkedRange: false
            )
        }

        // 5. Generic web page extraction
        return try await extractAudioFromWebPage(url: url)
    }

    // Legacy compatibility wrapper
    func resolve(baseURL: String, targetURL: String, mode: String = "stream") async throws -> (BackendResolveResponse, URL) {
        let stream = try await resolveStream(baseURL: baseURL, targetURL: targetURL, mode: mode)
        return (stream.meta, stream.audioURL)
    }

    func invalidateYouTubeCache(for urlString: String) {
        guard let url = URL(string: urlString),
              let yt = Self.parseYouTubeURL(url),
              let videoId = yt.videoId else {
            return
        }
        ytCache.removeValue(forKey: videoId)
    }

    // MARK: - Downloading (Fast chunked range downloader for YouTube M4A)

    func downloadToTempFile(stream: ResolvedAudioStream) async throws -> URL {
        let ext = stream.meta.ext.isEmpty ? "m4a" : stream.meta.ext
        let tempDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("blood_dl_\(UUID().uuidString).\(ext)")

        if stream.useYouTubeChunkedRange, let clen = stream.contentLength, clen > 512 * 1024 {
            do {
                try await downloadChunked(
                    url: stream.audioURL,
                    headers: stream.headers,
                    contentLength: clen,
                    destination: tempDest
                )
                return tempDest
            } catch {
                try? FileManager.default.removeItem(at: tempDest)
                // Fall back to single GET request if chunked download fails
            }
        }

        var req = URLRequest(url: stream.audioURL)
        req.timeoutInterval = 45
        for (k, v) in stream.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (downloadedTemp, resp) = try await session.download(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: downloadedTemp)
            throw StreamExtractorError.serverError(http.statusCode, "Ошибка загрузки аудио")
        }
        if FileManager.default.fileExists(atPath: tempDest.path) {
            try FileManager.default.removeItem(at: tempDest)
        }
        try FileManager.default.moveItem(at: downloadedTemp, to: tempDest)
        return tempDest
    }

    private func downloadChunked(
        url: URL,
        headers: [String: String],
        contentLength: Int64,
        destination: URL
    ) async throws {
        let chunkSize: Int64 = 512 * 1024
        var ranges: [(index: Int, start: Int64, end: Int64)] = []
        var offset: Int64 = 0
        var idx = 0
        while offset < contentLength {
            let end = min(offset + chunkSize - 1, contentLength - 1)
            ranges.append((index: idx, start: offset, end: end))
            offset += chunkSize
            idx += 1
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        fm.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        let sessionRef = self.session
        let baseURLString = url.absoluteString
        let separator = baseURLString.contains("?") ? "&" : "?"
        let maxConcurrency = 4

        var pending: [Int: Data] = [:]
        var nextToWrite = 0
        var nextToLaunch = 0

        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            func launchNext() {
                guard nextToLaunch < ranges.count else { return }
                let item = ranges[nextToLaunch]
                nextToLaunch += 1
                let chunkURLString = "\(baseURLString)\(separator)range=\(item.start)-\(item.end)"
                group.addTask {
                    guard let chunkURL = URL(string: chunkURLString) else {
                        throw StreamExtractorError.invalidURL
                    }
                    var req = URLRequest(url: chunkURL)
                    req.timeoutInterval = 20
                    for (k, v) in headers {
                        req.setValue(v, forHTTPHeaderField: k)
                    }
                    let (data, resp) = try await sessionRef.data(for: req)
                    if let http = resp as? HTTPURLResponse, http.statusCode != 200 && http.statusCode != 206 {
                        throw StreamExtractorError.serverError(http.statusCode, "Ошибка загрузки фрагмента")
                    }
                    let expected = Int(item.end - item.start + 1)
                    guard data.count == expected else {
                        throw StreamExtractorError.extractionFailed("Неполный фрагмент аудио")
                    }
                    return (item.index, data)
                }
            }

            for _ in 0..<min(maxConcurrency, ranges.count) {
                launchNext()
            }

            while let (chunkIndex, data) = try await group.next() {
                pending[chunkIndex] = data
                while let ready = pending.removeValue(forKey: nextToWrite) {
                    try handle.write(contentsOf: ready)
                    nextToWrite += 1
                }
                launchNext()
            }
        }
    }

    /// Downloads resolved audio into the app's persistent Documents/Downloads folder.
    func downloadToLibrary(stream: ResolvedAudioStream) async throws -> URL {
        let tempURL = try await downloadToTempFile(stream: stream)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let safeExt = stream.meta.ext.isEmpty ? "m4a" : stream.meta.ext
        let safeID = Self.sanitizeFilename(stream.meta.id)
        let dest = dir.appendingPathComponent("\(safeID).\(safeExt)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tempURL, to: dest)
        return dest
    }

    // MARK: - Optional Self-Hosted Backend

    private func fetchPlaylistFromBackend(base: URL, targetURL: String) async throws -> BackendPlaylistResponse {
        var req = URLRequest(url: base.appendingPathComponent("api/playlist"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in authHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["url": targetURL])

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw StreamExtractorError.serverError(http.statusCode, msg)
        }
        return try JSONDecoder().decode(BackendPlaylistResponse.self, from: data)
    }

    private func resolveFromBackend(base: URL, targetURL: String, mode: String) async throws -> (BackendResolveResponse, URL) {
        var req = URLRequest(url: base.appendingPathComponent("api/resolve"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in authHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["url": targetURL, "mode": mode])

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw StreamExtractorError.serverError(http.statusCode, msg)
        }
        let resolved = try JSONDecoder().decode(BackendResolveResponse.self, from: data)
        let absoluteAudioURL: URL
        if let full = URL(string: resolved.audio_url), full.scheme != nil {
            absoluteAudioURL = full
        } else {
            let cleanPath = resolved.audio_url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            absoluteAudioURL = base.appendingPathComponent(cleanPath)
        }
        return (resolved, absoluteAudioURL)
    }

    // MARK: - Native YouTube InnerTube Parser

    private struct InnerTubeProfile: Sendable {
        let clientName: String
        let clientVersion: String
        let clientNameHeader: String
        let userAgent: String
        let extraClientFields: [String: String]
        let androidSdkVersion: Int?
    }

    private static let playerProfiles: [InnerTubeProfile] = [
        InnerTubeProfile(
            clientName: "IOS",
            clientVersion: "20.10.4",
            clientNameHeader: "5",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            extraClientFields: [
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.3.2.22D82"
            ],
            androidSdkVersion: nil
        ),
        InnerTubeProfile(
            clientName: "ANDROID_VR",
            clientVersion: "1.65.10",
            clientNameHeader: "28",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            extraClientFields: [
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
                "osName": "Android",
                "osVersion": "12L"
            ],
            androidSdkVersion: 32
        ),
        InnerTubeProfile(
            clientName: "IOS",
            clientVersion: "19.45.4",
            clientNameHeader: "5",
            userAgent: "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)",
            extraClientFields: [
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.1.0.22B83"
            ],
            androidSdkVersion: nil
        )
    ]

    private func resolveYouTubeVideo(videoId: String) async throws -> ResolvedAudioStream {
        if let entry = ytCache[videoId], Date().timeIntervalSince(entry.cachedAt) < ytCacheTTL {
            return entry.stream
        }

        let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!
        var lastReason = "Видео недоступно"

        for profile in Self.playerProfiles {
            var clientDict: [String: Any] = [
                "clientName": profile.clientName,
                "clientVersion": profile.clientVersion,
                "hl": "ru",
                "gl": "RU"
            ]
            for (k, v) in profile.extraClientFields {
                clientDict[k] = v
            }
            if let sdk = profile.androidSdkVersion {
                clientDict["androidSdkVersion"] = sdk
            }

            let body: [String: Any] = [
                "context": ["client": clientDict],
                "videoId": videoId,
                "contentCheckOk": true,
                "racyCheckOk": true
            ]

            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(profile.clientNameHeader, forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(profile.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)

            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let playability = json["playabilityStatus"] as? [String: Any],
               let status = playability["status"] as? String,
               status != "OK" {
                if let reason = playability["reason"] as? String, !reason.isEmpty {
                    lastReason = reason
                }
                continue
            }

            guard let streaming = json["streamingData"] as? [String: Any] else {
                continue
            }

            let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] ?? []
            let muxed = streaming["formats"] as? [[String: Any]] ?? []

            let m4aCandidates = adaptive.filter { fmt in
                let mime = (fmt["mimeType"] as? String)?.lowercased() ?? ""
                return mime.contains("audio/mp4") && (fmt["url"] as? String)?.isEmpty == false
            }

            let chosenFormat: [String: Any]?
            if let bestAudio = m4aCandidates.max(by: { Self.intValue($0["bitrate"]) < Self.intValue($1["bitrate"]) }) {
                chosenFormat = bestAudio
            } else {
                let mp4Muxed = muxed.filter { fmt in
                    let mime = (fmt["mimeType"] as? String)?.lowercased() ?? ""
                    return mime.contains("video/mp4") && (fmt["url"] as? String)?.isEmpty == false
                }
                chosenFormat = mp4Muxed.max(by: { Self.intValue($0["bitrate"]) < Self.intValue($1["bitrate"]) })
            }

            guard let format = chosenFormat,
                  let urlStr = format["url"] as? String,
                  let audioURL = URL(string: urlStr) else {
                continue
            }

            // Probe a 1 KB range to make sure this profile's signed URL isn't rejected with 403
            let sep = urlStr.contains("?") ? "&" : "?"
            if let probeURL = URL(string: "\(urlStr)\(sep)range=0-1023") {
                var probeReq = URLRequest(url: probeURL)
                probeReq.timeoutInterval = 8
                probeReq.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
                if let (_, probeResp) = try? await session.data(for: probeReq),
                   let pHttp = probeResp as? HTTPURLResponse,
                   pHttp.statusCode == 403 || pHttp.statusCode == 404 || pHttp.statusCode == 410 {
                    lastReason = "Поток отклонил доступ (HTTP \(pHttp.statusCode))"
                    continue
                }
            }

            let vd = json["videoDetails"] as? [String: Any] ?? [:]
            let title = (vd["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "YouTube"
            let author = (vd["author"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let lengthSeconds = Self.int64Value(vd["lengthSeconds"]) ?? 0
            let durationMs = lengthSeconds > 0 ? Int(lengthSeconds * 1000) : nil

            let thumbs = (vd["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
            let thumbURL = thumbs.last?["url"] as? String ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
            let contentLength = Self.int64Value(format["contentLength"])

            let meta = BackendResolveResponse(
                id: "yt_\(videoId)",
                title: title.isEmpty ? "YouTube" : title,
                artist: author?.isEmpty == false ? author : "YouTube",
                duration_ms: durationMs,
                thumbnail_url: thumbURL,
                audio_url: urlStr,
                ext: "m4a"
            )
            let stream = ResolvedAudioStream(
                meta: meta,
                audioURL: audioURL,
                headers: ["User-Agent": profile.userAgent],
                contentLength: contentLength,
                useYouTubeChunkedRange: (contentLength ?? 0) > 512 * 1024
            )
            ytCache[videoId] = (stream: stream, cachedAt: Date())
            return stream
        }

        throw StreamExtractorError.extractionFailed("YouTube: \(lastReason)")
    }

    private func fetchYouTubePlaylist(playlistId: String, videoId: String?) async throws -> BackendPlaylistResponse {
        let isMix = playlistId.hasPrefix("RD")
        let endpointString = isMix
            ? "https://www.youtube.com/youtubei/v1/next?prettyPrint=false"
            : "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"
        let endpoint = URL(string: endpointString)!

        var body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": "2.20250301.00.00",
                    "hl": "ru",
                    "gl": "RU"
                ]
            ]
        ]

        if isMix {
            body["playlistId"] = playlistId
            if let videoId, !videoId.isEmpty {
                body["videoId"] = videoId
            }
        } else {
            body["browseId"] = playlistId.hasPrefix("VL") ? playlistId : "VL\(playlistId)"
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("1", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("2.20250301.00.00", forHTTPHeaderField: "X-YouTube-Client-Version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw StreamExtractorError.serverError(http.statusCode, "Ошибка загрузки плейлиста YouTube")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StreamExtractorError.extractionFailed("Не удалось разобрать плейлист YouTube")
        }

        var playlistTitle: String? = ((json["metadata"] as? [String: Any])?["playlistMetadataRenderer"] as? [String: Any])?["title"] as? String
        var items: [BackendPlaylistItem] = []
        var seenIDs = Set<String>()

        func appendItem(vid: String, title: String, artist: String?, durationMs: Int?, thumb: String?) {
            let cleanId = vid.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty, items.count < 100, seenIDs.insert(cleanId).inserted else { return }
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(
                BackendPlaylistItem(
                    url: "https://www.youtube.com/watch?v=\(cleanId)",
                    title: cleanTitle.isEmpty ? "YouTube" : cleanTitle,
                    artist: artist?.isEmpty == false ? artist : "YouTube",
                    duration_ms: durationMs,
                    thumbnail_url: thumb ?? "https://i.ytimg.com/vi/\(cleanId)/hqdefault.jpg"
                )
            )
        }

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if playlistTitle == nil, let header = dict["playlistHeaderRenderer"] as? [String: Any] {
                    playlistTitle = Self.ytText(header["title"])
                }

                // Modern YouTube playlist item (`lockupViewModel`)
                if let lvm = dict["lockupViewModel"] as? [String: Any],
                   let vid = lvm["contentId"] as? String,
                   vid.count == 11 {
                    let metaVM = (lvm["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]
                    let title = (metaVM?["title"] as? [String: Any])?["content"] as? String ?? ""
                    var artist = Self.extractLockupArtist(from: metaVM)
                    if artist == nil {
                        artist = Self.extractAvatarChannelName(from: metaVM)
                    }
                    let thumbVM = (lvm["contentImage"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any]
                    let sources = (thumbVM?["image"] as? [String: Any])?["sources"] as? [[String: Any]] ?? []
                    let thumb = sources.last?["url"] as? String
                    let durMs = Self.extractOverlayDurationMs(from: thumbVM?["overlays"])
                    appendItem(vid: vid, title: title, artist: artist, durationMs: durMs, thumb: thumb)
                }

                // Classic playlist item (`playlistVideoRenderer`)
                if let pvr = dict["playlistVideoRenderer"] as? [String: Any],
                   let vid = pvr["videoId"] as? String {
                    let title = Self.ytText(pvr["title"]) ?? ""
                    let artist = Self.ytText(pvr["shortBylineText"])
                    let secs = Self.int64Value(pvr["lengthSeconds"])
                    let durMs = (secs ?? 0) > 0 ? Int((secs ?? 0) * 1000) : Self.parseClockDurationMs(Self.ytText(pvr["lengthText"]))
                    let thumbs = (pvr["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
                    let thumb = thumbs.last?["url"] as? String
                    appendItem(vid: vid, title: title, artist: artist, durationMs: durMs, thumb: thumb)
                }

                // Mix / Radio panel item (`playlistPanelVideoRenderer`)
                if let panel = dict["playlistPanelVideoRenderer"] as? [String: Any],
                   let vid = panel["videoId"] as? String {
                    let title = Self.ytText(panel["title"]) ?? ""
                    let artist = Self.ytText(panel["shortBylineText"])
                    let durMs = Self.parseClockDurationMs(Self.ytText(panel["lengthText"]))
                    let thumbs = (panel["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
                    let thumb = thumbs.last?["url"] as? String
                    appendItem(vid: vid, title: title, artist: artist, durationMs: durMs, thumb: thumb)
                }

                for val in dict.values {
                    walk(val)
                }
            } else if let arr = node as? [Any] {
                for el in arr {
                    walk(el)
                }
            }
        }

        walk(json)
        let finalTitle = playlistTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return BackendPlaylistResponse(
            title: (finalTitle?.isEmpty == false ? finalTitle! : (isMix ? "Микс YouTube" : "Плейлист YouTube")),
            items: items
        )
    }

    // MARK: - Native SoundCloud Parser

    private func fetchSoundCloudPlaylist(url: URL) async throws -> BackendPlaylistResponse {
        let html = try await fetchText(url: url, userAgent: desktopUA)
        guard let hydration = Self.extractSoundCloudHydration(from: html) else {
            throw StreamExtractorError.extractionFailed("SoundCloud: не удалось разобрать страницу")
        }

        if let playlist = hydration.first(where: { ($0["hydratable"] as? String) == "playlist" })?["data"] as? [String: Any] {
            let title = playlist["title"] as? String ?? "Плейлист SoundCloud"
            let rawTracks = playlist["tracks"] as? [[String: Any]] ?? []
            var items: [BackendPlaylistItem] = []
            for track in rawTracks {
                guard let permalink = track["permalink_url"] as? String, !permalink.isEmpty else { continue }
                let tTitle = track["title"] as? String ?? "Трек"
                let artist = (track["user"] as? [String: Any])?["username"] as? String ?? "SoundCloud"
                let dur = track["duration"] as? Int
                let art = (track["artwork_url"] as? String)?.replacingOccurrences(of: "-large.", with: "-t500x500.")
                items.append(
                    BackendPlaylistItem(
                        url: permalink,
                        title: tTitle,
                        artist: artist,
                        duration_ms: dur,
                        thumbnail_url: art
                    )
                )
            }
            if !items.isEmpty {
                return BackendPlaylistResponse(title: title, items: items)
            }
        }

        if let sound = hydration.first(where: { ($0["hydratable"] as? String) == "sound" })?["data"] as? [String: Any] {
            let title = sound["title"] as? String ?? "SoundCloud"
            let artist = (sound["user"] as? [String: Any])?["username"] as? String ?? "SoundCloud"
            let dur = sound["duration"] as? Int
            let art = (sound["artwork_url"] as? String)?.replacingOccurrences(of: "-large.", with: "-t500x500.")
            let permalink = sound["permalink_url"] as? String ?? url.absoluteString
            return BackendPlaylistResponse(
                title: title,
                items: [
                    BackendPlaylistItem(
                        url: permalink,
                        title: title,
                        artist: artist,
                        duration_ms: dur,
                        thumbnail_url: art
                    )
                ]
            )
        }

        throw StreamExtractorError.extractionFailed("SoundCloud: треки не найдены")
    }

    private func resolveSoundCloudTrack(url: URL) async throws -> ResolvedAudioStream {
        let html = try await fetchText(url: url, userAgent: desktopUA)
        guard let hydration = Self.extractSoundCloudHydration(from: html),
              let sound = hydration.first(where: { ($0["hydratable"] as? String) == "sound" })?["data"] as? [String: Any] else {
            throw StreamExtractorError.extractionFailed("SoundCloud: трек не найден")
        }

        let transcodings = (sound["media"] as? [String: Any])?["transcodings"] as? [[String: Any]] ?? []
        let progressiveMP3 = transcodings.first { t in
            let format = t["format"] as? [String: Any]
            let proto = (format?["protocol"] as? String)?.lowercased() ?? ""
            let mime = (format?["mime_type"] as? String)?.lowercased() ?? ""
            return proto == "progressive" && mime.contains("audio/mpeg")
        } ?? transcodings.first { t in
            let format = t["format"] as? [String: Any]
            return ((format?["protocol"] as? String)?.lowercased() ?? "") == "progressive"
        }

        guard let chosen = progressiveMP3,
              let transcodingURLString = chosen["url"] as? String else {
            throw StreamExtractorError.extractionFailed("SoundCloud: прямой MP3-поток недоступен")
        }

        let clientId = try await resolveSoundCloudClientID(fromHTML: html)
        var comps = URLComponents(string: transcodingURLString)
        var items = comps?.queryItems ?? []
        items.append(URLQueryItem(name: "client_id", value: clientId))
        if let auth = sound["track_authorization"] as? String, !auth.isEmpty {
            items.append(URLQueryItem(name: "track_authorization", value: auth))
        }
        comps?.queryItems = items
        guard let endpoint = comps?.url else {
            throw StreamExtractorError.invalidURL
        }

        var req = URLRequest(url: endpoint)
        req.timeoutInterval = 15
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            cachedSoundCloudClientID = nil
            throw StreamExtractorError.serverError(http.statusCode, "SoundCloud API")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamStr = json["url"] as? String,
              let streamURL = URL(string: streamStr) else {
            throw StreamExtractorError.extractionFailed("SoundCloud: ссылка на поток не получена")
        }

        let title = sound["title"] as? String ?? "SoundCloud"
        let artist = (sound["user"] as? [String: Any])?["username"] as? String ?? "SoundCloud"
        let dur = sound["duration"] as? Int
        let art = (sound["artwork_url"] as? String)?.replacingOccurrences(of: "-large.", with: "-t500x500.")
        let idStr: String
        if let n = sound["id"] as? NSNumber {
            idStr = "sc_\(n.stringValue)"
        } else {
            idStr = "sc_\(Self.shortHash(url.absoluteString))"
        }

        let meta = BackendResolveResponse(
            id: idStr,
            title: title,
            artist: artist,
            duration_ms: dur,
            thumbnail_url: art,
            audio_url: streamStr,
            ext: "mp3"
        )
        return ResolvedAudioStream(
            meta: meta,
            audioURL: streamURL,
            headers: ["User-Agent": browserUA],
            contentLength: nil,
            useYouTubeChunkedRange: false
        )
    }

    private func resolveSoundCloudClientID(fromHTML html: String) async throws -> String {
        if let cached = cachedSoundCloudClientID, !cached.isEmpty {
            return cached
        }
        let scripts = Self.regexMatches(pattern: #"https://a-v2\.sndcdn\.com/assets/[^"]+\.js"#, in: html)
        for scriptURLStr in scripts.reversed().prefix(12) {
            guard let scriptURL = URL(string: scriptURLStr),
                  let js = try? await fetchText(url: scriptURL, userAgent: desktopUA) else {
                continue
            }
            if let match = Self.firstRegexCapture(pattern: #"client_id\s*[:=]\s*["']([a-zA-Z0-9]{20,40})["']"#, in: js) {
                cachedSoundCloudClientID = match
                return match
            }
        }
        throw StreamExtractorError.extractionFailed("SoundCloud: не удалось получить client_id")
    }

    // MARK: - Direct Audio & Generic Web Page Extraction

    private func isDirectAudioContentType(url: URL) async -> Bool {
        await detectDirectAudioExtension(url: url) != nil
    }

    private func detectDirectAudioExtension(url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 8
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        guard let (_, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let ct = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
              ct.contains("audio/") else {
            return nil
        }
        if ct.contains("mpeg") || ct.contains("mp3") { return "mp3" }
        if ct.contains("mp4") || ct.contains("m4a") || ct.contains("aac") { return "m4a" }
        if ct.contains("wav") { return "wav" }
        if ct.contains("flac") { return "flac" }
        if ct.contains("ogg") { return "ogg" }
        return "m4a"
    }

    private func extractAudioFromWebPage(url: URL) async throws -> ResolvedAudioStream {
        let html = try await fetchText(url: url, userAgent: browserUA)

        let audioCandidates: [String?] = [
            Self.firstRegexCapture(pattern: #"<meta[^>]+property=["']og:audio(?::secure_url|:url)?["'][^>]+content=["']([^"']+)["']"#, in: html),
            Self.firstRegexCapture(pattern: #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:audio(?::secure_url|:url)?["']"#, in: html),
            Self.firstRegexCapture(pattern: #"<audio[^>]+src=["']([^"']+)["']"#, in: html),
            Self.firstRegexCapture(pattern: #"<source[^>]+src=["']([^"']+)["'][^>]+type=["']audio/[^"']+["']"#, in: html),
            Self.firstRegexCapture(pattern: #"<source[^>]+type=["']audio/[^"']+["'][^>]+src=["']([^"']+)["']"#, in: html)
        ]

        guard let rawAudioRaw = audioCandidates.compactMap({ $0 }).first else {
            throw StreamExtractorError.unsupportedSource
        }
        let rawAudio = Self.decodeHTMLEntities(rawAudioRaw)
        guard let audioURL = URL(string: rawAudio, relativeTo: url)?.absoluteURL else {
            throw StreamExtractorError.unsupportedSource
        }

        let rawTitle = Self.firstRegexCapture(pattern: #"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#, in: html)
            ?? Self.firstRegexCapture(pattern: #"<title[^>]*>([^<]+)</title>"#, in: html)
            ?? url.host
            ?? "Аудио"
        let title = Self.decodeHTMLEntities(rawTitle)
        let rawThumb = Self.firstRegexCapture(pattern: #"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#, in: html)
        let thumb = rawThumb.map { Self.decodeHTMLEntities($0) }
        let ext = Self.audioExtension(from: audioURL) ?? "mp3"

        let meta = BackendResolveResponse(
            id: "web_\(Self.shortHash(audioURL.absoluteString))",
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            artist: url.host ?? "По ссылке",
            duration_ms: nil,
            thumbnail_url: thumb,
            audio_url: audioURL.absoluteString,
            ext: ext
        )
        return ResolvedAudioStream(
            meta: meta,
            audioURL: audioURL,
            headers: ["User-Agent": browserUA],
            contentLength: nil,
            useYouTubeChunkedRange: false
        )
    }

    private func fetchText(url: URL, userAgent: String) async throws -> String {
        var req = URLRequest(url: url)
        req.timeoutInterval = 18
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("ru,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw StreamExtractorError.serverError(http.statusCode, "Не удалось загрузить страницу")
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Pure Static URL & JSON Helpers

    private static func parseYouTubeURL(_ url: URL) -> (videoId: String?, playlistId: String?)? {
        guard let host = url.host?.lowercased() else { return nil }
        let isYT = host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
        guard isYT else { return nil }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = comps?.queryItems ?? []
        let playlistId = queryItems.first(where: { $0.name == "list" })?.value

        var videoId = queryItems.first(where: { $0.name == "v" })?.value
        if videoId == nil {
            let parts = url.pathComponents.filter { $0 != "/" }
            if host == "youtu.be", let first = parts.first, !first.isEmpty {
                videoId = first
            } else if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) {
                videoId = parts[1]
            }
        }
        return (videoId: videoId, playlistId: playlistId)
    }

    private static func isSoundCloudURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "soundcloud.com" || host.hasSuffix(".soundcloud.com")
    }

    private static func audioExtension(from url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        return audioExtensions.contains(ext) ? ext : nil
    }

    private static func extractSoundCloudHydration(from html: String) -> [[String: Any]]? {
        guard let marker = html.range(of: "window.__sc_hydration = ") else { return nil }
        let after = html[marker.upperBound...]
        guard let end = after.range(of: "</script>") else { return nil }
        let jsonStr = String(after[..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ";"))
        guard let data = jsonStr.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return arr
    }

    private static func ytText(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String { return simple }
        if let content = dict["content"] as? String { return content }
        if let runs = dict["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func extractLockupArtist(from metaVM: [String: Any]?) -> String? {
        guard let contentMeta = metaVM?["metadata"] as? [String: Any],
              let vm = contentMeta["contentMetadataViewModel"] as? [String: Any],
              let rows = vm["metadataRows"] as? [[String: Any]],
              let firstRow = rows.first,
              let parts = firstRow["metadataParts"] as? [[String: Any]],
              let firstPart = parts.first,
              let text = (firstPart["text"] as? [String: Any])?["content"] as? String,
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func extractAvatarChannelName(from metaVM: [String: Any]?) -> String? {
        guard let img = metaVM?["image"] as? [String: Any],
              let avatar = img["decoratedAvatarViewModel"] as? [String: Any],
              let label = avatar["a11yLabel"] as? String else {
            return nil
        }
        if let quoted = firstRegexCapture(pattern: #""([^"]+)""#, in: label) {
            return quoted
        }
        return nil
    }

    private static func extractOverlayDurationMs(from overlays: Any?) -> Int? {
        guard let list = overlays as? [[String: Any]] else { return nil }
        for ov in list {
            if let bottom = ov["thumbnailBottomOverlayViewModel"] as? [String: Any],
               let badges = bottom["badges"] as? [[String: Any]] {
                for badge in badges {
                    if let vm = badge["thumbnailBadgeViewModel"] as? [String: Any],
                       let text = vm["text"] as? String,
                       let ms = parseClockDurationMs(text) {
                        return ms
                    }
                }
            }
        }
        return nil
    }

    private static func parseClockDurationMs(_ text: String?) -> Int? {
        guard let text else { return nil }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":")
            .compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        var total = 0
        for part in parts {
            total = total * 60 + part
        }
        return total > 0 ? total * 1000 : nil
    }

    private static func intValue(_ raw: Any?) -> Int {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String, let i = Int(s) { return i }
        return 0
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let i = raw as? Int64 { return i }
        if let i = raw as? Int { return Int64(i) }
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String, let i = Int64(s) { return i }
        return nil
    }

    private static func shortHash(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) })
        return cleaned.isEmpty ? UUID().uuidString : cleaned
    }

    private static func firstRegexCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let capRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[capRange])
    }

    private static func regexMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return String(text[r])
        }
    }
}
