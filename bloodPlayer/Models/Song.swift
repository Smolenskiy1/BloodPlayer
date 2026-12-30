import SwiftUI

// MARK: - Song & Normalized URI Helpers

enum SongSource: String, Codable, Sendable {
    case local
    case link
    case yandexMusic
}

struct Song: Identifiable, Codable, Hashable, Sendable {
    let id: String              // Stable normalized ID (e.g. uri-derived or UUID)
    var uri: String             // file:///... | yt:<url> | ym:<trackId>
    var ymId: String?           // Preserved original Yandex Music track ID for dedup & API calls
    var title: String
    var artist: String
    var album: String
    var durationMs: Int
    var coverRef: String?       // https://... or local file path or special sentinel
    var addedAt: Date
    var isExplicit: Bool? = nil
    var version: String? = nil
    var isLossless: Bool? = nil
    var ymArtistId: String? = nil
    var ymArtistCoverRef: String? = nil

    var source: SongSource {
        if uri.hasPrefix("ym:") || ymId != nil {
            return .yandexMusic
        }
        if uri.hasPrefix("yt:") || uri.hasPrefix("http://") || uri.hasPrefix("https://") {
            return .link
        }
        return .local
    }

    var isYandexMusic: Bool { source == .yandexMusic }
    var isLink: Bool { source == .link }
    var isLocal: Bool { source == .local }

    var resolvedURL: URL? {
        if uri.hasPrefix("file://") {
            return URL(string: uri)
        }
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") {
            return URL(string: uri)
        }
        if uri.hasPrefix("yt:") {
            let raw = String(uri.dropFirst(3))
            return URL(string: raw)
        }
        return nil
    }

    init(
        id: String? = nil,
        uri: String,
        ymId: String? = nil,
        title: String,
        artist: String,
        album: String = "",
        durationMs: Int = 0,
        coverRef: String? = nil,
        addedAt: Date = Date(),
        isExplicit: Bool? = nil,
        version: String? = nil,
        isLossless: Bool? = nil,
        ymArtistId: String? = nil,
        ymArtistCoverRef: String? = nil
    ) {
        self.id = id ?? uri
        self.uri = uri
        self.ymId = ymId
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.coverRef = coverRef
        self.addedAt = addedAt
        self.isExplicit = isExplicit
        self.version = version
        self.isLossless = isLossless
        self.ymArtistId = ymArtistId
        self.ymArtistCoverRef = ymArtistCoverRef
    }
}

// MARK: - Special Playlist URIs

enum SpecialURI {
    static let liked = "bloodplayer:liked"
    static let wave = "bloodplayer:wave"
    static let local = "bloodplayer:local"
    static let offline = "bloodplayer:offline"
    static let offlineAlbumPrefix = "offline_album:"
    static let ymLiked = "ym:liked"
    static let ymChart = "ym:chart"
    static let ymPlaylistPrefix = "ym:pl:"
    static let ymAlbumPrefix = "ym:album:"

    static func ymPlaylist(kind: String) -> String {
        "\(ymPlaylistPrefix)\(kind)"
    }

    static func isYandexPlaylist(_ uri: String) -> Bool {
        uri == ymLiked || uri == ymChart || uri.hasPrefix(ymPlaylistPrefix)
    }
}

// MARK: - Playlist

enum PlaylistKind: String, Codable, Sendable {
    case wave
    case liked
    case localLibrary
    case offlineDownloads
    case localPlaylist
    case localAlbum
    case localArtist
    case ymLiked
    case ymPlaylist
    case ymChart
}

struct Playlist: Identifiable, Codable, Hashable, Sendable {
    let id: String              // Matches uri
    var uri: String
    var kind: PlaylistKind
    var title: String
    var subtitle: String
    var descriptionText: String
    var coverRef: String?
    var songIDs: [String]
    var isPinned: Bool
    var customOrder: Int
    var ymKind: String?
    var ymOwnerUid: String?
    var updatedAt: Date

    var isYandex: Bool {
        switch kind {
        case .ymLiked, .ymPlaylist, .ymChart: return true
        default: return false
        }
    }

    var isSystem: Bool {
        switch kind {
        case .wave, .liked, .localLibrary, .offlineDownloads, .ymLiked: return true
        default: return false
        }
    }

