import AVFoundation
import Accelerate
import Foundation
import os

/// Snapshot of real-time FFT spectrum & energy bands read safely from the Metal render thread.
struct SpectrumSnapshot: Sendable {
    var bands: [Float]          // Always 64 elements in 0...1
    var bass: Float             // 20–160 Hz
    var mid: Float              // 160–2000 Hz
    var high: Float             // 2000–16000 Hz
    var beat: Float             // clamp((bass - bassAvg) * 3.0, 0, 1)

    static let silent = SpectrumSnapshot(
        bands: Array(repeating: 0.02, count: 64),
        bass: 0.04,
        mid: 0.03,
        high: 0.02,
        beat: 0.0
    )
}

/// Real-time FFT spectrum analyzer using Accelerate (`vDSP_fft_zrip` + Hann window).
/// Produces 64 logarithmically spaced bands with asymmetric attack/decay smoothing.
final class SpectrumAnalyzer: @unchecked Sendable {
    static let fftSize = 1024
    static let halfSize = fftSize / 2
    static let bandCount = 64

    private let attackAlpha: Float = 0.45
    private let decayAlpha: Float = 0.12
    private let ambientFloor: Float = 0.02

    private let lock = OSAllocatedUnfairLock(initialState: SpectrumSnapshot.silent)

    private var fftSetup: FFTSetup?
    private var hannWindow: [Float]
    private var windowedSamples: [Float]
    private var realBuffer: [Float]
    private var imagBuffer: [Float]
    private var magnitudes: [Float]

    private var smoothedBands: [Float]
    private var bassAvg: Float = 0.05
    private var smoothedBass: Float = 0.04
    private var smoothedMid: Float = 0.03
    private var smoothedHigh: Float = 0.02
    private var smoothedBeat: Float = 0.0

    // Precomputed bin ranges for 64 log-spaced bands (cached per sample rate)
    private var cachedSampleRate: Float = 0
    private var bandBinRanges: [(start: Int, end: Int)] = []
    private var bassRange: (start: Int, end: Int) = (1, 4)
    private var midRange: (start: Int, end: Int) = (4, 46)
    private var highRange: (start: Int, end: Int) = (46, 370)

