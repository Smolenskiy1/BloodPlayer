import AudioToolbox
import AVFoundation
import Foundation

/// Progressive AudioFileStream + AVAudioConverter decoder used for chunked HTTP streaming.
/// Parses MP3 / M4A / AAC bytes incrementally and outputs PCM buffers ready for AVAudioPlayerNode.
private final class ChunkedAudioDecoder {
    private var streamID: AudioFileStreamID?
    private var asbd = AudioStreamBasicDescription()
    private var inputFormat: AVAudioFormat?
    private var magicCookie: Data?
    private var converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat
    private var pendingBuffers: [AVAudioPCMBuffer] = []

    init(fileTypeHint: AudioFileTypeID, outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var sid: AudioFileStreamID?
        let status = AudioFileStreamOpen(
            selfPtr,
            { clientData, fileStream, propertyID, _ in
                let me = Unmanaged<ChunkedAudioDecoder>.fromOpaque(clientData).takeUnretainedValue()
                me.handleProperty(fileStream: fileStream, propertyID: propertyID)
            },
            { clientData, numBytes, numPackets, inputData, packetDescs in
                let me = Unmanaged<ChunkedAudioDecoder>.fromOpaque(clientData).takeUnretainedValue()
                me.handlePackets(
                    numBytes: numBytes,
                    numPackets: numPackets,
                    inputData: inputData,
                    packetDescs: packetDescs
                )
            },
            fileTypeHint,
            &sid
        )
        if status == noErr {
            self.streamID = sid
        }
    }

    deinit {
        close()
    }

    func close() {
        if let sid = streamID {
            AudioFileStreamClose(sid)
            streamID = nil
        }
        converter = nil
        pendingBuffers.removeAll()
    }

    func feed(_ data: Data) -> [AVAudioPCMBuffer] {
        guard let sid = streamID, !data.isEmpty else { return [] }
        pendingBuffers.removeAll(keepingCapacity: true)
        data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            _ = AudioFileStreamParseBytes(sid, UInt32(data.count), base, [])
        }
        let result = pendingBuffers
        pendingBuffers.removeAll(keepingCapacity: true)
        return result
    }

    private func handleProperty(fileStream: AudioFileStreamID, propertyID: AudioFileStreamPropertyID) {
        if propertyID == kAudioFileStreamProperty_DataFormat {
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            if AudioFileStreamGetProperty(fileStream, propertyID, &size, &asbd) == noErr {
                inputFormat = AVAudioFormat(streamDescription: &asbd)
            }
        } else if propertyID == kAudioFileStreamProperty_MagicCookieData {
            var size: UInt32 = 0
            var writable: DarwinBoolean = false
            if AudioFileStreamGetPropertyInfo(fileStream, propertyID, &size, &writable) == noErr, size > 0 {
                var cookie = Data(count: Int(size))
                cookie.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress {
                        _ = AudioFileStreamGetProperty(fileStream, propertyID, &size, base)
                    }
                }
                magicCookie = cookie
            }
        } else if propertyID == kAudioFileStreamProperty_ReadyToProducePackets {
            if inputFormat == nil {
                var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                if AudioFileStreamGetProperty(fileStream, kAudioFileStreamProperty_DataFormat, &size, &asbd) == noErr {
                    inputFormat = AVAudioFormat(streamDescription: &asbd)
                }
            }
            if let inFmt = inputFormat {
                let conv = AVAudioConverter(from: inFmt, to: outputFormat)
                if let cookie = magicCookie {
                    conv?.magicCookie = cookie
                }
                converter = conv
            }
        }
    }

    private func handlePackets(
        numBytes: UInt32,
        numPackets: UInt32,
        inputData: UnsafeRawPointer,
        packetDescs: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        guard let converter, let inFmt = inputFormat, numBytes > 0, numPackets > 0 else { return }

        if let descs = packetDescs {
            let maxPacketsPerSlice = 64
            var startPacket = 0
            let totalPackets = Int(numPackets)

            while startPacket < totalPackets {
                let count = min(maxPacketsPerSlice, totalPackets - startPacket)
                let firstDesc = descs[startPacket]
                let lastDesc = descs[startPacket + count - 1]
                let sliceStartOffset = Int(firstDesc.mStartOffset)
                let sliceEndOffset = Int(lastDesc.mStartOffset) + Int(lastDesc.mDataByteSize)
                let sliceByteCount = sliceEndOffset - sliceStartOffset
                guard sliceStartOffset >= 0, sliceEndOffset <= Int(numBytes), sliceByteCount > 0 else {
                    break
                }

                let compBuf = AVAudioCompressedBuffer(
                    format: inFmt,
                    packetCapacity: AVAudioPacketCount(count),
                    maximumPacketSize: sliceByteCount
                )
                memcpy(compBuf.data, inputData.advanced(by: sliceStartOffset), sliceByteCount)
                compBuf.byteLength = UInt32(sliceByteCount)
                compBuf.packetCount = AVAudioPacketCount(count)
                if let dst = compBuf.packetDescriptions {
                    for i in 0..<count {
                        var d = descs[startPacket + i]
                        d.mStartOffset -= firstDesc.mStartOffset
                        dst[i] = d
                    }
                }
                convertAndAppend(compBuf: compBuf, packetCount: UInt32(count), converter: converter)
                startPacket += count
            }
        } else {
            let compBuf = AVAudioCompressedBuffer(
                format: inFmt,
                packetCapacity: max(1, numPackets),
                maximumPacketSize: Int(numBytes)
            )
            memcpy(compBuf.data, inputData, Int(numBytes))
            compBuf.byteLength = numBytes
            compBuf.packetCount = numPackets
            convertAndAppend(compBuf: compBuf, packetCount: numPackets, converter: converter)
        }
    }

    private func convertAndAppend(
        compBuf: AVAudioCompressedBuffer,
        packetCount: UInt32,
        converter: AVAudioConverter
    ) {
        let framesPerPacket = max(1152, asbd.mFramesPerPacket)
        let pcmCap = max(4096, AVAudioFrameCount(packetCount) * framesPerPacket * 2)
        guard let pcmBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: pcmCap) else { return }

        var consumed = false
        var err: NSError?
        let res = converter.convert(to: pcmBuf, error: &err) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return compBuf
        }
        if (res == .haveData || res == .inputRanDry) && pcmBuf.frameLength > 0 {
            pendingBuffers.append(pcmBuf)
        }
    }
}

