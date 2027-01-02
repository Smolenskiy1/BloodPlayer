import CryptoKit
import Foundation
import Network
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum PlayerTab: Hashable {
    case home
    case library
    case settings
}

enum NowPlayingMode: Int, CaseIterable, Identifiable {
    case artwork = 0
    case lyrics = 1
    case queue = 2
    case visualizer = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .artwork: return "Обложка"
        case .lyrics: return "Текст"
        case .queue: return "Очередь"
        case .visualizer: return "Визуал"
        }
    }

    var systemImage: String {
        switch self {
        case .artwork: return "music.note"
        case .lyrics: return "quote.bubble"
        case .queue: return "list.bullet"
        case .visualizer: return "sparkles"
        }
    }
}

/// Single @MainActor @Observable store coordinating UI, playback, queues, Yandex Music,
/// LRCLIB lyrics, local library bookmarks, equalizer, and Metal visualizers.
/// Uses dedicated generation tokens to prevent stale async responses from overwriting newer state.
@MainActor
@Observable
final class PlayerStore {
    // MARK: - Subsystems
    let audioEngine = AudioEngine()
    let nowPlayingBridge = NowPlayingBridge()

    // MARK: - Navigation / Sheets
    var selectedTab: PlayerTab = .home
    var isFullscreenPlayerPresented = false
    var fullscreenMode: NowPlayingMode = .artwork
    var isLinkImportPresented = false
    var prefilledLinkURL: String = ""
    var isEqualizerPresented = false

    // MARK: - Normalized Data Store
    var songStore = SongStore()
    var localSongIDs: [String] = []
    var localLikedIDs: [String] = []
    var recentSongIDs: [String] = []
    var localPlaylists: [Playlist] = []

    // MARK: - Yandex Music State (completely hidden when !isYMActive)
    var ymEnabled: Bool = false
    var ymUser: YMUser? = nil
    var ymLikedIDs: [String] = []
    var ymPlaylists: [Playlist] = []
    var ymChartIDs: [String] = []
    var ymHidden: Set<String> = []
    var ymUnpinned: Set<String> = []
    var likedPlaylistURIs: Set<String> = []
    var ymLikedPlaylistURIs: Set<String> = []
    var ymArtistPages: [String: YMArtistBriefInfo] = [:]
    var ymAlbumPages: [String: Playlist] = [:]
    var ymArtistCoverCache: [String: String] = [:]
    private var attemptedArtistCoverKeys: Set<String> = []
    var loadingDetailURIs: Set<String> = []

    var isYMActive: Bool {
        ymEnabled && ymUser != nil
    }

    // MARK: - Wave State (strictly separated so YM Wave tracks never leak into Globe / Link Wave)
    var waveMode: WaveMode = .link
    /// Persisted tracks for Globe ("По ссылке") mode only. Never stores `ym:` IDs.
    var linkWaveSongIDs: [String] = []
    /// Session-only tracks for Yandex Music "Моя волна". Always reset on app launch.
    var ymWaveSongIDs: [String] = []
    var waveSourceMode: WaveMode = .link

    var isLocalWaveFallbackActive: Bool {
        !isYandexWaveActive && linkWaveSongIDs.isEmpty
    }

    var waveSongIDs: [String] {
        get {
            if isOffline {
                if waveMode == .yandexMusic && isYMActive {
                    let cachedYM = ymWaveSongIDs.filter { id in
                        songStore[id].map { isAvailableOffline($0) } ?? false
                    }
                    return cachedYM.isEmpty ? allOfflinePlayableSongIDs : cachedYM
                }
                let playableLinks = linkWaveSongIDs.filter { id in
                    songStore[id].map { isAvailableOffline($0) } ?? false
                }
                return playableLinks.isEmpty ? allOfflinePlayableSongIDs : playableLinks
            }
            if waveMode == .yandexMusic && isYMActive {
                return ymWaveSongIDs
            }
            return linkWaveSongIDs.isEmpty ? localSongIDs : linkWaveSongIDs
        }
        set {
            if waveMode == .yandexMusic && isYMActive {
                ymWaveSongIDs = newValue
            } else {
                linkWaveSongIDs = newValue.filter { !$0.hasPrefix("ym:") }
            }
        }
    }

    /// Tracks every YM trackId already added during the current My Wave session to prevent duplicates.
    private var ymWaveSeen: Set<String> = []
    private var isLoadingMoreWave = false

    // MARK: - Library Ordering
    var pinnedPlaylistURIs: [String] = []
    var customPlaylistOrder: [String] = []
    var librarySortMode: LibrarySortMode = .recent
    var localFolderBookmarks: [Data] = []
    /// Active security-scoped folder URLs kept open for local playback across the session.
    private var activeScopedFolderURLs: [URL] = []
    var isLocalSectionExpanded: Bool = false

    // MARK: - Playback & Queue
    var queue = PlaybackQueue()
    var currentSongID: String?
    var isPlaying: Bool = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var currentArtwork: PlatformImage?

    var currentSong: Song? {
        guard let id = currentSongID else { return nil }
        return songStore[id]
    }

    /// True when the user is currently viewing/playing Yandex Music Wave (`waveMode == .yandexMusic`).
    var isYandexWaveActive: Bool {
        waveMode == .yandexMusic && isYMActive
    }

    var visualizerAccentMix: Float {
        (queue.sourcePlaylistURI == SpecialURI.wave && isYandexWaveActive) ? 1.0 : 0.0
    }

    // MARK: - Lyrics
    var currentLyrics: LyricsResult?
    var isLoadingLyrics = false

    // MARK: - Equalizer & Audio Options
    var eqEnabled: Bool = true
    var eqBands: [Float] = Array(repeating: 0, count: 10)
    var eqPreset: EqPreset = .flat
    var gaplessEnabled: Bool = true
    var selectedVisualizer: VisualizerPreset = .circularHalo
    var shadersEnabled: Bool = true
    var ymAntiCensor: Bool = false
    var batterySaver: Bool = false
    var dataSaver: Bool = false
    var appTheme: AppTheme = .system
    var isAppActive: Bool = true
    private var lastChartRefresh: Date?
    var effectiveBatterySaver: Bool {
        batterySaver || ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    /// In-memory set of track IDs currently resolved to an explicit alternative via Anti-Censorship.
    var antiCensoredSongIDs: Set<String> = []

    func isExplicitTrack(_ song: Song) -> Bool {
        song.isExplicit == true || antiCensoredSongIDs.contains(song.id)
    }

    private static let losslessExtensions: Set<String> = ["flac", "alac", "wav", "aiff", "aif"]

    func isLosslessTrack(_ song: Song) -> Bool {
        if song.isLossless == true { return true }
        if let filename = offlineFiles[song.id] {
            let ext = (filename as NSString).pathExtension.lowercased()
            if Self.losslessExtensions.contains(ext) { return true }
        }
        if song.isLocal, let url = song.resolvedURL {
            if Self.losslessExtensions.contains(url.pathExtension.lowercased()) { return true }
        }
        return false
    }

    // MARK: - Visualizer Tuning & Karaoke Lyrics
    var visualizerSpeed: Float = 1.0
    var visualizerIntensity: Float = 1.0
    var visualizerShowLyrics: Bool = false

    // MARK: - Search History & Network Status
    var recentSearches: [String] = []
    var isOffline: Bool = false
    private let pathMonitor = NWPathMonitor()

    // MARK: - Offline Downloads (Application Support/bloodPlayer/offline/)
    var offlineFiles: [String: String] = [:]
    var offlineStorageTotalBytes: Int64 = 0
    var cacheStorageTotalBytes: Int64 = 0
    var downloadingSongIDs: Set<String> = []
    var activeDownloadPlaylistURI: String? = nil
    var downloadProgress: (completed: Int, total: Int)? = nil
    private var offlineDownloadTask: Task<Void, Never>?

    private let offlineDir: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        var dir = appSupport.appendingPathComponent("bloodPlayer/offline", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var resValues = URLResourceValues()
        resValues.isExcludedFromBackup = true
        try? dir.setResourceValues(resValues)
        return dir
    }()

    // MARK: - Sheet Targets (Adder & Artist Navigation)
    var addToPlaylistSong: Song? = nil
    var inspectArtistTarget: ArtistInspectTarget? = nil

    // MARK: - Self-hosted Stream Extractor Backend
    var streamBackendURL: String = ""

    // MARK: - Toast Scheduler & Undo Stack
    private enum UndoAction {
        case restorePlaylistSong(playlistURI: String, songID: String, index: Int)
        case restoreLocalPlaylist(Playlist, index: Int)
        case restoreManualQueue(songID: String, index: Int)
        case restoreUpcomingQueue(songID: String, offset: Int)
    }

    var currentToast: ToastMessage?
    private var toastTask: Task<Void, Never>?
    private var lastUndoAction: UndoAction?

    // MARK: - Concurrency Generation Tokens (isolated per operation kind)
    private var syncGeneration: UInt64 = 0
    private var playlistGeneration: UInt64 = 0
    private var waveGeneration: UInt64 = 0
    private var fetchTrackGeneration: UInt64 = 0
    private var lyricsGeneration: UInt64 = 0
    private var persistTask: Task<Void, Never>?

    // MARK: - Init

    init() {
        wireAudioCallbacks()
        wireRemoteCommands()
        startNetworkMonitor()
        Task { await bootstrap() }
    }

    deinit {
        pathMonitor.cancel()
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let offline = (path.status != .satisfied)
            Task { @MainActor [weak self] in
                self?.isOffline = offline
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.bloodplayer.network"))
    }

    private func wireAudioCallbacks() {
        audioEngine.onTimeUpdate = { [weak self] time, dur in
            guard let self else { return }
            self.currentTime = time
            if dur > 0 {
                self.duration = dur
            }
        }

        audioEngine.onDurationUpdated = { [weak self] dur in
            guard let self, dur > 0 else { return }
            self.duration = dur
            self.nowPlayingBridge.update(
                song: self.currentSong,
                isPlaying: self.isPlaying,
                elapsedTime: self.currentTime,
                duration: dur,
                artworkImage: self.currentArtwork
            )
        }

        audioEngine.onStateChanged = { [weak self] playing in
            guard let self else { return }
            self.isPlaying = playing
            self.nowPlayingBridge.update(
                song: self.currentSong,
                isPlaying: playing,
                elapsedTime: self.currentTime,
                duration: self.duration,
                artworkImage: self.currentArtwork
            )
        }

        audioEngine.onRequestNextGaplessURL = { [weak self] in
            guard let self,
                  let nextID = self.queue.peekNext(),
                  let song = self.songStore[nextID] else {
                return nil
            }
            return self.offlineFileURL(for: song)
        }

        audioEngine.onTrackFinished = { [weak self] gaplessAlreadyStarted in
            guard let self else { return }
            self.handleTrackFinished(gaplessAlreadyStarted: gaplessAlreadyStarted)
        }
    }

    private func wireRemoteCommands() {
        nowPlayingBridge.configure()
        nowPlayingBridge.onPlay = { [weak self] in self?.playOrResume() }
        nowPlayingBridge.onPause = { [weak self] in self?.pause() }
        nowPlayingBridge.onTogglePlayPause = { [weak self] in self?.togglePlayPause() }
        nowPlayingBridge.onNext = { [weak self] in self?.playNext() }
        nowPlayingBridge.onPrevious = { [weak self] in self?.playPrevious() }
        nowPlayingBridge.onSeek = { [weak self] target in self?.seek(to: target) }
    }

    // MARK: - Bootstrap

    private func bootstrap() async {
        let saved = await StatePersistence.shared.load()
        self.waveMode = saved.waveMode
        self.ymEnabled = saved.ymEnabled
        self.ymUser = saved.ymUser
        self.ymHidden = saved.ymHidden
        self.ymUnpinned = saved.ymUnpinned
        self.pinnedPlaylistURIs = saved.pinnedPlaylistURIs
        self.customPlaylistOrder = saved.customPlaylistOrder
        self.librarySortMode = saved.librarySortMode
        self.eqEnabled = saved.eqEnabled
        self.eqBands = saved.eqBands.count == 10 ? saved.eqBands : Array(repeating: 0, count: 10)
        self.eqPreset = saved.eqPreset
        self.gaplessEnabled = saved.gaplessEnabled
        self.selectedVisualizer = saved.selectedVisualizer
        self.shadersEnabled = saved.shadersEnabled ?? true
        self.ymAntiCensor = saved.ymAntiCensor ?? false
        self.batterySaver = saved.batterySaver ?? false
        self.dataSaver = saved.dataSaver ?? false
        self.appTheme = saved.appTheme ?? .system
        self.visualizerSpeed = saved.visualizerSpeed ?? 1.0
        self.visualizerIntensity = saved.visualizerIntensity ?? 1.0
        self.visualizerShowLyrics = saved.visualizerShowLyrics ?? false
        self.recentSearches = saved.recentSearches ?? []
        self.streamBackendURL = saved.streamBackendURL
        self.localFolderBookmarks = saved.localFolderBookmarks
        self.localLikedIDs = saved.localLikedIDs
        self.recentSongIDs = saved.recentSongIDs
        self.localPlaylists = saved.localPlaylists
        let hadSavedYMWave = (saved.waveSourceMode == .yandexMusic)
            || saved.waveSongIDs.contains(where: { $0.hasPrefix("ym:") })
        // Strictly strip any legacy ym: tracks from the persisted Globe ("По ссылке") wave list
        self.linkWaveSongIDs = saved.waveSongIDs.filter { !$0.hasPrefix("ym:") }
        self.ymWaveSongIDs = []
        self.waveSourceMode = saved.waveSourceMode
        self.songStore = saved.songStore
        let rawOffline = saved.offlineFiles ?? [:]
        var validOffline: [String: String] = [:]
        for (songID, filename) in rawOffline {
            let url = offlineDir.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: url.path) {
                validOffline[songID] = filename
                let ext = (filename as NSString).pathExtension.lowercased()
                if Self.losslessExtensions.contains(ext) {
                    self.songStore.markLossless(songID)
                }
            }
        }
        self.offlineFiles = validOffline
        self.likedPlaylistURIs = saved.likedPlaylistURIs ?? []
        self.refreshStorageSizes()
        self.deduplicatePlaylists()

        let savedToken = KeychainStore.load(.yandexMusicToken)
        let hasToken = !(savedToken ?? "").isEmpty
        if hasToken {
            Task { await YandexMusicClient.shared.setSessionToken(savedToken) }
            self.ymPlaylists = saved.cachedYMPlaylists ?? []
            self.ymLikedIDs = saved.cachedYMLikedIDs ?? []
            self.ymChartIDs = saved.cachedYMChartIDs ?? []
            self.ymAlbumPages = saved.cachedYMAlbumPages ?? [:]
            self.ymArtistPages = saved.cachedYMArtistPages ?? [:]
            self.ymLikedPlaylistURIs = saved.cachedYMLikedPlaylistURIs ?? []
            self.ymArtistCoverCache = saved.ymArtistCoverCache ?? [:]
        }

        // Preserve ymUser across disabling the module (all YM UI stays hidden while !ymEnabled).
        // Only clear account state if no token exists in Keychain.
        if !hasToken {
            self.ymUser = nil
        }
        if (!ymEnabled || !hasToken) && self.waveMode == .yandexMusic {
            self.waveMode = .link
        }
        if ymEnabled && self.ymUser == nil && hasToken {
            Task { await restoreYandexSessionFromKeychain() }
        }

        audioEngine.applyEQ(enabled: eqEnabled, bands: eqBands)
        audioEngine.setGaplessEnabled(gaplessEnabled)
        Task { await YandexMusicClient.shared.setDataSaver(self.dataSaver) }
        updateSpectrumState()

        // Keep security-scoped folder access open for playback of local files
        refreshActiveScopedFolders()

        // Scan local folders asynchronously (never blocks launch)
        Task { await rescanLocalLibrary(showToastOnComplete: false) }

        // Yandex Music startup sync + Wave reset rule (fresh batch WITHOUT autoplay)
        if isYMActive {
            Task { await syncYandexMusic() }
            if hadSavedYMWave || waveMode == .yandexMusic {
                self.ymWaveSongIDs = []
                self.ymWaveSeen.removeAll()
                Task { await loadYandexWave(append: false, autoPlay: false) }
            }
        }
    }

    // MARK: - Persistence

    func schedulePersist() {
        persistTask?.cancel()
        let snapshot = PersistedAppState(
            waveMode: waveMode,
            ymEnabled: ymEnabled,
            ymUser: ymUser,
            ymHidden: ymHidden,
            ymUnpinned: ymUnpinned,
            pinnedPlaylistURIs: pinnedPlaylistURIs,
            customPlaylistOrder: customPlaylistOrder,
            librarySortMode: librarySortMode,
            eqEnabled: eqEnabled,
            eqBands: eqBands,
            eqPreset: eqPreset,
            gaplessEnabled: gaplessEnabled,
            selectedVisualizer: selectedVisualizer,
            shadersEnabled: shadersEnabled,
            ymAntiCensor: ymAntiCensor,
            batterySaver: batterySaver,
            dataSaver: dataSaver,
            appTheme: appTheme,
            visualizerSpeed: visualizerSpeed,
            visualizerIntensity: visualizerIntensity,
            visualizerShowLyrics: visualizerShowLyrics,
            recentSearches: recentSearches,
            streamBackendURL: streamBackendURL,
            localFolderBookmarks: localFolderBookmarks,
            localLikedIDs: localLikedIDs,
            recentSongIDs: Array(recentSongIDs.prefix(50)),
            localPlaylists: localPlaylists,
            waveSongIDs: linkWaveSongIDs,
            waveSourceMode: waveSourceMode,
            songStore: songStore,
            offlineFiles: offlineFiles,
            likedPlaylistURIs: likedPlaylistURIs,
            cachedYMPlaylists: ymPlaylists,
            cachedYMLikedIDs: ymLikedIDs,
            cachedYMChartIDs: ymChartIDs,
            cachedYMAlbumPages: ymAlbumPages,
            cachedYMArtistPages: ymArtistPages,
            cachedYMLikedPlaylistURIs: ymLikedPlaylistURIs,
            ymArtistCoverCache: ymArtistCoverCache
        )
        persistTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await StatePersistence.shared.save(snapshot)
        }
    }

