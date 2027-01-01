import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Live 5-Bar Equalizer Indicator (`live_wave`)

struct LiveWaveIcon: View {
    @Environment(\.scenePhase) private var scenePhase
    let isPlaying: Bool
    var color: Color = Palette.bright
    var barWidth: CGFloat = 2.5
    var maxHeight: CGFloat = 14

    @State private var phase = false

    private let ratios: [CGFloat] = [0.45, 0.95, 0.65, 1.0, 0.55]
    private let durations: [Double] = [0.46, 0.38, 0.52, 0.42, 0.50]

    private var shouldAnimate: Bool {
        isPlaying && scenePhase == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(
                        width: barWidth,
                        height: shouldAnimate
                            ? max(3, maxHeight * (phase ? ratios[index] : (1.15 - ratios[index]) * 0.65))
                            : (isPlaying ? max(3, maxHeight * ratios[index] * 0.65) : max(3, maxHeight * 0.25))
                    )
                    .animation(
                        shouldAnimate
                            ? .easeInOut(duration: durations[index]).repeatForever(autoreverses: true)
                            : .easeOut(duration: 0.2),
                        value: phase
                    )
            }
        }
        .frame(height: maxHeight)
        .onAppear {
            phase = shouldAnimate
        }
        .onChange(of: shouldAnimate) { _, active in
            phase = active
        }
    }
}

// MARK: - Cover View (Async cached artwork + special gradient placeholders)

struct CoverView: View {
    enum PlaceholderStyle {
        case track
        case liked
        case waveLink
        case waveYM
        case ymLiked
        case folder
        case offline
    }

    let coverRef: String?
    var placeholder: PlaceholderStyle = .track
    var cornerRadius: CGFloat = 10
    var onImageLoaded: ((PlatformImage) -> Void)? = nil

    @State private var loadedImage: PlatformImage?

    var body: some View {
        ZStack {
            placeholderView

            if let image = loadedImage {
                #if canImport(UIKit)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                #else
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                #endif
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: coverRef) {
            guard let ref = coverRef, !ref.isEmpty else {
                loadedImage = nil
                return
            }
            if let img = await CoverCache.shared.image(for: ref) {
                if !Task.isCancelled {
                    loadedImage = img
                    onImageLoaded?(img)
                }
            } else {
                loadedImage = nil
            }
        }
    }

    @ViewBuilder
    private var placeholderView: some View {
        switch placeholder {
        case .liked:
            ZStack {
                Palette.likedGradient
                Image(systemName: "heart.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
        case .waveLink:
            ZStack {
                Palette.waveLinkGradient
                Image(systemName: "waveform")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
        case .waveYM:
            ZStack {
                Palette.waveYMGradient
                Image(systemName: "waveform")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
        case .ymLiked:
            ZStack {
                Palette.ymLikedGradient
                Image(systemName: "heart.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Palette.ymLikedIcon)
            }
        case .folder:
            ZStack {
                Palette.coverPlaceholder
                Image(systemName: "folder.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Palette.dim)
            }
        case .offline:
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0x16A34A), Color(hex: 0x072B17)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
        case .track:
            ZStack {
                Palette.coverPlaceholder
                Image(systemName: "music.note")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Palette.faint)
            }
        }
    }
}

// MARK: - Pill Button

struct PillButton: View {
    let title: String
    var systemImage: String? = nil
    var isSelected: Bool = false
    var accent: Color = Palette.blood
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(isSelected ? .white : Palette.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? accent : Palette.surfaceElevated)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(isSelected ? Color.white.opacity(0.2) : Palette.surfaceBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Toast Host (Top safe-area pill with unified timer scheduler)

struct ToastHost: View {
    let toast: ToastMessage?
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack {
            if let toast {
                HStack(spacing: 10) {
                    Image(systemName: toast.systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(iconColor(for: toast.style))
                    Text(toast.text)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(2)

                    if let actionTitle = toast.actionTitle, let onAction {
                        Button(actionTitle, action: onAction)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Palette.blood, in: Capsule())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
        }
        .allowsHitTesting(toast?.actionTitle != nil)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: toast?.id)
    }

    private func iconColor(for style: ToastMessage.Style) -> Color {
        switch style {
        case .info: return Palette.dim
        case .success: return .green
        case .warning: return Palette.waveYMBottom
        case .error: return Palette.bright
        }
    }
}

// MARK: - Offline Status Badge

struct OfflineBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 11, weight: .bold))
            Text("Offline")
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(Palette.bright)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Palette.blood.opacity(0.22), in: Capsule())
        .overlay(Capsule().stroke(Palette.bright.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Add To Playlist Sheet (macOS Adder)

struct AddToPlaylistSheet: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let song: Song

    @State private var newPlaylistTitle = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        CoverView(coverRef: song.coverRef, placeholder: .track, cornerRadius: 8)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(song.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Palette.text)
                                    .lineLimit(1)
                                if store.isExplicitTrack(song) {
                                    ExplicitBadge(size: 14)
                                }
                                if store.isLosslessTrack(song) {
                                    LosslessBadge(size: 14)
                                }
                            }
                            Text(song.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.dim)
                                .lineLimit(1)
                        }
                    }
                    .listRowBackground(Palette.surface)
                }

                Section("Создать новый плейлист") {
                    HStack(spacing: 10) {
                        TextField("Название плейлиста", text: $newPlaylistTitle)
                            .foregroundStyle(Palette.text)
                        Button("Создать") {
                            let pl = store.createLocalPlaylist(title: newPlaylistTitle, initialSongIDs: [song.id])
                            store.songStore.upsert(song)
                            store.showToast("Добавлено в «\(pl.title)»", systemImage: "checkmark.circle.fill", style: .success)
                            dismiss()
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.bright)
                        .disabled(newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .listRowBackground(Palette.surface)
                }

                Section("Ваши плейлисты") {
                    if store.localPlaylists.isEmpty {
                        Text("Пока нет пользовательских плейлистов")
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.dim)
                            .listRowBackground(Palette.surface)
                    } else {
                        ForEach(store.localPlaylists) { pl in
                            let alreadyIn = pl.songIDs.contains(song.id)
                            Button {
                                store.addSong(song, toPlaylistURI: pl.uri)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    CoverView(coverRef: pl.coverRef, placeholder: .track, cornerRadius: 6)
                                        .frame(width: 40, height: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Palette.text)
                                        Text(Formatters.tracksCount(pl.songIDs.count))
                                            .font(.system(size: 12))
                                            .foregroundStyle(Palette.dim)
                                    }
                                    Spacer()
                                    if alreadyIn {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    } else {
                                        Image(systemName: "plus.circle")
                                            .foregroundStyle(Palette.bright)
                                    }
                                }
                            }
                            .listRowBackground(Palette.surface)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.secondaryBackground.ignoresSafeArea())
            .navigationTitle("Добавить в плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Закрыть") { dismiss() }
                        .foregroundStyle(Palette.dim)
                }
            }
        }
    }
}