    init(
        uri: String,
        kind: PlaylistKind,
        title: String,
        subtitle: String = "",
        descriptionText: String = "",
        coverRef: String? = nil,
        songIDs: [String] = [],
        isPinned: Bool = false,
        customOrder: Int = 0,
        ymKind: String? = nil,
        ymOwnerUid: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = uri
        self.uri = uri
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.descriptionText = descriptionText
        self.coverRef = coverRef
        self.songIDs = songIDs
        self.isPinned = isPinned
        self.customOrder = customOrder
        self.ymKind = ymKind
        self.ymOwnerUid = ymOwnerUid
        self.updatedAt = updatedAt
    }
}

// MARK: - SongStore (Normalized Registry)

struct SongStore: Codable, Sendable {
    private(set) var songs: [String: Song] = [:]

    subscript(id: String) -> Song? {
        songs[id]
    }

    mutating func upsert(_ song: Song) {
        // Never overwrite an existing ymId with nil when merging updates
        if let existing = songs[song.id] {
            var merged = song
            if merged.ymId == nil { merged.ymId = existing.ymId }
            if merged.coverRef == nil { merged.coverRef = existing.coverRef }
            if merged.durationMs == 0 { merged.durationMs = existing.durationMs }
            if merged.album.isEmpty { merged.album = existing.album }
            if merged.isExplicit == nil {
                merged.isExplicit = existing.isExplicit
            } else if existing.isExplicit == true {
                merged.isExplicit = true
            }
            if merged.version == nil { merged.version = existing.version }
            if merged.isLossless == nil {
                merged.isLossless = existing.isLossless
            } else if existing.isLossless == true {
                merged.isLossless = true
            }
            if merged.ymArtistId == nil { merged.ymArtistId = existing.ymArtistId }
            if merged.ymArtistCoverRef == nil { merged.ymArtistCoverRef = existing.ymArtistCoverRef }
            songs[song.id] = merged
        } else {
            songs[song.id] = song
        }
    }

    mutating func markLossless(_ id: String) {
        songs[id]?.isLossless = true
    }

    mutating func markExplicit(_ id: String) {
        songs[id]?.isExplicit = true
    }

    mutating func upsertAll(_ list: [Song]) {
        for song in list {
            upsert(song)
        }
    }

    func resolve(_ ids: [String]) -> [Song] {
        ids.compactMap { songs[$0] }
    }
}

// MARK: - Library Sidebar / Row Models

enum LibrarySortMode: String, Codable, CaseIterable, Sendable {
    case recent = "Недавние"
    case title = "По названию"
    case custom = "Вручную"
}

enum TrackSortColumn: String, Codable, CaseIterable, Sendable {
    case defaultOrder = "Порядок"
    case title = "Название"
    case artist = "Исполнитель"
    case album = "Альбом"
    case duration = "Длительность"
}

struct ArtistSummary: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let coverRef: String?
    let songIDs: [String]
    var ymArtistId: String? = nil
}

struct YMAlbumSummary: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let year: Int?
    let trackCount: Int
    let coverRef: String?

    var uri: String { "\(SpecialURI.ymAlbumPrefix)\(id)" }
}

struct YMArtistBriefInfo: Codable, Sendable {
    let artistId: String
    let name: String
    let coverRef: String?
    let description: String
    let genres: [String]
    let likesCount: Int
    let monthlyListeners: Int?
    let popularTracks: [Song]
    let albums: [YMAlbumSummary]
    let similarArtists: [ArtistSummary]
}

struct AlbumSummary: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let coverRef: String?
    let songIDs: [String]
}

// MARK: - Lyrics Models

struct LyricLine: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let timeMs: Int
    let text: String
}

struct LyricsResult: Codable, Sendable, Hashable {
    let syncedLines: [LyricLine]
    let plainText: String?

    var hasSynced: Bool { !syncedLines.isEmpty }
    var isEmpty: Bool { syncedLines.isEmpty && (plainText?.isEmpty ?? true) }
}

struct ArtistInspectTarget: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var ymArtistId: String? = nil
}

// MARK: - Toast Notification

struct ToastMessage: Identifiable, Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case info
        case success
        case warning
        case error
    }

    let id = UUID()
    let text: String
    let systemImage: String
    let style: Style
    let actionTitle: String?

    init(_ text: String, systemImage: String = "info.circle.fill", style: Style = .info, actionTitle: String? = nil) {
        self.text = text
        self.systemImage = systemImage
        self.style = style
        self.actionTitle = actionTitle
    }
}