/// Core audio playback engine built on AVAudioEngine:
/// AVAudioPlayerNode -> AVAudioUnitEQ (10 bands) -> mainMixerNode (FFT tap) -> outputNode
/// Supports local files with gapless transition (~100ms pre-schedule), progressive chunked streaming,
/// interruption & media-services-reset recovery, and audio route-change handling (AirPods disconnect -> pause).
@MainActor
final class AudioEngine {
    let spectrumAnalyzer = SpectrumAnalyzer()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let eqNode = AVAudioUnitEQ(numberOfBands: 10)

    private var currentFile: AVAudioFile?
    private var nextPreScheduledFile: AVAudioFile?
    private var nextPreScheduledURL: URL?
    private var hasPreScheduledNext = false

    private var activeURL: URL?
    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var seekFrameOffset: AVAudioFramePosition = 0
    private var nodeBaseSampleTime: AVAudioFramePosition = 0
    private var scheduleToken: UInt64 = 0
    nonisolated(unsafe) private var progressTimer: Timer?
    private var decayTicksLeft = 0
    private var tapInstalled = false
    private var spectrumEnabled = true
    private var isEngineConfigured = false
    private var gaplessEnabled = true
    private var lastEqEnabled = true
    private var lastEqBands: [Float] = Array(repeating: 0, count: 10)

    // Progressive chunked streaming state
    private var streamTask: Task<Void, Never>?
    private var configChangeTask: Task<Void, Never>?
    private var isStreamingProgressive = false
    private var streamEOFReached = false
    private var pendingStreamBuffers = 0
    private var needsRescheduleOnResume = false
    private var wasPlayingBeforeInterruption = false
    private var lastRouteWasExternal = false

    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    var hasLoadedAudio: Bool {
        currentFile != nil || isStreamingProgressive
    }

    // Callbacks
    var onTimeUpdate: ((TimeInterval, TimeInterval) -> Void)?
    var onDurationUpdated: ((TimeInterval) -> Void)?
    var onTrackFinished: ((_ gaplessAlreadyStarted: Bool) -> Void)?
    var onRequestNextGaplessURL: (() -> URL?)?
    var onStateChanged: ((Bool) -> Void)?

    // Stream cache directory (cleaned only after a new stream starts successfully)
    private let streamCacheDir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("bloodPlayer/streams", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        configureGraph()
        registerNotifications()
    }

