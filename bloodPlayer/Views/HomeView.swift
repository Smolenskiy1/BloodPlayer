import SwiftUI

struct HomeView: View {
    @Environment(PlayerStore.self) private var store
    @State private var pulseWave = false

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 5 { return "Доброй ночи" }
        if hour < 12 { return "Доброе утро" }
        if hour < 18 { return "Добрый день" }
        return "Добрый вечер"
    }

    private var useYandexWave: Bool {
        store.isYMActive && !store.isOffline
    }

    private var offlineWavePool: [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for id in store.offlineFiles.keys where store.songStore[id] != nil {
            if seen.insert(id).inserted { ids.append(id) }
        }
        for id in store.localSongIDs {
            if seen.insert(id).inserted { ids.append(id) }
        }
        return ids
    }

    private var isWavePlayingNow: Bool {
        guard store.isPlaying, store.queue.sourcePlaylistURI == SpecialURI.wave else { return false }
        return useYandexWave ? store.isYandexWaveActive : !store.isYandexWaveActive
    }

    private var waveGradient: LinearGradient {
        if useYandexWave {
            return LinearGradient(
                colors: [Color(hex: 0xFFD426), Color(hex: 0xFF8A00), Color(hex: 0xFF4500)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [Color(hex: 0x7C3AED), Color(hex: 0x4F46E5), Color(hex: 0x2563EB)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var waveGlowColor: Color {
        useYandexWave ? Color(hex: 0xFF9F0A) : Color(hex: 0x6366F1)
    }

    private var homeHeaderTint: Color {
        useYandexWave ? Color(hex: 0xB45309) : Color(hex: 0x3730A3)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Greeting header + Offline badge
                HStack(alignment: .center) {
                    Text(greeting)
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    if store.isOffline {
                        OfflineBadge()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, -6)

                // Centered Wave Hero Area (replaces pinned playlists grid)
                waveHeroCard
                    .padding(.horizontal, 16)

                // Albums shelf (local + downloaded offline albums)
                if !store.displayAlbums.isEmpty {
                    shelfSection(title: "Альбомы") {
                        ForEach(store.displayAlbums) { album in
                            NavigationLink {
                                PlaylistDetailView(playlistURI: album.id)
                            } label: {
                                homeCardContent(
                                    title: album.title,
                                    subtitle: "\(Formatters.tracksCount(album.songIDs.count)), \(album.artist)",
                                    coverRef: album.coverRef,
                                    placeholder: .track
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Recent Tracks shelf
                if !store.recentSongs.isEmpty {
                    shelfSection(title: "Недавние") {
                        ForEach(store.recentSongs.prefix(12)) { song in
                            homeCard(
                                title: song.title,
                                subtitle: song.artist,
                                coverRef: song.coverRef,
                                placeholder: .track,
                                isExplicit: store.isExplicitTrack(song),
                                isLossless: store.isLosslessTrack(song)
                            ) {
                                store.playPlaylist(
                                    uri: "recent",
                                    songIDs: store.recentSongIDs,
                                    startAt: store.recentSongIDs.firstIndex(of: song.id) ?? 0
                                )
                            }
                        }
                    }
                }

                // Yandex Music shelves (STRICTLY hidden unless enabled & signed in)
                if store.isYMActive {
                    if !store.visibleYMPlaylists.isEmpty {
                        shelfSection(title: "Яндекс Музыка · Плейлисты") {
                            ForEach(store.visibleYMPlaylists) { pl in
                                NavigationLink {
                                    PlaylistDetailView(playlistURI: pl.uri)
                                } label: {
                                    homeCardContent(
                                        title: pl.title,
                                        subtitle: pl.subtitle,
                                        coverRef: pl.coverRef,
                                        placeholder: .ymLiked
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !store.ymChartIDs.isEmpty {
                        shelfSection(title: "Новое и популярное") {
                            ForEach(store.songStore.resolve(store.ymChartIDs.prefix(18).map { $0 })) { song in
                                homeCard(
                                    title: song.title,
                                    subtitle: song.artist,
                                    coverRef: song.coverRef,
                                    placeholder: .track,
                                    isExplicit: store.isExplicitTrack(song),
                                    isLossless: store.isLosslessTrack(song)
                                ) {
                                    store.playPlaylist(
                                        uri: SpecialURI.ymChart,
                                        songIDs: store.ymChartIDs,
                                        startAt: store.ymChartIDs.firstIndex(of: song.id) ?? 0
                                    )
                                }
                            }
                        }
                    }
                }

                // Authors shelf (circular avatars — navigates to Artist page)
                let combinedArtists = store.displayArtists
                if !combinedArtists.isEmpty {
                    shelfSection(title: "Авторы") {
                        ForEach(combinedArtists.prefix(20)) { artist in
                            NavigationLink {
                                PlaylistDetailView(playlistURI: artist.id)
                            } label: {
                                VStack(spacing: 8) {
                                    CoverView(coverRef: artist.coverRef, placeholder: .track, cornerRadius: 58)
                                        .frame(width: 116, height: 116)
                                    Text(artist.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Palette.text)
                                        .lineLimit(1)
                                        .frame(width: 116)
                                }
                            }
                            .buttonStyle(.plain)
                            .task(id: "\(artist.id)-\(store.isYMActive)") {
                                store.ensureArtistCoverIfNeeded(name: artist.name, ymArtistId: artist.ymArtistId)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 140)
        }
        .background(
            ZStack(alignment: .top) {
                Palette.background
                Palette.pageHeaderGradient(tint: homeHeaderTint)
                    .frame(height: 360)
            }
            .ignoresSafeArea()
        )
        .navigationBarHidden(true)
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                pulseWave = true
            }
        }
    }

    // MARK: - Centered Wave Hero Card

    private var waveHeroCard: some View {
        let localCount = offlineWavePool.count
        return ZStack {
            // Gradient base
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(waveGradient)

            // Ambient soft glow orbs
            Circle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 190, height: 190)
                .blur(radius: 46)
                .offset(x: -70, y: -50)

            Circle()
                .fill(Color.black.opacity(0.28))
                .frame(width: 240, height: 240)
                .blur(radius: 50)
                .offset(x: 90, y: 80)

            // Subtle concentric rings behind the center play button
            Circle()
                .stroke(Color.white.opacity(0.16), lineWidth: 1.5)
                .frame(width: pulseWave && isWavePlayingNow ? 156 : 138, height: pulseWave && isWavePlayingNow ? 156 : 138)
                .offset(y: -14)

            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                .frame(width: pulseWave && isWavePlayingNow ? 204 : 182, height: pulseWave && isWavePlayingNow ? 204 : 182)
                .offset(y: -14)

            // Subtle open-wave link in top-right corner
            VStack {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: useYandexWave ? "waveform" : "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(useYandexWave ? "Я.Музыка" : "Офлайн")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.22), in: Capsule())

                    Spacer()

                    NavigationLink {
                        PlaylistDetailView(playlistURI: SpecialURI.wave)
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 30, height: 30)
                            .background(Color.black.opacity(0.22), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(16)

            // Center Play/Pause Button + Title
            VStack(spacing: 14) {
                Button {
                    triggerHomeWave()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.black.opacity(0.24))
                            .frame(width: 82, height: 82)
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.45), lineWidth: 1.5)
                            )
                            .shadow(color: Color.black.opacity(0.32), radius: 16, y: 8)

                        Image(systemName: isWavePlayingNow ? "pause.fill" : "play.fill")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: isWavePlayingNow ? 0 : 2)
                    }
                }
                .buttonStyle(.plain)
                .scaleEffect(isWavePlayingNow && pulseWave ? 1.04 : 1.0)

                VStack(spacing: 3) {
                    Text(useYandexWave ? "Моя волна" : "Локальная волна")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    Text(useYandexWave
                         ? "Подстраивается под ваш вкус"
                         : (localCount > 0 ? "\(Formatters.tracksCount(localCount)) · скачанные и локальные" : "Добавьте музыку или скачайте треки"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(1)
                }
            }
            .padding(.top, 12)
        }
        .frame(height: 248)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: waveGlowColor.opacity(0.26), radius: 22, y: 10)
    }

    private func triggerHomeWave() {
        if useYandexWave {
            if store.queue.sourcePlaylistURI == SpecialURI.wave && store.isYandexWaveActive {
                store.togglePlayPause()
                return
            }
            store.waveMode = .yandexMusic
            store.waveSourceMode = .yandexMusic
            store.queue.setShuffled(false, forceDisabled: true)
            store.schedulePersist()
            Task { await store.loadYandexWave(append: false, autoPlay: true) }
        } else {
            if store.queue.sourcePlaylistURI == SpecialURI.wave && !store.isYandexWaveActive {
                store.togglePlayPause()
                return
            }
            let pool = offlineWavePool
            guard !pool.isEmpty else {
                store.showToast("Нет скачанных или локальных треков", systemImage: "waveform", style: .error)
                return
            }
            store.waveMode = .link
            store.waveSourceMode = .link
            store.schedulePersist()
            store.playPlaylist(uri: SpecialURI.wave, songIDs: pool.shuffled(), startAt: 0)
        }
    }

    private func shelfSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    content()
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func homeCard(
        title: String,
        subtitle: String,
        coverRef: String?,
        placeholder: CoverView.PlaceholderStyle,
        isExplicit: Bool = false,
        isLossless: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            homeCardContent(
                title: title,
                subtitle: subtitle,
                coverRef: coverRef,
                placeholder: placeholder,
                isExplicit: isExplicit,
                isLossless: isLossless
            )
        }
        .buttonStyle(.plain)
    }

    private func homeCardContent(
        title: String,
        subtitle: String,
        coverRef: String?,
        placeholder: CoverView.PlaceholderStyle,
        isExplicit: Bool = false,
        isLossless: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverView(coverRef: coverRef, placeholder: placeholder, cornerRadius: 8)
                .frame(width: 140, height: 140)

            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if isExplicit {
                    ExplicitBadge()
                }
                if isLossless {
                    LosslessBadge()
                }
            }
            .frame(width: 140, alignment: .leading)

            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Palette.dim)
                .lineLimit(1)
                .frame(width: 140, alignment: .leading)
        }
    }
}
