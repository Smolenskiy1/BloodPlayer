package app.bloodplayer.audio

import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.Equalizer
import android.os.Build
import kotlin.math.abs

/**
 * Контроллер 10-полосного эквалайзера поверх ExoPlayer audioSessionId:
 * - Android 9+ (API 28+): `DynamicsProcessing` с честными 10 полосами (`31..16K`).
 * - Android 8.x (API 26–27): fallback на системный `android.media.audiofx.Equalizer`.
 * Все вызовы AudioEffect обёрнуты в `runCatching`, чтобы не падать на эмуляторах/HAL.
 */
class EqualizerController {

    private var sessionId: Int = 0
    private var dynamics: DynamicsProcessing? = null
    private var legacyEq: Equalizer? = null

    private var lastEnabled: Boolean = false
    private var lastBands: List<Float> = List(10) { 0f }

    fun attach(audioSessionId: Int) {
        if (audioSessionId == 0 || audioSessionId == sessionId) return
        release()
        sessionId = audioSessionId

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            runCatching {
                val config = DynamicsProcessing.Config.Builder(
                    DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                    /* channelCount = */ 1,
                    /* preEqInUse = */ true,
                    /* preEqBandCount = */ EQ_BAND_FREQS.size,
                    /* mbcInUse = */ false,
                    /* mbcBandCount = */ 0,
                    /* postEqInUse = */ false,
                    /* postEqBandCount = */ 0,
                    /* limiterInUse = */ false,
                ).build()
                val dp = DynamicsProcessing(0, audioSessionId, config)
                val eqConfig = dp.getPreEqByChannelIndex(0)
                for (i in EQ_BAND_FREQS.indices) {
                    val band = eqConfig.getBand(i)
                    band.isEnabled = true
                    band.cutoffFrequency = EQ_BAND_FREQS[i]
                    band.gain = 0f
                }
                dp.setPreEqAllChannelsTo(eqConfig)
                dp.enabled = lastEnabled
                dynamics = dp
            }
        }

        if (dynamics == null) {
            runCatching {
                val eq = Equalizer(0, audioSessionId)
                eq.enabled = lastEnabled
                legacyEq = eq
            }
        }

        apply(lastEnabled, lastBands)
    }

    fun apply(enabled: Boolean, bandsDb: List<Float>) {
        lastEnabled = enabled
        lastBands = (0 until EQ_BAND_FREQS.size).map { i ->
            (bandsDb.getOrNull(i) ?: 0f).coerceIn(-12f, 12f)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            dynamics?.let { dp ->
                runCatching {
                    val eqConfig = dp.getPreEqByChannelIndex(0)
                    for (i in EQ_BAND_FREQS.indices) {
                        val band = eqConfig.getBand(i)
                        band.isEnabled = true
                        band.cutoffFrequency = EQ_BAND_FREQS[i]
                        band.gain = if (enabled) lastBands[i] else 0f
                    }
                    dp.setPreEqAllChannelsTo(eqConfig)
                    dp.enabled = enabled
                }
                return
            }
        }

        legacyEq?.let { eq ->
            runCatching {
                eq.enabled = enabled
                val range = eq.bandLevelRange
                val minMb = range[0].toInt()
                val maxMb = range[1].toInt()
                val count = eq.numberOfBands.toInt()
                for (b in 0 until count) {
                    val hz = eq.getCenterFreq(b.toShort()) / 1000f
                    val closest = EQ_BAND_FREQS.indices.minByOrNull { abs(EQ_BAND_FREQS[it] - hz) } ?: 0
                    val targetMb = (if (enabled) lastBands[closest] * 100f else 0f).toInt().coerceIn(minMb, maxMb)
                    eq.setBandLevel(b.toShort(), targetMb.toShort())
                }
            }
        }
    }

    fun release() {
        runCatching { dynamics?.release() }
        runCatching { legacyEq?.release() }
        dynamics = null
        legacyEq = null
        sessionId = 0
    }
}
