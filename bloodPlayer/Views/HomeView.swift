import SwiftUI

struct HomeView: View {
    @Environment(PlayerStore.self) private var store

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 5 { return "Доброй ночи" }
        if hour < 12 { return "Доброе утро" }
        if hour < 18 { return "Добрый день" }
        return "Добрый вечер"
    }

    private struct QuickTile: Identifiable {
        let id: String
        let title: String
        let coverRef: String?
        let placeholder: CoverView.PlaceholderStyle
        let isActive: Bool
        let destinationURI: String
    }

    private var quickTiles: [QuickTile] {
        var tiles: [QuickTile] = []

        if !store.offlineFiles.isEmpty && store.isOffline {
            tiles.append(QuickTile(
                id: SpecialURI.offline,
                title: "Скачанные треки",
                coverRef: nil,
                placeholder: .offline,
                isActive: store.queue.sourcePlaylistURI == SpecialURI.offline,
                destinationURI: SpecialURI.offline
            ))
        }

        if store.isYMActive {
            tiles.append(QuickTile(
                id: SpecialURI.ymLiked,
                title: "Мне нравится",
                coverRef: nil,
                placeholder: .ymLiked,
                isActive: store.queue.sourcePlaylistURI == SpecialURI.ymLiked,
                destinationURI: SpecialURI.ymLiked
            ))
        }

        tiles.append(QuickTile(
            id: SpecialURI.wave,
            title: "Волна",
            coverRef: nil,
            placeholder: store.isYandexWaveActive ? .waveYM : .waveLink,
            isActive: store.queue.sourcePlaylistURI == SpecialURI.wave,
            destinationURI: SpecialURI.wave
        ))

        if !store.offlineFiles.isEmpty && !store.isOffline {
            tiles.append(QuickTile(
                id: SpecialURI.offline,
                title: "Скачанные треки",
                coverRef: nil,
                placeholder: .offline,
                isActive: store.queue.sourcePlaylistURI == SpecialURI.offline,
                destinationURI: SpecialURI.offline
            ))
        }

        tiles.append(QuickTile(
            id: SpecialURI.liked,
            title: "Любимые треки",
            coverRef: nil,
            placeholder: .liked,
            isActive: store.queue.sourcePlaylistURI == SpecialURI.liked,
            destinationURI: SpecialURI.liked
        ))

        tiles.append(QuickTile(
            id: SpecialURI.local,
            title: "На устройстве",
            coverRef: nil,
            placeholder: .folder,
            isActive: store.queue.sourcePlaylistURI == SpecialURI.local,
            destinationURI: SpecialURI.local
        ))

        for album in store.displayAlbums.prefix(4) {
            tiles.append(QuickTile(
                id: album.id,
                title: album.title,
                coverRef: album.coverRef,
                placeholder: .track,
                isActive: store.queue.sourcePlaylistURI == album.id,
                destinationURI: album.id
            ))
        }

        return Array(tiles.prefix(6))
    }

    private let tileColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Large greeting header (matches macOS "Добрый вечер") + Offline badge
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
                .padding(.bottom, -8)

                // 2-column quick access tiles (matches macOS home.blood draw_tile grid)
                LazyVGrid(columns: tileColumns, spacing: 10) {
                    ForEach(quickTiles) { tile in
                        NavigationLink {
                            PlaylistDetailView(playlistURI: tile.destinationURI)
                        } label: {
                            HStack(spacing: 10) {
                                CoverView(coverRef: tile.coverRef, placeholder: tile.placeholder, cornerRadius: 0)
                                    .frame(width: 56, height: 56)

                                Text(tile.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(tile.isActive ? Palette.bright : Palette.text)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                Spacer(minLength: 4)

                                if tile.isActive && store.isPlaying {
                                    LiveWaveIcon(isPlaying: true, color: Palette.blood, barWidth: 2, maxHeight: 12)
                                        .padding(.trailing, 8)
                                }
                            }
                            .frame(height: 56)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                // Albums shelf (local + downloaded offline albums; opens album tracklist page)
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
                Palette.pageHeaderGradient(tint: Palette.homeHeaderTint)
                    .frame(height: 360)
            }
            .ignoresSafeArea()
        )
        .navigationBarHidden(true)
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
        VStack(alignment: .leading, spacing: 6) {
            CoverView(coverRef: coverRef, placeholder: placeholder, cornerRadius: 10)
                .frame(width: 136, height: 136)
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if isExplicit {
                    ExplicitBadge(size: 12)
                }
                if isLossless {
                    LosslessBadge(size: 12)
                }
            }
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Palette.dim)
                .lineLimit(1)
        }
        .frame(width: 136, alignment: .leading)
    }
}
