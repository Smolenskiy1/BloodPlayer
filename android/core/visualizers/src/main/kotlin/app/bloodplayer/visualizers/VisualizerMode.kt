package app.bloodplayer.visualizers

/** 5 GLSL ES 3.0 визуализаторов (перенос из `bloodPlayer/Visualizers/Shaders.metal`). */
enum class VisualizerMode(val title: String) {
    CIRCULAR_HALO("Ореол спектра"),
    AURORA_FLOW("Северное сияние"),
    BLOOD_WAVES("Кровавые волны"),
    CRIMSON_PULSAR("Пульсар"),
    OBSIDIAN_NEBULA("Туманность");

    fun next(): VisualizerMode {
        val all = entries
        return all[(ordinal + 1) % all.size]
    }
}
