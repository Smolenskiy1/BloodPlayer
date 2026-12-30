import SwiftUI

struct MiniPlayerBar: View {
    @Environment(PlayerStore.self) private var store
    let namespace: Namespace.ID
    @State private var dragOffset: CGFloat = 0

    private var progress: Double {
        guard store.duration > 0 else { return 0 }
        return min(1, max(0, store.currentTime / store.duration))
    }

    var body: some View {
        if let song = store.currentSong {
            VStack(spacing: 4) {
                HStack(spacing: 10) {
                    CoverView(coverRef: song.coverRef, placeholder: .track, cornerRadius: 10)
                        .frame(width: 44, height: 44)
                        .matchedGeometryEffect(id: "playerCover", in: namespace)
                        .onTapGesture {
                            store.fullscreenMode = .artwork
                            store.isFullscreenPlayerPresented = true
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            MarqueeText(
                                text: song.title,
                                font: .system(size: 14, weight: .semibold),
                                color: .white
                            )
                            if store.isExplicitTrack(song) {
                                ExplicitBadge(size: 13)
                            }
                            if store.isLosslessTrack(song) {
                                LosslessBadge(size: 13)
                            }
                        }
                        Text(song.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.fullscreenMode = .artwork
                        store.isFullscreenPlayerPresented = true
                    }

                    Button {
                        store.toggleLike(song)
                    } label: {
                        let liked = store.isLiked(song)
                        Image(systemName: liked ? "heart.fill" : "heart")
                            .font(.system(size: 16))
                            .foregroundStyle(liked ? (song.isYandexMusic ? Palette.ymLikedTop : Palette.bright) : .white.opacity(0.8))
                            .frame(width: 32, height: 34)
                    }
                    .buttonStyle(.plain)

                    Button {
                        store.togglePlayPause()
                    } label: {
                        Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 34, height: 34)
                            .background(.white, in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        store.playNext()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)
                }

                // Thin blood-red progress line inset cleanly INSIDE the Liquid Glass pill
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.18))
                        Capsule()
                            .fill(Palette.bright)
                            .frame(width: max(0, w * progress))
                    }
                }
                .frame(height: 2.5)
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 7)
            .liquidGlass(cornerRadius: 24, tintOpacity: 0.08)
            .offset(x: dragOffset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                        dragOffset = value.translation.width * 0.45
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        if dx < -50 && abs(dx) > abs(value.translation.height) {
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                            store.playNext()
                        } else if dx > 50 && abs(dx) > abs(value.translation.height) {
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                            store.playPrevious()
                        }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            dragOffset = 0
                        }
                    }
            )
        }
    }
}
