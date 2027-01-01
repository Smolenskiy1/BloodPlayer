import SwiftUI

struct PlaylistDetailView: View {
    @Environment(PlayerStore.self) private var store
    let playlistURI: String

    @State private var headerTint: Color = Palette.homeHeaderTint
    @State private var filterText: String = ""
    @State private var showFilterField: Bool = false
    @State private var sortColumn: TrackSortColumn = .defaultOrder
    @State private var isEditingTracks = false

    private var isWavePage: Bool { playlistURI == SpecialURI.wave }
    private var isYandexWaveStrict: Bool { isWavePage && store.isYandexWaveActive }

    private var playlist: Playlist? {
        store.playlist(for: playlistURI)
    }

    private var songs: [Song] {
        guard let pl = playlist else { return [] }
        let raw = store.songStore.resolve(pl.songIDs)

        // CRITICAL RULE: For Yandex Wave (waveMode == 1), NEVER filter or sort — strictly sequential!
        if isYandexWaveStrict {
            return raw
        }

        var filtered = raw
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            filtered = filtered.filter {
                $0.title.localizedCaseInsensitiveContains(q)
                    || $0.artist.localizedCaseInsensitiveContains(q)
                    || $0.album.localizedCaseInsensitiveContains(q)
            }
        }

        switch sortColumn {
        case .defaultOrder: return filtered
        case .title: return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: return filtered.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .album: return filtered.sorted { $0.album.localizedCaseInsensitiveCompare($1.album) == .orderedAscending }
        case .duration: return filtered.sorted { $0.durationMs < $1.durationMs }
        }
    }

    private var totalDurationMs: Int {
        songs.reduce(0) { $0 + $1.durationMs }
    }

    private var effectiveTint: Color {
        if isWavePage {
            return Palette.waveHeaderTint(for: store.waveMode)
        }
        if playlistURI == SpecialURI.liked {
            return Palette.likedHeaderTint
        }
        if playlistURI == SpecialURI.offline {
            return Color(hex: 0x0E6B38)
        }
        return headerTint
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let pl = playlist {
                    headerView(for: pl)

                    // Optional inline filter field (toggled by magnifier icon, hidden in YM Wave)
                    if showFilterField && !isYandexWaveStrict {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(Palette.faint)
                            TextField("Фильтр по трекам...", text: $filterText)
                                .foregroundStyle(Palette.text)
                                .font(.system(size: 14))
                            if !filterText.isEmpty {
                                Button { filterText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(Palette.faint)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.35), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }

                    // Table header row matching macOS (`#   Название      ⏱`)
                    if !songs.isEmpty {
                        HStack {
                            Text("#")
                                .frame(width: 22, alignment: .center)
                            Text("Название")
                            Spacer()
                            Image(systemName: "clock")
                                .frame(width: 40, alignment: .trailing)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.faint)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)

                        Divider()
                            .overlay(Color.white.opacity(0.08))
                            .padding(.horizontal, 16)
                            .padding(.bottom, 6)
                    }

                    // Track Rows
                    if songs.isEmpty && store.loadingDetailURIs.contains(playlistURI) {
                        ProgressView("Загрузка...")
                            .tint(Palette.bright)
                            .foregroundStyle(Palette.dim)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 52)
                    } else if songs.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: isWavePage ? "waveform" : "music.note.list")
                                .font(.system(size: 36))
                                .foregroundStyle(Palette.faint)
                            Text(isYandexWaveStrict
                                 ? "Нажмите Play для загрузки Моей волны"
                                 : (isWavePage ? "Добавьте локальные треки или вставьте ссылку" : "Пока пусто"))
                                .font(.system(size: 15))
                                .foregroundStyle(Palette.dim)
                                .multilineTextAlignment(.center)
                            if isWavePage && !isYandexWaveStrict {
                                PillButton(title: "Добавить по ссылке", systemImage: "link", isSelected: true, accent: Palette.waveLinkTop) {
                                    store.isLinkImportPresented = true
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 52)
                    } else if isEditingTracks && pl.kind == .localPlaylist {
                        List {
                            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                                TrackRow(
                                    song: song,
                                    index: index,
                                    isCurrent: store.currentSongID == song.id,
                                    isPlaying: store.currentSongID == song.id && store.isPlaying,
                                    isLiked: store.isLiked(song),
                                    isExplicit: store.isExplicitTrack(song),
                                    isLossless: store.isLosslessTrack(song),
                                    isDownloaded: store.isDownloadedOffline(song),
                                    isDownloading: store.downloadingSongIDs.contains(song.id),
                                    isUnavailableOffline: store.isOffline && !store.isAvailableOffline(song),
                                    onTap: {},
                                    onToggleLike: { store.toggleLike(song) }
                                )
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Palette.background)
                            }
                            .onMove { source, destination in
                                store.moveSongs(from: source, to: destination, inPlaylistURI: playlistURI)
                            }
                            .onDelete { offsets in
                                for idx in offsets.sorted(by: >) where songs.indices.contains(idx) {
                                    store.removeSong(id: songs[idx].id, fromPlaylistURI: playlistURI)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .scrollDisabled(true)
                        .environment(\.editMode, .constant(.active))
                        .frame(minHeight: CGFloat(max(1, songs.count)) * 62)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                                TrackRow(
                                    song: song,
                                    index: index,
                                    isCurrent: store.currentSongID == song.id,
                                    isPlaying: store.currentSongID == song.id && store.isPlaying,
                                    isLiked: store.isLiked(song),
                                    isExplicit: store.isExplicitTrack(song),
                                    isLossless: store.isLosslessTrack(song),
                                    isDownloaded: store.isDownloadedOffline(song),
                                    isDownloading: store.downloadingSongIDs.contains(song.id),
                                    isUnavailableOffline: store.isOffline && !store.isAvailableOffline(song),
                                    onTap: {
                                        store.playPlaylist(
                                            uri: playlistURI,
                                            songIDs: songs.map(\.id),
                                            startAt: index,
                                            shuffled: false
                                        )
                                    },
                                    onToggleLike: {
                                        store.toggleLike(song)
                                    },
                                    onAddToQueue: {
                                        store.enqueueNext(song)
                                    },
                                    onPlayNext: {
                                        store.enqueueNext(song)
                                    },
                                    onAddToPlaylist: {
                                        store.addToPlaylistSong = song
                                    },
                                    onGoToArtist: {
                                        store.openArtist(named: song.artist, artistId: song.ymArtistId)
                                    },
                                    onDownloadOffline: (isWavePage || song.isLocal) ? nil : {
                                        store.downloadSongOffline(song)
                                    },
                                    onRemoveOffline: (isWavePage || song.isLocal) ? nil : {
                                        store.removeOfflineDownload(for: song)
                                    },
                                    onRemoveFromPlaylist: pl.kind == .localPlaylist ? {
                                        store.removeSong(id: song.id, fromPlaylistURI: playlistURI)
                                    } : nil
                                )
                            }
                        }
                        .padding(.horizontal, 4)
                    }

                    // Yandex Music Artist Page: Bio, Discography & Similar Artists shelves
                    if let artistInfo = store.ymArtistPages[playlistURI] {
                        if !artistInfo.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Об авторе")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                Text(artistInfo.description)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Palette.dim)
                                    .lineSpacing(3)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 20)
                        }

                        if !artistInfo.albums.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Альбомы")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(alignment: .top, spacing: 12) {
                                        ForEach(artistInfo.albums.prefix(20)) { album in
                                            NavigationLink {
                                                PlaylistDetailView(playlistURI: album.uri)
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    CoverView(coverRef: album.coverRef, placeholder: .track, cornerRadius: 10)
                                                        .frame(width: 132, height: 132)
                                                    Text(album.title)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundStyle(Palette.text)
                                                        .lineLimit(1)
                                                    Text(album.year.map { "\($0)" } ?? Formatters.tracksCount(album.trackCount))
                                                        .font(.system(size: 11).monospacedDigit())
                                                        .foregroundStyle(Palette.dim)
                                                        .lineLimit(1)
                                                }
                                                .frame(width: 132, alignment: .leading)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                            .padding(.top, 24)
                        }

                        if !artistInfo.similarArtists.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Похожие исполнители")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(alignment: .top, spacing: 14) {
                                        ForEach(artistInfo.similarArtists.prefix(15)) { sim in
                                            NavigationLink {
                                                PlaylistDetailView(playlistURI: sim.id)
                                            } label: {
                                                VStack(spacing: 8) {
                                                    CoverView(coverRef: sim.coverRef, placeholder: .track, cornerRadius: 52)
                                                        .frame(width: 104, height: 104)
                                                    Text(sim.name)
                                                        .font(.system(size: 13, weight: .medium))
                                                        .foregroundStyle(Palette.text)
                                                        .lineLimit(1)
                                                        .frame(width: 104)
                                                }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                            .padding(.top, 24)
                        }
                    }
                }
            }
            .padding(.bottom, 140)
        }
        .background(
            ZStack(alignment: .top) {
                Palette.background
                if let pl = playlist, pl.kind == .localArtist, let cover = pl.coverRef, !cover.isEmpty {
                    ZStack(alignment: .bottom) {
                        CoverView(coverRef: cover, placeholder: .track, cornerRadius: 0)
                            .frame(maxWidth: .infinity)
                            .frame(height: 300)
                            .clipped()
                            .opacity(0.42)
                        LinearGradient(
                            colors: [.black.opacity(0.2), Palette.background.opacity(0.85), Palette.background],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 300)
                    }
                } else {
                    Palette.pageHeaderGradient(tint: effectiveTint)
                        .frame(height: 460)
                        .animation(.easeInOut(duration: 0.35), value: store.waveMode)
                }
            }
            .ignoresSafeArea()
        )
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: playlistURI) { _, _ in
            headerTint = Palette.homeHeaderTint
        }
        .task(id: playlistURI) {
            await store.loadPlaylistTracksIfNeeded(uri: playlistURI)
        }
    }

    private func headerView(for pl: Playlist) -> some View {
        let placeholder: CoverView.PlaceholderStyle = {
            switch pl.kind {
            case .liked: return .liked
            case .wave: return store.isYandexWaveActive ? .waveYM : .waveLink
            case .ymLiked, .ymPlaylist, .ymChart: return .ymLiked
            case .localLibrary: return .folder
            case .offlineDownloads: return .offline
            default: return .track
            }
        }()

        let kindLabel: String = {
            switch pl.kind {
            case .localLibrary: return "Ваши файлы"
            case .offlineDownloads: return "Офлайн-кэш"
            case .localAlbum: return "Альбом"
            case .localArtist: return "Автор"
            default: return "Плейлист"
            }
        }()

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverView(
                    coverRef: pl.coverRef,
                    placeholder: placeholder,
                    cornerRadius: pl.kind == .localArtist ? 71 : 10
                ) { img in
                    #if canImport(UIKit)
                    headerTint = img.extractDominantColor()
                    #endif
                }
                .frame(width: 142, height: 142)
                .shadow(color: .black.opacity(0.55), radius: 22, y: 10)

                VStack(alignment: .leading, spacing: 4) {
                    Text(kindLabel)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hex: 0xD9CFD0))

                    Text(pl.title)
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    if !pl.descriptionText.isEmpty {
                        Text(pl.descriptionText)
                            .font(.system(size: 13))
                            .foregroundStyle(Color(hex: 0xB9ADAF))
                            .lineLimit(2)
                    }

                    if let artistInfo = store.ymArtistPages[playlistURI],
                       let metaLine = artistMetaLine(for: artistInfo) {
                        Text(metaLine)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.dim)
                            .lineLimit(1)
                    }

                    Text(songs.isEmpty ? "Пока пусто" : "\(Formatters.tracksCount(songs.count)), \(Formatters.totalDuration(totalDurationMs))")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Color(hex: 0xB9ADAF))

                    if store.isOffline && songs.contains(where: { !$0.isLocal }) {
                        let availableCount = songs.filter { store.isAvailableOffline($0) }.count
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(availableCount > 0 ? .green : Palette.bright)
                            Text("Офлайн: доступно \(availableCount) из \(songs.count)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(availableCount > 0 ? .green : Palette.bright)
                        }
                        .padding(.top, 2)
                    }
                }
            }

            // Action bar matching macOS screenshot (Play circle + Shuffle + Check + Wave switcher pills + Search)
            HStack(spacing: 8) {
                Button {
                    if isYandexWaveStrict && songs.isEmpty {
                        Task { await store.loadYandexWave(append: false, autoPlay: true) }
                    } else if store.queue.sourcePlaylistURI == playlistURI && store.currentSong != nil {
                        store.togglePlayPause()
                    } else {
                        store.playPlaylist(uri: playlistURI, songIDs: songs.map(\.id), startAt: 0, shuffled: false)
                    }
                } label: {
                    Image(systemName: (store.queue.sourcePlaylistURI == playlistURI && store.isPlaying) ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(Palette.blood, in: Circle())
                        .shadow(color: Palette.blood.opacity(0.45), radius: 12, y: 5)
                }

                // Shuffle button is STRICTLY HIDDEN in Yandex Wave mode
                if !isYandexWaveStrict {
                    Button {
                        store.playPlaylist(uri: playlistURI, songIDs: songs.map(\.id), startAt: 0, shuffled: true)
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.dim)
                            .frame(width: 34, height: 34)
                    }
                }

                // Playlist / Album / Artist Like button (local or Yandex Music API)
                switch pl.kind {
                case .localPlaylist, .localAlbum, .localArtist, .ymPlaylist, .ymChart:
                    let liked = store.isPlaylistLiked(pl)
                    Button {
                        store.toggleLikePlaylist(pl)
                    } label: {
                        Image(systemName: liked ? "heart.fill" : "heart")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(liked ? (pl.isYandex ? Palette.ymLikedTop : Palette.bright) : Palette.dim)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel(liked ? "Убрать лайк с плейлиста" : "Нравится плейлист")
                default:
                    EmptyView()
                }

                // Wave Mode Switcher: blue circular Waveform (Local Wave / Link) + red-orange gradient "Я.Музыка" capsule
                if isWavePage && store.isYMActive {
                    let localWaveGradient = LinearGradient(
                        colors: [Color(hex: 0x3B82F6), Color(hex: 0x1D4ED8)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    let ymWaveGradient = LinearGradient(
                        colors: [Color(hex: 0xFF2424), Color(hex: 0xFF6A00), Color(hex: 0xFF9E00)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                store.switchWaveMode(to: .link)
                            }
                        } label: {
                            Image(systemName: "waveform")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(store.waveMode == .link ? .white : Color(hex: 0x93C5FD))
                                .frame(width: 40, height: 40)
                                .background(
                                    Circle()
                                        .fill(localWaveGradient)
                                        .opacity(store.waveMode == .link ? 1.0 : 0.24)
                                )
                                .overlay(
                                    Circle()
                                        .stroke(
                                            localWaveGradient.opacity(store.waveMode == .link ? 0.55 : 0.65),
                                            lineWidth: 1
                                        )
                                )
                                .shadow(
                                    color: store.waveMode == .link ? Color(hex: 0x2563EB).opacity(0.45) : .clear,
                                    radius: 10,
                                    y: 4
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Локальная волна / По ссылке")

                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                store.switchWaveMode(to: .yandexMusic)
                            }
                        } label: {
                            Text("Я.Музыка")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(store.waveMode == .yandexMusic ? .white : Color.white.opacity(0.88))
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(ymWaveGradient)
                                        .opacity(store.waveMode == .yandexMusic ? 1.0 : 0.26)
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(
                                            ymWaveGradient.opacity(store.waveMode == .yandexMusic ? 0.5 : 0.65),
                                            lineWidth: 1
                                        )
                                )
                                .shadow(
                                    color: store.waveMode == .yandexMusic ? Color(hex: 0xFF5A00).opacity(0.45) : .clear,
                                    radius: 10,
                                    y: 4
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Я.Музыка")
                    }
                }

                if pl.kind == .localLibrary {
                    PillButton(title: "Импортировать", systemImage: "doc.badge.plus") {
                        #if canImport(UIKit)
                        DocumentPickerPresenter.shared.presentAudioFilesPicker { urls in
                            store.importAudioFiles(urls: urls)
                        }
                        #endif
                    }
                }

                // Offline download control for playlists containing remote tracks (disabled in Wave & Offline hub)
                if !isWavePage && playlistURI != SpecialURI.offline && songs.contains(where: { !$0.isLocal }) {
                    if store.activeDownloadPlaylistURI == playlistURI {
                        Button {
                            store.cancelOfflineDownload()
                        } label: {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .tint(.white)
                                Text(store.downloadProgress.map { "\($0.completed)/\($0.total)" } ?? "...")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Palette.bright)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Остановить загрузку")
                    } else if store.isPlaylistDownloaded(pl) {
                        Menu {
                            Button(role: .destructive) {
                                store.removeOfflineDownloads(forPlaylistURI: playlistURI)
                            } label: {
                                Label("Удалить загрузки плейлиста", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.green)
                                .frame(width: 36, height: 36)
                        }
                        .accessibilityLabel("Плейлист скачан офлайн")
                    } else {
                        Button {
                            store.downloadPlaylistOffline(uri: playlistURI)
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Palette.dim)
                                .frame(width: 36, height: 36)
                        }
                        .accessibilityLabel("Скачать для офлайн")
                    }
                }

                if pl.kind == .localPlaylist && !songs.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isEditingTracks.toggle()
                        }
                    } label: {
                        Image(systemName: isEditingTracks ? "checkmark.circle.fill" : "arrow.up.arrow.down.circle")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(isEditingTracks ? Palette.bright : Palette.dim)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Порядок треков")
                }

                Spacer()

                if !isYandexWaveStrict {
                    Menu {
                        if isWavePage && !store.linkWaveSongIDs.isEmpty {
                            Button {
                                store.clearLinkWave()
                            } label: {
                                Label("Очистить ссылки (локальная волна)", systemImage: "arrow.uturn.backward")
                            }
                            Divider()
                        }
                        if let pl = playlist, pl.isYandex || pl.uri == SpecialURI.ymLiked {
                            let isHid = store.ymHidden.contains(pl.uri)
                            Button {
                                store.toggleHidden(playlistURI: pl.uri)
                            } label: {
                                Label(isHid ? "Убрать из скрытых" : "Добавить в скрытые",
                                      systemImage: isHid ? "eye" : "eye.slash")
                            }
                            Divider()
                        }
                        ForEach(TrackSortColumn.allCases, id: \.self) { col in
                            Button {
                                sortColumn = col
                            } label: {
                                if sortColumn == col {
                                    Label(col.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(col.rawValue)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.dim)
                            .frame(width: 32, height: 32)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showFilterField.toggle()
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(showFilterField ? Palette.bright : Palette.dim)
                            .frame(width: 32, height: 32)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private func artistMetaLine(for info: YMArtistBriefInfo) -> String? {
        var parts: [String] = []
        if !info.genres.isEmpty {
            parts.append(info.genres.prefix(2).joined(separator: ", "))
        }
        if let listeners = info.monthlyListeners, listeners > 0 {
            parts.append("\(listeners.formatted()) слуш./мес")
        } else if info.likesCount > 0 {
            parts.append("\(info.likesCount.formatted()) лайков")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