// MARK: - Explicit Badge (`E`)

struct ExplicitBadge: View {
    var size: CGFloat = 14
    var dimmed: Bool = false

    var body: some View {
        Text("E")
            .font(.system(size: size * 0.68, weight: .bold))
            .foregroundStyle(dimmed ? Palette.dim : Palette.text)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous)
                    .fill(dimmed ? Color.white.opacity(0.10) : Palette.explicitBg)
            )
            .fixedSize()
            .accessibilityLabel("Без цензуры")
    }
}

// MARK: - Lossless Badge (`FLAC`)

struct LosslessBadge: View {
    var size: CGFloat = 14
    var dimmed: Bool = false

    var body: some View {
        Text("FLAC")
            .font(.system(size: size * 0.62, weight: .bold))
            .foregroundStyle(Palette.flacFg)
            .padding(.horizontal, max(5, size * 0.34))
            .frame(height: size)
            .background(
                RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous)
                    .fill(Palette.flacBg.opacity(dimmed ? 0.35 : 0.80))
            )
            .fixedSize()
            .accessibilityLabel("Lossless качество")
    }
}

// MARK: - Track Row

struct TrackRow: View {
    let song: Song
    let index: Int?
    let isCurrent: Bool
    let isPlaying: Bool
    let isLiked: Bool
    var isExplicit: Bool? = nil
    var isLossless: Bool? = nil
    var isDownloaded: Bool = false
    var isDownloading: Bool = false
    var isUnavailableOffline: Bool = false
    let onTap: () -> Void
    let onToggleLike: () -> Void
    var onAddToQueue: (() -> Void)? = nil
    var onPlayNext: (() -> Void)? = nil
    var onAddToPlaylist: (() -> Void)? = nil
    var onGoToArtist: (() -> Void)? = nil
    var onDownloadOffline: (() -> Void)? = nil
    var onRemoveOffline: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil

