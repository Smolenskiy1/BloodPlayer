import SwiftUI

struct HomeView: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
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
        useYandexWave ? Color(hex: 0x2D0F1E) : Color(hex: 0x161238)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Greeting header + Offline badge
                HStack(alignment: .center) {
                    Text(greeting)
                        .font(Palette.Typography.heroTitle(36))
                        .foregroundStyle(Palette.text)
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

                // Recent Tracks shelf (above Albums)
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

                // Albums shelf (below Recent)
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
                    .frame(height: 460)
                waveAuroraBackground
            }
            .ignoresSafeArea()
        )
        .navigationBarHidden(true)
        .refreshable {
            await store.refreshChartIfStale(force: true)
        }
        .onAppear {
            Task { await store.refreshChartIfStale() }
            if store.shadersEnabled && !store.effectiveBatterySaver && scenePhase == .active {
                withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) {
                    pulseWave = true
                }
            }
        }
        .onChange(of: store.shadersEnabled && !store.effectiveBatterySaver && scenePhase == .active) { _, active in
            if active {
                withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) {
                    pulseWave = true
                }
            } else {
                pulseWave = false
            }
        }
    }

    // MARK: - Full-Page Borderless Wave Aurora Background

    private var waveAuroraBackground: some View {
        let animate = store.shadersEnabled && !store.effectiveBatterySaver && scenePhase == .active && pulseWave
        let orb1Color = useYandexWave ? Color(hex: 0xE11D74) : Color(hex: 0x7C3AED)
        let orb2Color = useYandexWave ? Color(hex: 0xFFD426) : Color(hex: 0x2563EB)
        let orb3Color = useYandexWave ? Color(hex: 0xFF5A1F) : Color(hex: 0x38BDF8)

        return ZStack {
            RadialGradient(
                colors: [orb1Color.opacity(0.62), orb1Color.opacity(0.24), .clear],
                center: .center,
                startRadius: 10,
                endRadius: 280
            )
            .frame(width: 560, height: 500)
            .offset(x: animate ? -70 : -100, y: animate ? 10 : 34)
            .blendMode(.screen)

            RadialGradient(
                colors: [orb2Color.opacity(0.65), orb2Color.opacity(0.26), .clear],
                center: .center,
                startRadius: 8,
                endRadius: 250
            )
            .frame(width: 500, height: 460)
            .offset(x: animate ? 82 : 56, y: animate ? 0 : 28)
            .blendMode(.screen)

            RadialGradient(
                colors: [orb3Color.opacity(0.48), orb3Color.opacity(0.16), .clear],
                center: .center,
                startRadius: 6,
                endRadius: 220
            )
            .frame(width: 440, height: 390)
            .offset(x: animate ? 18 : -24, y: animate ? 72 : 52)
            .blendMode(.screen)

            ForEach(0..<8, id: \.self) { idx in
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [
                                (idx.isMultiple(of: 2) ? orb2Color : orb1Color).opacity(0.28),
                                .clear
                            ],
                            startPoint: .center,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 620, height: idx.isMultiple(of: 2) ? 34 : 22)
                    .rotationEffect(.degrees(Double(idx) * 22.5 + (animate ? 8.0 : 0.0)))
                    .blur(radius: 34)
                    .blendMode(.screen)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
        .allowsHitTesting(false)
    }

    // MARK: - Centered Transparent Wave Hero Area

    private var waveHeroCard: some View {
        let localCount = offlineWavePool.count
        let animate = store.shadersEnabled && pulseWave
        let btnColor = useYandexWave ? Color(hex: 0xFFE033) : Color(hex: 0x6366F1)
        let btnIconColor: Color = useYandexWave ? .black : .white

        return VStack(spacing: 14) {
            HStack(spacing: 5) {
                Image(systemName: useYandexWave ? "waveform" : "arrow.down.circle.fill")
                    .font(.system(size: 11, weight: .bold))
                Text(useYandexWave ? "Я.Музыка" : "Офлайн")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.28), in: Capsule())

            Text(useYandexWave ? "Моя волна" : "Локальная волна")
                .font(.system(size: 36, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.42), radius: 14, y: 4)

            Button {
                triggerHomeWave()
            } label: {
                ZStack {
                    Circle()
                        .fill(btnColor)
                        .frame(width: 76, height: 76)
                        .shadow(color: btnColor.opacity(0.55), radius: 22, y: 6)

                    Image(systemName: isWavePlayingNow ? "pause.fill" : "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(btnIconColor)
                        .offset(x: isWavePlayingNow ? 0 : 2)
                }
            }
            .buttonStyle(.plain)
            .scaleEffect(isWavePlayingNow && animate ? 1.06 : 1.0)

            Text(useYandexWave
                 ? "Подстраивается под ваш вкус"
                 : (localCount > 0 ? "\(Formatters.tracksCount(localCount)) · скачанные и локальные" : "Добавьте музыку или скачайте треки"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
                .lineLimit(1)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 256)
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
