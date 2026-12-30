import MetalKit
import SwiftUI

// MARK: - 16-byte Aligned GPU Uniform Struct (48 bytes, mirrors Shaders.metal)

struct VisualUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var bass: Float
    var mid: Float
    var high: Float
    var beat: Float
    var accentMix: Float   // 0 = blood (#E0122F), 1 = yandex wave (#FF3B1F -> #FFB800)
    var speed: Float       // 0.25..2.0
    var intensity: Float   // 0.4..2.0
    var _pad0: Float = 0
    var _pad1: Float = 0
}

// MARK: - MTKView Wrapper

#if canImport(UIKit)
struct MetalVisualizerSurface: UIViewRepresentable {
    let preset: VisualizerPreset
    let spectrumAnalyzer: SpectrumAnalyzer
    let accentMix: Float
    var speed: Float = 1.0
    var intensity: Float = 1.0
    var isPaused: Bool = false

    func makeCoordinator() -> Coordinator {
        Coordinator(spectrumAnalyzer: spectrumAnalyzer)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.isPaused = isPaused
        view.enableSetNeedsDisplay = false
        // Cap at 60 fps (30 fps in Low Power Mode) for much lower GPU/battery draw
        view.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        view.clearColor = MTLClearColor(red: 0.067, green: 0.051, blue: 0.055, alpha: 1.0)

        context.coordinator.configure(device: view.device)
        context.coordinator.preset = preset
        context.coordinator.accentMix = accentMix
        context.coordinator.speed = speed
        context.coordinator.intensity = intensity
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.preset = preset
        context.coordinator.accentMix = accentMix
        context.coordinator.speed = speed
        context.coordinator.intensity = intensity
        if uiView.isPaused != isPaused {
            uiView.isPaused = isPaused
        }
        let targetFPS = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        if uiView.preferredFramesPerSecond != targetFPS {
            uiView.preferredFramesPerSecond = targetFPS
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private let spectrumAnalyzer: SpectrumAnalyzer
        private var commandQueue: MTLCommandQueue?
        private var device: MTLDevice?
        private var pipelines: [VisualizerPreset: MTLRenderPipelineState] = [:]

        // Ping-pong textures for Feedback Vortex & Pulse Ring
        private var pingPongTextures: [MTLTexture] = []
        private var pingPongIndex = 0
        private var lastTextureSize: CGSize = .zero

        private var startTime: CFTimeInterval = CACurrentMediaTime()
        private var smoothedAccentMix: Float = 0

        var preset: VisualizerPreset = .circularHalo
        var accentMix: Float = 0
        var speed: Float = 1.0
        var intensity: Float = 1.0

        init(spectrumAnalyzer: SpectrumAnalyzer) {
            self.spectrumAnalyzer = spectrumAnalyzer
            super.init()
        }

        func configure(device: MTLDevice?) {
            guard let device else { return }
            self.device = device
            self.commandQueue = device.makeCommandQueue()

            guard let library = device.makeDefaultLibrary(),
                  let vertexFn = library.makeFunction(name: "fullscreenVertex") else {
                return
            }

            for item in VisualizerPreset.allCases {
                guard let fragmentFn = library.makeFunction(name: item.fragmentFunctionName) else {
                    continue
                }
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = vertexFn
                descriptor.fragmentFunction = fragmentFn
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                pipelines[item] = try? device.makeRenderPipelineState(descriptor: descriptor)
            }
        }

        private func ensurePingPongTextures(size: CGSize) {
            guard let device, size.width > 0, size.height > 0 else { return }
            if lastTextureSize == size && pingPongTextures.count == 2 { return }
            lastTextureSize = size

            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: Int(size.width),
                height: Int(size.height),
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private

            pingPongTextures = [
                device.makeTexture(descriptor: desc),
                device.makeTexture(descriptor: desc)
            ].compactMap { $0 }
            pingPongIndex = 0
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            ensurePingPongTextures(size: size)
        }

        func draw(in view: MTKView) {
            let targetFPS = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
            if view.preferredFramesPerSecond != targetFPS {
                view.preferredFramesPerSecond = targetFPS
            }

            guard let commandQueue,
                  let pipeline = pipelines[preset],
                  let drawable = view.currentDrawable,
                  let renderPassDescriptor = view.currentRenderPassDescriptor,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                return
            }

            let snap = spectrumAnalyzer.snapshot()
            smoothedAccentMix += (accentMix - smoothedAccentMix) * 0.08

            var uniforms = VisualUniforms(
                resolution: SIMD2<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height)),
                time: Float(CACurrentMediaTime() - startTime),
                bass: snap.bass,
                mid: snap.mid,
                high: snap.high,
                beat: snap.beat,
                accentMix: smoothedAccentMix,
                speed: speed,
                intensity: intensity
            )

            var bands = snap.bands
            if bands.count != SpectrumAnalyzer.bandCount {
                bands = Array(repeating: 0.02, count: SpectrumAnalyzer.bandCount)
            }

