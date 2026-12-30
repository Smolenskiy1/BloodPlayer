import SwiftUI

struct SearchView: View {
    @Environment(PlayerStore.self) private var store
    @State private var query = ""
    @FocusState private var isFocused: Bool

    private var looksLikeURL: Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
    }

    private var localMatches: [Song] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = store.localSongs
        if q.isEmpty { return Array(pool.prefix(15)) }
        return pool.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    private var ymMatches: [Song] {
        guard store.isYMActive else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let unique = store.allCachedYMSongs
        if q.isEmpty { return Array(unique.prefix(10)) }
        return unique.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Поиск")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                // Search bar with built-in Paste button
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Palette.faint)
                    TextField("Треки, альбомы, плейлисты...", text: $query)
                        .foregroundStyle(Palette.text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($isFocused)
                        .submitLabel(.search)

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Palette.faint)
                        }
                    }

                    PasteIconButton { pasted in
                        query = pasted
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 16)

                if !localMatches.isEmpty {
                    sectionHeader("На устройстве")
                    LazyVStack(spacing: 2) {
                        ForEach(Array(localMatches.enumerated()), id: \.element.id) { idx, song in
                            TrackRow(
                                song: song,
                                index: idx,
                                isCurrent: store.currentSongID == song.id,
                                isPlaying: store.currentSongID == song.id && store.isPlaying,
                                isLiked: store.isLiked(song),
                                onTap: {
                                    store.playPlaylist(
                                        uri: "search:local",
                                        songIDs: localMatches.map(\.id),
                                        startAt: idx
                                    )
                                },
                                onToggleLike: { store.toggleLike(song) },
                                onAddToQueue: { store.enqueueNext(song) }
                            )
                        }
                    }
                }

                if store.isYMActive && !ymMatches.isEmpty {
                    sectionHeader("Яндекс Музыка")
                    LazyVStack(spacing: 2) {
                        ForEach(Array(ymMatches.enumerated()), id: \.element.id) { idx, song in
                            TrackRow(
                                song: song,
                                index: idx,
                                isCurrent: store.currentSongID == song.id,
                                isPlaying: store.currentSongID == song.id && store.isPlaying,
                                isLiked: store.isLiked(song),
                                onTap: {
                                    store.playPlaylist(
                                        uri: "search:ym",
                                        songIDs: ymMatches.map(\.id),
                                        startAt: idx
                                    )
                                },
                                onToggleLike: { store.toggleLike(song) },
                                onAddToQueue: { store.enqueueNext(song) }
                            )
                        }
                    }
                }
            }
            .padding(.bottom, 130)
        }
        .background(Palette.secondaryBackground.ignoresSafeArea())
        .navigationBarHidden(true)
        .onAppear {
            isFocused = true
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .semibold, design: .rounded))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 16)
    }

    private func openLinkSheet(with urlString: String) {
        store.prefilledLinkURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        store.isLinkImportPresented = true
    }
}