    deinit {
        streamTask?.cancel()
        configChangeTask?.cancel()
        progressTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Setup

    private func activateAudioSessionAndStartEngine() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            // Avoid redundant setCategory calls on every play/resume (which trigger
            // spurious .categoryChange route notifications and can disrupt AirPods state).
            if session.category != .playback || session.routeSharingPolicy != .longFormAudio {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            }
            try session.setActive(true)
        } catch {
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)
        }
        #endif
        if !engine.isRunning {
            engine.prepare()
            try? engine.start()
        }
        #if os(iOS)
        lastRouteWasExternal = AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: Self.isHeadphoneOrBluetoothPort)
        #endif
    }

    private func configureGraph() {
        guard !isEngineConfigured else { return }
        isEngineConfigured = true

        engine.attach(playerNode)
        engine.attach(eqNode)

        // Configure 10 parametric peaking bands: 31..16k Hz
        for i in 0..<EqFrequencies.bands.count {
            let band = eqNode.bands[i]
            band.filterType = .parametric
            band.frequency = EqFrequencies.bands[i]
            band.bandwidth = 1.0
            band.gain = 0.0
            band.bypass = false
        }

        engine.connect(playerNode, to: eqNode, format: nil)
        engine.connect(eqNode, to: engine.mainMixerNode, format: nil)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)

        applyEQ(enabled: lastEqEnabled, bands: lastEqBands)
        installFFTTapIfNeeded()
    }

    private func installFFTTapIfNeeded() {
        guard spectrumEnabled, !tapInstalled else { return }
        let analyzer = spectrumAnalyzer
        engine.mainMixerNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(SpectrumAnalyzer.fftSize),
            format: nil
        ) { buffer, _ in
            analyzer.process(buffer: buffer)
        }
        tapInstalled = true
    }

    private func registerNotifications() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            guard let self, let typeValue else { return }
            MainActor.assumeIsolated {
                self.handleInterruption(typeValue: typeValue, optionsValue: optionsValue)
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let previousRoute = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            guard let self, let reasonValue else { return }
            MainActor.assumeIsolated {
                self.handleRouteChange(reasonValue: reasonValue, previousRoute: previousRoute)
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleMediaServicesReset()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSNotification.Name.AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleEngineConfigurationChange()
            }
        }
        #endif
    }

    #if os(iOS)
    private func handleEngineConfigurationChange() {
        configChangeTask?.cancel()
        configChangeTask = nil

        if isPlaying {
            // Defer ~450ms so AirPods Automatic Ear Detection (~300-400ms sensor confirm window)
            // pauseCommand / interruption / routeChange is never overridden by an engine restart.
            configChangeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled, self.isPlaying else { return }
                let hasExternalNow = AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: Self.isHeadphoneOrBluetoothPort)
                if self.lastRouteWasExternal && !hasExternalNow {
                    self.pause()
                    return
                }
                self.lastRouteWasExternal = hasExternalNow
                if !self.engine.isRunning {
                    self.engine.prepare()
                    try? self.engine.start()
                }
                if self.currentFile != nil {
                    self.seek(to: self.currentTime)
                } else {
                    self.needsRescheduleOnResume = true
                }
            }
        } else {
            needsRescheduleOnResume = true
        }
    }

    private func handleInterruption(typeValue: UInt, optionsValue: UInt?) {
        guard let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                pause()
            }
        case .ended:
            let shouldAttemptResume = wasPlayingBeforeInterruption
            wasPlayingBeforeInterruption = false
            if shouldAttemptResume, let optionsValue {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if options.contains(.shouldResume) {
                    resume()
                }
            }
        @unknown default:
            break
        }
    }

    private static func isHeadphoneOrBluetoothPort(_ port: AVAudioSessionPortDescription) -> Bool {
        switch port.portType {
        case .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay, .usbAudio:
            return true
        default:
            return false
        }
    }

    private func handleRouteChange(reasonValue: UInt, previousRoute: AVAudioSessionRouteDescription?) {
        guard let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }
        let currentOutputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let hasExternalAudioNow = currentOutputs.contains(where: Self.isHeadphoneOrBluetoothPort)
        defer { lastRouteWasExternal = hasExternalAudioNow }

        guard isPlaying else { return }

        if reason == .oldDeviceUnavailable || reason == .noSuitableRouteForCategory {
            pause()
            return
        }

        if let prev = previousRoute {
            let hadExternalAudio = prev.outputs.contains(where: Self.isHeadphoneOrBluetoothPort)
            if hadExternalAudio && !hasExternalAudioNow {
                pause()
                return
            }

            // When removing one AirPod while wearing both, iOS often keeps the same Bluetooth port
            // active but drops Spatial Audio or channel count and posts .routeConfigurationChange.
            if reason == .routeConfigurationChange {
                let prevBTPorts = prev.outputs.filter { $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE }
                let currBTPorts = currentOutputs.filter { $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE }
                if let prevPort = prevBTPorts.first,
                   let currPort = currBTPorts.first(where: { $0.uid == prevPort.uid }) {
                    if prevPort.isSpatialAudioEnabled && !currPort.isSpatialAudioEnabled {
                        pause()
                        return
                    }
                    if (prevPort.channels?.count ?? 0) > (currPort.channels?.count ?? 0) {
                        pause()
                        return
                    }
                }
            }
        }
    }

    private func handleMediaServicesReset() {
        let wasPlaying = isPlaying
        let savedTime = currentTime
        streamTask?.cancel()
        streamTask = nil
        isStreamingProgressive = false
        streamEOFReached = false
        pendingStreamBuffers = 0
        tapInstalled = false
        isEngineConfigured = false
        configureGraph()
        if wasPlaying {
            if currentFile != nil {
                activateAudioSessionAndStartEngine()
                seek(to: savedTime)
            } else {
                isPlaying = false
                onStateChanged?(false)
            }
        }
    }
    #endif

    // MARK: - Equalizer & Gapless Configuration

    func applyEQ(enabled: Bool, bands: [Float]) {
        lastEqEnabled = enabled
        lastEqBands = bands
        eqNode.bypass = !enabled
        for i in 0..<min(eqNode.bands.count, bands.count) {
            let clamped = max(EqFrequencies.minGain, min(EqFrequencies.maxGain, bands[i]))
            eqNode.bands[i].gain = clamped
        }
    }

    func setGaplessEnabled(_ enabled: Bool) {
        gaplessEnabled = enabled
        if !enabled {
            nextPreScheduledFile = nil
            nextPreScheduledURL = nil
            hasPreScheduledNext = false
        }
    }

    func setSpectrumEnabled(_ enabled: Bool) {
        spectrumEnabled = enabled
        if enabled {
            installFFTTapIfNeeded()
        } else if tapInstalled {
            engine.mainMixerNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    // MARK: - Stream Cache Cleanup

    func clearStreamCache() {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: streamCacheDir,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in items {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Playback Controls

    /// Loads and starts playing a local file URL (from disk, offline store, or security-scoped folder).
    func playFile(url: URL, autoPlay: Bool = true) throws {
        streamTask?.cancel()
        streamTask = nil
        isStreamingProgressive = false
        streamEOFReached = false
        pendingStreamBuffers = 0

        activateAudioSessionAndStartEngine()
        scheduleToken &+= 1
        let token = scheduleToken

        hasPreScheduledNext = false
        nextPreScheduledFile = nil
        nextPreScheduledURL = nil

        playerNode.stop()

        let file = try AVAudioFile(forReading: url)
        currentFile = file
        activeURL = url
        sampleRate = file.processingFormat.sampleRate
        totalFrames = file.length
        seekFrameOffset = 0
        nodeBaseSampleTime = 0
        currentTime = 0
        duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : 0

        scheduleFile(file, fromFrame: 0, token: token)

        // Emit time/duration BEFORE state change so Now Playing info gets accurate scrubber immediately
        onTimeUpdate?(currentTime, duration)
        onDurationUpdated?(duration)

        if autoPlay {
            playerNode.play()
            isPlaying = true
            startProgressTimer()
            onStateChanged?(true)
        } else {
            if engine.isRunning {
                engine.pause()
            }
            isPlaying = false
            startDecayTimer()
            onStateChanged?(false)
        }
    }

    /// Progressive chunked HTTP streaming: downloads the first 256 KB chunk, starts playing decoded
    /// PCM buffers immediately, and keeps fetching remaining 512 KB chunks in parallel behind playback.
    /// Automatically falls back to full-file `playFile` on HTTP 200 or non-streamable containers.
    func streamChunkedAndPlay(
        remoteURL: URL,
        headers: [String: String] = [:],
        fileExtension: String = "mp3",
        knownContentLength: Int64? = nil,
        useQueryRange: Bool = false,
        expectedDuration: TimeInterval = 0,
        autoPlay: Bool = true
    ) async throws {
        streamTask?.cancel()
        streamTask = nil
        isStreamingProgressive = false
        streamEOFReached = false
        pendingStreamBuffers = 0

        scheduleToken &+= 1
        let token = scheduleToken

        let safeExt = fileExtension.isEmpty ? "m4a" : fileExtension
        let firstChunkSize: Int64 = 256 * 1024
        let restChunkSize: Int64 = 512 * 1024
        let session = URLSession.shared

        // 1. Fetch Chunk 0
        let firstEnd = knownContentLength.map { min(firstChunkSize - 1, $0 - 1) } ?? (firstChunkSize - 1)
        let (chunk0Data, httpStatus, resolvedTotalLength) = try await fetchByteRange(
            session: session,
            url: remoteURL,
            headers: headers,
            start: 0,
            end: firstEnd,
            useQueryRange: useQueryRange && knownContentLength != nil
        )

        guard scheduleToken == token else { return }

        let totalLength = knownContentLength ?? resolvedTotalLength

        // Clear previous stream cache only after Chunk 0 succeeds
        playerNode.stop()
        clearStreamCache()
        let destURL = streamCacheDir.appendingPathComponent("stream_\(UUID().uuidString).\(safeExt)")

        // If the server ignored Range and returned the full body (HTTP 200 without query range), play as file
        let receivedFullFile = (httpStatus == 200 && !(useQueryRange && knownContentLength != nil))
            || (totalLength.map { Int64(chunk0Data.count) >= $0 } ?? false)

        if receivedFullFile {
            try chunk0Data.write(to: destURL, options: [.atomic])
            try playFile(url: destURL, autoPlay: autoPlay)
            return
        }

        // Activate audio session & start engine BEFORE reading outputFormat so sampleRate matches hardware (e.g. 48 kHz)
        activateAudioSessionAndStartEngine()
        let outFmtCandidate = playerNode.outputFormat(forBus: 0)
        let outFmt = (outFmtCandidate.sampleRate > 0 && outFmtCandidate.channelCount > 0)
            ? outFmtCandidate
            : AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!

        let typeHint = Self.audioFileTypeHint(for: safeExt)
        let decoder = ChunkedAudioDecoder(fileTypeHint: typeHint, outputFormat: outFmt)
        let initialBuffers = decoder.feed(chunk0Data)

        // Fallback to full download if format is not progressively decodable (e.g. FLAC/WAV/non-faststart MP4)
        guard !initialBuffers.isEmpty, let knownTotal = totalLength, knownTotal > Int64(chunk0Data.count) else {
            decoder.close()
            FileManager.default.createFile(atPath: destURL.path, contents: chunk0Data)
            if let knownTotal = totalLength, knownTotal > Int64(chunk0Data.count) {
                try await appendRemainingChunks(
                    session: session,
                    url: remoteURL,
                    headers: headers,
                    startOffset: Int64(chunk0Data.count),
                    totalLength: knownTotal,
                    chunkSize: restChunkSize,
                    useQueryRange: useQueryRange,
                    destination: destURL
                )
            }
            guard scheduleToken == token else { return }
            try playFile(url: destURL, autoPlay: autoPlay)
            return
        }

        // 2. Start playback IMMEDIATELY from Chunk 0!
        FileManager.default.createFile(atPath: destURL.path, contents: chunk0Data)

        currentFile = nil
        activeURL = destURL
        hasPreScheduledNext = false
        nextPreScheduledFile = nil
        nextPreScheduledURL = nil
        sampleRate = outFmt.sampleRate
        totalFrames = 0
        seekFrameOffset = 0
        nodeBaseSampleTime = 0
        currentTime = 0
        duration = max(0, expectedDuration)
        isStreamingProgressive = true
        streamEOFReached = false
        pendingStreamBuffers = 0

        for buf in initialBuffers {
            scheduleStreamBuffer(buf, token: token)
        }

        onTimeUpdate?(currentTime, duration)
        onDurationUpdated?(duration)

        if autoPlay {
            playerNode.play()
            isPlaying = true
            startProgressTimer()
            onStateChanged?(true)
        } else {
            if engine.isRunning {
                engine.pause()
            }
            isPlaying = false
            startDecayTimer()
            onStateChanged?(false)
        }

        // 3. Download remaining 512 KB chunks in background (up to 3 concurrent workers, fed strictly in order)
        let startOffset = Int64(chunk0Data.count)
        let useQuery = useQueryRange
        streamTask = Task { @MainActor [weak self] in
            defer { decoder.close() }
            guard let self, self.scheduleToken == token else { return }

            guard let handle = try? FileHandle(forWritingTo: destURL) else {
                self.streamEOFReached = true
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()

            var ranges: [(index: Int, start: Int64, end: Int64)] = []
            var offset = startOffset
            var idx = 0
            while offset < knownTotal {
                let end = min(offset + restChunkSize - 1, knownTotal - 1)
                ranges.append((index: idx, start: offset, end: end))
                offset += restChunkSize
                idx += 1
            }

            let maxConcurrency = 3
            var pendingData: [Int: Data] = [:]
            var deferredChunks: [Data] = []
            var nextToWrite = 0
            var nextToLaunch = 0

            do {
                try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                    func launchNext() {
                        guard nextToLaunch < ranges.count, !Task.isCancelled else { return }
                        let item = ranges[nextToLaunch]
                        nextToLaunch += 1
                        group.addTask {
                            let (data, _, _) = try await Self.fetchByteRangeStatic(
                                session: session,
                                url: remoteURL,
                                headers: headers,
                                start: item.start,
                                end: item.end,
                                useQueryRange: useQuery
                            )
                            return (item.index, data)
                        }
                    }

                    for _ in 0..<min(maxConcurrency, ranges.count) {
                        launchNext()
                    }

                    while let (chunkIdx, data) = try await group.next() {
                        guard !Task.isCancelled, self.scheduleToken == token else {
                            group.cancelAll()
                            return
                        }
                        pendingData[chunkIdx] = data
                        while let ready = pendingData.removeValue(forKey: nextToWrite) {
                            // Always write to disk immediately without sleeping so full-file seeking unlocks fast
                            try handle.write(contentsOf: ready)
                            nextToWrite += 1

                            if deferredChunks.isEmpty && self.pendingStreamBuffers <= 12 {
                                let decoded = decoder.feed(ready)
                                for buf in decoded {
                                    self.scheduleStreamBuffer(buf, token: token)
                                }
                            } else {
                                deferredChunks.append(ready)
                            }
                        }
                        launchNext()
                    }
                }

                guard self.scheduleToken == token else { return }

                // Open complete file immediately after disk download finishes so seeking works right away
                try? handle.synchronize()
                if let completeFile = try? AVAudioFile(forReading: destURL) {
                    self.currentFile = completeFile
                    let exactDuration = completeFile.processingFormat.sampleRate > 0
                        ? Double(completeFile.length) / completeFile.processingFormat.sampleRate
                        : self.duration
                    if exactDuration > 0 {
                        self.totalFrames = completeFile.length
                        self.duration = exactDuration
                        self.onDurationUpdated?(exactDuration)
                    }
                }

                // Drain deferred chunks sequentially with gentle RAM backpressure
                for chunk in deferredChunks {
                    while self.pendingStreamBuffers > 12 && !Task.isCancelled && self.scheduleToken == token {
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                    guard !Task.isCancelled, self.scheduleToken == token else { return }
                    let decoded = decoder.feed(chunk)
                    for buf in decoded {
                        self.scheduleStreamBuffer(buf, token: token)
                    }
                }

                guard self.scheduleToken == token else { return }
                self.streamEOFReached = true

                if self.isStreamingProgressive && self.pendingStreamBuffers == 0 {
                    self.isStreamingProgressive = false
                    self.isPlaying = false
                    self.onStateChanged?(false)
                    self.onTrackFinished?(false)
                }
            } catch {
                guard self.scheduleToken == token else { return }
                self.streamEOFReached = true
                if self.pendingStreamBuffers == 0 && self.isStreamingProgressive {
                    self.isStreamingProgressive = false
                    self.isPlaying = false
                    self.onStateChanged?(false)
                    self.onTrackFinished?(false)
                }
            }
        }
    }

    private func scheduleStreamBuffer(_ buffer: AVAudioPCMBuffer, token: UInt64) {
        pendingStreamBuffers += 1
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.scheduleToken == token else { return }
                self.pendingStreamBuffers = max(0, self.pendingStreamBuffers - 1)
                if self.isStreamingProgressive && self.streamEOFReached && self.pendingStreamBuffers == 0 {
                    self.isStreamingProgressive = false
                    self.isPlaying = false
                    self.onStateChanged?(false)
                    self.onTrackFinished?(false)
                }
            }
        }
    }

    /// Downloads a remote audio stream to a clean temporary file first, and only after
    /// verifying HTTP 200 clears old cached stream files and starts playback.
    func downloadStreamAndPlay(
        remoteURL: URL,
        headers: [String: String] = [:],
        fileExtension: String = "m4a",
        autoPlay: Bool = true
    ) async throws {
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 25
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let (tempURL, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw URLError(.badServerResponse)
        }

        playerNode.stop()
        clearStreamCache()

        let ext = fileExtension.isEmpty ? "m4a" : fileExtension
        let dest = streamCacheDir.appendingPathComponent("stream_\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: tempURL, to: dest)

        try playFile(url: dest, autoPlay: autoPlay)
    }

    /// Moves an already-downloaded temporary stream file into the active stream cache
    /// (clearing previous cached stream files only after success) and starts playback.
    func replaceStreamAndPlay(
        tempFileURL: URL,
        fileExtension: String = "m4a",
        autoPlay: Bool = true
    ) throws {
        playerNode.stop()
        clearStreamCache()

        let ext = fileExtension.isEmpty ? "m4a" : fileExtension
        let dest = streamCacheDir.appendingPathComponent("stream_\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: tempFileURL, to: dest)

        try playFile(url: dest, autoPlay: autoPlay)
    }

    func pause() {
        configChangeTask?.cancel()
        configChangeTask = nil
        if isPlaying {
            updateCurrentTime()
        }
        playerNode.pause()
        if engine.isRunning {
            engine.pause()
        }
        isPlaying = false
        startDecayTimer()
        onStateChanged?(false)
    }

    func resume() {
        guard currentFile != nil || isStreamingProgressive else { return }
        configChangeTask?.cancel()
        configChangeTask = nil
        let engineWasStopped = !engine.isRunning
        activateAudioSessionAndStartEngine()

        if (engineWasStopped || needsRescheduleOnResume), let file = currentFile {
            needsRescheduleOnResume = false
            let fileRate = file.processingFormat.sampleRate
            if fileRate > 0 {
                let fileDuration = Double(file.length) / fileRate
                let clamped = max(0, min(fileDuration, currentTime))
                let targetFrame = AVAudioFramePosition(clamped * fileRate)
                if file.length > targetFrame {
                    streamTask?.cancel()
                    streamTask = nil
                    isStreamingProgressive = false
                    streamEOFReached = false
                    pendingStreamBuffers = 0

                    scheduleToken &+= 1
                    let token = scheduleToken
                    hasPreScheduledNext = false
                    nextPreScheduledFile = nil
                    nextPreScheduledURL = nil

                    sampleRate = fileRate
                    totalFrames = file.length
                    seekFrameOffset = targetFrame
                    nodeBaseSampleTime = 0
                    currentTime = clamped
                    duration = fileDuration

                    playerNode.stop()
                    scheduleFile(file, fromFrame: targetFrame, token: token)
                }
            }
        }

        playerNode.play()
        isPlaying = true
        startProgressTimer()
        onStateChanged?(true)
    }

    func stop() {
        configChangeTask?.cancel()
        configChangeTask = nil
        streamTask?.cancel()
        streamTask = nil
        isStreamingProgressive = false
        streamEOFReached = false
        pendingStreamBuffers = 0

        scheduleToken &+= 1
        playerNode.stop()
        if engine.isRunning {
            engine.pause()
        }
        currentFile = nil
        nextPreScheduledFile = nil
        nextPreScheduledURL = nil
        hasPreScheduledNext = false
        activeURL = nil
        currentTime = 0
        duration = 0
        isPlaying = false
        startDecayTimer()
        onStateChanged?(false)
        onTimeUpdate?(0, 0)
    }

    func seek(to seconds: TimeInterval) {
        guard let file = currentFile else { return }
        let fileRate = file.processingFormat.sampleRate
        guard fileRate > 0 else { return }

        // If progressive streaming finished populating `currentFile`, switch seamlessly to file seeking
        streamTask?.cancel()
        streamTask = nil
        isStreamingProgressive = false
        streamEOFReached = false
        pendingStreamBuffers = 0

        sampleRate = fileRate
        totalFrames = file.length
        let fileDuration = Double(totalFrames) / fileRate
        let clamped = max(0, min(fileDuration, seconds))
        let targetFrame = AVAudioFramePosition(clamped * fileRate)
        let remaining = totalFrames - targetFrame
        guard remaining > 0 else {
            scheduleToken &+= 1
            playerNode.stop()
            isPlaying = false
            currentTime = fileDuration
            duration = fileDuration
            onTimeUpdate?(fileDuration, fileDuration)
            onStateChanged?(false)
            onTrackFinished?(false)
            return
        }

        let wasPlaying = isPlaying
        scheduleToken &+= 1
        let token = scheduleToken
        hasPreScheduledNext = false
        nextPreScheduledFile = nil
        nextPreScheduledURL = nil

        playerNode.stop()
        seekFrameOffset = targetFrame
        nodeBaseSampleTime = 0
        currentTime = clamped
        duration = fileDuration

        scheduleFile(file, fromFrame: targetFrame, token: token)

        if wasPlaying {
            activateAudioSessionAndStartEngine()
            playerNode.play()
            isPlaying = true
        }
        onTimeUpdate?(currentTime, duration)
    }

    // MARK: - Scheduling & Gapless

    private func currentPlayerSampleTime() -> AVAudioFramePosition {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return 0
        }
        return playerTime.sampleTime
    }

    private func handleSegmentCompleted(token: UInt64) {
        guard scheduleToken == token else { return }
        if hasPreScheduledNext,
           let nextFile = nextPreScheduledFile,
           let nextURL = nextPreScheduledURL {
            currentFile = nextFile
            activeURL = nextURL
            sampleRate = nextFile.processingFormat.sampleRate
            totalFrames = nextFile.length
            seekFrameOffset = 0
            nodeBaseSampleTime = currentPlayerSampleTime()
            currentTime = 0
            duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : 0
            hasPreScheduledNext = false
            nextPreScheduledFile = nil
            nextPreScheduledURL = nil
            onTimeUpdate?(0, duration)
            onDurationUpdated?(duration)
            onTrackFinished?(true)
        } else {
            isPlaying = false
            onStateChanged?(false)
            onTrackFinished?(false)
        }
    }

    private func scheduleFile(_ file: AVAudioFile, fromFrame startFrame: AVAudioFramePosition, token: UInt64) {
        let frameCount = max(0, file.length - startFrame)
        guard frameCount > 0 else { return }

        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(frameCount),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(token: token)
            }
        }
    }

    private func tryPreScheduleNextIfNeeded() {
        guard gaplessEnabled, isPlaying, !isStreamingProgressive, !hasPreScheduledNext, duration > 0 else { return }
        let remaining = duration - currentTime
        guard remaining <= 0.25 && remaining > 0.02 else { return }
        guard let nextURL = onRequestNextGaplessURL?(),
              nextURL.isFileURL,
              let nextFile = try? AVAudioFile(forReading: nextURL) else {
            return
        }

        hasPreScheduledNext = true
        nextPreScheduledFile = nextFile
        nextPreScheduledURL = nextURL

        let token = scheduleToken
        playerNode.scheduleSegment(
            nextFile,
            startingFrame: 0,
            frameCount: AVAudioFrameCount(nextFile.length),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(token: token)
            }
        }
    }

    // MARK: - Byte Range Helpers

    private static func audioFileTypeHint(for ext: String) -> AudioFileTypeID {
        switch ext.lowercased() {
        case "mp3": return kAudioFileMP3Type
        case "m4a", "mp4": return kAudioFileM4AType
        case "aac": return kAudioFileAAC_ADTSType
        case "flac": return kAudioFileFLACType
        default: return kAudioFileM4AType
        }
    }

    private func fetchByteRange(
        session: URLSession,
        url: URL,
        headers: [String: String],
        start: Int64,
        end: Int64,
        useQueryRange: Bool
    ) async throws -> (Data, Int, Int64?) {
        try await Self.fetchByteRangeStatic(
            session: session,
            url: url,
            headers: headers,
            start: start,
            end: end,
            useQueryRange: useQueryRange
        )
    }

    private nonisolated static func fetchByteRangeStatic(
        session: URLSession,
        url: URL,
        headers: [String: String],
        start: Int64,
        end: Int64,
        useQueryRange: Bool
    ) async throws -> (Data, Int, Int64?) {
        let targetURL: URL
        var req: URLRequest
        if useQueryRange {
            let base = url.absoluteString
            let sep = base.contains("?") ? "&" : "?"
            targetURL = URL(string: "\(base)\(sep)range=\(start)-\(end)") ?? url
            req = URLRequest(url: targetURL)
        } else {
            targetURL = url
            req = URLRequest(url: targetURL)
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        }
        req.timeoutInterval = 25
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
        guard status == 200 || status == 206 else {
            throw URLError(.badServerResponse)
        }

        var total: Int64?
        if let cr = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/") {
            let totalStr = String(cr[cr.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            total = Int64(totalStr)
        } else if status == 200 && !useQueryRange {
            total = Int64(data.count)
        }
        return (data, status, total)
    }

    private func appendRemainingChunks(
        session: URLSession,
        url: URL,
        headers: [String: String],
        startOffset: Int64,
        totalLength: Int64,
        chunkSize: Int64,
        useQueryRange: Bool,
        destination: URL
    ) async throws {
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()

        var ranges: [(index: Int, start: Int64, end: Int64)] = []
        var offset = startOffset
        var idx = 0
        while offset < totalLength {
            let end = min(offset + chunkSize - 1, totalLength - 1)
            ranges.append((index: idx, start: offset, end: end))
            offset += chunkSize
            idx += 1
        }
        guard !ranges.isEmpty else { return }

        let maxConcurrency = 3
        var pending: [Int: Data] = [:]
        var nextToWrite = 0
        var nextToLaunch = 0

        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            func launchNext() {
                guard nextToLaunch < ranges.count, !Task.isCancelled else { return }
                let item = ranges[nextToLaunch]
                nextToLaunch += 1
                group.addTask {
                    let (data, _, _) = try await Self.fetchByteRangeStatic(
                        session: session,
                        url: url,
                        headers: headers,
                        start: item.start,
                        end: item.end,
                        useQueryRange: useQueryRange
                    )
                    return (item.index, data)
                }
            }

            for _ in 0..<min(maxConcurrency, ranges.count) {
                launchNext()
            }

            while let (chunkIndex, data) = try await group.next() {
                try Task.checkCancellation()
                pending[chunkIndex] = data
                while let ready = pending.removeValue(forKey: nextToWrite) {
                    try handle.write(contentsOf: ready)
                    nextToWrite += 1
                }
                launchNext()
            }
        }
        try? handle.synchronize()
    }

    // MARK: - Timers

    private func startProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.updateCurrentTime()
                self.tryPreScheduleNextIfNeeded()
            }
        }
    }

    private func startDecayTimer() {
        progressTimer?.invalidate()
        guard spectrumEnabled else { return }
        decayTicksLeft = 24 // ~1.2s smooth decay, then stop timer completely to save battery
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPlaying {
                    self.progressTimer?.invalidate()
                    return
                }
                self.spectrumAnalyzer.decayTick()
                self.decayTicksLeft -= 1
                if self.decayTicksLeft <= 0 {
                    self.progressTimer?.invalidate()
                }
            }
        }
    }

    private func updateCurrentTime() {
        guard sampleRate > 0 else { return }
        let elapsedFrames = seekFrameOffset + max(0, currentPlayerSampleTime() - nodeBaseSampleTime)
        let rawTime = Double(elapsedFrames) / sampleRate
        currentTime = duration > 0 ? max(0, min(duration, rawTime)) : max(0, rawTime)
        onTimeUpdate?(currentTime, duration)
    }
}