            if preset.usesFeedback {
                ensurePingPongTextures(size: view.drawableSize)
                if pingPongTextures.count == 2 {
                    let readTex = pingPongTextures[pingPongIndex]
                    let writeTex = pingPongTextures[1 - pingPongIndex]

                    let offscreenPass = MTLRenderPassDescriptor()
                    offscreenPass.colorAttachments[0].texture = writeTex
                    offscreenPass.colorAttachments[0].loadAction = .clear
                    offscreenPass.colorAttachments[0].storeAction = .store

                    if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: offscreenPass) {
                        encoder.setRenderPipelineState(pipeline)
                        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VisualUniforms>.stride, index: 0)
                        bands.withUnsafeBytes { raw in
                            if let base = raw.baseAddress {
                                encoder.setFragmentBytes(base, length: raw.count, index: 1)
                            }
                        }
                        encoder.setFragmentTexture(readTex, index: 0)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                        encoder.endEncoding()
                    }

                    if let blit = commandBuffer.makeBlitCommandEncoder() {
                        let width = min(writeTex.width, drawable.texture.width)
                        let height = min(writeTex.height, drawable.texture.height)
                        blit.copy(
                            from: writeTex,
                            sourceSlice: 0,
                            sourceLevel: 0,
                            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                            sourceSize: MTLSize(width: width, height: height, depth: 1),
                            to: drawable.texture,
                            destinationSlice: 0,
                            destinationLevel: 0,
                            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                        )
                        blit.endEncoding()
                    }

                    pingPongIndex = 1 - pingPongIndex
                    commandBuffer.present(drawable)
                    commandBuffer.commit()
                    return
                }
            }

            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
                encoder.setRenderPipelineState(pipeline)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VisualUniforms>.stride, index: 0)
                bands.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        encoder.setFragmentBytes(base, length: raw.count, index: 1)
                    }
                }
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
            }

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
#endif

// MARK: - Fullscreen Interactive Visualizer View (0.35s crossfade, karaoke lyrics, tuning panel)