    var body: some View {
        let showExplicit = isExplicit ?? (song.isExplicit == true)
        let showLossless = isLossless ?? (song.isLossless == true)
        HStack(spacing: 12) {
            // Track index or live 5-bar wave indicator
            ZStack {
                if isCurrent {
                    LiveWaveIcon(isPlaying: isPlaying, color: Palette.bright)
                } else if let index {
                    Text("\(index + 1)")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Palette.faint)
                }
            }
            .frame(width: 22)

            CoverView(coverRef: song.coverRef, placeholder: .track, cornerRadius: 8)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(song.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isCurrent ? Palette.bright : Palette.text)
                        .lineLimit(1)
                    if showExplicit {
                        ExplicitBadge(size: 14)
                    }
                    if showLossless {
                        LosslessBadge(size: 14)
                    }
                }
                HStack(spacing: 5) {
                    if isDownloading {
                        ProgressView()
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                            .tint(Palette.bright)
                    } else if isDownloaded && !song.isLocal {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    }
                    Text(song.artist)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.dim)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button(action: onToggleLike) {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 15))
                    .foregroundStyle(isLiked ? (song.isYandexMusic ? Palette.ymLikedTop : Palette.bright) : Palette.faint)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)

            Text(Formatters.duration(song.durationMs))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Palette.faint)
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? Palette.surfaceElevated : Color.clear)
        )
        .opacity(isUnavailableOffline ? 0.44 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .contextMenu {
            Button(action: onTap) {
                Label("Воспроизвести", systemImage: "play.fill")
            }
            if let onPlayNext {
                Button(action: onPlayNext) {
                    Label("В очередь (следующим)", systemImage: "text.insert")
                }
            }
            if let onAddToQueue {
                Button(action: onAddToQueue) {
                    Label("Добавить в очередь", systemImage: "text.append")
                }
            }
            if let onAddToPlaylist {
                Button(action: onAddToPlaylist) {
                    Label("Добавить в плейлист", systemImage: "plus.circle")
                }
            }
            if let onGoToArtist {
                Button(action: onGoToArtist) {
                    Label("Перейти к автору", systemImage: "person.fill")
                }
            }
            if let onDownloadOffline, !isDownloaded, !song.isLocal {
                Button(action: onDownloadOffline) {
                    Label("Скачать офлайн", systemImage: "arrow.down.circle")
                }
            }
            if let onRemoveOffline, isDownloaded, !song.isLocal {
                Button(role: .destructive, action: onRemoveOffline) {
                    Label("Удалить загрузку", systemImage: "arrow.down.circle.dotted")
                }
            }
            Button(action: onToggleLike) {
                Label(isLiked ? "Убрать лайк" : "Мне нравится", systemImage: isLiked ? "heart.slash" : "heart")
            }
            if let onRemoveFromPlaylist {
                Divider()
                Button(role: .destructive, action: onRemoveFromPlaylist) {
                    Label("Убрать из плейлиста", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - Marquee Text

struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

// MARK: - Clipboard Paste Button

struct PasteIconButton: View {
    let onPaste: (String) -> Void

    var body: some View {
        Button {
            #if canImport(UIKit)
            let pasted = (UIPasteboard.general.string ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !pasted.isEmpty {
                onPaste(pasted)
            }
            #endif
        } label: {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 30, height: 30)
                .background(Palette.surfaceElevated, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Вставить")
    }
}

// MARK: - UIKit Direct Document Picker & Apple Audio Route Picker

#if canImport(UIKit)
import AVKit
import UniformTypeIdentifiers

/// Presents UIDocumentPickerViewController directly on the topmost UIViewController
/// (avoiding double SwiftUI `.sheet` bugs where "Открыть" can stay disabled on iOS).
@MainActor
final class DocumentPickerPresenter: NSObject, UIDocumentPickerDelegate {
    static let shared = DocumentPickerPresenter()

    private var onPick: (([URL]) -> Void)?

    func presentFolderPicker(onPick: @escaping (URL) -> Void) {
        guard let presenter = Self.topViewController() else { return }
        self.onPick = { urls in
            if let first = urls.first {
                onPick(first)
            }
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    func presentAudioFilesPicker(onPick: @escaping ([URL]) -> Void) {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        if let flac = UTType(filenameExtension: "flac") { types.append(flac) }
        if let ogg = UTType(filenameExtension: "ogg") { types.append(ogg) }
        present(types: types, multiple: true, asCopy: true, onPick: onPick)
    }

    private func present(
        types: [UTType],
        multiple: Bool,
        asCopy: Bool,
        onPick: @escaping ([URL]) -> Void
    ) {
        guard let presenter = Self.topViewController() else { return }
        self.onPick = onPick

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let handler = onPick
        onPick = nil
        handler?(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        onPick = nil
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

/// Native Apple AirPlay / AirPods / Bluetooth audio output selector (`AVRoutePickerView`).
struct AudioRoutePickerButton: UIViewRepresentable {
    var tintColor: UIColor = UIColor(hex: 0xF6F0F0)
    var activeTintColor: UIColor = UIColor(hex: 0xFF3550)

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.prioritizesVideoDevices = false
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
#endif

// MARK: - Liquid Glass Surface Modifier

struct LiquidGlassStyle: ViewModifier {
    var cornerRadius: CGFloat = 24
    var tintOpacity: Double = 0.08

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
                .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
        } else {
            fallbackGlass(content)
        }
        #else
        fallbackGlass(content)
        #endif
    }

    private func fallbackGlass(_ content: Content) -> some View {
        content
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.white.opacity(tintOpacity))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.34),
                                Color.white.opacity(0.10),
                                Color.white.opacity(0.04),
                                Color.white.opacity(0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }
}

extension View {
    func liquidGlass(cornerRadius: CGFloat = 24, tintOpacity: Double = 0.08) -> some View {
        modifier(LiquidGlassStyle(cornerRadius: cornerRadius, tintOpacity: tintOpacity))
    }

    /// Unified native glass card wrapper matching `docs/DESIGN_SYSTEM.md`.
    func nativeGlassCard(cornerRadius: CGFloat = Palette.Radius.lg) -> some View {
        modifier(LiquidGlassStyle(cornerRadius: cornerRadius, tintOpacity: 0.06))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Palette.surfaceBorder, lineWidth: 1)
            )
    }
}
