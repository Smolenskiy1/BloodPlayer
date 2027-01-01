import SwiftUI

struct RootView: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var playerNamespace

    var body: some View {
        @Bindable var bindableStore = store

        ZStack(alignment: .bottom) {
            TabView(selection: $bindableStore.selectedTab) {
                NavigationStack {
                    HomeView()
                }
                .tabItem {
                    Label("Главная", systemImage: "house.fill")
                }
                .tag(PlayerTab.home)

                NavigationStack {
                    LibraryView()
                }
                .tabItem {
                    Label("Медиатека", systemImage: "music.note.list")
                }
                .tag(PlayerTab.library)

                NavigationStack {
                    SettingsView()
                }
                .tabItem {
                    Label("Настройки", systemImage: "gearshape.fill")
                }
                .tag(PlayerTab.settings)
            }
            .tint(Palette.bright)

            // Floating Mini-Player directly above the TabBar
            if store.currentSong != nil {
                MiniPlayerBar(namespace: playerNamespace)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 54)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Unified Toast Overlay (with Undo action support)
            ToastHost(toast: store.currentToast, onAction: {
                store.performUndo()
            })
        }
        .background(Palette.background.ignoresSafeArea())
        .onOpenURL { url in
            if url.scheme == "bloodplayer", store.currentSong != nil {
                store.isFullscreenPlayerPresented = true
            }
        }
        .fullScreenCover(isPresented: $bindableStore.isFullscreenPlayerPresented) {
            FullscreenPlayerView(namespace: playerNamespace)
                .environment(store)
        }
        .sheet(isPresented: $bindableStore.isLinkImportPresented) {
            LinkImportSheet()
                .environment(store)
                .presentationDetents([.medium, .large])
                .presentationCornerRadius(24)
        }
        .sheet(isPresented: $bindableStore.isEqualizerPresented) {
            EqualizerView()
                .environment(store)
                .presentationDetents([.large])
                .presentationCornerRadius(24)
        }
        .sheet(item: $bindableStore.addToPlaylistSong) { song in
            AddToPlaylistSheet(song: song)
                .environment(store)
                .presentationDetents([.medium, .large])
                .presentationCornerRadius(24)
        }
        .sheet(item: $bindableStore.inspectArtistTarget) { target in
            NavigationStack {
                let targetURI = target.ymArtistId.map { "ym_artist:\($0):\(target.name)" } ?? "artist:\(target.name)"
                PlaylistDetailView(playlistURI: targetURI)
                    .environment(store)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Закрыть") {
                                store.inspectArtistTarget = nil
                            }
                            .foregroundStyle(Palette.dim)
                        }
                    }
            }
            .presentationCornerRadius(24)
        }
        .onChange(of: scenePhase) { _, phase in
            store.setAppActive(phase == .active)
        }
        .onChange(of: store.isFullscreenPlayerPresented) { _, _ in
            store.updateSpectrumState()
        }
    }
}