struct VisualizerView: View {
    @Binding var selectedPreset: VisualizerPreset
    @Binding var speed: Float
    @Binding var intensity: Float
    @Binding var showLyrics: Bool
    let spectrumAnalyzer: SpectrumAnalyzer
    let accentMix: Float
    var lyrics: LyricsResult? = nil
    var currentTime: TimeInterval = 0
    var onSeek: ((TimeInterval) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @Environment(\.scenePhase) private var scenePhase
    @State private var previousPreset: VisualizerPreset?
    @State private var crossfadeProgress: Double = 1.0
    @State private var controlsVisible = true
    @State private var showSettingsPanel = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()

            #if canImport(UIKit)
            if let prev = previousPreset, crossfadeProgress < 1.0 {
                MetalVisualizerSurface(
                    preset: prev,
                    spectrumAnalyzer: spectrumAnalyzer,
                    accentMix: accentMix,
                    speed: speed,
                    intensity: intensity,
                    isPaused: scenePhase != .active
                )
                .ignoresSafeArea()
                .opacity(1.0 - crossfadeProgress)
            }

            MetalVisualizerSurface(
                preset: selectedPreset,
                spectrumAnalyzer: spectrumAnalyzer,
                accentMix: accentMix,
                speed: speed,
                intensity: intensity,
                isPaused: scenePhase != .active
            )
            .ignoresSafeArea()
            .opacity(previousPreset == nil ? 1.0 : crossfadeProgress)
            #else
            LinearGradient(
                colors: [Palette.deepWine, Palette.background],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            #endif

            // Optional karaoke synced lyrics overlay over the live shader
            if showLyrics {
                stageLyricsOverlay
                    .transition(.opacity)
            }

            // Optional Liquid Glass shader tuning panel (preset list + speed/intensity + reset)
            if showSettingsPanel {
                shaderSettingsPanel
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // Controls overlay (auto-hides after 3s of inactivity unless settings panel is open)
            if controlsVisible || showSettingsPanel {
                VStack {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selectedPreset.title)
                                .font(.system(size: 18, weight: .semibold, design: .rounded))
                                .foregroundStyle(Palette.text)
                            Text(selectedPreset.subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.dim)
                        }

                        Spacer()

                        if let onClose {
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Palette.text)
                                    .frame(width: 36, height: 36)
                                    .liquidGlass(cornerRadius: 18, tintOpacity: 0.10)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    Spacer()

                    HStack(spacing: 10) {
                        Button {
                            switchPreset(to: selectedPreset.previous)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Palette.text)
                                .frame(width: 38, height: 38)
                                .background(Palette.surfaceElevated, in: Circle())
                        }

                        Text("\(selectedPreset.rawValue + 1) / \(VisualizerPreset.allCases.count)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8)

                        Button {
                            switchPreset(to: selectedPreset.next)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Palette.text)
                                .frame(width: 38, height: 38)
                                .background(Palette.surfaceElevated, in: Circle())
                        }

                        Divider()
                            .frame(height: 20)
                            .overlay(Color.white.opacity(0.2))

                        Button {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                showLyrics.toggle()
                            }
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: "quote.bubble")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(showLyrics ? .white : Palette.dim)
                                .frame(width: 38, height: 38)
                                .background(showLyrics ? Palette.blood : Palette.surfaceElevated, in: Circle())
                        }
                        .accessibilityLabel("Текст поверх визуализатора")

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                showSettingsPanel.toggle()
                            }
                            if showSettingsPanel {
                                hideTask?.cancel()
                                controlsVisible = true
                            } else {
                                scheduleAutoHide()
                            }
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(showSettingsPanel ? .white : Palette.dim)
                                .frame(width: 38, height: 38)
                                .background(showSettingsPanel ? Palette.blood : Palette.surfaceElevated, in: Circle())
                        }
                        .accessibilityLabel("Настройки шейдера")
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .liquidGlass(cornerRadius: 28, tintOpacity: 0.08)
                    .padding(.bottom, 26)
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if showSettingsPanel {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showSettingsPanel = false
                }
                scheduleAutoHide()
                return
            }
            withAnimation(.easeInOut(duration: 0.22)) {
                controlsVisible.toggle()
            }
            if controlsVisible {
                scheduleAutoHide()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    guard !showSettingsPanel else { return }
                    if abs(value.translation.width) > abs(value.translation.height) * 1.2 {
                        if value.translation.width < -50 {
                            switchPreset(to: selectedPreset.next)
                        } else if value.translation.width > 50 {
                            switchPreset(to: selectedPreset.previous)
                        }
                    }
                }
        )
        .onAppear {
            scheduleAutoHide()
        }
        .onDisappear {
            hideTask?.cancel()
        }
    }

    // MARK: - Karaoke Lyrics Overlay

    private var stageLyricsOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        if let lyrics, lyrics.hasSynced {
                            let currentMs = Int(currentTime * 1000)
                            let activeIndex = lyrics.syncedLines.lastIndex(where: { $0.timeMs <= currentMs }) ?? 0

                            ForEach(Array(lyrics.syncedLines.enumerated()), id: \.element.id) { idx, line in
                                Text(line.text)
                                    .font(.system(size: idx == activeIndex ? 28 : 22, weight: idx == activeIndex ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(idx == activeIndex ? .white : Color.white.opacity(0.45))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                                    .onTapGesture {
                                        onSeek?(Double(line.timeMs) / 1000.0)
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
                        } else if let plain = lyrics?.plainText, !plain.isEmpty {
                            Text(plain)
                                .font(.system(size: 20, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineSpacing(9)
                        } else {
                            Text("Текст песни не найден")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 120)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 84)
                    .padding(.bottom, 120)
                }
            }
        }
    }

    // MARK: - Shader Settings Panel (12 presets + Speed + Intensity + Reset)

    private var shaderSettingsPanel: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Настройки визуализатора")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Сбросить") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            speed = 1.0
                            intensity = 1.0
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.bright)
                }

                // Speed slider
                VStack(spacing: 4) {
                    HStack {
                        Text("Скорость")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Text(String(format: "%.2f×", speed))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Palette.dim)
                    }
                    Slider(value: $speed, in: 0.25...2.0)
                        .tint(Palette.bright)
                }

                // Intensity slider
                VStack(spacing: 4) {
                    HStack {
                        Text("Интенсивность")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Text(String(format: "%.0f%%", intensity * 100))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Palette.dim)
                    }
                    Slider(value: $intensity, in: 0.4...2.0)
                        .tint(Palette.bright)
                }

                // Preset selector list
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(VisualizerPreset.allCases) { item in
                            let isSelected = item == selectedPreset
                            Button {
                                switchPreset(to: item)
                            } label: {
                                Text(item.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.8))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .padding(.horizontal, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? Palette.blood : Color.white.opacity(0.08))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 210)
            }
            .padding(16)
            .liquidGlass(cornerRadius: 24, tintOpacity: 0.12)
            .padding(.horizontal, 16)
            .padding(.bottom, 88)
        }
    }

    private func switchPreset(to next: VisualizerPreset) {
        guard next != selectedPreset else { return }
        previousPreset = selectedPreset
        selectedPreset = next
        crossfadeProgress = 0.0
        withAnimation(.easeInOut(duration: 0.35)) {
            crossfadeProgress = 1.0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            if crossfadeProgress >= 1.0 {
                previousPreset = nil
            }
        }
        controlsVisible = true
        if !showSettingsPanel {
            scheduleAutoHide()
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard !showSettingsPanel else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !showSettingsPanel else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                controlsVisible = false
            }
        }
    }
}
