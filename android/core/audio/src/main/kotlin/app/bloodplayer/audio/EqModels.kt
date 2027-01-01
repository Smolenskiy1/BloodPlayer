package app.bloodplayer.audio

val EQ_BAND_FREQS = floatArrayOf(31f, 62f, 125f, 250f, 500f, 1000f, 2000f, 4000f, 8000f, 16000f)

val EQ_BAND_LABELS = listOf("31", "62", "125", "250", "500", "1K", "2K", "4K", "8K", "16K")

data class EqPreset(
    val name: String,
    val bandsDb: List<Float>,
)

/** 12 пресетов эквалайзера (совпадают с macOS / Windows). */
val EQ_PRESETS = listOf(
    EqPreset("Плоский", listOf(0f, 0f, 0f, 0f, 0f, 0f, 0f, 0f, 0f, 0f)),
    EqPreset("Бас", listOf(6f, 5f, 4f, 2f, 0f, 0f, 0f, 0f, 0f, 0f)),
    EqPreset("Меньше баса", listOf(-6f, -4f, -2f, 0f, 0f, 0f, 0f, 0f, 0f, 0f)),
    EqPreset("Вокал", listOf(-2f, -2f, -1f, 1f, 3.5f, 4f, 3f, 1f, 0f, -1f)),
    EqPreset("Высокие", listOf(0f, 0f, 0f, 0f, 0f, 1f, 3f, 5f, 6f, 6f)),
    EqPreset("Громче", listOf(4f, 3f, 1f, 0f, -1f, 0f, 1f, 3f, 4f, 4f)),
    EqPreset("Рок", listOf(4.5f, 3f, 1f, -1.5f, -2f, -0.5f, 2f, 3.5f, 4.5f, 5f)),
    EqPreset("Электро", listOf(5f, 4f, 1.5f, 0f, -2f, 1.5f, 0.5f, 2f, 4.5f, 5f)),
    EqPreset("Акустика", listOf(3f, 2.5f, 1f, 0.5f, 1.5f, 1f, 2f, 2.5f, 3f, 1.5f)),
    EqPreset("Классика", listOf(0f, 0f, 0f, 0f, 0f, 0f, -1.5f, -2.5f, -2.5f, -3.5f)),
    EqPreset("Подкаст", listOf(-4f, -3f, -1f, 2f, 4f, 4f, 3f, 1f, -1f, -2f)),
    EqPreset("Ночь", listOf(2f, 1.5f, 0f, -1f, -1f, 0f, -1f, -2f, -3f, -4f)),
)
