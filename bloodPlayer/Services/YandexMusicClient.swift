import CryptoKit
import Foundation

/// Errors returned by YandexMusicClient.
enum YandexMusicError: LocalizedError {
    case missingToken
    case invalidURL
    case httpStatus(Int)
    case decodingFailed
    case noDownloadInfo

    var errorDescription: String? {
        switch self {
        case .missingToken: return "Токен Яндекс Музыки не найден"
        case .invalidURL: return "Некорректный адрес API"
        case .httpStatus(let code): return "Ошибка Яндекс Музыки (HTTP \(code))"
        case .decodingFailed: return "Не удалось разобрать ответ API"
        case .noDownloadInfo: return "Трек недоступен для воспроизведения"
        }
    }
}

/// Resolved audio stream info returned by `/get-file-info` (Lossless FLAC / AAC / MP3)
/// or legacy `/tracks/<id>/download-info` (320 kbps MP3 fallback).
struct YMResolvedStream: Sendable {
    let urls: [URL]
    let fileExtension: String
    let codec: String
    let isLossless: Bool
    let bitrate: Int
}

/// Async actor client for Yandex Music API (`https://api.music.yandex.net`).
/// Uses OAuth token loaded exclusively from iOS Keychain; never logs tokens.
actor YandexMusicClient {
    static let shared = YandexMusicClient()

    private let baseURL = "https://api.music.yandex.net"
    private let signSalt = "XGRlBW9FXlekgbPrRHuSiA"
    private let fileInfoSecret = "kzqU4XhfCaY6B6JTHODeq5"
    private let session: URLSession
    /// In-memory session copy so unsigned Simulator builds (where Keychain may return errSecMissingEntitlement) still work.
    private var sessionToken: String?
    private var dataSaverEnabled: Bool = false
    nonisolated(unsafe) private static var coverSizeToken: String = "400x400"
    /// Cache mapping original ymId -> best explicit alternative ymId (or self if none found).
    private var explicitAlternativeCache: [String: String] = [:]
    /// Cache of resolved stream URLs (10-minute TTL) for fast playback & prefetching.
    private var streamInfoCache: [String: (info: YMResolvedStream, cachedAt: Date)] = [:]
    private let streamCacheTTL: TimeInterval = 10 * 60

    init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: config)
    }

    func setSessionToken(_ value: String?) {
        sessionToken = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func setDataSaver(_ enabled: Bool) {
        dataSaverEnabled = enabled
        Self.coverSizeToken = enabled ? "200x200" : "400x400"
    }

    func hasSavedToken() -> Bool {
        if let t = KeychainStore.load(.yandexMusicToken), !t.isEmpty {
            return true
        }
        if let t = sessionToken, !t.isEmpty {
            return true
        }
        return false
    }

    func invalidateStreamCache(for ymId: String) {
        streamInfoCache.removeValue(forKey: ymId)
    }

    private func token() throws -> String {
        if let t = KeychainStore.load(.yandexMusicToken), !t.isEmpty {
            return t
        }
        if let t = sessionToken, !t.isEmpty {
            return t
        }
        throw YandexMusicError.missingToken
    }

    private func makeRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        formBody: [String: String]? = nil,
        overrideToken: String? = nil,
        clientHeader: String = "YandexMusicAndroid/24023621"
    ) throws -> URLRequest {
        var comps = URLComponents(string: baseURL + path)
        if !queryItems.isEmpty {
            comps?.queryItems = queryItems
        }
        guard let url = comps?.url else {
            throw YandexMusicError.invalidURL
        }
        let resolvedToken: String
        if let overrideToken, !overrideToken.isEmpty {
            resolvedToken = overrideToken
        } else {
            resolvedToken = try token()
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("OAuth \(resolvedToken)", forHTTPHeaderField: "Authorization")
        request.setValue(clientHeader, forHTTPHeaderField: "X-Yandex-Music-Client")
        request.setValue("ru", forHTTPHeaderField: "Accept-Language")

        if let formBody {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let bodyString = formBody.map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
                return "\(k)=\(v)"
            }.joined(separator: "&")
            request.httpBody = bodyString.data(using: .utf8)
        }
        return request
    }

    private func fetchJSON(request: URLRequest, retries: Int = 2) async throws -> [String: Any] {
        let backoffMs: [UInt64] = [300, 800]
        var attempt = 0

        while true {
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    let retryable = [429, 500, 502, 503, 504].contains(http.statusCode)
                    if retryable && attempt < retries {
                        let delay = backoffMs[min(attempt, backoffMs.count - 1)]
                        attempt += 1
                        try await Task.sleep(for: .milliseconds(delay))
                        continue
                    }
                    throw YandexMusicError.httpStatus(http.statusCode)
                }
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw YandexMusicError.decodingFailed
                }
                return obj
            } catch let urlErr as URLError where attempt < retries && (urlErr.code == .timedOut || urlErr.code == .networkConnectionLost) {
                let delay = backoffMs[min(attempt, backoffMs.count - 1)]
                attempt += 1
                try await Task.sleep(for: .milliseconds(delay))
                continue
            }
        }
    }

    // MARK: - Account

    func fetchAccountStatus(overrideToken: String? = nil) async throws -> YMUser {
        let req = try makeRequest(path: "/account/status", overrideToken: overrideToken)
        let json = try await fetchJSON(request: req)
        if let overrideToken, !overrideToken.isEmpty {
            self.sessionToken = overrideToken
        }
        guard let result = json["result"] as? [String: Any],
              let account = result["account"] as? [String: Any] else {
            throw YandexMusicError.decodingFailed
        }

        let uid: String
        if let n = account["uid"] as? NSNumber {
            uid = n.stringValue
        } else if let s = account["uid"] as? String {
            uid = s
        } else {
            throw YandexMusicError.decodingFailed
        }

        let login = account["login"] as? String ?? ""
        let displayName = account["displayName"] as? String
            ?? account["fullName"] as? String
            ?? login
        return YMUser(uid: uid, login: login, displayName: displayName)
    }

    // MARK: - Track Likes

    func fetchLikedTrackIDs(uid: String) async throws -> [String] {
        let req = try makeRequest(path: "/users/\(uid)/likes/tracks")
        let json = try await fetchJSON(request: req)
        guard let result = json["result"] as? [String: Any],
              let library = result["library"] as? [String: Any],
              let tracks = library["tracks"] as? [[String: Any]] else {
            return []
        }

        return tracks.compactMap { entry in
            if let id = entry["id"] as? String { return id }
            if let id = entry["id"] as? NSNumber { return id.stringValue }
            return nil
        }
    }

    func fetchTracksBatch(ids: [String]) async throws -> [Song] {
        guard !ids.isEmpty else { return [] }
        var collected: [Song] = []
        let chunkSize = 100

        for start in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[start..<min(start + chunkSize, ids.count)])
            let req = try makeRequest(
                path: "/tracks",
                method: "POST",
                formBody: ["track-ids": chunk.joined(separator: ",")]
            )
            let json = try await fetchJSON(request: req)
            if let list = json["result"] as? [[String: Any]] {
                collected.append(contentsOf: list.compactMap { Self.parseTrack($0) })
            }
        }
        return collected
    }

    /// Progressively loads tracks in chunks (smaller first chunk for instant UI display).
    func fetchTracksBatchChunked(
        ids: [String],
        firstChunkSize: Int = 50,
        chunkSize: Int = 100,
        onChunk: @Sendable (_ isFirst: Bool, _ songs: [Song]) async -> Void
    ) async throws {
        guard !ids.isEmpty else { return }
        var start = 0
        var isFirst = true

        while start < ids.count {
            try Task.checkCancellation()
            let currentIsFirst = isFirst
            let size = currentIsFirst ? firstChunkSize : chunkSize
            isFirst = false
            let end = min(start + size, ids.count)
            let chunk = Array(ids[start..<end])
            start = end

            let req = try makeRequest(
                path: "/tracks",
                method: "POST",
                formBody: ["track-ids": chunk.joined(separator: ",")]
            )
            let json = try await fetchJSON(request: req)
            if let list = json["result"] as? [[String: Any]] {
                let songs = list.compactMap { Self.parseTrack($0) }
                if !songs.isEmpty {
                    await onChunk(currentIsFirst, songs)
                }
            }
        }
    }

    func likeTrack(uid: String, ymId: String) async throws {
        let req = try makeRequest(
            path: "/users/\(uid)/likes/tracks/add-multiple",
            method: "POST",
            formBody: ["track-ids": ymId]
        )
        _ = try await fetchJSON(request: req)
    }

    func unlikeTrack(uid: String, ymId: String) async throws {
        let req = try makeRequest(
            path: "/users/\(uid)/likes/tracks/remove",
            method: "POST",
            formBody: ["track-ids": ymId]
        )
        _ = try await fetchJSON(request: req)
    }

    // MARK: - Playlist Likes

    func fetchLikedPlaylists(uid: String) async throws -> [Playlist] {
        let req = try makeRequest(path: "/users/\(uid)/likes/playlists")
        let json = try await fetchJSON(request: req)
        guard let list = json["result"] as? [[String: Any]] else {
            return []
        }

        return list.enumerated().compactMap { idx, entry in
            let dict = (entry["playlist"] as? [String: Any]) ?? entry
            let kindValue = Self.stringID(dict["kind"])
            guard let kindValue else { return nil }

            let ownerDict = dict["owner"] as? [String: Any]
            let ownerUid = Self.stringID(ownerDict?["uid"]) ?? Self.stringID(dict["uid"]) ?? uid
            let title = dict["title"] as? String ?? "Плейлист"
            let trackCount = dict["trackCount"] as? Int ?? 0
            let coverUri = Self.extractCoverURI(from: dict["cover"] as? [String: Any])
                ?? (dict["ogImage"] as? String).flatMap { $0.isEmpty ? nil : "https://" + $0.replacingOccurrences(of: "%%", with: "400x400") }
            let uri = (ownerUid == uid)
                ? SpecialURI.ymPlaylist(kind: kindValue)
                : "\(SpecialURI.ymPlaylistPrefix)\(ownerUid):\(kindValue)"

            return Playlist(
                uri: uri,
                kind: .ymPlaylist,
                title: title,
                subtitle: Formatters.tracksCount(trackCount),
                descriptionText: dict["description"] as? String ?? "",
                coverRef: coverUri,
                songIDs: [],
                isPinned: false,
                customOrder: 200 + idx,
                ymKind: kindValue,
                ymOwnerUid: ownerUid
            )
        }
    }

    func likePlaylist(uid: String, ownerUid: String, kind: String) async throws {
        let req = try makeRequest(
            path: "/users/\(uid)/likes/playlists/add-multiple",
            method: "POST",
            formBody: ["playlist-ids": "\(ownerUid):\(kind)"]
        )
        _ = try await fetchJSON(request: req)
    }

    func unlikePlaylist(uid: String, ownerUid: String, kind: String) async throws {
        let req = try makeRequest(
            path: "/users/\(uid)/likes/playlists/remove",
            method: "POST",
            formBody: ["playlist-ids": "\(ownerUid):\(kind)"]
        )
        _ = try await fetchJSON(request: req)
    }

    // MARK: - Playlists & Chart

    func fetchUserPlaylists(uid: String) async throws -> [Playlist] {
        let req = try makeRequest(path: "/users/\(uid)/playlists/list")
        let json = try await fetchJSON(request: req)
        guard let list = json["result"] as? [[String: Any]] else {
            return []
        }

        return list.enumerated().compactMap { idx, dict in
            guard let kindValue = Self.stringID(dict["kind"]) else { return nil }
            let title = dict["title"] as? String ?? "Плейлист"
            let trackCount = dict["trackCount"] as? Int ?? 0
            let coverUri = Self.extractCoverURI(from: dict["cover"] as? [String: Any])
                ?? (dict["ogImage"] as? String).flatMap { $0.isEmpty ? nil : "https://" + $0.replacingOccurrences(of: "%%", with: "400x400") }
            let uri = SpecialURI.ymPlaylist(kind: kindValue)

            return Playlist(
                uri: uri,
                kind: .ymPlaylist,
                title: title,
                subtitle: Formatters.tracksCount(trackCount),
                descriptionText: dict["description"] as? String ?? "",
                coverRef: coverUri,
                songIDs: [],
                isPinned: false,
                customOrder: 100 + idx,
                ymKind: kindValue,
                ymOwnerUid: uid
            )
        }
    }

    func fetchPlaylistTracks(uid: String, kind: String) async throws -> [Song] {
        let req = try makeRequest(path: "/users/\(uid)/playlists/\(kind)")
        let json = try await fetchJSON(request: req)
        guard let result = json["result"] as? [String: Any],
              let tracks = result["tracks"] as? [[String: Any]] else {
            return []
        }

        var songs: [Song] = []
        songs.reserveCapacity(tracks.count)
        for item in tracks {
            if let trackObj = item["track"] as? [String: Any],
               let song = Self.parseTrack(trackObj) {
                songs.append(song)
            } else if let song = Self.parseTrack(item) {
                songs.append(song)
            }
        }
        return songs
    }

    func fetchChartTracks() async throws -> [Song] {
        var combined: [Song] = []
        var seen = Set<String>()

        // 1. Fresh chart (bypass local HTTP cache so it always reflects the latest updates)
        var req = try makeRequest(path: "/landing3/chart")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let json = try await fetchJSON(request: req)
        if let result = json["result"] as? [String: Any],
           let chart = result["chart"] as? [String: Any],
           let tracks = chart["tracks"] as? [[String: Any]] {
            for item in tracks {
                let song = (item["track"] as? [String: Any]).flatMap { Self.parseTrack($0) } ?? Self.parseTrack(item)
                if let song, seen.insert(song.id).inserted {
                    combined.append(song)
                }
            }
        }

        // 2. Also fetch fresh new-releases landing block when available
        if var nrReq = try? makeRequest(path: "/landing3", queryItems: [URLQueryItem(name: "blocks", value: "new-releases")]) {
            nrReq.cachePolicy = .reloadIgnoringLocalCacheData
            nrReq.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            if let nrJSON = try? await fetchJSON(request: nrReq, retries: 1),
               let result = nrJSON["result"] as? [String: Any],
               let blocks = result["blocks"] as? [[String: Any]] {
                for block in blocks {
                    guard let entities = block["entities"] as? [[String: Any]] else { continue }
                    for ent in entities {
                        if let data = ent["data"] as? [String: Any],
                           let trackObj = data["track"] as? [String: Any],
                           let song = Self.parseTrack(trackObj),
                           seen.insert(song.id).inserted {
                            combined.insert(song, at: min(combined.count, 10))
                        }
                    }
                }
            }
        }
        return Array(combined.prefix(50))
    }

    // MARK: - Search & Artist Brief-Info & Album Tracks

    func searchTracks(query rawQuery: String, limit: Int = 30) async throws -> [Song] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let req = try makeRequest(
            path: "/search",
            queryItems: [
                URLQueryItem(name: "type", value: "track"),
                URLQueryItem(name: "text", value: query),
                URLQueryItem(name: "page", value: "0")
            ]
        )
        let json = try await fetchJSON(request: req, retries: 1)
        guard let result = json["result"] as? [String: Any],
              let tracksBlock = result["tracks"] as? [String: Any],
              let results = tracksBlock["results"] as? [[String: Any]] else {
            return []
        }
        return Array(results.compactMap { Self.parseTrack($0) }.prefix(limit))
    }

    func searchArtistId(named name: String) async -> String? {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        do {
            let req = try makeRequest(
                path: "/search",
                queryItems: [
                    URLQueryItem(name: "type", value: "artist"),
                    URLQueryItem(name: "text", value: query),
                    URLQueryItem(name: "page", value: "0")
                ]
            )
            let json = try await fetchJSON(request: req)
            guard let result = json["result"] as? [String: Any],
                  let artistsBlock = result["artists"] as? [String: Any],
                  let results = artistsBlock["results"] as? [[String: Any]],
                  let first = results.first else {
                return nil
            }
            return Self.stringID(first["id"])
        } catch {
            return nil
        }
    }

    func fetchArtistCover(artistId: String?, name: String) async -> String? {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            do {
                let req = try makeRequest(
                    path: "/search",
                    queryItems: [
                        URLQueryItem(name: "type", value: "artist"),
                        URLQueryItem(name: "text", value: query),
                        URLQueryItem(name: "page", value: "0")
                    ]
                )
                let json = try await fetchJSON(request: req, retries: 1)
                if let result = json["result"] as? [String: Any],
                   let artistsBlock = result["artists"] as? [String: Any],
                   let results = artistsBlock["results"] as? [[String: Any]],
                   !results.isEmpty {
                    let matched: [String: Any]?
                    if let artistId, !artistId.isEmpty {
                        matched = results.first(where: { Self.stringID($0["id"]) == artistId })
                            ?? results.first(where: { ($0["name"] as? String)?.caseInsensitiveCompare(query) == .orderedSame })
                            ?? results.first
                    } else {
                        matched = results.first(where: { ($0["name"] as? String)?.caseInsensitiveCompare(query) == .orderedSame })
                            ?? results.first
                    }
                    if let entry = matched {
                        if let cover = Self.extractCoverURI(from: entry["cover"] as? [String: Any]) {
                            return cover
                        }
                        if let og = entry["ogImage"] as? String, !og.isEmpty {
                            return "https://" + og.replacingOccurrences(of: "%%", with: "400x400")
                        }
                    }
                }
            } catch {
                // Fall through to brief-info if artistId is known
            }
        }

        if let artistId, !artistId.isEmpty {
            if let brief = try? await fetchArtistBriefInfo(artistId: artistId), let cover = brief.coverRef {
                return cover
            }
        }
        return nil
    }

    func fetchArtistBriefInfo(artistId: String) async throws -> YMArtistBriefInfo {
        let req = try makeRequest(path: "/artists/\(artistId)/brief-info")
        let json = try await fetchJSON(request: req)
        guard let result = json["result"] as? [String: Any],
              let artistDict = result["artist"] as? [String: Any] else {
            throw YandexMusicError.decodingFailed
        }

        let name = artistDict["name"] as? String ?? "Автор"
        let coverRef = Self.extractCoverURI(from: artistDict["cover"] as? [String: Any])
            .map { $0.replacingOccurrences(of: "400x400", with: "600x600") }
            ?? (artistDict["ogImage"] as? String).flatMap { $0.isEmpty ? nil : "https://" + $0.replacingOccurrences(of: "%%", with: "1000x1000") }

        let descText: String
        if let descDict = artistDict["description"] as? [String: Any] {
            descText = descDict["text"] as? String ?? ""
        } else if let plain = artistDict["description"] as? String {
            descText = plain
        } else {
            descText = ""
        }

        let genres = artistDict["genres"] as? [String] ?? []
        let likesCount = artistDict["likesCount"] as? Int ?? 0
        let monthlyListeners = (result["stats"] as? [String: Any])?["lastMonthListeners"] as? Int

        let popularRaw = result["popularTracks"] as? [[String: Any]] ?? []
        let popularTracks = popularRaw.compactMap { Self.parseTrack($0) }

        let albumsRaw = result["albums"] as? [[String: Any]] ?? []
        let albums: [YMAlbumSummary] = albumsRaw.compactMap { dict in
            guard let id = Self.stringID(dict["id"]) else { return nil }
            let title = dict["title"] as? String ?? "Альбом"
            let artistsArr = dict["artists"] as? [[String: Any]] ?? []
            let artistNames = artistsArr.compactMap { $0["name"] as? String }
            let aName = artistNames.isEmpty ? name : artistNames.joined(separator: ", ")
            let year = dict["year"] as? Int
            let trackCount = dict["trackCount"] as? Int ?? 0
            let aCover = (dict["coverUri"] as? String).flatMap { $0.isEmpty ? nil : "https://" + $0.replacingOccurrences(of: "%%", with: "400x400") }
                ?? Self.extractCoverURI(from: dict["cover"] as? [String: Any])
                ?? (dict["ogImage"] as? String).flatMap { $0.isEmpty ? nil : "https://" + $0.replacingOccurrences(of: "%%", with: "400x400") }
            return YMAlbumSummary(
                id: id,
                title: title,
                artist: aName,
                year: year,
                trackCount: trackCount,
                coverRef: aCover
            )
        }

        let similarRaw = result["similarArtists"] as? [[String: Any]] ?? []
        let similar: [ArtistSummary] = similarRaw.compactMap { dict in
            guard let id = Self.stringID(dict["id"]),
                  let sName = dict["name"] as? String else { return nil }
            let sCover = Self.extractCoverURI(from: dict["cover"] as? [String: Any])
            return ArtistSummary(
                id: "ym_artist:\(id):\(sName)",
                name: sName,
                coverRef: sCover,
                songIDs: [],
                ymArtistId: id
            )
        }

        return YMArtistBriefInfo(
            artistId: artistId,
            name: name,
            coverRef: coverRef,
            description: descText,
            genres: genres,
            likesCount: likesCount,
            monthlyListeners: monthlyListeners,
            popularTracks: popularTracks,
            albums: albums,
            similarArtists: similar
        )
    }

    func fetchAlbumTracks(albumId: String) async throws -> (title: String, artist: String, year: Int?, coverRef: String?, tracks: [Song]) {
        let req = try makeRequest(path: "/albums/\(albumId)/with-tracks")
        let json = try await fetchJSON(request: req)
        guard let result = json["result"] as? [String: Any] else {
            throw YandexMusicError.decodingFailed
        }

        let title = result["title"] as? String ?? "Альбом"
        let artistsArr = result["artists"] as? [[String: Any]] ?? []
        let artistNames = artistsArr.compactMap { $0["name"] as? String }
        let artist = artistNames.isEmpty ? "Исполнитель" : artistNames.joined(separator: ", ")
        let year = result["year"] as? Int
        let coverRef = (result["coverUri"] as? String).map { "https://" + $0.replacingOccurrences(of: "%%", with: "600x600") }

        var tracks: [Song] = []
        if let volumes = result["volumes"] as? [[[String: Any]]] {
            for volume in volumes {
                for item in volume {
                    if let song = Self.parseTrack(item) {
                        tracks.append(song)
                    }
                }
            }
        }
        return (title: title, artist: artist, year: year, coverRef: coverRef, tracks: tracks)
    }

    // MARK: - My Wave (/rotor/station/user:onyourwave/tracks)

    func fetchMyWave(queueLastTrackID: String? = nil) async throws -> [Song] {
        var query: [URLQueryItem] = []
        if let queueLastTrackID, !queueLastTrackID.isEmpty {
            query.append(URLQueryItem(name: "queue", value: queueLastTrackID))
        }
        let req = try makeRequest(path: "/rotor/station/user:onyourwave/tracks", queryItems: query)
        let json = try await fetchJSON(request: req)
        guard let result = json["result"] as? [String: Any],
              let sequence = result["sequence"] as? [[String: Any]] else {
            return []
        }

        return sequence.compactMap { item in
            guard let trackObj = item["track"] as? [String: Any] else { return nil }
            return Self.parseTrack(trackObj)
        }
    }

    // MARK: - Lossless FLAC (`/get-file-info`) + 320 kbps MP3 Fallback

    func resolveStream(ymId: String) async throws -> YMResolvedStream {
        if let cached = streamInfoCache[ymId], Date().timeIntervalSince(cached.cachedAt) < streamCacheTTL {
            return cached.info
        }

        // 1. Prefer Lossless FLAC / AAC via HMAC-signed `/get-file-info` (skip in Data Saver mode to cut bandwidth 5-10x)
        if !dataSaverEnabled, let hiRes = try? await resolveFileInfoStream(ymId: ymId) {
            streamInfoCache[ymId] = (info: hiRes, cachedAt: Date())
            return hiRes
        }

        // 2. Fallback to MD5-signed 320 kbps MP3 via `/tracks/<id>/download-info`
        let mp3URL = try await resolveLegacyMP3URL(ymId: ymId)
        let fallback = YMResolvedStream(
            urls: [mp3URL],
            fileExtension: "mp3",
            codec: "mp3",
            isLossless: false,
            bitrate: 320
        )
        streamInfoCache[ymId] = (info: fallback, cachedAt: Date())
        return fallback
    }

    func resolveStreamURL(ymId: String) async throws -> URL {
        let info = try await resolveStream(ymId: ymId)
        guard let first = info.urls.first else {
            throw YandexMusicError.noDownloadInfo
        }
        return first
    }

    func prefetchStream(ymId: String) async {
        _ = try? await resolveStream(ymId: ymId)
    }

    private func resolveFileInfoStream(ymId: String) async throws -> YMResolvedStream {
        let ts = String(Int(Date().timeIntervalSince1970))
        let quality = "lossless"
        let codecsParam = "flac,aac,he-aac,mp3"
        let codecsSign = "flacaache-aacmp3"
        let transports = "raw"

        let signPayload = "\(ts)\(ymId)\(quality)\(codecsSign)\(transports)"
        let key = SymmetricKey(data: Data(fileInfoSecret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(signPayload.utf8), using: key)
        var sign = Data(mac).base64EncodedString()
        if sign.hasSuffix("=") {
            sign.removeLast()
        }

        let req = try makeRequest(
            path: "/get-file-info",
            queryItems: [
                URLQueryItem(name: "ts", value: ts),
                URLQueryItem(name: "trackId", value: ymId),
                URLQueryItem(name: "quality", value: quality),
                URLQueryItem(name: "codecs", value: codecsParam),
                URLQueryItem(name: "transports", value: transports),
                URLQueryItem(name: "sign", value: sign)
            ],
            clientHeader: "YandexMusicDesktopAppWindows/5.13.2"
        )
        let json = try await fetchJSON(request: req, retries: 1)
        guard let result = json["result"] as? [String: Any],
              let info = result["downloadInfo"] as? [String: Any] else {
            throw YandexMusicError.noDownloadInfo
        }

        var urlStrings: [String] = []
        if let primary = info["url"] as? String, !primary.isEmpty {
            urlStrings.append(primary)
        }
        if let extras = info["urls"] as? [String] {
            for u in extras where !u.isEmpty && !urlStrings.contains(u) {
                urlStrings.append(u)
            }
        }
        let urls = urlStrings.compactMap { URL(string: $0) }
        guard !urls.isEmpty else {
            throw YandexMusicError.noDownloadInfo
        }

        let codec = (info["codec"] as? String)?.lowercased() ?? "mp3"
        let qualityStr = (info["quality"] as? String)?.lowercased() ?? ""
        let bitrate = info["bitrate"] as? Int ?? 0
        let isLossless = qualityStr == "lossless" || codec.contains("flac")

        let ext: String
        if codec.contains("flac") {
            ext = "flac"
        } else if codec.contains("aac") || codec.contains("mp4") {
            ext = "m4a"
        } else {
            ext = "mp3"
        }

        return YMResolvedStream(
            urls: urls,
            fileExtension: ext,
            codec: codec,
            isLossless: isLossless,
            bitrate: bitrate
        )
    }

    private func resolveLegacyMP3URL(ymId: String) async throws -> URL {
        let req = try makeRequest(path: "/tracks/\(ymId)/download-info")
        let json = try await fetchJSON(request: req)
        guard let list = json["result"] as? [[String: Any]] else {
            throw YandexMusicError.noDownloadInfo
        }

        // Choose best mp3 bitrate (prefer 320 kbps)
        let candidates = list.filter { ($0["codec"] as? String)?.lowercased() == "mp3" }
        guard let best = (candidates.isEmpty ? list : candidates).max(by: {
            ($0["bitrateInKbps"] as? Int ?? 0) < ($1["bitrateInKbps"] as? Int ?? 0)
        }),
        let downloadInfoUrlStr = best["downloadInfoUrl"] as? String,
        let infoURL = URL(string: downloadInfoUrlStr) else {
            throw YandexMusicError.noDownloadInfo
        }

        let (xmlData, xmlResp) = try await session.data(from: infoURL)
        if let http = xmlResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YandexMusicError.httpStatus(http.statusCode)
        }
        guard let xmlString = String(data: xmlData, encoding: .utf8) else {
            throw YandexMusicError.decodingFailed
        }

        guard let host = Self.extractXMLTag("host", from: xmlString),
              let path = Self.extractXMLTag("path", from: xmlString),
              let ts = Self.extractXMLTag("ts", from: xmlString),
              let s = Self.extractXMLTag("s", from: xmlString) else {
            throw YandexMusicError.decodingFailed
        }

        let pathWithoutSlash = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let signInput = signSalt + pathWithoutSlash + s
        let md5Digest = Insecure.MD5.hash(data: Data(signInput.utf8))
        let sign = md5Digest.map { String(format: "%02x", $0) }.joined()

        guard let finalURL = URL(string: "https://\(host)/get-mp3/\(sign)/\(ts)\(path)") else {
            throw YandexMusicError.invalidURL
        }
        return finalURL
    }

    // MARK: - Anti-Censorship (Level 1: Explicit alternative lookup inside Yandex Music catalog)

    func findExplicitAlternative(for song: Song) async -> String? {
        guard let origId = song.ymId, !origId.isEmpty else { return nil }

        let origVersionLower = (song.version ?? "").lowercased()
        let origTitleLower = song.title.lowercased()
        if song.isExplicit == true && !Self.isCleanMarker(origVersionLower) && !Self.isCleanMarker(origTitleLower) {
            return nil
        }

        if let cached = explicitAlternativeCache[origId] {
            return cached == origId ? nil : cached
        }

        let cleanTitle = Self.stripCleanMarkers(from: song.title)
        let primaryArtist = LyricsClient.extractPrimaryArtist(song.artist)
        let query = [primaryArtist, cleanTitle]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !query.isEmpty else {
            explicitAlternativeCache[origId] = origId
            return nil
        }

        do {
            let req = try makeRequest(
                path: "/search",
                queryItems: [
                    URLQueryItem(name: "type", value: "track"),
                    URLQueryItem(name: "text", value: query),
                    URLQueryItem(name: "page", value: "0")
                ]
            )
            let json = try await fetchJSON(request: req)
            guard let result = json["result"] as? [String: Any],
                  let tracksBlock = result["tracks"] as? [String: Any],
                  let results = tracksBlock["results"] as? [[String: Any]] else {
                explicitAlternativeCache[origId] = origId
                return nil
            }

            let normalizedOrigTitle = Self.stripCleanMarkers(from: song.title).lowercased()
            let normalizedOrigArtist = primaryArtist.lowercased()
            let origCombined = "\(origTitleLower) \(origVersionLower)"

            let variantKeywords = [
                "remix", "slowed", "speed up", "sped up", "live",
                "acoustic", "cover", "karaoke", "instrumental",
                "clean", "radio edit", "censored"
            ]

            var bestId: String?
            var bestScore = Int.min
            var bestDurationDiff = Int.max

            for dict in results {
                if let available = dict["available"] as? Bool, !available {
                    continue
                }
                guard let candidate = Self.parseTrack(dict),
                      let candId = candidate.ymId,
                      candId != origId,
                      candidate.isExplicit == true else {
                    continue
                }

                let candTitleLower = candidate.title.lowercased()
                let candVersionLower = (candidate.version ?? "").lowercased()
                let candCombined = "\(candTitleLower) \(candVersionLower)"

                var variantMismatch = false
                for kw in variantKeywords {
                    if candCombined.contains(kw) && !origCombined.contains(kw) {
                        variantMismatch = true
                        break
                    }
                }
                if variantMismatch { continue }

                let normalizedCandTitle = Self.stripCleanMarkers(from: candidate.title).lowercased()
                guard normalizedCandTitle == normalizedOrigTitle else { continue }

                let candPrimaryArtist = LyricsClient.extractPrimaryArtist(candidate.artist).lowercased()
                let candAllArtists = candidate.artist.lowercased()
                let artistMatches = !normalizedOrigArtist.isEmpty && (
                    candPrimaryArtist.contains(normalizedOrigArtist)
                        || normalizedOrigArtist.contains(candPrimaryArtist)
                        || candAllArtists.contains(normalizedOrigArtist)
                )
                guard artistMatches else { continue }

                let durationDiff: Int
                if song.durationMs > 0 && candidate.durationMs > 0 {
                    durationDiff = abs(candidate.durationMs - song.durationMs)
                    if durationDiff > 15_000 { continue }
                } else {
                    durationDiff = 0
                }

                let cleanedOrigVer = Self.stripCleanMarkers(from: song.version ?? "").lowercased()
                let cleanedCandVer = Self.stripCleanMarkers(from: candidate.version ?? "").lowercased()
                var score = 0
                if cleanedCandVer.isEmpty && cleanedOrigVer.isEmpty {
                    score += 30
                } else if !cleanedOrigVer.isEmpty && cleanedCandVer == cleanedOrigVer {
                    score += 25
                } else if cleanedCandVer.isEmpty {
                    score += 15
                }

                if score > bestScore || (score == bestScore && durationDiff < bestDurationDiff) {
                    bestScore = score
                    bestDurationDiff = durationDiff
                    bestId = candId
                }
            }

            explicitAlternativeCache[origId] = bestId ?? origId
            return bestId
        } catch {
            return nil
        }
    }

    private static func isCleanMarker(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("clean")
            || lower.contains("radio edit")
            || lower.contains("censored")
            || lower.contains("edited")
    }

    private static func stripCleanMarkers(from text: String) -> String {
        var result = text
        let patterns = [
            #"\(\s*(?:clean|radio edit|censored|edited)(?:\s+version)?\s*\)"#,
            #"\[\s*(?:clean|radio edit|censored|edited)(?:\s+version)?\s*\]"#,
            #"\b(?:clean version|radio edit|censored|edited)\b"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let nsRange = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: nsRange, withTemplate: "")
            }
        }
        return result
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Parsing Helpers (uses realId to prevent duplicates)

    static func parseTrack(_ dict: [String: Any]) -> Song? {
        let ymId: String
        if let real = dict["realId"] as? String, !real.isEmpty {
            ymId = real
        } else if let realNum = dict["realId"] as? NSNumber {
            ymId = realNum.stringValue
        } else if let id = dict["id"] as? String, !id.isEmpty {
            ymId = id
        } else if let idNum = dict["id"] as? NSNumber {
            ymId = idNum.stringValue
        } else {
            return nil
        }

        let title = dict["title"] as? String ?? "Без названия"
        let artistsArray = dict["artists"] as? [[String: Any]] ?? []
        let artistNames = artistsArray.compactMap { $0["name"] as? String }
        let artist = artistNames.isEmpty ? "Неизвестный исполнитель" : artistNames.joined(separator: ", ")
        let primaryArtistId = artistsArray.first.flatMap { Self.stringID($0["id"]) }
        let primaryArtistCover = Self.extractCoverURI(from: artistsArray.first?["cover"] as? [String: Any])

        let albums = dict["albums"] as? [[String: Any]] ?? []
        let albumTitle = albums.first?["title"] as? String ?? ""
        let durationMs = dict["durationMs"] as? Int ?? 0

        let contentWarning = (dict["contentWarning"] as? String)?.lowercased()
        let disclaimers = dict["disclaimers"] as? [String] ?? []
        let isExplicit = (contentWarning == "explicit") || disclaimers.contains(where: { $0.lowercased() == "explicit" })
        let version = dict["version"] as? String

        var isLossless: Bool? = nil
        for key in ["derivedQuality", "bestQuality", "availableQuality"] {
            if let q = (dict[key] as? String)?.lowercased(), q.contains("lossless") || q.contains("flac") {
                isLossless = true
                break
            }
        }

        var coverURL: String?
        if let coverUri = dict["coverUri"] as? String, !coverUri.isEmpty {
            coverURL = "https://" + coverUri.replacingOccurrences(of: "%%", with: Self.coverSizeToken)
        } else if let albumCover = albums.first?["coverUri"] as? String, !albumCover.isEmpty {
            coverURL = "https://" + albumCover.replacingOccurrences(of: "%%", with: Self.coverSizeToken)
        }

        let uri = "ym:\(ymId)"
        return Song(
            id: uri,
            uri: uri,
            ymId: ymId,
            title: title,
            artist: artist,
            album: albumTitle,
            durationMs: durationMs,
            coverRef: coverURL,
            isExplicit: isExplicit,
            version: version,
            isLossless: isLossless,
            ymArtistId: primaryArtistId,
            ymArtistCoverRef: primaryArtistCover
        )
    }

    private static func stringID(_ raw: Any?) -> String? {
        if let s = raw as? String, !s.isEmpty { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func extractCoverURI(from coverDict: [String: Any]?) -> String? {
        guard let coverDict else { return nil }
        if let uri = coverDict["uri"] as? String, !uri.isEmpty {
            return "https://" + uri.replacingOccurrences(of: "%%", with: "400x400")
        }
        if let items = coverDict["itemsUri"] as? [String], let first = items.first, !first.isEmpty {
            return "https://" + first.replacingOccurrences(of: "%%", with: "400x400")
        }
        return nil
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        let open = "<\(tag)>"
        let close = "</\(tag)>"
        guard let startRange = xml.range(of: open),
              let endRange = xml.range(of: close, range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[startRange.upperBound..<endRange.lowerBound])
    }
}