    init() {
        let log2n = vDSP_Length(log2(Float(Self.fftSize)))
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.hannWindow = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&self.hannWindow, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))

        self.windowedSamples = [Float](repeating: 0, count: Self.fftSize)
        self.realBuffer = [Float](repeating: 0, count: Self.halfSize)
        self.imagBuffer = [Float](repeating: 0, count: Self.halfSize)
        self.magnitudes = [Float](repeating: 0, count: Self.halfSize)
        self.smoothedBands = [Float](repeating: ambientFloor, count: Self.bandCount)

        configureFrequencyBins(sampleRate: 44100)
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    /// Reads the latest spectrum snapshot (safe to call from MTKView draw loop at 60/120 fps).
    func snapshot() -> SpectrumSnapshot {
        lock.withLock { $0 }
    }

    /// Smoothly decays energy toward a minimal ambient floor when playback is paused.
    func decayTick() {
        let fadeAlpha: Float = 0.08
        for i in 0..<Self.bandCount {
            smoothedBands[i] += (ambientFloor - smoothedBands[i]) * fadeAlpha
        }
        smoothedBass += (0.04 - smoothedBass) * fadeAlpha
        smoothedMid += (0.03 - smoothedMid) * fadeAlpha
        smoothedHigh += (0.02 - smoothedHigh) * fadeAlpha
        smoothedBeat += (0.0 - smoothedBeat) * 0.15
        bassAvg += (0.04 - bassAvg) * 0.05

        let snap = SpectrumSnapshot(
            bands: smoothedBands,
            bass: smoothedBass,
            mid: smoothedMid,
            high: smoothedHigh,
            beat: smoothedBeat
        )
        lock.withLock { $0 = snap }
    }

    /// Processes an incoming PCM audio buffer from `mainMixerNode.installTap`.
    func process(buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData,
              buffer.frameLength > 0,
              let fftSetup else {
            return
        }

        let sampleRate = Float(buffer.format.sampleRate)
        if abs(sampleRate - cachedSampleRate) > 1.0 {
            configureFrequencyBins(sampleRate: sampleRate)
        }

        let frameCount = min(Int(buffer.frameLength), Self.fftSize)
        let channels = Int(buffer.format.channelCount)

        // Downmix to mono
        for i in 0..<Self.fftSize {
            if i < frameCount {
                if channels >= 2 {
                    windowedSamples[i] = 0.5 * (channelData[0][i] + channelData[1][i])
                } else {
                    windowedSamples[i] = channelData[0][i]
                }
            } else {
                windowedSamples[i] = 0
            }
        }

        // Apply Hann window
        vDSP_vmul(windowedSamples, 1, hannWindow, 1, &windowedSamples, 1, vDSP_Length(Self.fftSize))

        // Pack into split complex buffer and execute forward real FFT
        realBuffer.withUnsafeMutableBufferPointer { realPtr in
            imagBuffer.withUnsafeMutableBufferPointer { imagPtr in
                var splitComplex = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                windowedSamples.withUnsafeBufferPointer { inputPtr in
                    inputPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.halfSize) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(Self.halfSize))
                    }
                }
                let log2n = vDSP_Length(log2(Float(Self.fftSize)))
                vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(Self.halfSize))
            }
        }

        // Normalize magnitudes to roughly 0...1 perceptual range
        let normFactor: Float = 1.0 / Float(Self.fftSize * 2)
        for i in 0..<Self.halfSize {
            let amp = sqrt(max(0, magnitudes[i] * normFactor))
            // Gentle logarithmic compression so quiet and loud tracks both look expressive
            let db = 20.0 * log10(max(amp, 1e-5))
            magnitudes[i] = max(0, min(1, (db + 62.0) / 56.0))
        }

        // Aggregate 64 log-spaced bands with asymmetric smoothing
        for i in 0..<Self.bandCount {
            let range = bandBinRanges[i]
            var peak: Float = 0
            var sum: Float = 0
            let count = max(1, range.end - range.start + 1)
            for bin in range.start...range.end {
                let v = magnitudes[bin]
                sum += v
                if v > peak { peak = v }
            }
            let raw = max(ambientFloor, 0.55 * peak + 0.45 * (sum / Float(count)))
            let alpha = raw > smoothedBands[i] ? attackAlpha : decayAlpha
            smoothedBands[i] += (raw - smoothedBands[i]) * alpha
        }

        // Extract 3 macro energies: bass (20–160 Hz), mid (160–2000 Hz), high (2000–16000 Hz)
        let rawBass = averageMagnitude(in: bassRange)
        let rawMid = averageMagnitude(in: midRange)
        let rawHigh = averageMagnitude(in: highRange)

        smoothedBass += (rawBass - smoothedBass) * (rawBass > smoothedBass ? attackAlpha : decayAlpha)
        smoothedMid += (rawMid - smoothedMid) * (rawMid > smoothedMid ? attackAlpha : decayAlpha)
        smoothedHigh += (rawHigh - smoothedHigh) * (rawHigh > smoothedHigh ? attackAlpha : decayAlpha)

        // Simple beat detector: beat = clamp((bass - bassAvg) * 3.0, 0.0, 1.0)
        bassAvg += (rawBass - bassAvg) * 0.06
        let rawBeat = max(0.0, min(1.0, (rawBass - bassAvg) * 3.0))
        smoothedBeat += (rawBeat - smoothedBeat) * (rawBeat > smoothedBeat ? 0.65 : 0.14)

        let snap = SpectrumSnapshot(
            bands: smoothedBands,
            bass: smoothedBass,
            mid: smoothedMid,
            high: smoothedHigh,
            beat: smoothedBeat
        )
        lock.withLock { $0 = snap }
    }

    private func averageMagnitude(in range: (start: Int, end: Int)) -> Float {
        let s = max(0, min(Self.halfSize - 1, range.start))
        let e = max(s, min(Self.halfSize - 1, range.end))
        var sum: Float = 0
        for bin in s...e {
            sum += magnitudes[bin]
        }
        return sum / Float(e - s + 1)
    }

    private func configureFrequencyBins(sampleRate: Float) {
        cachedSampleRate = sampleRate
        let binWidth = sampleRate / Float(Self.fftSize)
        let minFreq: Float = 20.0
        let maxFreq: Float = min(16_000.0, sampleRate * 0.48)
        let logMin = log10(minFreq)
        let logMax = log10(maxFreq)

        func bin(for freq: Float) -> Int {
            max(1, min(Self.halfSize - 1, Int((freq / binWidth).rounded())))
        }

        var ranges: [(start: Int, end: Int)] = []
        ranges.reserveCapacity(Self.bandCount)
        for i in 0..<Self.bandCount {
            let f0 = pow(10.0, logMin + (logMax - logMin) * (Float(i) / Float(Self.bandCount)))
            let f1 = pow(10.0, logMin + (logMax - logMin) * (Float(i + 1) / Float(Self.bandCount)))
            let b0 = bin(for: f0)
            let b1 = max(b0, bin(for: f1))
            ranges.append((b0, b1))
        }
        bandBinRanges = ranges
        bassRange = (bin(for: 20), max(bin(for: 20), bin(for: 160)))
        midRange = (bin(for: 160), max(bin(for: 160), bin(for: 2000)))
        highRange = (bin(for: 2000), max(bin(for: 2000), bin(for: 16000)))
    }
}