    // MARK: - Toast Notification (Unified Timer + Optional Undo Action)

    func showToast(
        _ text: String,
        systemImage: String = "info.circle.fill",
        style: ToastMessage.Style = .info,
        duration: Double = 3.0,
        actionTitle: String? = nil
    ) {
        toastTask?.cancel()
        if actionTitle == nil {
            lastUndoAction = nil
        }
        currentToast = ToastMessage(text, systemImage: systemImage, style: style, actionTitle: actionTitle)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.currentToast = nil
            self?.lastUndoAction = nil
        }
    }

    func performUndo() {
        guard let action = lastUndoAction else { return }
        lastUndoAction = nil
        toastTask?.cancel()
        currentToast = nil

        switch action {
        case .restorePlaylistSong(let playlistURI, let songID, let index):
            if let idx = localPlaylists.firstIndex(where: { $0.uri == playlistURI }) {
                let safeIdx = min(max(0, index), localPlaylists[idx].songIDs.count)
                localPlaylists[idx].songIDs.insert(songID, at: safeIdx)
                localPlaylists[idx].updatedAt = Date()
                schedulePersist()
                showToast("Трек возвращён в плейлист", systemImage: "arrow.uturn.backward", style: .success, duration: 2.0)
            }
        case .restoreLocalPlaylist(let playlist, let index):
            let safeIdx = min(max(0, index), localPlaylists.count)
            localPlaylists.insert(playlist, at: safeIdx)
            schedulePersist()
            showToast("Плейлист восстановлен", systemImage: "arrow.uturn.backward", style: .success, duration: 2.0)
        case .restoreManualQueue(let songID, let index):
            queue.insertManual(songID, at: index)
            showToast("Трек возвращён в очередь", systemImage: "arrow.uturn.backward", style: .success, duration: 2.0)
        case .restoreUpcomingQueue(let songID, let offset):
            queue.insertUpcoming(songID, at: offset)
            showToast("Трек возвращён в очередь", systemImage: "arrow.uturn.backward", style: .success, duration: 2.0)
        }
    }

    // MARK: - Search History

    func recordSearch(_ rawQuery: String) {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recentSearches.insert(q, at: 0)
        if recentSearches.count > 10 {
            recentSearches = Array(recentSearches.prefix(10))
        }
        schedulePersist()
    }

    func removeSearch(_ query: String) {
        recentSearches.removeAll { $0 == query }
        schedulePersist()
    }

    func clearSearchHistory() {
        recentSearches.removeAll()
        schedulePersist()
    }

    // MARK: - Artist Navigation

    func openArtist(named rawArtist: String, artistId: String? = nil) {
        let primary = LyricsClient.extractPrimaryArtist(rawArtist)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primary.isEmpty else { return }
        inspectArtistTarget = ArtistInspectTarget(id: artistId ?? primary, name: primary, ymArtistId: artistId)
    }

    func resetVisualizerSettings() {
        visualizerSpeed = 1.0
        visualizerIntensity = 1.0
        schedulePersist()
    }

    // MARK: - Derived Library Collections

    var recentSongs: [Song] {
        songStore.resolve(recentSongIDs)
    }

    var localSongs: [Song] {
        songStore.resolve(localSongIDs)
    }

    /// All downloaded remote tracks stored in `offlineFiles`, ordered stably by recency / title.
    var offlineDownloadedSongIDs: [String] {
        let downloaded = offlineFiles.keys.compactMap { songStore[$0] }
        return downloaded
            .sorted {
                if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            .map(\.id)
    }

    /// All songs guaranteed playable without internet (local files + offline downloads, deduplicated).
    var allOfflinePlayableSongIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for id in offlineDownloadedSongIDs + localSongIDs {
            if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    func isAvailableOffline(_ song: Song) -> Bool {
        song.isLocal || isDownloadedOffline(song)
    }

    /// All Yandex Music tracks currently known in the user's library (Liked, Chart, Playlists, Albums, Artists, SongStore).
    var allCachedYMSongs: [Song] {
        guard isYMActive else { return [] }
        var seen = Set<String>()
        var result: [Song] = []
        let orderedIDs = ymLikedIDs
            + ymChartIDs
            + ymPlaylists.flatMap(\.songIDs)
            + ymAlbumPages.values.flatMap(\.songIDs)
        for id in orderedIDs {
            if seen.insert(id).inserted, let song = songStore[id], song.isYandexMusic {
                result.append(song)
            }
        }
        for song in songStore.songs.values where song.isYandexMusic {
            if seen.insert(song.id).inserted {
                result.append(song)
            }
        }
        return result
    }

    var localAlbums: [AlbumSummary] {
        var grouped: [String: [Song]] = [:]
        for song in localSongs where !song.album.isEmpty {
            grouped[song.album, default: []].append(song)
        }
        return grouped.keys.sorted().map { title in
            let list = grouped[title] ?? []
            return AlbumSummary(
                id: "album:\(title)",
                title: title,
                artist: list.first?.artist ?? "",
                coverRef: list.first?.coverRef,
                songIDs: list.map(\.id)
            )
        }
    }

    /// Albums with downloaded tracks (both cached YM albums and albums grouped from downloaded tracks)
    /// so downloaded albums remain visible & playable even without internet.
    var offlineAlbums: [AlbumSummary] {
        var result: [AlbumSummary] = []
        var seenTitles = Set<String>()

        // 1. Cached YM album pages containing at least one downloaded track
        for pl in ymAlbumPages.values.sorted(by: { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) {
            let hasDownloaded = pl.songIDs.contains { offlineFiles[$0] != nil }
            guard hasDownloaded else { continue }
            let key = pl.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, seenTitles.insert(key).inserted else { continue }
            result.append(AlbumSummary(
                id: pl.uri,
                title: pl.title,
                artist: pl.subtitle,
                coverRef: pl.coverRef,
                songIDs: pl.songIDs
            ))
        }

        // 2. Group downloaded remote tracks that carry an album tag into offline-browsable albums
        var grouped: [String: [Song]] = [:]
        for song in songStore.resolve(offlineDownloadedSongIDs) where !song.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            grouped[song.album, default: []].append(song)
        }
        for title in grouped.keys.sorted() {
            let key = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard seenTitles.insert(key).inserted else { continue }
            let list = grouped[title] ?? []
            result.append(AlbumSummary(
                id: "\(SpecialURI.offlineAlbumPrefix)\(title)",
                title: title,
                artist: list.first?.artist ?? "",
                coverRef: list.first(where: { $0.coverRef != nil })?.coverRef,
                songIDs: list.map(\.id)
            ))
        }

        return result
    }

    /// Combined local + downloaded/cached albums (deduplicated) for Home and Library.
    var displayAlbums: [AlbumSummary] {
        var combined = localAlbums
        var seen = Set(combined.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        for album in offlineAlbums {
            let key = album.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen.insert(key).inserted {
                combined.append(album)
            }
        }
        return combined
    }

    func normalizedArtistKey(_ rawName: String) -> String {
        LyricsClient.extractPrimaryArtist(rawName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    func artistCoverRef(forName name: String, localFallback: String?, ymSongs: [Song] = []) -> String? {
        guard isYMActive else { return localFallback }
        let key = normalizedArtistKey(name)
        if let cached = ymArtistCoverCache[key], !cached.isEmpty {
            return cached
        }
        if let fromTrack = ymSongs.first(where: { $0.ymArtistCoverRef != nil })?.ymArtistCoverRef {
            return fromTrack
        }
        return localFallback
    }

    func ensureArtistCoverIfNeeded(name: String, ymArtistId: String?) {
        guard isYMActive, !isOffline else { return }
        let primary = LyricsClient.extractPrimaryArtist(name)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = primary.lowercased()
        guard !key.isEmpty, ymArtistCoverCache[key] == nil, !attemptedArtistCoverKeys.contains(key) else {
            return
        }
        attemptedArtistCoverKeys.insert(key)
        Task { [weak self] in
            guard let cover = await YandexMusicClient.shared.fetchArtistCover(artistId: ymArtistId, name: primary),
                  let self else { return }
            self.ymArtistCoverCache[key] = cover
            self.schedulePersist()
        }
    }

    var localArtists: [ArtistSummary] {
        var grouped: [String: [Song]] = [:]
        for song in localSongs {
            let name = song.artist.isEmpty ? "Неизвестный исполнитель" : song.artist
            grouped[name, default: []].append(song)
        }
        return grouped.keys.sorted().map { name in
            let list = grouped[name] ?? []
            let localCover = list.first(where: { $0.coverRef != nil })?.coverRef
            return ArtistSummary(
                id: "artist:\(name)",
                name: name,
                coverRef: artistCoverRef(forName: name, localFallback: localCover),
                songIDs: list.map(\.id)
            )
        }
    }

    var ymArtists: [ArtistSummary] {
        guard isYMActive else { return [] }
        var grouped: [String: [Song]] = [:]
        for song in songStore.resolve(ymChartIDs + ymLikedIDs) {
            let name = LyricsClient.extractPrimaryArtist(song.artist)
            guard !name.isEmpty else { continue }
            grouped[name, default: []].append(song)
        }
        return grouped.keys.sorted().prefix(20).map { name in
            let list = grouped[name] ?? []
            let aId = list.first(where: { $0.ymArtistId != nil })?.ymArtistId
            let uri = aId.map { "ym_artist:\($0):\(name)" } ?? "ym_artist:\(name)"
            return ArtistSummary(
                id: uri,
                name: name,
                coverRef: artistCoverRef(forName: name, localFallback: list.first?.coverRef, ymSongs: list),
                songIDs: list.map(\.id),
                ymArtistId: aId
            )
        }
    }

    var displayArtists: [ArtistSummary] {
        let local = localArtists
        guard isYMActive else { return local }

        var merged: [ArtistSummary] = []
        var indexByKey: [String: Int] = [:]

        for artist in local {
            let key = normalizedArtistKey(artist.name)
            if let existingIdx = indexByKey[key] {
                var current = merged[existingIdx]
                if current.coverRef == nil, let cov = artist.coverRef {
                    current = ArtistSummary(
                        id: current.id,
                        name: current.name,
                        coverRef: cov,
                        songIDs: current.songIDs + artist.songIDs,
                        ymArtistId: current.ymArtistId ?? artist.ymArtistId
                    )
                    merged[existingIdx] = current
                }
            } else {
                indexByKey[key] = merged.count
                merged.append(artist)
            }
        }

        for artist in ymArtists {
            let key = normalizedArtistKey(artist.name)
            if let existingIdx = indexByKey[key] {
                let existing = merged[existingIdx]
                let prioritizedCover = ymArtistCoverCache[key] ?? artist.coverRef ?? existing.coverRef
                merged[existingIdx] = ArtistSummary(
                    id: artist.ymArtistId != nil ? artist.id : existing.id,
                    name: existing.name,
                    coverRef: prioritizedCover,
                    songIDs: existing.songIDs,
                    ymArtistId: artist.ymArtistId ?? existing.ymArtistId
                )
            } else {
                indexByKey[key] = merged.count
                merged.append(artist)
            }
        }
        return merged
    }

    var visibleYMPlaylists: [Playlist] {
        guard isYMActive else { return [] }
        return ymPlaylists.filter { !ymHidden.contains($0.uri) }
    }

    var hiddenYMPlaylists: [Playlist] {
        guard isYMActive else { return [] }
        var out: [Playlist] = []
        if ymHidden.contains(SpecialURI.ymLiked), let liked = playlist(for: SpecialURI.ymLiked) {
            out.append(liked)
        }
        out.append(contentsOf: ymPlaylists.filter { ymHidden.contains($0.uri) })
        return out
    }

    var allUserPlaylists: [Playlist] {
        let combined = localPlaylists + visibleYMPlaylists
        return sortPlaylists(combined)
    }

    private func sortPlaylists(_ list: [Playlist]) -> [Playlist] {
        let pinnedSet = Set(pinnedPlaylistURIs)
        func effectivePinned(_ p: Playlist) -> Bool {
            if p.isYandex && ymUnpinned.contains(p.uri) { return false }
            return pinnedSet.contains(p.uri) || p.isPinned
        }

        return list.sorted { a, b in
            let pa = effectivePinned(a)
            let pb = effectivePinned(b)
            if pa != pb { return pa && !pb }

            switch librarySortMode {
            case .custom:
                let ia = customPlaylistOrder.firstIndex(of: a.uri) ?? Int.max
                let ib = customPlaylistOrder.firstIndex(of: b.uri) ?? Int.max
                if ia != ib { return ia < ib }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .title:
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .recent:
                return a.updatedAt > b.updatedAt
            }
        }
    }

    func playlist(for uri: String) -> Playlist? {
        switch uri {
        case SpecialURI.wave:
            let subtitle: String
            let desc: String
            if isYandexWaveActive {
                subtitle = "Я.Музыка"
                desc = "Бесконечный поток рекомендаций Яндекс Музыки"
            } else if linkWaveSongIDs.isEmpty {
                subtitle = "Локальная волна"
                desc = "Все локальные треки на устройстве · добавьте ссылку, чтобы переключить на поток"
            } else {
                subtitle = "По ссылке"
                desc = "Временный плейлист для потокового воспроизведения по ссылкам"
            }
            return Playlist(
                uri: SpecialURI.wave,
                kind: .wave,
                title: "Волна",
                subtitle: subtitle,
                descriptionText: desc,
                songIDs: waveSongIDs
            )
        case SpecialURI.liked:
            return Playlist(
                uri: SpecialURI.liked,
                kind: .liked,
                title: "Любимые треки",
                subtitle: "Локальные лайки",
                descriptionText: "Треки, отмеченные сердцем в локальной медиатеке",
                songIDs: localLikedIDs
            )
        case SpecialURI.local:
            return Playlist(
                uri: SpecialURI.local,
                kind: .localLibrary,
                title: "На устройстве",
                subtitle: "Ваши файлы",
                descriptionText: "Аудиофайлы из подключённых папок и загрузок",
                songIDs: localSongIDs
            )
        case SpecialURI.offline:
            return Playlist(
                uri: SpecialURI.offline,
                kind: .offlineDownloads,
                title: "Скачанные треки",
                subtitle: "Офлайн-кэш",
                descriptionText: "Скачанные треки с сохранёнными обложками и текстами песен — доступны без интернета",
                songIDs: offlineDownloadedSongIDs
            )
        case SpecialURI.ymLiked:
            guard isYMActive else { return nil }
            return Playlist(
                uri: SpecialURI.ymLiked,
                kind: .ymLiked,
                title: "Мне нравится",
                subtitle: "Яндекс Музыка",
                descriptionText: "Ваши сохранённые лайки из Яндекс Музыки",
                songIDs: ymLikedIDs,
                ymOwnerUid: ymUser?.uid
            )
        case SpecialURI.ymChart:
            guard isYMActive else { return nil }
            return Playlist(
                uri: SpecialURI.ymChart,
                kind: .ymChart,
                title: "Чарт и новинки",
                subtitle: "Яндекс Музыка",
                descriptionText: "Популярные треки прямо сейчас",
                songIDs: ymChartIDs
            )
        default:
            if uri.hasPrefix(SpecialURI.ymAlbumPrefix) {
                if let cached = ymAlbumPages[uri] { return cached }
                let albumId = String(uri.dropFirst(SpecialURI.ymAlbumPrefix.count))
                return Playlist(uri: uri, kind: .localAlbum, title: "Альбом", subtitle: "Яндекс Музыка", ymKind: albumId)
            }
            if uri.hasPrefix("artist:") || uri.hasPrefix("ym_artist:") {
                let parsed = Self.parseArtistURI(uri)
                let matchingAll = songStore.songs.values
                    .filter { $0.artist.localizedCaseInsensitiveContains(parsed.name) }
                    .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                let localMatching = matchingAll.filter { $0.isLocal }
                let localCover = localMatching.first(where: { $0.coverRef != nil })?.coverRef

                if isYMActive, let brief = ymArtistPages[uri] {
                    let popIDs = brief.popularTracks.map(\.id)
                    let desc = brief.description.isEmpty ? "" : brief.description
                    let prioritizedCover = brief.coverRef
                        ?? artistCoverRef(forName: brief.name, localFallback: localCover ?? matchingAll.first(where: { $0.coverRef != nil })?.coverRef, ymSongs: brief.popularTracks)
                    return Playlist(
                        uri: uri,
                        kind: .localArtist,
                        title: brief.name,
                        subtitle: "Автор",
                        descriptionText: desc,
                        coverRef: prioritizedCover,
                        songIDs: popIDs,
                        ymKind: brief.artistId
                    )
                }

                let songsPool = isYMActive ? matchingAll : localMatching
                let fallbackCover = isYMActive
                    ? (localCover ?? matchingAll.first(where: { $0.coverRef != nil })?.coverRef)
                    : localCover
                return Playlist(
                    uri: uri,
                    kind: .localArtist,
                    title: parsed.name,
                    subtitle: "Автор",
                    coverRef: artistCoverRef(forName: parsed.name, localFallback: fallbackCover, ymSongs: matchingAll),
                    songIDs: songsPool.map(\.id),
                    ymKind: isYMActive ? parsed.artistId : nil
                )
            }
            if uri.hasPrefix(SpecialURI.offlineAlbumPrefix) {
                let title = String(uri.dropFirst(SpecialURI.offlineAlbumPrefix.count))
                let matching = songStore.resolve(offlineDownloadedSongIDs)
                    .filter { $0.album.caseInsensitiveCompare(title) == .orderedSame }
                    .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                return Playlist(
                    uri: uri,
                    kind: .localAlbum,
                    title: title,
                    subtitle: matching.first?.artist ?? "Скачанный альбом",
                    descriptionText: "Доступно офлайн",
                    coverRef: matching.first(where: { $0.coverRef != nil })?.coverRef,
                    songIDs: matching.map(\.id)
                )
            }
            if uri.hasPrefix("album:") {
                let title = String(uri.dropFirst("album:".count))
                let matching = songStore.songs.values
                    .filter { $0.album.caseInsensitiveCompare(title) == .orderedSame }
                    .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                return Playlist(
                    uri: uri,
                    kind: .localAlbum,
                    title: title,
                    subtitle: matching.first?.artist ?? "Альбом",
                    coverRef: matching.first(where: { $0.coverRef != nil })?.coverRef,
                    songIDs: matching.map(\.id)
                )
            }
            return localPlaylists.first(where: { $0.uri == uri })
                ?? ymPlaylists.first(where: { $0.uri == uri })
        }
    }

    // MARK: - Playlist Likes (Local or Yandex Music API)

    func isPlaylistLiked(_ playlist: Playlist) -> Bool {
        if playlist.isYandex && playlist.ymKind != nil {
            return ymLikedPlaylistURIs.contains(playlist.uri)
        }
        return likedPlaylistURIs.contains(playlist.uri)
    }

    func toggleLikePlaylist(_ playlist: Playlist) {
        if playlist.isYandex, let kind = playlist.ymKind {
            guard isYMActive, let uid = ymUser?.uid else {
                showToast("Подключите Яндекс Музыку в Настройках", systemImage: "exclamationmark.triangle", style: .warning)
                return
            }
            let ownerUid = playlist.ymOwnerUid ?? uid
            let currentlyLiked = ymLikedPlaylistURIs.contains(playlist.uri)
            if currentlyLiked {
                ymLikedPlaylistURIs.remove(playlist.uri)
                showToast("Плейлист убран из лайков ЯМ", systemImage: "heart.slash")
                Task { [weak self] in
                    do {
                        try await YandexMusicClient.shared.unlikePlaylist(uid: uid, ownerUid: ownerUid, kind: kind)
                    } catch {
                        guard let self else { return }
                        self.ymLikedPlaylistURIs.insert(playlist.uri)
                        self.showToast("Ошибка API ЯМ: \(error.localizedDescription)", systemImage: "xmark.circle.fill", style: .error)
                    }
                }
            } else {
                ymLikedPlaylistURIs.insert(playlist.uri)
                if !ymPlaylists.contains(where: { $0.uri == playlist.uri }) {
                    ymPlaylists.insert(playlist, at: 0)
                }
                showToast("Плейлист добавлен в Яндекс Музыку", systemImage: "heart.fill", style: .success)
                Task { [weak self] in
                    do {
                        try await YandexMusicClient.shared.likePlaylist(uid: uid, ownerUid: ownerUid, kind: kind)
                    } catch {
                        guard let self else { return }
                        self.ymLikedPlaylistURIs.remove(playlist.uri)
                        self.showToast("Ошибка API ЯМ: \(error.localizedDescription)", systemImage: "xmark.circle.fill", style: .error)
                    }
                }
            }
        } else {
            if likedPlaylistURIs.contains(playlist.uri) {
                likedPlaylistURIs.remove(playlist.uri)
                showToast("Убрано из любимых плейлистов", systemImage: "heart.slash")
            } else {
                likedPlaylistURIs.insert(playlist.uri)
                showToast("Добавлено в любимые плейлисты", systemImage: "heart.fill", style: .success)
            }
            schedulePersist()
        }
    }

    // MARK: - Likes (strictly separated between local and Yandex Music)

    func isLiked(_ song: Song) -> Bool {
        if song.isYandexMusic {
            return ymLikedIDs.contains(song.id)
        }
        return localLikedIDs.contains(song.id)
    }

    func toggleLike(_ song: Song) {
        if song.isYandexMusic {
            guard isYMActive, let uid = ymUser?.uid else {
                showToast("Подключите Яндекс Музыку в Настройках", systemImage: "exclamationmark.triangle", style: .warning)
                return
            }
            let ymId = song.ymId ?? (song.uri.hasPrefix("ym:") ? String(song.uri.dropFirst(3)) : nil)
            guard let ymId, !ymId.isEmpty else { return }

            let currentlyLiked = ymLikedIDs.contains(song.id)
            if currentlyLiked {
                ymLikedIDs.removeAll { $0 == song.id }
                showToast("Убрано из Яндекс · Мне нравится", systemImage: "heart.slash")
                Task { [weak self] in
                    do {
                        try await YandexMusicClient.shared.unlikeTrack(uid: uid, ymId: ymId)
                    } catch {
                        guard let self else { return }
                        if !self.ymLikedIDs.contains(song.id) {
                            self.ymLikedIDs.insert(song.id, at: 0)
                        }
                        self.showToast("Ошибка API ЯМ: \(error.localizedDescription)", systemImage: "xmark.circle.fill", style: .error)
                    }
                }
            } else {
                songStore.upsert(song)
                ymLikedIDs.insert(song.id, at: 0)
                showToast("Добавлено в Яндекс · Мне нравится", systemImage: "heart.fill", style: .success)
                Task { [weak self] in
                    do {
                        try await YandexMusicClient.shared.likeTrack(uid: uid, ymId: ymId)
                    } catch {
                        guard let self else { return }
                        self.ymLikedIDs.removeAll { $0 == song.id }
                        self.showToast("Ошибка API ЯМ: \(error.localizedDescription)", systemImage: "xmark.circle.fill", style: .error)
                    }
                }
            }
            schedulePersist()
        } else {
            if let idx = localLikedIDs.firstIndex(of: song.id) {
                localLikedIDs.remove(at: idx)
                showToast("Убрано из Любимых", systemImage: "heart.slash")
            } else {
                songStore.upsert(song)
                localLikedIDs.insert(song.id, at: 0)
                showToast("Добавлено в Любимые", systemImage: "heart.fill", style: .success)
            }
            schedulePersist()
        }
    }

    // MARK: - Playlist Management (Pin / Hide / Drag & Drop Reorder)

    func isPinned(_ playlist: Playlist) -> Bool {
        if playlist.isYandex && ymUnpinned.contains(playlist.uri) { return false }
        return pinnedPlaylistURIs.contains(playlist.uri) || playlist.isPinned
    }

    func togglePin(playlist: Playlist) {
        let uri = playlist.uri
        if isPinned(playlist) {
            pinnedPlaylistURIs.removeAll { $0 == uri }
            if playlist.isYandex {
                ymUnpinned.insert(uri)
            }
            if let idx = localPlaylists.firstIndex(where: { $0.uri == uri }) {
                localPlaylists[idx].isPinned = false
            }
            showToast("Откреплено", systemImage: "pin.slash")
        } else {
            if !pinnedPlaylistURIs.contains(uri) {
                pinnedPlaylistURIs.insert(uri, at: 0)
            }
            if playlist.isYandex {
                ymUnpinned.remove(uri)
            }
            if let idx = localPlaylists.firstIndex(where: { $0.uri == uri }) {
                localPlaylists[idx].isPinned = true
            }
            showToast("Закреплено сверху", systemImage: "pin.fill", style: .success)
        }
        schedulePersist()
    }

    func toggleHidden(playlistURI uri: String) {
        if ymHidden.contains(uri) {
            ymHidden.remove(uri)
            showToast("Убрано из скрытых", systemImage: "eye", style: .success)
        } else {
            ymHidden.insert(uri)
            pinnedPlaylistURIs.removeAll { $0 == uri }
            showToast("Добавлено в скрытые", systemImage: "eye.slash")
        }
        schedulePersist()
    }

    func deleteOrHide(playlist: Playlist) {
        if playlist.isYandex {
            toggleHidden(playlistURI: playlist.uri)
            return
        } else {
            let removedIndex = localPlaylists.firstIndex(where: { $0.uri == playlist.uri }) ?? 0
            localPlaylists.removeAll { $0.uri == playlist.uri }
            pinnedPlaylistURIs.removeAll { $0 == playlist.uri }
            customPlaylistOrder.removeAll { $0 == playlist.uri }
            lastUndoAction = .restoreLocalPlaylist(playlist, index: removedIndex)
            showToast("Плейлист удалён", systemImage: "trash", duration: 4.5, actionTitle: "Отменить")
        }
        schedulePersist()
    }

    func addSong(_ song: Song, toPlaylistURI uri: String) {
        guard let idx = localPlaylists.firstIndex(where: { $0.uri == uri }) else { return }
        songStore.upsert(song)
        if !localPlaylists[idx].songIDs.contains(song.id) {
            localPlaylists[idx].songIDs.append(song.id)
            localPlaylists[idx].updatedAt = Date()
            schedulePersist()
            showToast("Добавлено в «\(localPlaylists[idx].title)»", systemImage: "checkmark.circle.fill", style: .success)
        } else {
            showToast("Трек уже в «\(localPlaylists[idx].title)»", systemImage: "info.circle", style: .info)
        }
    }

    func removeSong(id songID: String, fromPlaylistURI uri: String) {
        guard let plIdx = localPlaylists.firstIndex(where: { $0.uri == uri }),
              let songIdx = localPlaylists[plIdx].songIDs.firstIndex(of: songID) else { return }
        localPlaylists[plIdx].songIDs.remove(at: songIdx)
        localPlaylists[plIdx].updatedAt = Date()
        schedulePersist()
        lastUndoAction = .restorePlaylistSong(playlistURI: uri, songID: songID, index: songIdx)
        showToast("Удалено из плейлиста", systemImage: "trash", duration: 4.5, actionTitle: "Отменить")
    }

    func moveSongs(from source: IndexSet, to destination: Int, inPlaylistURI uri: String) {
        guard let plIdx = localPlaylists.firstIndex(where: { $0.uri == uri }) else { return }
        localPlaylists[plIdx].songIDs.move(fromOffsets: source, toOffset: destination)
        localPlaylists[plIdx].updatedAt = Date()
        schedulePersist()
    }

    func deduplicatePlaylists() {
        // Deduplicate local playlists by URI and case-insensitive trimmed title (merging unique song IDs).
        var seenLocalURIs = Set<String>()
        var localByTitle: [String: Int] = [:]
        var cleanLocal: [Playlist] = []
        for pl in localPlaylists {
            if !seenLocalURIs.insert(pl.uri).inserted { continue }
            let key = pl.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, let existingIdx = localByTitle[key] {
                var merged = Set(cleanLocal[existingIdx].songIDs)
                for id in pl.songIDs where merged.insert(id).inserted {
                    cleanLocal[existingIdx].songIDs.append(id)
                }
                continue
            }
            if !key.isEmpty {
                localByTitle[key] = cleanLocal.count
            }
            cleanLocal.append(pl)
        }
        localPlaylists = cleanLocal

        // Deduplicate Yandex Music playlists by URI and case-insensitive trimmed title.
        var seenYMURIs = Set<String>()
        var seenYMTitles = Set<String>()
        var cleanYM: [Playlist] = []
        for pl in ymPlaylists {
            if !seenYMURIs.insert(pl.uri).inserted { continue }
            let key = pl.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty && !seenYMTitles.insert(key).inserted { continue }
            cleanYM.append(pl)
        }
        ymPlaylists = cleanYM
    }

    func createLocalPlaylist(title: String, initialSongIDs: [String] = []) -> Playlist {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = trimmed.isEmpty ? "Новый плейлист" : trimmed
        let titleKey = clean.lowercased()
        if let existingIdx = localPlaylists.firstIndex(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == titleKey
        }) {
            if !initialSongIDs.isEmpty {
                var seen = Set(localPlaylists[existingIdx].songIDs)
                for id in initialSongIDs where seen.insert(id).inserted {
                    localPlaylists[existingIdx].songIDs.append(id)
                }
                localPlaylists[existingIdx].updatedAt = Date()
                schedulePersist()
            } else {
                showToast("Плейлист «\(localPlaylists[existingIdx].title)» уже существует", systemImage: "exclamationmark.triangle", style: .warning)
            }
            return localPlaylists[existingIdx]
        }
        let uri = "bloodplayer:pl:\(UUID().uuidString)"
        let pl = Playlist(
            uri: uri,
            kind: .localPlaylist,
            title: clean,
            subtitle: "Локальный плейлист",
            songIDs: initialSongIDs,
            customOrder: localPlaylists.count
        )
        localPlaylists.insert(pl, at: 0)
        schedulePersist()
        return pl
    }

    func renameLocalPlaylist(uri: String, to newTitle: String) {
        guard let idx = localPlaylists.firstIndex(where: { $0.uri == uri }) else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = trimmed.lowercased()
        if localPlaylists.contains(where: {
            $0.uri != uri && $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
        }) {
            showToast("Плейлист с таким названием уже существует", systemImage: "exclamationmark.triangle", style: .warning)
            return
        }
        localPlaylists[idx].title = trimmed
        localPlaylists[idx].updatedAt = Date()
        schedulePersist()
    }

    func movePlaylists(from source: IndexSet, to destination: Int) {
        var ordered = allUserPlaylists.map(\.uri)
        ordered.move(fromOffsets: source, toOffset: destination)
        customPlaylistOrder = ordered
        librarySortMode = .custom

        // Recompute pinned list preserving relative order without losing pins
        let currentPins = Set(pinnedPlaylistURIs)
        pinnedPlaylistURIs = ordered.filter { currentPins.contains($0) && !ymUnpinned.contains($0) }
        schedulePersist()
    }

    // MARK: - Playback Actions

    func playPlaylist(uri: String, songIDs: [String], startAt index: Int = 0, shuffled: Bool = false) {
        guard !songIDs.isEmpty else { return }
        let safeIndex = songIDs.indices.contains(index) ? index : 0

        // Do NOT skip to another track if the selected track is not downloaded while offline
        if isOffline {
            let targetID = songIDs[safeIndex]
            if let song = songStore[targetID], !isAvailableOffline(song) {
                showToast("Нет сети · трек не скачан офлайн", systemImage: "wifi.slash", style: .warning)
                return
            }
        }

        let strictYM = (uri == SpecialURI.wave && waveMode == .yandexMusic && !isOffline)
        queue.load(
            songIDs: songIDs,
            startAt: safeIndex,
            playlistURI: uri,
            shuffled: shuffled,
            forceStrictSequential: strictYM
        )
        if let targetID = queue.currentSongID, let song = songStore[targetID] {
            playSong(song, autoPlay: true)
        }
    }

    func playSong(_ song: Song, autoPlay: Bool = true) {
        // Never skip to the next track when offline and the track is not downloaded locally
        if isOffline && !isAvailableOffline(song) {
            if isPlaying {
                audioEngine.pause()
            }
            showToast("Нет сети · трек не скачан офлайн", systemImage: "wifi.slash", style: .warning)
            return
        }

        fetchTrackGeneration &+= 1
        let gen = fetchTrackGeneration

        songStore.upsert(song)
        currentSongID = song.id
        currentTime = 0
        duration = Double(song.durationMs) / 1000.0
        currentLyrics = nil
        currentArtwork = nil
        nowPlayingBridge.update(
            song: song,
            isPlaying: autoPlay,
            elapsedTime: 0,
            duration: duration,
            artworkImage: nil
        )

        // Push to recents
        recentSongIDs.removeAll { $0 == song.id }
        recentSongIDs.insert(song.id, at: 0)
        if recentSongIDs.count > 50 { recentSongIDs = Array(recentSongIDs.prefix(50)) }
        schedulePersist()

        // Load artwork in background
        Task { [weak self] in
            guard let self else { return }
            let img = await CoverCache.shared.image(for: song.coverRef)
            if self.currentSongID == song.id {
                self.currentArtwork = img
                self.nowPlayingBridge.update(
                    song: song,
                    isPlaying: self.isPlaying,
                    elapsedTime: self.currentTime,
                    duration: self.duration,
                    artworkImage: img
                )
            }
        }

        // Reset stale lyrics; fetch lazily only when the Lyrics tab is open
        lyricsGeneration &+= 1
        currentLyrics = nil
        isLoadingLyrics = false
        if fullscreenMode == .lyrics || (fullscreenMode == .visualizer && visualizerShowLyrics) {
            fetchLyricsForCurrentSong()
        }

        // Fast path: play local or already-downloaded offline file immediately (0 network latency)
        if let localOffline = offlineFileURL(for: song) {
            do {
                try audioEngine.playFile(url: localOffline, autoPlay: autoPlay)
                maybeLoadMoreYMWave()
                return
            } catch {
                // If an offline copy became unreadable, prune and fall back to streaming
                if !song.isLocal {
                    removeOfflineDownload(for: song, showToastOnRemove: false)
                } else {
                    if queue.sourcePlaylistURI == SpecialURI.wave && !queue.rest.isEmpty {
                        showToast("Трек недоступен — пропускаем", systemImage: "forward.fill", style: .warning)
                        playNext()
                    } else {
                        showToast(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", style: .error)
                    }
                    return
                }
            }
        }

        // Resolve and progressively stream remote audio source (protected by a background task)
        Task { [weak self] in
            guard let self else { return }
            #if canImport(UIKit)
            var bgTaskID: UIBackgroundTaskIdentifier = .invalid
            bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "bloodPlayer.loadTrack") {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
            defer {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
            #endif

            do {
                switch song.source {
                case .local:
                    guard let url = song.resolvedURL else { throw URLError(.badURL) }
                    try self.audioEngine.playFile(url: url, autoPlay: autoPlay)

                case .yandexMusic:
                    guard let ymId = song.ymId else { throw YandexMusicError.noDownloadInfo }
                    var targetYmId = ymId
                    if self.ymAntiCensor {
                        if let altId = await YandexMusicClient.shared.findExplicitAlternative(for: song) {
                            guard self.fetchTrackGeneration == gen else { return }
                            targetYmId = altId
                            self.antiCensoredSongIDs.insert(song.id)
                            self.songStore.upsert(song)
                            self.songStore.markExplicit(song.id)
                            self.showToast("Версия без цензуры (Explicit)", systemImage: "e.square.fill", style: .info, duration: 2.2)
                        }
                    }
                    let resolved = try await YandexMusicClient.shared.resolveStream(ymId: targetYmId)
                    guard self.fetchTrackGeneration == gen else { return }
                    if resolved.isLossless {
                        self.songStore.markLossless(song.id)
                        self.schedulePersist()
                    }
                    var played = false
                    var lastErr: Error = YandexMusicError.noDownloadInfo
                    for url in resolved.urls {
                        guard self.fetchTrackGeneration == gen else { return }
                        do {
                            try await self.audioEngine.streamChunkedAndPlay(
                                remoteURL: url,
                                headers: [:],
                                fileExtension: resolved.fileExtension,
                                knownContentLength: nil,
                                useQueryRange: false,
                                expectedDuration: Double(song.durationMs) / 1000.0,
                                autoPlay: autoPlay
                            )
                            played = true
                            break
                        } catch {
                            lastErr = error
                        }
                    }
                    if !played {
                        // Invalidate cache & retry once (handles expired CDN URLs)
                        guard self.fetchTrackGeneration == gen else { return }
                        await YandexMusicClient.shared.invalidateStreamCache(for: targetYmId)
                        let fresh = try await YandexMusicClient.shared.resolveStream(ymId: targetYmId)
                        guard self.fetchTrackGeneration == gen, let freshURL = fresh.urls.first else {
                            throw lastErr
                        }
                        if fresh.isLossless {
                            self.songStore.markLossless(song.id)
                            self.schedulePersist()
                        }
                        try await self.audioEngine.streamChunkedAndPlay(
                            remoteURL: freshURL,
                            headers: [:],
                            fileExtension: fresh.fileExtension,
                            knownContentLength: nil,
                            useQueryRange: false,
                            expectedDuration: Double(song.durationMs) / 1000.0,
                            autoPlay: autoPlay
                        )
                    }

                case .link:
                    guard let rawURL = song.resolvedURL else { throw StreamExtractorError.invalidURL }
                    let stream = try await StreamExtractorClient.shared.resolveStream(
                        baseURL: self.streamBackendURL,
                        targetURL: rawURL.absoluteString,
                        mode: "stream"
                    )
                    guard self.fetchTrackGeneration == gen else { return }
                    do {
                        try await self.audioEngine.streamChunkedAndPlay(
                            remoteURL: stream.audioURL,
                            headers: stream.headers,
                            fileExtension: stream.meta.ext,
                            knownContentLength: stream.contentLength,
                            useQueryRange: stream.useYouTubeChunkedRange,
                            expectedDuration: Double(stream.meta.duration_ms ?? song.durationMs) / 1000.0,
                            autoPlay: autoPlay
                        )
                    } catch {
                        // Retry once after invalidating cached YouTube URL (e.g. Wi-Fi <-> LTE IP change -> 403)
                        guard self.fetchTrackGeneration == gen else { return }
                        await StreamExtractorClient.shared.invalidateYouTubeCache(for: rawURL.absoluteString)
                        let fresh = try await StreamExtractorClient.shared.resolveStream(
                            baseURL: self.streamBackendURL,
                            targetURL: rawURL.absoluteString,
                            mode: "stream"
                        )
                        guard self.fetchTrackGeneration == gen else { return }
                        try await self.audioEngine.streamChunkedAndPlay(
                            remoteURL: fresh.audioURL,
                            headers: fresh.headers,
                            fileExtension: fresh.meta.ext,
                            knownContentLength: fresh.contentLength,
                            useQueryRange: fresh.useYouTubeChunkedRange,
                            expectedDuration: Double(fresh.meta.duration_ms ?? song.durationMs) / 1000.0,
                            autoPlay: autoPlay
                        )
                    }
                }

                // Trigger infinite My Wave prefetch & warm next YM track stream URL
                self.maybeLoadMoreYMWave()
                self.prefetchNextYandexTrackIfNeeded()
            } catch {
                guard self.fetchTrackGeneration == gen else { return }
                // Never auto-skip to the next track when a remote track cannot be loaded from network
                if self.isPlaying {
                    self.audioEngine.pause()
                } else {
                    self.isPlaying = false
                    self.nowPlayingBridge.update(
                        song: self.currentSong,
                        isPlaying: false,
                        elapsedTime: self.currentTime,
                        duration: self.duration,
                        artworkImage: self.currentArtwork
                    )
                }
                if self.isOffline || error is URLError {
                    self.showToast("Нет сети · трек не скачан офлайн", systemImage: "wifi.slash", style: .warning)
                } else {
                    self.showToast(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", style: .error)
                }
            }
        }
    }

    private func prefetchNextYandexTrackIfNeeded() {
        guard !dataSaver,
              !isOffline,
              let nextID = queue.peekNext(),
              let nextSong = songStore[nextID],
              nextSong.isYandexMusic,
              offlineFileURL(for: nextSong) == nil,
              let nextYmId = nextSong.ymId else {
            return
        }
        Task {
            await YandexMusicClient.shared.prefetchStream(ymId: nextYmId)
        }
    }

    func playOrResume() {
        if isPlaying { return }
        if audioEngine.hasLoadedAudio {
            resume()
        } else if let song = currentSong {
            playSong(song, autoPlay: true)
        } else if let firstID = queue.currentSongID ?? waveSongIDs.first ?? localSongIDs.first,
                  let song = songStore[firstID] {
            playSong(song, autoPlay: true)
        }
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else if currentSongID != nil {
            if !audioEngine.hasLoadedAudio {
                if let song = currentSong {
                    playSong(song, autoPlay: true)
                    return
                }
            }
            resume()
        } else if let firstID = queue.currentSongID ?? waveSongIDs.first ?? localSongIDs.first,
                  let song = songStore[firstID] {
            playSong(song, autoPlay: true)
        }
    }

    func pause() {
        audioEngine.pause()
    }

    func resume() {
        audioEngine.resume()
    }

    func seek(to seconds: TimeInterval) {
        audioEngine.seek(to: seconds)
        nowPlayingBridge.update(
            song: currentSong,
            isPlaying: isPlaying,
            elapsedTime: seconds,
            duration: duration,
            artworkImage: currentArtwork
        )
    }

    func playNext() {
        if isOffline, let peekID = queue.peekNext(), let candidate = songStore[peekID], !isAvailableOffline(candidate) {
            if isPlaying {
                audioEngine.pause()
            }
            showToast("Нет сети · следующий трек не скачан", systemImage: "wifi.slash", style: .warning)
            return
        }
        if let nextID = queue.moveNext(), let song = songStore[nextID] {
            playSong(song, autoPlay: true)
            maybeLoadMoreYMWave()
        }
    }

    func playPrevious() {
        if currentTime > 3.5 {
            seek(to: 0)
            return
        }
        if let prevID = queue.movePrevious(), let song = songStore[prevID] {
            playSong(song, autoPlay: true)
        }
    }

    func toggleShuffle() {
        if queue.sourcePlaylistURI == SpecialURI.wave && isYandexWaveActive {
            queue.setShuffled(false, forceDisabled: true)
            return
        }
        queue.setShuffled(!queue.isShuffled)
    }

    func cycleRepeat() {
        queue.repeatMode = queue.repeatMode.next
    }

    func enqueueNext(_ song: Song) {
        songStore.upsert(song)
        queue.enqueueNext(song.id)
        showToast("Добавлено в очередь", systemImage: "text.insert", style: .success)
    }

    // MARK: - Queue Editing (Manual & Upcoming)

    func playManualQueueItem(at index: Int) {
        guard let id = queue.playManual(at: index), let song = songStore[id] else { return }
        playSong(song, autoPlay: true)
    }

    func removeManualQueueItem(at index: Int) {
        guard let removed = queue.removeManual(at: index) else { return }
        lastUndoAction = .restoreManualQueue(songID: removed, index: index)
        showToast("Удалено из очереди", systemImage: "trash", duration: 4.5, actionTitle: "Отменить")
    }

    func moveManualQueueItems(from source: IndexSet, to destination: Int) {
        queue.moveManual(from: source, to: destination)
    }

    func clearManualQueue() {
        queue.clearManual()
        showToast("Ручная очередь очищена", systemImage: "trash")
    }

    func removeUpcomingQueueItem(at offset: Int) {
        guard let removed = queue.removeUpcoming(at: offset) else { return }
        lastUndoAction = .restoreUpcomingQueue(songID: removed, offset: offset)
        showToast("Удалено из очереди", systemImage: "trash", duration: 4.5, actionTitle: "Отменить")
    }

    func moveUpcomingQueueItems(from source: IndexSet, to destination: Int) {
        queue.moveUpcoming(from: source, to: destination)
    }

    private func handleTrackFinished(gaplessAlreadyStarted: Bool) {
        if gaplessAlreadyStarted, let nextID = queue.moveNext(), let song = songStore[nextID] {
            songStore.upsert(song)
            currentSongID = song.id
            currentLyrics = nil
            currentArtwork = nil
            let dur = audioEngine.duration > 0 ? audioEngine.duration : Double(song.durationMs) / 1000.0
            duration = dur
            nowPlayingBridge.update(
                song: song,
                isPlaying: isPlaying,
                elapsedTime: 0,
                duration: dur,
                artworkImage: nil
            )
            Task { [weak self] in
                guard let self else { return }
                let img = await CoverCache.shared.image(for: song.coverRef)
                if self.currentSongID == song.id {
                    self.currentArtwork = img
                    self.nowPlayingBridge.update(
                        song: song,
                        isPlaying: self.isPlaying,
                        elapsedTime: self.currentTime,
                        duration: self.duration,
                        artworkImage: img
                    )
                }
            }
            lyricsGeneration &+= 1
            currentLyrics = nil
            isLoadingLyrics = false
            if fullscreenMode == .lyrics || (fullscreenMode == .visualizer && visualizerShowLyrics) {
                fetchLyricsForCurrentSong()
            }
            maybeLoadMoreYMWave()
            return
        }
        playNext()
    }

    // MARK: - Equalizer Controls

    func setEqEnabled(_ enabled: Bool) {
        eqEnabled = enabled
        audioEngine.applyEQ(enabled: eqEnabled, bands: eqBands)
        schedulePersist()
    }

    func setEqBand(index: Int, gain: Float) {
        guard eqBands.indices.contains(index) else { return }
        eqBands[index] = max(EqFrequencies.minGain, min(EqFrequencies.maxGain, gain))
        eqPreset = .custom
        audioEngine.applyEQ(enabled: eqEnabled, bands: eqBands)
        schedulePersist()
    }

    func applyEqPreset(_ preset: EqPreset) {
        eqPreset = preset
        if preset != .custom {
            eqBands = preset.gains
            audioEngine.applyEQ(enabled: eqEnabled, bands: eqBands)
        }
        schedulePersist()
    }

    func setGapless(_ enabled: Bool) {
        gaplessEnabled = enabled
        audioEngine.setGaplessEnabled(enabled)
        schedulePersist()
    }

    func updateSpectrumState() {
        let active = shadersEnabled && isFullscreenPlayerPresented && !effectiveBatterySaver && isAppActive
        audioEngine.setSpectrumEnabled(active)
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        updateSpectrumState()
    }

    func setShadersEnabled(_ enabled: Bool) {
        shadersEnabled = enabled
        updateSpectrumState()
        if !enabled && fullscreenMode == .visualizer {
            fullscreenMode = .artwork
        }
        schedulePersist()
    }

    func setBatterySaver(_ enabled: Bool) {
        batterySaver = enabled
        updateSpectrumState()
        schedulePersist()
    }

    func setDataSaver(_ enabled: Bool) {
        dataSaver = enabled
        Task { await YandexMusicClient.shared.setDataSaver(enabled) }
        schedulePersist()
    }

    func setAppTheme(_ theme: AppTheme) {
        appTheme = theme
        schedulePersist()
    }

    func refreshChartIfStale(force: Bool = false) async {
        guard isYMActive, !isOffline else { return }
        if !force, let last = lastChartRefresh, Date().timeIntervalSince(last) < 15 * 60 {
            return
        }
        if let chartSongs = try? await YandexMusicClient.shared.fetchChartTracks(), !chartSongs.isEmpty {
            songStore.upsertAll(chartSongs)
            self.ymChartIDs = chartSongs.map(\.id)
            self.lastChartRefresh = Date()
            schedulePersist()
        }
    }

    func setYMAntiCensor(_ enabled: Bool) {
        ymAntiCensor = enabled
        if !enabled {
            antiCensoredSongIDs.removeAll()
        }
        schedulePersist()
    }

    // MARK: - Wave Switching & Yandex My Wave

    func switchWaveMode(to mode: WaveMode) {
        guard mode != waveMode else { return }
        if mode == .yandexMusic && !isYMActive { return }

        waveGeneration &+= 1 // Cancel any in-flight responses from the previous mode
        waveMode = mode

        if mode == .yandexMusic {
            queue.setShuffled(false, forceDisabled: true)
            ymWaveSeen.removeAll()
            ymWaveSongIDs = []
            waveSourceMode = .yandexMusic
            Task { await loadYandexWave(append: false, autoPlay: false) }
        } else {
            // Ensure Globe ("По ссылке") list never contains Yandex tracks
            linkWaveSongIDs = linkWaveSongIDs.filter { !$0.hasPrefix("ym:") }
            waveSourceMode = .link
        }
        schedulePersist()
    }

    func clearLinkWave() {
        linkWaveSongIDs = []
        waveSourceMode = .link
        schedulePersist()
        showToast("Переключено на локальную волну", systemImage: "waveform", style: .info)
    }

    func loadYandexWave(append: Bool, autoPlay: Bool) async {
        guard isYMActive else { return }
        if append && isLoadingMoreWave { return }

        if !append {
            waveGeneration &+= 1
            ymWaveSeen.removeAll()
        }
        let gen = waveGeneration
        isLoadingMoreWave = true
        defer { if waveGeneration == gen { isLoadingMoreWave = false } }

        let lastYmId: String? = append
            ? ymWaveSongIDs.last.flatMap { songStore[$0]?.ymId }
            : nil

        do {
            let incoming = try await YandexMusicClient.shared.fetchMyWave(queueLastTrackID: lastYmId)
            guard waveGeneration == gen else { return } // Drop stale responses

            var uniqueSongs: [Song] = []
            for song in incoming {
                let key = song.ymId ?? song.id
                guard !ymWaveSeen.contains(key) else { continue }
                ymWaveSeen.insert(key)
                songStore.upsert(song)
                uniqueSongs.append(song)
            }

            let newIDs = uniqueSongs.map(\.id)
            if append {
                var existing = Set(ymWaveSongIDs)
                for id in newIDs where !existing.contains(id) {
                    existing.insert(id)
                    ymWaveSongIDs.append(id)
                }
                if queue.sourcePlaylistURI == SpecialURI.wave && waveMode == .yandexMusic {
                    queue.appendUnique(newIDs)
                }
            } else {
                ymWaveSongIDs = newIDs
                waveSourceMode = .yandexMusic
                if autoPlay, let first = uniqueSongs.first {
                    playPlaylist(uri: SpecialURI.wave, songIDs: newIDs, startAt: 0, shuffled: false)
                    currentSongID = first.id
                }
            }
            schedulePersist()
        } catch {
            guard waveGeneration == gen else { return }
            if !append {
                showToast("Не удалось загрузить Мою волну", systemImage: "exclamationmark.triangle", style: .error)
            }
        }
    }

    private func maybeLoadMoreYMWave() {
        guard isYandexWaveActive,
              queue.sourcePlaylistURI == SpecialURI.wave,
              queue.rest.count <= 2 else {
            return
        }
        Task { await loadYandexWave(append: true, autoPlay: false) }
    }

    // MARK: - Yandex Music Auth & Sync

    func setYandexModuleEnabled(_ enabled: Bool) {
        ymEnabled = enabled
        if !enabled {
            // Keep Keychain token and ymUser intact so re-enabling works instantly.
            // `isYMActive` is `ymEnabled && ymUser != nil`, so all YM UI stays hidden.
            if waveMode == .yandexMusic { waveMode = .link }
            schedulePersist()
        } else {
            schedulePersist()
            if ymUser != nil {
                Task { await syncYandexMusic() }
            } else {
                Task { await restoreYandexSessionFromKeychain() }
            }
        }
    }

    func restoreYandexSessionFromKeychain() async {
        let savedToken = KeychainStore.load(.yandexMusicToken)
        let clientHasToken = await YandexMusicClient.shared.hasSavedToken()
        guard !(savedToken ?? "").isEmpty || clientHasToken else { return }

        do {
            let user = try await YandexMusicClient.shared.fetchAccountStatus(overrideToken: savedToken)
            self.ymUser = user
            schedulePersist()
            await syncYandexMusic()
        } catch YandexMusicError.httpStatus(401) {
            showToast("Токен Яндекс Музыки устарел — войдите снова", systemImage: "exclamationmark.triangle", style: .warning, duration: 4.5)
        } catch {
            // Keep saved token intact on transient/offline network failures
        }
    }

    func connectYandexMusic(rawTokenOrURL: String) async {
        let token = Self.extractOAuthToken(from: rawTokenOrURL)
        guard !token.isEmpty else {
            showToast("Введите корректный токен Яндекс Музыки", systemImage: "exclamationmark.triangle", style: .error)
            return
        }
        do {
            // Validate token directly first, then persist to Keychain
            let user = try await YandexMusicClient.shared.fetchAccountStatus(overrideToken: token)
            KeychainStore.save(token, for: .yandexMusicToken)
            ymEnabled = true
            ymUser = user
            showToast("Подключён аккаунт: \(user.shownName)", systemImage: "checkmark.circle.fill", style: .success)
            schedulePersist()
            await syncYandexMusic()
        } catch {
            KeychainStore.delete(.yandexMusicToken)
            showToast(
                "Ошибка авторизации ЯМ: \(error.localizedDescription) (длина токена: \(token.count))",
                systemImage: "xmark.circle.fill",
                style: .error,
                duration: 5.0
            )
        }
    }

    func signOutYandexMusic() {
        KeychainStore.delete(.yandexMusicToken)
        Task { await YandexMusicClient.shared.setSessionToken(nil) }
        ymUser = nil
        ymLikedIDs = []
        ymPlaylists = []
        ymChartIDs = []
        ymLikedPlaylistURIs = []
        ymArtistPages = [:]
        ymAlbumPages = [:]
        ymArtistCoverCache = [:]
        attemptedArtistCoverKeys.removeAll()
        if waveMode == .yandexMusic { waveMode = .link }
        showToast("Вы вышли из Яндекс Музыки", systemImage: "rectangle.portrait.and.arrow.right")
        schedulePersist()
    }

    func syncYandexMusic() async {
        guard isYMActive, !isOffline, let uid = ymUser?.uid else { return }
        syncGeneration &+= 1
        let gen = syncGeneration

        var errors: [String] = []

        // 1. User playlists + liked playlists (preserving cached songIDs & offline playlists)
        do {
            let ownPlaylists = try await YandexMusicClient.shared.fetchUserPlaylists(uid: uid)
            guard syncGeneration == gen else { return }
            let likedPlaylists = (try? await YandexMusicClient.shared.fetchLikedPlaylists(uid: uid)) ?? []
            guard syncGeneration == gen else { return }

            let existingByURI = Dictionary(uniqueKeysWithValues: ymPlaylists.map { ($0.uri, $0) })
            var merged: [Playlist] = []
            var seenURIs = Set<String>()
            for var pl in ownPlaylists + likedPlaylists {
                guard seenURIs.insert(pl.uri).inserted else { continue }
                if pl.songIDs.isEmpty, let old = existingByURI[pl.uri], !old.songIDs.isEmpty {
                    pl.songIDs = old.songIDs
                }
                merged.append(pl)
            }
            // Keep any previously cached playlist that still has offline-downloaded tracks
            for old in ymPlaylists where !seenURIs.contains(old.uri) {
                if old.songIDs.contains(where: { offlineFiles[$0] != nil }) {
                    merged.append(old)
                }
            }
            self.ymPlaylists = merged
            self.ymLikedPlaylistURIs = Set(likedPlaylists.map(\.uri))
        } catch {
            errors.append("плейлисты: \(error.localizedDescription)")
        }

        // 2. Liked tracks (progressive chunked loading — first 50 appear immediately, no 150 cap!)
        do {
            let likedTrackIDs = try await YandexMusicClient.shared.fetchLikedTrackIDs(uid: uid)
            guard syncGeneration == gen else { return }
            if !likedTrackIDs.isEmpty {
                try await YandexMusicClient.shared.fetchTracksBatchChunked(
                    ids: likedTrackIDs,
                    firstChunkSize: 50,
                    chunkSize: 100
                ) { [weak self] isFirst, chunk in
                    await self?.applyLikedTracksChunk(chunk, isFirst: isFirst, generation: gen)
                }
            } else {
                self.ymLikedIDs = []
            }
        } catch {
            errors.append("лайки: \(error.localizedDescription)")
        }

        // 3. Chart / New & Popular
        do {
            let chartSongs = try await YandexMusicClient.shared.fetchChartTracks()
            guard syncGeneration == gen else { return }
            songStore.upsertAll(chartSongs)
            self.ymChartIDs = chartSongs.map(\.id)
            self.lastChartRefresh = Date()
        } catch {
            errors.append("чарт: \(error.localizedDescription)")
        }

        guard syncGeneration == gen else { return }
        deduplicatePlaylists()
        schedulePersist()

        if errors.isEmpty {
            showToast("Яндекс Музыка синхронизирована", systemImage: "checkmark.circle.fill", style: .success)
        } else if !isOffline {
            showToast("Ошибка ЯМ (\(errors.joined(separator: "; ")))", systemImage: "exclamationmark.triangle", style: .warning, duration: 5.0)
        }
    }

    private func applyLikedTracksChunk(_ chunk: [Song], isFirst: Bool, generation gen: UInt64) {
        guard syncGeneration == gen else { return }
        songStore.upsertAll(chunk)
        let ids = chunk.map(\.id)
        if isFirst {
            ymLikedIDs = ids
        } else {
            ymLikedIDs.append(contentsOf: ids)
        }
    }

    static func parseArtistURI(_ uri: String) -> (artistId: String?, name: String) {
        if uri.hasPrefix("ym_artist:") {
            let tail = String(uri.dropFirst("ym_artist:".count))
            if let colon = tail.firstIndex(of: ":") {
                let maybeId = String(tail[..<colon])
                let name = String(tail[tail.index(after: colon)...])
                if !maybeId.isEmpty && maybeId.allSatisfy(\.isNumber) && !name.isEmpty {
                    return (artistId: maybeId, name: name)
                }
            }
            return (artistId: nil, name: tail)
        }
        if uri.hasPrefix("artist:") {
            return (artistId: nil, name: String(uri.dropFirst("artist:".count)))
        }
        return (artistId: nil, name: uri)
    }

    func loadPlaylistTracksIfNeeded(uri: String) async {
        // 1. Yandex Music Playlist (uses cached tracks seamlessly when offline)
        if uri.hasPrefix(SpecialURI.ymPlaylistPrefix),
           let uid = ymUser?.uid,
           let pl = ymPlaylists.first(where: { $0.uri == uri }),
           let kind = pl.ymKind {
            if isOffline && !pl.songIDs.isEmpty {
                return
            }
            playlistGeneration &+= 1
            let gen = playlistGeneration
            let ownerUid = pl.ymOwnerUid ?? uid
            loadingDetailURIs.insert(uri)
            defer { loadingDetailURIs.remove(uri) }

            do {
                let songs = try await YandexMusicClient.shared.fetchPlaylistTracks(uid: ownerUid, kind: kind)
                guard playlistGeneration == gen else { return }
                songStore.upsertAll(songs)
                if let currentIdx = ymPlaylists.firstIndex(where: { $0.uri == uri }) {
                    ymPlaylists[currentIdx].songIDs = songs.map(\.id)
                }
                schedulePersist()
            } catch {
                if pl.songIDs.isEmpty {
                    showToast("Ошибка загрузки плейлиста", systemImage: "exclamationmark.triangle", style: .warning)
                }
            }
            return
        }

        // 2. Yandex Music Album
        if uri.hasPrefix(SpecialURI.ymAlbumPrefix) {
            if let existing = ymAlbumPages[uri], !existing.songIDs.isEmpty { return }
            guard isYMActive, !isOffline else { return }
            let albumId = String(uri.dropFirst(SpecialURI.ymAlbumPrefix.count))
            loadingDetailURIs.insert(uri)
            defer { loadingDetailURIs.remove(uri) }

            do {
                let data = try await YandexMusicClient.shared.fetchAlbumTracks(albumId: albumId)
                songStore.upsertAll(data.tracks)
                let yearStr = data.year.map { " · \($0)" } ?? ""
                ymAlbumPages[uri] = Playlist(
                    uri: uri,
                    kind: .localAlbum,
                    title: data.title,
                    subtitle: "\(data.artist)\(yearStr)",
                    descriptionText: "\(data.artist)\(yearStr)",
                    coverRef: data.coverRef,
                    songIDs: data.tracks.map(\.id),
                    ymKind: albumId
                )
                schedulePersist()
            } catch {
                showToast("Ошибка загрузки альбома", systemImage: "exclamationmark.triangle", style: .warning)
            }
            return
        }

        // 3. Artist page enriched from Yandex Music `/artists/<id>/brief-info`
        if uri.hasPrefix("ym_artist:") || uri.hasPrefix("artist:") {
            guard isYMActive, !isOffline, ymArtistPages[uri] == nil else { return }
            let parsed = Self.parseArtistURI(uri)
            loadingDetailURIs.insert(uri)
            defer { loadingDetailURIs.remove(uri) }

            let artistId: String?
            if let id = parsed.artistId {
                artistId = id
            } else {
                artistId = await YandexMusicClient.shared.searchArtistId(named: parsed.name)
            }
            guard let artistId, !artistId.isEmpty else { return }

            do {
                let brief = try await YandexMusicClient.shared.fetchArtistBriefInfo(artistId: artistId)
                songStore.upsertAll(brief.popularTracks)
                ymArtistPages[uri] = brief
                if let cover = brief.coverRef, !cover.isEmpty {
                    let briefKey = normalizedArtistKey(brief.name)
                    let parsedKey = normalizedArtistKey(parsed.name)
                    if !briefKey.isEmpty { ymArtistCoverCache[briefKey] = cover }
                    if !parsedKey.isEmpty { ymArtistCoverCache[parsedKey] = cover }
                    schedulePersist()
                }
            } catch {
                // Keep local artist view silently if YM API unavailable
            }
        }
    }

    static func extractOAuthToken(from input: String) -> String {
        var cleaned = input
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))

        // Decode percent-encoding up to 2 passes so `access_token%3D...` and double-encoded URLs also match
        for _ in 0..<2 {
            if cleaned.contains("%"),
               let decoded = cleaned.removingPercentEncoding,
               !decoded.isEmpty,
               decoded != cleaned {
                cleaned = decoded
            }
        }

        // Support full redirect URL (fragment #access_token=... / query ?access_token=... / token=..., case-insensitive)
        for key in ["access_token=", "token="] {
            if let range = cleaned.range(of: key, options: .caseInsensitive) {
                let tail = cleaned[range.upperBound...]
                cleaned = String(tail.prefix(while: {
                    $0 != "&" && $0 != "#" && $0 != "?" && $0 != "\"" && $0 != "'" && !$0.isWhitespace
                }))
                break
            }
        }

        cleaned = cleaned
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))

        // Strip accidental "OAuth " or "Bearer " prefix
        for prefix in ["OAuth ", "oauth ", "Bearer ", "bearer "] {
            if cleaned.lowercased().hasPrefix(prefix.lowercased()) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }

        // If a Yandex token (`y0_...`) is embedded in surrounding text, extract it cleanly
        if let range = cleaned.range(of: #"y0_[A-Za-z0-9_-]+"#, options: .regularExpression) {
            return String(cleaned[range])
        }

        // Keep only valid ASCII token characters (strips zero-width spaces, BOM, smart quotes, newlines)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-.")
        return String(cleaned.unicodeScalars.filter { allowed.contains($0) })
    }

    // MARK: - Local Library

    private func refreshActiveScopedFolders() {
        for url in activeScopedFolderURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedFolderURLs.removeAll()

        var refreshedBookmarks: [Data] = []
        var changed = false

        for bookmark in localFolderBookmarks {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                refreshedBookmarks.append(bookmark)
                continue
            }

            if url.startAccessingSecurityScopedResource() {
                activeScopedFolderURLs.append(url)
            }

            if isStale, let renewed = try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil) {
                refreshedBookmarks.append(renewed)
                changed = true
            } else {
                refreshedBookmarks.append(bookmark)
            }
        }

        if changed {
            localFolderBookmarks = refreshedBookmarks
            schedulePersist()
        }
    }

    func addLocalFolder(url: URL) {
        let folderName = url.lastPathComponent
        showToast("Добавляю папку «\(folderName)»...", systemImage: "folder.fill")

        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }

        let savedBookmark: Data?
        if let minimal = try? url.bookmarkData(
            options: [.minimalBookmark],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            savedBookmark = minimal
        } else if let standard = try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            savedBookmark = standard
        } else {
            savedBookmark = nil
        }

        if let bookmark = savedBookmark {
            if !localFolderBookmarks.contains(bookmark) {
                localFolderBookmarks.append(bookmark)
            }
            refreshActiveScopedFolders()
            schedulePersist()
            Task { await rescanLocalLibrary(showToastOnComplete: true) }
        } else {
            // Fallback when the provider refuses persistent bookmarks (e.g., sideloaded restriction):
            // copy supported audio files inside Documents/Imported/<folderName>/ while the security scope is open.
            let supported: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "caf", "ogg"]
            let fm = FileManager.default
            var copied = 0
            if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                let targetDir = docs
                    .appendingPathComponent("Imported", isDirectory: true)
                    .appendingPathComponent(folderName, isDirectory: true)
                try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

                var audioURLs: [URL] = []
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in enumerator {
                        if supported.contains(fileURL.pathExtension.lowercased()) {
                            audioURLs.append(fileURL)
                        }
                    }
                }

                for fileURL in audioURLs {
                    let dest = targetDir.appendingPathComponent(fileURL.lastPathComponent)
                    do {
                        if fm.fileExists(atPath: dest.path) {
                            try fm.removeItem(at: dest)
                        }
                        try fm.copyItem(at: fileURL, to: dest)
                        copied += 1
                    } catch {
                        continue
                    }
                }
            }

            if copied > 0 {
                showToast("Импортировано из «\(folderName)»: \(copied)", systemImage: "checkmark.circle.fill", style: .success)
                Task { await rescanLocalLibrary(showToastOnComplete: false) }
            } else {
                showToast("Не удалось сохранить доступ к папке «\(folderName)». Попробуйте «Импортировать аудиофайлы».", systemImage: "exclamationmark.triangle", style: .error, duration: 5.0)
            }
        }
    }

    func importAudioFiles(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let downloadsDir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        var imported = 0
        for url in urls {
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            let dest = downloadsDir.appendingPathComponent(url.lastPathComponent)
            do {
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: url, to: dest)
                imported += 1
            } catch {
                continue
            }
        }

        if imported > 0 {
            showToast("Импортировано треков: \(imported)", systemImage: "checkmark.circle.fill", style: .success)
            Task { await rescanLocalLibrary(showToastOnComplete: false) }
        } else {
            showToast("Не удалось импортировать выбранные файлы", systemImage: "exclamationmark.triangle", style: .error)
        }
    }

    func removeLocalFolder(at index: Int) {
        guard localFolderBookmarks.indices.contains(index) else { return }
        localFolderBookmarks.remove(at: index)
        refreshActiveScopedFolders()
        schedulePersist()
        Task { await rescanLocalLibrary(showToastOnComplete: false) }
    }

    func rescanLocalLibrary(showToastOnComplete: Bool = true) async {
        let songs = await LocalLibraryScanner.shared.scanFolders(bookmarks: localFolderBookmarks)
        songStore.upsertAll(songs)
        localSongIDs = songs.map(\.id)
        if showToastOnComplete {
            showToast("Найдено локальных треков: \(songs.count)", systemImage: "folder.fill", style: .success)
        }
        schedulePersist()
    }

    func clearAllCaches() async {
        audioEngine.clearStreamCache()
        await CoverCache.shared.clearAll()
        refreshStorageSizes()
        showToast("Кэш потоков и обложек очищен", systemImage: "trash", style: .success)
    }

    // MARK: - Offline Downloads (Persistent for Background & Offline Listening)

    func offlineFileURL(for song: Song) -> URL? {
        if song.isLocal {
            return song.resolvedURL
        }
        guard let filename = offlineFiles[song.id] else { return nil }
        let url = offlineDir.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func isDownloadedOffline(_ song: Song) -> Bool {
        guard !song.isLocal else { return true }
        return offlineFileURL(for: song) != nil
    }

    func downloadedCount(in playlist: Playlist) -> Int {
        songStore.resolve(playlist.songIDs).filter { !$0.isLocal && isDownloadedOffline($0) }.count
    }

    func isPlaylistDownloaded(_ playlist: Playlist) -> Bool {
        let remote = songStore.resolve(playlist.songIDs).filter { !$0.isLocal }
        guard !remote.isEmpty else { return false }
        return remote.allSatisfy { isDownloadedOffline($0) }
    }

    func refreshStorageSizes() {
        refreshOfflineStorageBytes()
        refreshCacheStorageBytes()
    }

    private func refreshOfflineStorageBytes() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let offlineCovers = appSupport.appendingPathComponent("bloodPlayer/offline_covers", isDirectory: true)
        let lyricsCache = appSupport.appendingPathComponent("bloodPlayer/lyrics_cache", isDirectory: true)
        offlineStorageTotalBytes = Self.directorySize(at: offlineDir)
            + Self.directorySize(at: offlineCovers)
            + Self.directorySize(at: lyricsCache)
    }

    func refreshCacheStorageBytes() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let bpCache = caches.appendingPathComponent("bloodPlayer", isDirectory: true)
        cacheStorageTotalBytes = Self.directorySize(at: bpCache)
    }

    func offlineStorageBytes() -> Int64 {
        Self.directorySize(at: offlineDir)
    }

    private static func directorySize(at dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true,
                  let size = vals.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    private func offlineFilename(for song: Song, ext: String) -> String {
        let digest = SHA256.hash(data: Data(song.id.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        let safeExt = ext.isEmpty ? "m4a" : ext
        return "\(hex).\(safeExt)"
    }

    private func performOfflineDownload(for song: Song) async throws {
        guard !song.isLocal else { return }
        if offlineFileURL(for: song) != nil { return }

        // Pin cover in protected offline cover store (survives iOS Caches purge & clearAll)
        await CoverCache.shared.pinOffline(for: song.coverRef)
        // Prefetch & cache lyrics in background so karaoke/lyrics work offline too
        let lyricsTitle = song.title
        let lyricsArtist = song.artist
        Task.detached(priority: .utility) {
            _ = await LyricsClient.shared.fetchLyrics(rawTitle: lyricsTitle, rawArtist: lyricsArtist)
        }

        switch song.source {
        case .local:
            return
        case .yandexMusic:
            songStore.upsert(song)
            guard let ymId = song.ymId else { throw YandexMusicError.noDownloadInfo }
            var targetYmId = ymId
            if ymAntiCensor, let altId = await YandexMusicClient.shared.findExplicitAlternative(for: song) {
                targetYmId = altId
                antiCensoredSongIDs.insert(song.id)
                songStore.markExplicit(song.id)
            }
            let resolved = try await YandexMusicClient.shared.resolveStream(ymId: targetYmId)
            guard let streamURL = resolved.urls.first else { throw YandexMusicError.noDownloadInfo }
            if resolved.isLossless {
                songStore.markLossless(song.id)
            }
            let (tempURL, resp) = try await URLSession.shared.download(for: URLRequest(url: streamURL))
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tempURL)
                throw URLError(.badServerResponse)
            }
            let filename = offlineFilename(for: song, ext: resolved.fileExtension)
            let dest = offlineDir.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tempURL, to: dest)
            offlineFiles[song.id] = filename
            refreshOfflineStorageBytes()
            schedulePersist()

        case .link:
            guard let rawURL = song.resolvedURL else { throw StreamExtractorError.invalidURL }
            let stream = try await StreamExtractorClient.shared.resolveStream(
                baseURL: streamBackendURL,
                targetURL: rawURL.absoluteString,
                mode: "download"
            )
            let tempURL = try await StreamExtractorClient.shared.downloadToTempFile(stream: stream)
            let filename = offlineFilename(for: song, ext: stream.meta.ext)
            let dest = offlineDir.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tempURL, to: dest)
            offlineFiles[song.id] = filename
            refreshOfflineStorageBytes()
            schedulePersist()
        }
    }

    func downloadSongOffline(_ song: Song) {
        guard !song.isLocal, !isDownloadedOffline(song), !downloadingSongIDs.contains(song.id) else { return }
        downloadingSongIDs.insert(song.id)
        Task { [weak self] in
            guard let self else { return }
            defer { self.downloadingSongIDs.remove(song.id) }
            do {
                try await self.performOfflineDownload(for: song)
                self.showToast("Сохранено офлайн: \(song.title)", systemImage: "arrow.down.circle.fill", style: .success)
            } catch {
                self.showToast("Не удалось скачать: \(error.localizedDescription)", systemImage: "exclamationmark.triangle", style: .error)
            }
        }
    }

    func downloadPlaylistOffline(uri: String) {
        if activeDownloadPlaylistURI == uri {
            cancelOfflineDownload()
            return
        }
        cancelOfflineDownload()
        activeDownloadPlaylistURI = uri

        offlineDownloadTask = Task { [weak self] in
            guard let self else { return }
            #if canImport(UIKit)
            var bgTaskID: UIBackgroundTaskIdentifier = .invalid
            bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "bloodPlayer.offlinePlaylist") {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
            defer {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
            #endif
            defer {
                if self.activeDownloadPlaylistURI == uri {
                    self.activeDownloadPlaylistURI = nil
                    self.downloadProgress = nil
                }
            }

            await self.loadPlaylistTracksIfNeeded(uri: uri)
            guard !Task.isCancelled, let pl = self.playlist(for: uri) else { return }
            // Persist playlist metadata + songIDs and pin playlist cover in protected offline store
            self.schedulePersist()
            await CoverCache.shared.pinOffline(for: pl.coverRef)
            let pending = self.songStore.resolve(pl.songIDs).filter { !$0.isLocal && !self.isDownloadedOffline($0) }
            guard !pending.isEmpty else {
                self.showToast("Все треки уже скачаны", systemImage: "checkmark.circle.fill", style: .success)
                return
            }

            var completed = 0
            var succeeded = 0
            self.downloadProgress = (0, pending.count)

            for song in pending {
                guard !Task.isCancelled else { break }
                self.downloadingSongIDs.insert(song.id)
                do {
                    try await self.performOfflineDownload(for: song)
                    succeeded += 1
                } catch {
                    // Continue with remaining tracks
                }
                self.downloadingSongIDs.remove(song.id)
                completed += 1
                self.downloadProgress = (completed, pending.count)
            }

            if Task.isCancelled {
                self.showToast("Загрузка остановлена (\(succeeded)/\(pending.count))", systemImage: "stop.circle", style: .info)
            } else {
                self.showToast("Скачано для офлайн: \(succeeded)/\(pending.count)", systemImage: "arrow.down.circle.fill", style: .success)
            }
        }
    }

    func cancelOfflineDownload() {
        offlineDownloadTask?.cancel()
        offlineDownloadTask = nil
        activeDownloadPlaylistURI = nil
        downloadProgress = nil
    }

    func removeOfflineDownload(for song: Song, showToastOnRemove: Bool = true) {
        guard let filename = offlineFiles.removeValue(forKey: song.id) else { return }
        let url = offlineDir.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: url)
        refreshOfflineStorageBytes()
        schedulePersist()
        if showToastOnRemove {
            showToast("Офлайн-копия удалена", systemImage: "trash")
        }
    }

    func removeOfflineDownloads(forPlaylistURI uri: String) {
        guard let pl = playlist(for: uri) else { return }
        var removed = 0
        for song in songStore.resolve(pl.songIDs) where !song.isLocal {
            if let filename = offlineFiles.removeValue(forKey: song.id) {
                try? FileManager.default.removeItem(at: offlineDir.appendingPathComponent(filename))
                removed += 1
            }
        }
        refreshOfflineStorageBytes()
        schedulePersist()
        if removed > 0 {
            showToast("Удалено загрузок: \(removed)", systemImage: "trash", style: .success)
        }
    }

    func clearAllOfflineDownloads() {
        cancelOfflineDownload()
        for filename in offlineFiles.values {
            try? FileManager.default.removeItem(at: offlineDir.appendingPathComponent(filename))
        }
        offlineFiles.removeAll()
        if let items = try? FileManager.default.contentsOfDirectory(at: offlineDir, includingPropertiesForKeys: nil) {
            for item in items {
                try? FileManager.default.removeItem(at: item)
            }
        }
        refreshOfflineStorageBytes()
        schedulePersist()
        showToast("Все офлайн-загрузки удалены", systemImage: "trash", style: .success)
    }

    // MARK: - Link Import (Stream or Download)

    @discardableResult
    func importFromLink(urlString: String, downloadToLibrary: Bool, targetPlaylistTitle: String?) async -> String? {
        let clean = StreamExtractorClient.normalizeInputURL(urlString)
        guard let parsed = URL(string: clean), let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            let msg = "Введите корректную ссылку (http:// или https://)"
            showToast(msg, systemImage: "exclamationmark.triangle", style: .error)
            return msg
        }

        do {
            let playlistResp = try await StreamExtractorClient.shared.fetchPlaylist(
                baseURL: streamBackendURL,
                targetURL: clean
            )

            if downloadToLibrary {
                var savedIDs: [String] = []
                for item in playlistResp.items {
                    do {
                        let stream = try await StreamExtractorClient.shared.resolveStream(
                            baseURL: streamBackendURL,
                            targetURL: item.url,
                            mode: "download"
                        )
                        let localURL = try await StreamExtractorClient.shared.downloadToLibrary(stream: stream)
                        let song = Song(
                            id: localURL.absoluteString,
                            uri: localURL.absoluteString,
                            title: stream.meta.title,
                            artist: stream.meta.artist ?? item.artist ?? "По ссылке",
                            durationMs: stream.meta.duration_ms ?? item.duration_ms ?? 0,
                            coverRef: stream.meta.thumbnail_url ?? item.thumbnail_url
                        )
                        songStore.upsert(song)
                        savedIDs.append(song.id)
                        if !localSongIDs.contains(song.id) {
                            localSongIDs.insert(song.id, at: 0)
                        }
                    } catch {
                        // Skip unavailable tracks and keep downloading the rest of the playlist
                        continue
                    }
                }
                if !savedIDs.isEmpty {
                    let title = (targetPlaylistTitle?.isEmpty == false ? targetPlaylistTitle! : playlistResp.title)
                    let pl = createLocalPlaylist(title: title, initialSongIDs: savedIDs)
                    showToast("Сохранено в «\(pl.title)»: \(savedIDs.count)/\(playlistResp.items.count)", systemImage: "arrow.down.circle.fill", style: .success)
                } else {
                    let msg = "Не удалось скачать треки из плейлиста"
                    showToast(msg, systemImage: "exclamationmark.triangle.fill", style: .error)
                    return msg
                }
            } else {
                // Save imported link playlist into Library so it can be replayed or deleted later
                let songs: [Song] = playlistResp.items.map { item in
                    Song(
                        id: "yt:\(item.url)",
                        uri: "yt:\(item.url)",
                        title: item.title,
                        artist: item.artist ?? "По ссылке",
                        durationMs: item.duration_ms ?? 0,
                        coverRef: item.thumbnail_url
                    )
                }
                songStore.upsertAll(songs)
                let ids = songs.map(\.id)
                if !ids.isEmpty {
                    let rawTitle = (targetPlaylistTitle?.isEmpty == false ? targetPlaylistTitle! : playlistResp.title)
                    let plTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Плейлист по ссылке" : rawTitle
                    let pl = createLocalPlaylist(title: plTitle, initialSongIDs: ids)
                    playPlaylist(uri: pl.uri, songIDs: ids, startAt: 0, shuffled: false)
                    showToast("Сохранено в медиатеку: «\(pl.title)»", systemImage: "bookmark.fill", style: .success)
                } else {
                    let msg = "Не удалось найти треки по ссылке"
                    showToast(msg, systemImage: "exclamationmark.triangle", style: .warning)
                    return msg
                }
            }
            schedulePersist()
            return nil
        } catch {
            let msg = error.localizedDescription
            showToast(msg, systemImage: "exclamationmark.triangle.fill", style: .error)
            return msg
        }
    }

    // MARK: - Lyrics (isolated generation token)

    func fetchLyricsForCurrentSong() {
        guard let song = currentSong else { return }
        lyricsGeneration &+= 1
        let gen = lyricsGeneration
        isLoadingLyrics = true

        let offlineOnly = isOffline
        Task { [weak self] in
            guard let self else { return }
            let result = await LyricsClient.shared.fetchLyrics(
                rawTitle: song.title,
                rawArtist: song.artist,
                offlineOnly: offlineOnly
            )
            guard self.lyricsGeneration == gen else { return }
            self.currentLyrics = result
            self.isLoadingLyrics = false
        }
    }
}
