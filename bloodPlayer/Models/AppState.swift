import Foundation

// MARK: - Wave Mode

enum WaveMode: Int, Codable, CaseIterable, Sendable {
    case link = 0
    case yandexMusic = 1

    var title: String {
        switch self {
        case .link: return "По ссылке"
        case .yandexMusic: return "Яндекс Музыка"
        }
    }
}

// MARK: - Visualizer Presets (all 12 macOS looks)

enum VisualizerPreset: Int, Codable, CaseIterable, Identifiable, Sendable {
    case circularHalo = 0
    case auroraFlow = 1
    case synthwaveGrid = 2
    case blackHoleAccretion = 3
    case feedbackVortex = 4
    case rainOnGlass = 5
    case blocks = 6
    case lightShow = 7
    case melt = 8
    case minimal = 9
    case pulseRing = 10
    case tunnel = 11

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .circularHalo: return "Ореол спектра"
        case .auroraFlow: return "Северное сияние"
        case .synthwaveGrid: return "Ретро-сетка"
        case .blackHoleAccretion: return "Аккреционный диск"
        case .feedbackVortex: return "Воронка импульсов"
        case .rainOnGlass: return "Дождь на стекле"
        case .blocks: return "Блоки"
        case .lightShow: return "Световое шоу"
        case .melt: return "Расплав"
        case .minimal: return "Минимал"
        case .pulseRing: return "Импульс"
        case .tunnel: return "Тоннель"
        }
    }

    var subtitle: String {
        switch self {
        case .circularHalo: return "Circular Spectrum Halo"
        case .auroraFlow: return "Aurora Flow"
        case .synthwaveGrid: return "Synthwave Grid"
        case .blackHoleAccretion: return "Black Hole Accretion"
        case .feedbackVortex: return "Feedback Vortex"
        case .rainOnGlass: return "Rain on Glass"
        case .blocks: return "Blocks"
        case .lightShow: return "Light Show"
        case .melt: return "Melt"
        case .minimal: return "Minimal"
        case .pulseRing: return "Pulse Ring"
        case .tunnel: return "Tunnel"
        }
    }

    var fragmentFunctionName: String {
        switch self {
        case .circularHalo: return "circularHaloFragment"
        case .auroraFlow: return "auroraFlowFragment"
        case .synthwaveGrid: return "synthwaveGridFragment"
        case .blackHoleAccretion: return "blackHoleFragment"
        case .feedbackVortex: return "feedbackVortexFragment"
        case .rainOnGlass: return "rainOnGlassFragment"
        case .blocks: return "blocksFragment"
        case .lightShow: return "lightShowFragment"
        case .melt: return "meltFragment"
        case .minimal: return "minimalFragment"
        case .pulseRing: return "pulseRingFragment"
        case .tunnel: return "tunnelFragment"
        }
    }

    var usesFeedback: Bool {
        self == .feedbackVortex || self == .pulseRing
    }

    var next: VisualizerPreset {
        let all = Self.allCases
        return all[(rawValue + 1) % all.count]
    }

    var previous: VisualizerPreset {
        let all = Self.allCases
        return all[(rawValue - 1 + all.count) % all.count]
    }
}

// MARK: - Equalizer (all 12 macOS presets + custom)

enum EqFrequencies {
    static let bands: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels: [String] = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let minGain: Float = -13.0
    static let maxGain: Float = 13.0
}

