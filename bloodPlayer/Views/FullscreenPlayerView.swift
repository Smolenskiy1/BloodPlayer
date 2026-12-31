import SwiftUI

struct FullscreenPlayerView: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let namespace: Namespace.ID

    @State private var isDraggingSlider = false
    @State private var sliderValue: Double = 0
    @State private var dismissDragOffset: CGFloat = 0
    @State private var isEditingQueue = false

    private var isStrictYMWave: Bool {
        store.queue.sourcePlaylistURI == SpecialURI.wave && store.isYandexWaveActive
    }

    private var availableModes: [NowPlayingMode] {
        store.shadersEnabled ? NowPlayingMode.allCases : NowPlayingMode.allCases.filter { $0 != .visualizer }
    }

    var body: some View {
        @Bindable var bindableStore = store

        ZStack {
            if store.fullscreenMode == .visualizer && store.shadersEnabled {
                VisualizerView(
                    selectedPreset: $bindableStore.selectedVisualizer,
                    speed: $bindableStore.visualizerSpeed,
                    intensity: $bindableStore.visualizerIntensity,
                    showLyrics: $bindableStore.visualizerShowLyrics,
                    spectrumAnalyzer: store.audioEngine.spectrumAnalyzer,
                    accentMix: store.visualizerAccentMix,
                    lyrics: store.currentLyrics,
                    currentTime: store.currentTime,
                    onSeek: { store.seek(to: $0) },
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            store.fullscreenMode = .artwork
                        }
                    }
                )
            } else {
                // Live Metal shader background when enabled; static gradient when disabled (0% GPU usage)
                if store.shadersEnabled {
                    #if canImport(UIKit)
                    MetalVisualizerSurface(
                        preset: store.selectedVisualizer,
                        spectrumAnalyzer: store.audioEngine.spectrumAnalyzer,
                        accentMix: store.visualizerAccentMix,
                        speed: store.visualizerSpeed,
                        intensity: store.visualizerIntensity,
                        isPaused: scenePhase != .active
                    )
                    .ignoresSafeArea()
                    .opacity(0.82)
                    #else
                    Palette.pageHeaderGradient(
                        tint: store.visualizerAccentMix > 0.5 ? Palette.waveYMTop : Palette.blood
                    )
                    .ignoresSafeArea()
                    #endif
                } else {
                    FullBleedCoverView(
                        coverRef: store.currentSong?.coverRef,
                        fallbackImage: store.currentArtwork,
                        tint: store.visualizerAccentMix > 0.5 ? Palette.waveYMTop : Palette.blood
                    )
                    .blur(radius: 46)
                    .scaleEffect(1.18)
                    .ignoresSafeArea()
                }

                // Readability scrim over shaders or blurred ambient artwork
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.36),
                        Color.black.opacity(0.24),
                        Color.black.opacity(0.56)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                VStack(spacing: 16) {
                    // Top bar with Liquid Glass buttons & Apple Audio Route Picker on the right
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .liquidGlass(cornerRadius: 18, tintOpacity: 0.10)
                        }

                        Spacer()

                        Picker("Режим", selection: $bindableStore.fullscreenMode) {
                            ForEach(availableModes) { mode in
                                Image(systemName: mode.systemImage).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                        .padding(4)
                        .liquidGlass(cornerRadius: 16, tintOpacity: 0.08)

                        Spacer()

                        // Native Apple Audio Devices / AirPlay / AirPods Route Picker
                        #if canImport(UIKit)
                        AudioRoutePickerButton()
                            .frame(width: 36, height: 36)
                            .liquidGlass(cornerRadius: 18, tintOpacity: 0.10)
                            .accessibilityLabel("Аудиоустройства")
                        #else
                        Color.clear.frame(width: 36, height: 36)
                        #endif
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)

                    // Content Area
                    switch store.fullscreenMode {
                    case .artwork:
                        artworkView
                    case .lyrics:
                        lyricsView
                            .task(id: store.currentSongID) {
                                if store.currentLyrics == nil && !store.isLoadingLyrics {
                                    store.fetchLyricsForCurrentSong()
                                }
                            }
                    case .queue:
                        queueView
                    case .visualizer:
                        EmptyView()
                    }
                }
            }
        }
        .background(Palette.background.ignoresSafeArea())
        .offset(y: dismissDragOffset)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    // Only track clear downward drags (don't fight horizontal visualizer swipes or sliders)
                    guard !isDraggingSlider,
                          value.translation.height > 0,
                          abs(value.translation.height) > abs(value.translation.width) * 1.4 else {
                        return
                    }
                    dismissDragOffset = value.translation.height * 0.65
                }
                .onEnded { value in
                    guard !isDraggingSlider else {
                        dismissDragOffset = 0
                        return
                    }
                    if value.translation.height > 110 && abs(value.translation.height) > abs(value.translation.width) * 1.3 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dismissDragOffset = 0
                        }
                    }
                }
        )
        .onChange(of: store.currentTime) { _, newValue in
            if !isDraggingSlider {
                sliderValue = newValue
            }
        }
        .onChange(of: store.visualizerShowLyrics) { _, show in
            if show && store.currentLyrics == nil && !store.isLoadingLyrics {
                store.fetchLyricsForCurrentSong()
            }
        }
        .onAppear {
            sliderValue = store.currentTime
        }
        .onChange(of: store.visualizerSpeed) { _, _ in store.schedulePersist() }
        .onChange(of: store.visualizerIntensity) { _, _ in store.schedulePersist() }
        .onChange(of: store.visualizerShowLyrics) { _, _ in store.schedulePersist() }
        .onChange(of: store.selectedVisualizer) { _, _ in store.schedulePersist() }
    }

    // MARK: - Artwork Mode (Cover above, Liquid Glass Controls anchored at bottom)

    private var artworkView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            if let song = store.currentSong {
                CoverView(coverRef: song.coverRef, placeholder: .track, cornerRadius: 22)
                    .matchedGeometryEffect(id: "playerCover", in: namespace)
                    .frame(maxWidth: 310, maxHeight: 310)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.24), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.55), radius: 28, y: 14)
                    .padding(.horizontal, 28)

                Spacer(minLength: 20)

                // Compact Liquid Glass Track Info + Progress + Transport Deck anchored firmly at the bottom
                VStack(spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(song.title)
                                    .font(.system(size: 17, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if store.isExplicitTrack(song) {
                                    ExplicitBadge(size: 16)
                                }
                                if store.isLosslessTrack(song) {
                                    LosslessBadge(size: 16)
                                }
                            }
                            Button {
                                dismiss()
                                store.openArtist(named: song.artist, artistId: song.ymArtistId)
                            } label: {
                                Text(song.artist)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Palette.dim)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Button {
                                store.addToPlaylistSong = song
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 32, height: 32)
                                    .background(Color.white.opacity(0.10), in: Circle())
                            }
                            .accessibilityLabel("Добавить в плейлист")

                            Button {
                                store.toggleLike(song)
                            } label: {
                                let liked = store.isLiked(song)
                                Image(systemName: liked ? "heart.fill" : "heart")
                                    .font(.system(size: 16))
                                    .foregroundStyle(liked ? (song.isYandexMusic ? Palette.ymLikedTop : Palette.bright) : .white.opacity(0.85))
                                    .frame(width: 32, height: 32)
                                    .background(Color.white.opacity(0.10), in: Circle())
                            }
                        }
                    }

                    // Seek Slider
                    VStack(spacing: 2) {
                        Slider(
                            value: $sliderValue,
                            in: 0...max(store.duration, 1),
                            onEditingChanged: { editing in
                                isDraggingSlider = editing
                                if !editing {
                                    store.seek(to: sliderValue)
                                }
                            }
                        )
                        .tint(isDraggingSlider ? Palette.bright : .white)

                        HStack {
                            Text(Formatters.timeSeconds(isDraggingSlider ? sliderValue : store.currentTime))
                            Spacer()
                            Text("-" + Formatters.timeSeconds(max(0, store.duration - (isDraggingSlider ? sliderValue : store.currentTime))))
                        }
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                    }

                    // Transport Controls
                    HStack(spacing: 18) {
                        if !isStrictYMWave {
                            Button {
                                store.toggleShuffle()
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(store.queue.isShuffled ? Palette.bright : .white.opacity(0.75))
                                    .frame(width: 30, height: 30)
                            }
                        } else {
                            Color.clear.frame(width: 30, height: 30)
                        }

                        Button {
                            store.playPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 19))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                        }

                        Button {
                            store.togglePlayPause()
                        } label: {
                            Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 50, height: 50)
                                .background(
                                    ZStack {
                                        Circle().fill(Palette.blood.opacity(0.88))
                                        Circle().stroke(Color.white.opacity(0.35), lineWidth: 1)
                                    }
                                )
                                .shadow(color: Palette.blood.opacity(0.45), radius: 12, y: 4)
                        }

                        Button {
                            store.playNext()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 19))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                        }

                        Button {
                            store.cycleRepeat()
                        } label: {
                            Image(systemName: store.queue.repeatMode.systemImage)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(store.queue.repeatMode == .off ? .white.opacity(0.75) : Palette.bright)
                                .frame(width: 30, height: 30)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .liquidGlass(cornerRadius: 24, tintOpacity: 0.08)
                .padding(.horizontal, 14)
                .padding(.bottom, 20)
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    // MARK: - Synced Lyrics Mode (LRCLIB over Liquid Glass)

    private var lyricsView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if store.isLoadingLyrics {
                        ProgressView("Поиск текста...")
                            .tint(Palette.bright)
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                    } else if let lyrics = store.currentLyrics, lyrics.hasSynced {
                        let currentMs = Int(store.currentTime * 1000)
                        let activeIndex = lyrics.syncedLines.lastIndex(where: { $0.timeMs <= currentMs }) ?? 0

                        ForEach(Array(lyrics.syncedLines.enumerated()), id: \.element.id) { idx, line in
                            Text(line.text)
                                .font(.system(size: idx == activeIndex ? 24 : 20, weight: idx == activeIndex ? .bold : .medium, design: .rounded))
                                .foregroundStyle(idx == activeIndex ? .white : Color.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                                .onTapGesture {
                                    store.seek(to: Double(line.timeMs) / 1000.0)
                                }
                                .animation(.easeInOut(duration: 0.2), value: activeIndex)
                        }
                        .onChange(of: activeIndex) { _, newIdx in
                            if lyrics.syncedLines.indices.contains(newIdx) {
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    proxy.scrollTo(lyrics.syncedLines[newIdx].id, anchor: .center)
                                }
                            }
                        }
                    } else if let plain = store.currentLyrics?.plainText, !plain.isEmpty {
                        Text(plain)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white)
                            .lineSpacing(8)
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "quote.bubble")
                                .font(.system(size: 36))
                                .foregroundStyle(Palette.faint)
                            Text("Текст песни не найден")
                                .foregroundStyle(Palette.dim)
                            PillButton(title: "Повторить поиск", systemImage: "arrow.clockwise") {
                                store.fetchLyricsForCurrentSong()
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    }
                }
                .padding(22)
            }
            .liquidGlass(cornerRadius: 24, tintOpacity: 0.06)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Queue Mode (Liquid Glass, Editable & Reorderable, Manual Queue Section)

    private var queueView: some View {
        let manualSongs = store.songStore.resolve(store.queue.manualUpNext)
        let upcoming = store.songStore.resolve(store.queue.rest)

        return VStack(spacing: 8) {
            HStack {
                Text("Очередь")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                if !isStrictYMWave && (!manualSongs.isEmpty || !upcoming.isEmpty) {
                    Button(isEditingQueue ? "Готово" : "Изменить") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isEditingQueue.toggle()
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.bright)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            List {
                if let current = store.currentSong {
                    Section {
                        TrackRow(
                            song: current,
                            index: nil,
                            isCurrent: true,
                            isPlaying: store.isPlaying,
                            isLiked: store.isLiked(current),
                            isExplicit: store.isExplicitTrack(current),
                            isLossless: store.isLosslessTrack(current),
                            isDownloaded: store.isDownloadedOffline(current),
                            isDownloading: store.downloadingSongIDs.contains(current.id),
                            onTap: { store.togglePlayPause() },
                            onToggleLike: { store.toggleLike(current) },
                            onAddToPlaylist: { store.addToPlaylistSong = current },
                            onGoToArtist: {
                                dismiss()
                                store.openArtist(named: current.artist, artistId: current.ymArtistId)
                            },
                            onDownloadOffline: current.isLocal ? nil : { store.downloadSongOffline(current) },
                            onRemoveOffline: current.isLocal ? nil : { store.removeOfflineDownload(for: current) }
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    } header: {
                        Text("Сейчас играет")
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }

                if !manualSongs.isEmpty {
                    Section {
                        ForEach(Array(manualSongs.enumerated()), id: \.offset) { idx, song in
                            TrackRow(
                                song: song,
                                index: idx,
                                isCurrent: false,
                                isPlaying: false,
                                isLiked: store.isLiked(song),
                                isExplicit: store.isExplicitTrack(song),
                                isLossless: store.isLosslessTrack(song),
                                isDownloaded: store.isDownloadedOffline(song),
                                isDownloading: store.downloadingSongIDs.contains(song.id),
                                onTap: { store.playManualQueueItem(at: idx) },
                                onToggleLike: { store.toggleLike(song) },
                                onAddToPlaylist: { store.addToPlaylistSong = song },
                                onGoToArtist: {
                                    dismiss()
                                    store.openArtist(named: song.artist, artistId: song.ymArtistId)
                                },
                                onDownloadOffline: song.isLocal ? nil : { store.downloadSongOffline(song) },
                                onRemoveOffline: song.isLocal ? nil : { store.removeOfflineDownload(for: song) }
                            )
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                        .onDelete { offsets in
                            for idx in offsets.sorted(by: >) {
                                store.removeManualQueueItem(at: idx)
                            }
                        }
                        .onMove { source, destination in
                            store.moveManualQueueItems(from: source, to: destination)
                        }
                    } header: {
                        HStack {
                            Text("Добавлено вручную")
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            Button("Очистить") {
                                store.clearManualQueue()
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.bright)
                        }
                    }
                }

                if !upcoming.isEmpty {
                    Section {
                        ForEach(Array(upcoming.enumerated()), id: \.offset) { offset, song in
                            let targetIndex = store.queue.currentIndex + 1 + offset
                            TrackRow(
                                song: song,
                                index: offset,
                                isCurrent: false,
                                isPlaying: false,
                                isLiked: store.isLiked(song),
                                isExplicit: store.isExplicitTrack(song),
                                isLossless: store.isLosslessTrack(song),
                                isDownloaded: store.isDownloadedOffline(song),
                                isDownloading: store.downloadingSongIDs.contains(song.id),
                                onTap: {
                                    if let id = store.queue.jump(to: targetIndex),
                                       let target = store.songStore[id] {
                                        store.playSong(target, autoPlay: true)
                                    }
                                },
                                onToggleLike: { store.toggleLike(song) },
                                onAddToPlaylist: { store.addToPlaylistSong = song },
                                onGoToArtist: {
                                    dismiss()
                                    store.openArtist(named: song.artist, artistId: song.ymArtistId)
                                },
                                onDownloadOffline: song.isLocal ? nil : { store.downloadSongOffline(song) },
                                onRemoveOffline: song.isLocal ? nil : { store.removeOfflineDownload(for: song) }
                            )
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                        .onDelete { offsets in
                            for offset in offsets.sorted(by: >) {
                                store.removeUpcomingQueueItem(at: offset)
                            }
                        }
                        .onMove { source, destination in
                            guard !isStrictYMWave else { return }
                            store.moveUpcomingQueueItems(from: source, to: destination)
                        }
                    } header: {
                        Text(isStrictYMWave ? "Далее (строгий порядок Волны)" : "Далее в очереди")
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(isEditingQueue ? .active : .inactive))
        }
        .liquidGlass(cornerRadius: 24, tintOpacity: 0.06)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }
}

// MARK: - Full-Bleed Artwork Background (used when shaders are disabled)

private struct FullBleedCoverView: View {
    let coverRef: String?
    let fallbackImage: PlatformImage?
    let tint: Color

    @State private var loadedImage: PlatformImage?

    private var highResRef: String? {
        guard let ref = coverRef, !ref.isEmpty else { return nil }
        if ref.contains("avatars.yandex.net") && ref.hasSuffix("/400x400") {
            return String(ref.dropLast("/400x400".count)) + "/1000x1000"
        }
        return ref
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image = loadedImage ?? fallbackImage {
                    #if canImport(UIKit)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                    #else
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                    #endif
                } else {
                    Palette.pageHeaderGradient(tint: tint)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .task(id: coverRef) {
            guard let ref = coverRef, !ref.isEmpty else {
                loadedImage = nil
                return
            }
            if let hiRef = highResRef, hiRef != ref,
               let hiImg = await CoverCache.shared.image(for: hiRef) {
                if !Task.isCancelled {
                    loadedImage = hiImg
                }
                return
            }
            if let img = await CoverCache.shared.image(for: ref) {
                if !Task.isCancelled {
                    loadedImage = img
                }
            }
        }
    }
}
