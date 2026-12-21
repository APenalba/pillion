package app.pillion.core

/** Streaming priority preset for iOS NaviLite adaptive byte-budget control. */
enum class StreamPreset(
    val wireValue: String,
    val label: String,
    val shortLabel: String,
    val description: String,
    val defaultMaxFps: Int,
    val defaultQuality: Int,
) {
    Performance(
        wireValue = "performance",
        label = "Fluidez máxima",
        shortLabel = "Fluidez",
        description = "Prioriza los FPS para un movimiento más suave del mapa.",
        defaultMaxFps = 25,
        defaultQuality = 45,
    ),
    Balanced(
        wireValue = "balanced",
        label = "Equilibrado",
        shortLabel = "Equilibrado",
        description = "Buen equilibrio entre fluidez y nitidez de calles y cruces.",
        defaultMaxFps = 20,
        defaultQuality = 55,
    ),
    Sharpness(
        wireValue = "sharpness",
        label = "Máxima nitidez",
        shortLabel = "Nitidez",
        description = "Prioriza la lectura de nombres de calles y señales.",
        defaultMaxFps = 15,
        defaultQuality = 70,
    );

    companion object {
        fun fromWire(value: String?): StreamPreset =
            entries.firstOrNull { it.wireValue == value || it.name.equals(value, ignoreCase = true) } ?: Balanced
    }
}

/** How the phone screen is mapped to the 480x240 (or 480x234) TFT panel on iOS. */
enum class ScaleLayoutMode(val wireValue: String, val label: String) {
    Fill("fill", "Rellenar 2:1"),
    FitMcu("fitMCU", "Ajustar"),
    PortraitBand("portraitBand", "Vertical");

    companion object {
        fun fromWire(value: String?): ScaleLayoutMode =
            entries.firstOrNull { it.wireValue == value || it.name.equals(value, ignoreCase = true) } ?: Fill
    }
}

/** JPEG codec preference on iOS (Auto starts with Compact Turbo and auto-falls back on timeout). */
enum class CodecMode(val wireValue: String, val label: String) {
    Auto("auto", "Auto Turbo"),
    Standard("standard", "Estándar"),
    Apple("apple", "Apple");

    companion object {
        fun fromWire(value: String?): CodecMode =
            entries.firstOrNull { it.wireValue == value || it.name.equals(value, ignoreCase = true) } ?: Auto
    }
}

/**
 * User-tunable session settings. Lower values trade smoothness for battery, heat and bandwidth.
 *
 * @param quality JPEG quality of each frame (10–80).
 * @param maxFps  upper bound on frames sent per second; the engine paces to this.
 * @param dashResolution off-screen display size for dedicated dash mode; output is scaled to 480x240.
 */
data class MirrorSettings(
    val quality: Int = 40,
    val maxFps: Int = 15,
    val dashResolution: DashResolution = DashResolution.DEFAULT,
    val dashDpi: Int = DashDpi.DEFAULT,
    val dashMargins: DashMargins = DashMargins(),
    val dashMarginColor: DashMarginColor = DashMarginColor.Black,
    val streamPreset: StreamPreset = StreamPreset.Balanced,
    val scaleLayout: ScaleLayoutMode = ScaleLayoutMode.Fill,
    val codecMode: CodecMode = CodecMode.Auto,
    val disconnectAlertEnabled: Boolean = true,
    val disconnectAlertSound: Boolean = true,
)
