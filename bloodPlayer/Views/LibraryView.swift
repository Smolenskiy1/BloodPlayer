import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(PlayerStore.self) private var store
    @State private var showNewPlaylistAlert = false
    @State private var openLinkImportAfterDismiss = false
    @State private var newPlaylistTitle = ""
    @State private var renameTarget: Playlist?
    @State private var renameText = ""
    @State private var activeFilter: LibraryFilter = .all
    @State private var searchQuery = ""
    @State private var ymRemoteSearchResults: [Song] = []
    @State private var isSearchingYMRemote = false

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var albumSearchMatches: [AlbumSummary] {
        guard isSearching else { return [] }
        return store.displayAlbums.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.artist.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var playlistSearchMatches: [Playlist] {
        guard isSearching else { return [] }
        return store.allUserPlaylists.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.subtitle.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var localSearchMatches: [Song] {
        guard isSearching else { return [] }
        return store.localSongs.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.album.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var ymSearchMatches: [Song] {
        guard isSearching, store.isYMActive else { return [] }
        var seen = Set<String>()
        var combined: [Song] = []

        // 1. Instant matches from all cached YM library tracks (Liked, Chart, Playlists, Albums, Artists)
        for song in store.allCachedYMSongs {
            guard seen.insert(song.id).inserted else { continue }
            if song.title.localizedCaseInsensitiveContains(trimmedQuery)
                || song.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || song.album.localizedCaseInsensitiveContains(trimmedQuery) {
                combined.append(song)
            }
        }

        // 2. Live Yandex Music catalog search results (when online)
        for song in ymRemoteSearchResults {
            if seen.insert(song.id).inserted {
                combined.append(song)
            }
        }
        return combined
    }

    private enum LibraryFilter: String, CaseIterable {
        case all = "Все"
        case playlists = "Плейлисты"
        case albums = "Альбомы"
        case artists = "Авторы"
        case hidden = "Скрытые"
    }

    var body: some View {
        @Bindable var bindableStore = store

        List {
            // Embedded Search bar (replaces removed Search tab)
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Palette.faint)
                    TextField("Треки, альбомы, плейлисты...", text: $searchQuery)
                        .foregroundStyle(Palette.text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .onSubmit {
                            if !trimmedQuery.isEmpty {
                                store.recordSearch(trimmedQuery)
                            }
                        }

                    if isSearching {
                        Button { searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Palette.faint)
                        }
                    }

                    PasteIconButton { pasted in
                        searchQuery = pasted
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.black.opacity(0.42), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Palette.background)
            }

            if isSearching {
                if !playlistSearchMatches.isEmpty {
                    Section("Плейлисты") {
                        ForEach(playlistSearchMatches) { playlist in
                            NavigationLink {
                                PlaylistDetailView(playlistURI: playlist.uri)
                            } label: {
                                HStack(spacing: 12) {
                                    CoverView(
                                        coverRef: playlist.coverRef,
                                        placeholder: playlist.isYandex ? .ymLiked : .track,
                                        cornerRadius: 8
                                    )
                                    .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Palette.text)
                                            .lineLimit(1)
                                        Text(playlist.isYandex ? "Плейлист · Я.Музыка" : "Плейлист · \(Formatters.tracksCount(playlist.songIDs.count))")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Palette.dim)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                        }
                    }
                }

                if !albumSearchMatches.isEmpty {
                    Section("Альбомы") {
                        ForEach(albumSearchMatches) { album in
                            NavigationLink {
                                PlaylistDetailView(playlistURI: album.id)
                            } label: {
                                HStack(spacing: 12) {
                                    CoverView(coverRef: album.coverRef, placeholder: .track, cornerRadius: 8)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Palette.text)
                                            .lineLimit(1)
                                        Text("Альбом · \(album.artist)")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Palette.dim)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                        }
                    }
                }

                if !localSearchMatches.isEmpty {
                    Section("На устройстве") {
                        ForEach(Array(localSearchMatches.enumerated()), id: \.element.id) { idx, song in
                            TrackRow(
                                song: song,
                                index: idx,
                                isCurrent: store.currentSongID == song.id,
                                isPlaying: store.currentSongID == song.id && store.isPlaying,
                                isLiked: store.isLiked(song),
                                isExplicit: store.isExplicitTrack(song),
                                isLossless: store.isLosslessTrack(song),
                                onTap: {
                                    store.recordSearch(trimmedQuery)
                                    store.playPlaylist(
                                        uri: "search:local",
                                        songIDs: localSearchMatches.map(\.id),
                                        startAt: idx
                                    )
                                },
                                onToggleLike: { store.toggleLike(song) },
                                onAddToQueue: { store.enqueueNext(song) },
                                onAddToPlaylist: { store.addToPlaylistSong = song },
                                onGoToArtist: { store.openArtist(named: song.artist, artistId: song.ymArtistId) }
                            )
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                        }
                    }
                }

                if store.isYMActive && (!ymSearchMatches.isEmpty || isSearchingYMRemote) {
                    Section {
                        if ymSearchMatches.isEmpty && isSearchingYMRemote {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .tint(Palette.bright)
                                Text("Поиск в Яндекс Музыке...")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Palette.dim)
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 14)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                        } else {
                            ForEach(Array(ymSearchMatches.enumerated()), id: \.element.id) { idx, song in
                                TrackRow(
                                    song: song,
                                    index: idx,
                                    isCurrent: store.currentSongID == song.id,
                                    isPlaying: store.currentSongID == song.id && store.isPlaying,
                                    isLiked: store.isLiked(song),
                                    isExplicit: store.isExplicitTrack(song),
                                    isLossless: store.isLosslessTrack(song),
                                    isDownloaded: store.isDownloadedOffline(song),
                                    isDownloading: store.downloadingSongIDs.contains(song.id),
                                    isUnavailableOffline: store.isOffline && !store.isAvailableOffline(song),
                                    onTap: {
                                        store.recordSearch(trimmedQuery)
                                        store.songStore.upsertAll(ymSearchMatches)
                                        store.playPlaylist(
                                            uri: "search:ym",
                                            songIDs: ymSearchMatches.map(\.id),
                                            startAt: idx
                                        )
                                    },
                                    onToggleLike: { store.toggleLike(song) },
                                    onAddToQueue: { store.enqueueNext(song) },
                                    onAddToPlaylist: { store.addToPlaylistSong = song },
                                    onGoToArtist: { store.openArtist(named: song.artist, artistId: song.ymArtistId) },
                                    onDownloadOffline: { store.downloadSongOffline(song) },
                                    onRemoveOffline: { store.removeOfflineDownload(for: song) }
                                )
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Palette.background)
                            }
                        }
                    } header: {
                        HStack(spacing: 8) {
                            Text("Яндекс Музыка")
                            if isSearchingYMRemote && !ymSearchMatches.isEmpty {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .tint(Palette.bright)
                            }
                        }
                    }
                }

                if localSearchMatches.isEmpty
                    && ymSearchMatches.isEmpty
                    && albumSearchMatches.isEmpty
                    && playlistSearchMatches.isEmpty
                    && !isSearchingYMRemote {
                    Section {
                        Text("Ничего не найдено")
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.dim)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                    }
                }
            } else {
            // Recent search history chips (macOS "Searched before")
            if !store.recentSearches.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.recentSearches, id: \.self) { recent in
                                HStack(spacing: 5) {
                                    Button {
                                        searchQuery = recent
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Palette.faint)
                                            Text(recent)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Palette.text)
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        store.removeSearch(recent)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Palette.faint)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Palette.background)
                }
            }

            // Filter pills row (matches macOS sidebar filter chips)
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LibraryFilter.allCases.filter { $0 != .hidden || !store.ymHidden.isEmpty || activeFilter == .hidden }, id: \.self) { filter in
                            PillButton(
                                title: filter.rawValue,
                                isSelected: activeFilter == filter,
                                accent: Color.white.opacity(0.22)
                            ) {
                                activeFilter = filter
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Palette.background)
            }

            // Hidden Yandex playlists filter
            if activeFilter == .hidden {
                Section {
                    if store.hiddenYMPlaylists.isEmpty {
                        Text("Нет скрытых плейлистов")
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.dim)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                    } else {
                        ForEach(store.hiddenYMPlaylists) { playlist in
                            HStack(spacing: 12) {
                                NavigationLink {
                                    PlaylistDetailView(playlistURI: playlist.uri)
                                } label: {
                                    HStack(spacing: 12) {
                                        CoverView(
                                            coverRef: playlist.coverRef,
                                            placeholder: .ymLiked,
                                            cornerRadius: 8
                                        )
                                        .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.title)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(Palette.text)
                                                .lineLimit(1)
                                            Text("Скрыт · Яндекс Музыка")
                                                .font(.system(size: 12))
                                                .foregroundStyle(Palette.dim)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                Spacer()
                                Button {
                                    store.toggleHidden(playlistURI: playlist.uri)
                                } label: {
                                    Image(systemName: "eye")
                                        .font(.system(size: 15))
                                        .foregroundStyle(Palette.bright)
                                        .frame(width: 34, height: 34)
                                }
                                .buttonStyle(.plain)
                            }
                            .contextMenu {
                                Button {
                                    store.toggleHidden(playlistURI: playlist.uri)
                                } label: {
                                    Label("Убрать из скрытых", systemImage: "eye")
                                }
                            }
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                        }
                    }
                }
            }

            // Pinned System Rows (Wave lives on Home hero card; link playlists are saved here)
            if activeFilter == .all || activeFilter == .playlists {
                Section {
                    NavigationLink {
                        PlaylistDetailView(playlistURI: SpecialURI.liked)
                    } label: {
                        pinnedRow(
                            title: "Любимые треки",
                            subtitle: "Плейлист",
                            placeholder: .liked,
                            isActive: store.queue.sourcePlaylistURI == SpecialURI.liked
                        )
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Palette.background)

                    if !store.offlineFiles.isEmpty {
                        NavigationLink {
                            PlaylistDetailView(playlistURI: SpecialURI.offline)
                        } label: {
                            pinnedRow(
                                title: "Скачанные треки",
                                subtitle: "Офлайн · \(Formatters.tracksCount(store.offlineFiles.count))",
                                placeholder: .offline,
                                isActive: store.queue.sourcePlaylistURI == SpecialURI.offline
                            )
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Palette.background)
                    }

                    if store.isYMActive && !store.ymHidden.contains(SpecialURI.ymLiked) {
                        NavigationLink {
                            PlaylistDetailView(playlistURI: SpecialURI.ymLiked)
                        } label: {
                            pinnedRow(
                                title: "Мне нравится (Яндекс)",
                                subtitle: "Плейлист · Яндекс Музыка",
                                placeholder: .ymLiked,
                                isActive: store.queue.sourcePlaylistURI == SpecialURI.ymLiked
                            )
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                store.toggleHidden(playlistURI: SpecialURI.ymLiked)
                            } label: {
                                Label("Добавить в скрытые", systemImage: "eye.slash")
                            }
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Palette.background)
                    }
                }
            }

            // Collapsible "На устройстве" Tree (collapsed by default)
            if activeFilter == .all || activeFilter == .albums || activeFilter == .artists {
                Section {
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            store.isLocalSectionExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            CoverView(coverRef: nil, placeholder: .folder, cornerRadius: 8)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("На устройстве")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Palette.text)
                                Text("Плейлист · \(Formatters.tracksCount(store.localSongIDs.count))")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Palette.dim)
                            }
                            Spacer()
                            Image(systemName: store.isLocalSectionExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.faint)
                        }
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Palette.background)

                    if store.isLocalSectionExpanded || activeFilter == .albums || activeFilter == .artists {
                        if activeFilter == .all {
                            NavigationLink {
                                PlaylistDetailView(playlistURI: SpecialURI.local)
                            } label: {
                                HStack {
                                    Image(systemName: "music.note")
                                        .foregroundStyle(Palette.bright)
                                    Text("Все локальные треки")
                                        .foregroundStyle(Palette.text)
                                    Spacer()
                                    Text("\(store.localSongIDs.count)")
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(Palette.faint)
                                }
                                .padding(.leading, 18)
                            }
                            .listRowSeparator(.hidden)
                            .listRowBackground(Palette.background)
                        }

                        if activeFilter == .all || activeFilter == .albums {
                            ForEach(store.displayAlbums) { album in
                                NavigationLink {
                                    PlaylistDetailView(playlistURI: album.id)
                                } label: {
                                    HStack(spacing: 10) {
                                        CoverView(coverRef: album.coverRef, placeholder: .track, cornerRadius: 6)
                                            .frame(width: 40, height: 40)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(album.title)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(Palette.text)
                                            HStack(spacing: 4) {
                                                if album.id.hasPrefix(SpecialURI.ymAlbumPrefix) || album.id.hasPrefix(SpecialURI.offlineAlbumPrefix) {
                                                    Image(systemName: "arrow.down.circle.fill")
                                                        .font(.system(size: 10))
                                                        .foregroundStyle(.green)
                                                }
                                                Text("Альбом · \(album.artist)")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(Palette.dim)
                                            }
                                        }
                                    }
                                    .padding(.leading, activeFilter == .all ? 18 : 0)
                                }
                                .listRowSeparator(.hidden)
                                .listRowBackground(Palette.background)
                            }
                        }

                        if activeFilter == .all || activeFilter == .artists {
                            ForEach(store.localArtists) { artist in
                                NavigationLink {
                                    PlaylistDetailView(playlistURI: artist.id)
                                } label: {
                                    HStack(spacing: 10) {
                                        CoverView(coverRef: artist.coverRef, placeholder: .track, cornerRadius: 20)
                                            .frame(width: 40, height: 40)
                                        Text(artist.name)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(Palette.text)
                                        Spacer()
                                        Text("\(artist.songIDs.count)")
                                            .font(.system(size: 12).monospacedDigit())
                                            .foregroundStyle(Palette.faint)
                                    }
                                    .padding(.leading, activeFilter == .all ? 18 : 0)
                                }
                                .task(id: "\(artist.id)-\(store.isYMActive)") {
                                    store.ensureArtistCoverIfNeeded(name: artist.name, ymArtistId: artist.ymArtistId)
                                }
                                .listRowSeparator(.hidden)
                                .listRowBackground(Palette.background)
                            }
                        }

                        Button {
                            #if canImport(UIKit)
                            DocumentPickerPresenter.shared.presentAudioFilesPicker { urls in
                                store.importAudioFiles(urls: urls)
                            }
                            #endif
                        } label: {
                            Label("Импортировать аудиофайлы", systemImage: "doc.badge.plus")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Palette.text)
                                .padding(.leading, activeFilter == .all ? 18 : 0)
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Palette.background)
                    }
                }
            }

            // User & YM Playlists (with drag & drop custom reordering + context menus)
            if activeFilter == .all || activeFilter == .playlists {
                Section {
                    ForEach(store.allUserPlaylists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlistURI: playlist.uri)
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(
                                    coverRef: playlist.coverRef,
                                    placeholder: playlist.isYandex ? .ymLiked : .track,
                                    cornerRadius: 8
                                )
                                .frame(width: 48, height: 48)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Palette.text)
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        if store.isPinned(playlist) {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(Palette.bright)
                                        }
                                        if store.isPlaylistLiked(playlist) {
                                            Image(systemName: "heart.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(playlist.isYandex ? Palette.ymLikedTop : Palette.bright)
                                        }
                                        if store.downloadedCount(in: playlist) > 0 {
                                            Image(systemName: "arrow.down.circle.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.green)
                                        }
                                        Text(playlist.isYandex ? "Плейлист · Яндекс Музыка" : "Плейлист · \(Formatters.tracksCount(playlist.songIDs.count))")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Palette.dim)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Palette.background)
                        .contextMenu {
                            Button {
                                if !playlist.songIDs.isEmpty {
                                    store.playPlaylist(uri: playlist.uri, songIDs: playlist.songIDs)
                                }
                            } label: {
                                Label("Воспроизвести", systemImage: "play.fill")
                            }
                            Button {
                                if !playlist.songIDs.isEmpty {
                                    store.playPlaylist(uri: playlist.uri, songIDs: playlist.songIDs, shuffled: true)
                                }
                            } label: {
                                Label("Перемешать", systemImage: "shuffle")
                            }
                            Button {
                                for id in playlist.songIDs {
                                    if let s = store.songStore[id] { store.enqueueNext(s) }
                                }
                            } label: {
                                Label("В очередь", systemImage: "text.append")
                            }
                            Button {
                                store.toggleLikePlaylist(playlist)
                            } label: {
                                let pLiked = store.isPlaylistLiked(playlist)
                                Label(pLiked ? "Убрать лайк" : "Мне нравится",
                                      systemImage: pLiked ? "heart.slash" : "heart")
                            }
                            Divider()
                            Button {
                                store.togglePin(playlist: playlist)
                            } label: {
                                Label(store.isPinned(playlist) ? "Открепить" : "Закрепить сверху",
                                      systemImage: store.isPinned(playlist) ? "pin.slash" : "pin")
                            }
                            if !playlist.isYandex {
                                Button {
                                    renameTarget = playlist
                                    renameText = playlist.title
                                } label: {
                                    Label("Изменить", systemImage: "pencil")
                                }
                            }
                            Button(role: .destructive) {
                                store.deleteOrHide(playlist: playlist)
                            } label: {
                                Label(playlist.isYandex ? "Добавить в скрытые" : "Удалить",
                                      systemImage: playlist.isYandex ? "eye.slash" : "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        store.movePlaylists(from: source, to: destination)
                    }
                } header: {
                    HStack {
                        Text("Плейлисты")
                            .foregroundStyle(Palette.dim)
                        Spacer()
                        Picker("Сортировка", selection: $bindableStore.librarySortMode) {
                            ForEach(LibrarySortMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Palette.dim)
                    }
                }
            }
            } // end if isSearching else
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Palette.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: 120)
        }
        .navigationTitle("Медиатека")
        .task(id: trimmedQuery) {
            guard store.isYMActive, !store.isOffline, trimmedQuery.count >= 2 else {
                ymRemoteSearchResults = []
                isSearchingYMRemote = false
                return
            }
            isSearchingYMRemote = true
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            let query = trimmedQuery
            let results = (try? await YandexMusicClient.shared.searchTracks(query: query)) ?? []
            guard !Task.isCancelled, query == trimmedQuery else { return }
            store.songStore.upsertAll(results)
            ymRemoteSearchResults = results
            isSearchingYMRemote = false
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    if store.isOffline {
                        OfflineBadge()
                    }
                    Button {
                        newPlaylistTitle = ""
                        showNewPlaylistAlert = true
                    } label: {
                        Image(systemName: "plus")
                            .foregroundStyle(Palette.text)
                    }
                }
            }
        }
        .sheet(isPresented: $showNewPlaylistAlert, onDismiss: {
            if openLinkImportAfterDismiss {
                openLinkImportAfterDismiss = false
                store.prefilledLinkURL = ""
                store.isLinkImportPresented = true
            }
        }) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        TextField("Название плейлиста", text: $newPlaylistTitle)
                            .foregroundStyle(Palette.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            openLinkImportAfterDismiss = true
                            showNewPlaylistAlert = false
                        } label: {
                            Image(systemName: "link.circle.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(Palette.waveLinkTop)
                        }
                        .accessibilityLabel("Добавить по ссылке")
                    }

                    Button {
                        _ = store.createLocalPlaylist(title: newPlaylistTitle)
                        showNewPlaylistAlert = false
                    } label: {
                        Text("Создать")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Palette.blood, in: Capsule())
                    }
                }
                .padding(20)
                .background(Palette.background.ignoresSafeArea())
                .navigationTitle("Новый плейлист")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { showNewPlaylistAlert = false }
                            .foregroundStyle(Palette.dim)
                    }
                }
            }
            .presentationDetents([.height(220)])
            .presentationCornerRadius(24)
        }
        .alert("Переименовать", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Название", text: $renameText)
            Button("Сохранить") {
                if let target = renameTarget {
                    store.renameLocalPlaylist(uri: target.uri, to: renameText)
                }
                renameTarget = nil
            }
            Button("Отмена", role: .cancel) { renameTarget = nil }
        }
    }

    private func pinnedRow(
        title: String,
        subtitle: String,
        placeholder: CoverView.PlaceholderStyle,
        isActive: Bool
    ) -> some View {
        HStack(spacing: 12) {
            CoverView(coverRef: nil, placeholder: placeholder, cornerRadius: 8)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isActive ? Palette.bright : Palette.text)
                HStack(spacing: 4) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.blood)
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.dim)
                }
            }
        }
    }
}