enum EqPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case flat = "Flat"
    case bassBoost = "Bass Boost"
    case lessBass = "Less Bass"
    case vocal = "Vocal"
    case treble = "Treble"
    case loud = "Loud"
    case rock = "Rock"
    case electronic = "Electronic"
    case acoustic = "Acoustic"
    case classical = "Classical"
    case podcast = "Podcast"
    case lateNight = "Late Night"
    case custom = "Custom"

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "Flat"
        self = EqPreset(rawValue: raw) ?? .flat
    }

    var displayName: String {
        switch self {
        case .flat: return "Плоский"
        case .bassBoost: return "Бас"
        case .lessBass: return "Меньше баса"
        case .vocal: return "Вокал"
        case .treble: return "Высокие"
        case .loud: return "Громче"
        case .rock: return "Рок"
        case .electronic: return "Электро"
        case .acoustic: return "Акустика"
        case .classical: return "Классика"
        case .podcast: return "Подкаст"
        case .lateNight: return "Ночь"
        case .custom: return "Свой"
        }
    }

    var gains: [Float] {
        switch self {
        case .flat:       return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bassBoost:  return [5.0, 5.0, 4.0, 2.5, 0.5, 0, 0, 0, 0, 0]
        case .lessBass:   return [-6.0, -5.0, -4.0, -2.0, -0.5, 0, 0, 0, 0, 0]
        case .vocal:      return [-3.0, -3.0, -2.0, 0, 2.0, 3.5, 4.0, 3.0, 1.0, 0]
        case .treble:     return [0, 0, 0, 0, 0, 0.5, 2.0, 3.5, 5.0, 5.0]
        case .loud:       return [5.0, 4.0, 2.0, 0, -1.0, -1.0, 0, 2.0, 4.0, 5.0]
        case .rock:       return [4.0, 3.5, 2.0, 0, -1.0, -0.5, 1.0, 2.5, 3.5, 3.5]
        case .electronic: return [4.5, 4.0, 1.5, 0, -1.5, 1.0, 0.5, 1.5, 3.5, 4.0]
        case .acoustic:   return [2.5, 2.5, 2.0, 0.5, 1.0, 1.0, 2.0, 2.5, 2.0, 1.0]
        case .classical:  return [2.5, 2.0, 1.5, 1.0, -0.5, -0.5, 0, 1.5, 2.0, 2.5]
        case .podcast:    return [-8.0, -5.0, -1.0, 0, 1.0, 3.0, 4.0, 2.5, 0, -2.0]
        case .lateNight:  return [-8.0, -6.0, -3.0, 0, 1.0, 1.5, 1.5, 0, -2.0, -3.0]
        case .custom:     return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }
    }
}

// MARK: - Yandex Music User Info

struct YMUser: Codable, Hashable, Sendable {
    let uid: String
    let login: String
    let displayName: String

    var shownName: String {
        displayName.isEmpty ? login : displayName
    }
}

// MARK: - Persisted Application State (state.json)

struct PersistedAppState: Codable, Sendable {
    var waveMode: WaveMode = .link
    var ymEnabled: Bool = false
    var ymUser: YMUser? = nil
    var ymHidden: Set<String> = []
    var ymUnpinned: Set<String> = []
    var pinnedPlaylistURIs: [String] = []
    var customPlaylistOrder: [String] = []
    var librarySortMode: LibrarySortMode = .recent

    var eqEnabled: Bool = true
    var eqBands: [Float] = Array(repeating: 0, count: 10)
    var eqPreset: EqPreset = .flat

    var gaplessEnabled: Bool = true
    var selectedVisualizer: VisualizerPreset = .circularHalo
    /// Optional for backward-compatibility with older state.json files (nil defaults to true).
    var shadersEnabled: Bool? = true
    /// Optional for backward-compatibility with older state.json files (nil defaults to false).
    var ymAntiCensor: Bool? = false
    /// Battery / Data saver & Theme (optional for backward compatibility).
    var batterySaver: Bool? = false
    var dataSaver: Bool? = false
    var appTheme: AppTheme? = .system

    // Visualizer tuning & lyrics overlay (optional for backward compatibility)
    var visualizerSpeed: Float? = 1.0
    var visualizerIntensity: Float? = 1.0
    var visualizerShowLyrics: Bool? = false
    // Search history (optional for backward compatibility)
    var recentSearches: [String]? = []

    var streamBackendURL: String = ""
    var localFolderBookmarks: [Data] = []
    var localLikedIDs: [String] = []
    var recentSongIDs: [String] = []
    var localPlaylists: [Playlist] = []
    var waveSongIDs: [String] = []
    var waveSourceMode: WaveMode = .link
    var songStore: SongStore = SongStore()
    /// Maps song.id -> filename inside Application Support/bloodPlayer/offline/ (optional for backward compatibility).
    var offlineFiles: [String: String]? = nil
    /// Local liked playlist/album/artist URIs (optional for backward compatibility).
    var likedPlaylistURIs: Set<String>? = nil
    /// Cached Yandex Music playlists, liked IDs, chart IDs, albums, and artist covers for offline access (optional for backward compatibility).
    var cachedYMPlaylists: [Playlist]? = nil
    var cachedYMLikedIDs: [String]? = nil
    var cachedYMChartIDs: [String]? = nil
    var cachedYMAlbumPages: [String: Playlist]? = nil
    var cachedYMArtistPages: [String: YMArtistBriefInfo]? = nil
    var cachedYMLikedPlaylistURIs: Set<String>? = nil
    var ymArtistCoverCache: [String: String]? = nil

    static let `default` = PersistedAppState()
}
