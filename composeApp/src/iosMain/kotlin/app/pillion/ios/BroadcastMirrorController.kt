package app.pillion.ios

import app.pillion.core.MirrorController
import app.pillion.core.MirrorSettings
import app.pillion.core.MirrorState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import platform.Foundation.NSUserDefaults

/** Swift-friendly flat config passed across Kotlin/Native -> Swift for atomic App Group sync. */
data class IosStreamConfig(
    val maxFps: Int,
    val quality: Int,
    val preset: String,
    val layout: String,
    val codec: String,
)

/**
 * Backs the Pillion "Start mirroring" button on iOS with the ReplayKit Broadcast Upload Extension.
 *
 * Syncs live settings to the out-of-process extension (both atomic JSON via [onSettingsChanged]
 * and App Group UserDefaults fallback) and surfaces live FPS / throughput / ACK / codec telemetry
 * pushed back from the extension via Darwin notifications + shared App Group container.
 */
class BroadcastMirrorController : MirrorController {
    /** Set by the Swift shell: shows the system broadcast picker (start or stop). */
    var onToggle: (() -> Unit)? = null

    /** Set by the Swift shell: atomically writes `pillion-settings.json` and posts Darwin settings signal. */
    var onSettingsChanged: ((IosStreamConfig) -> Unit)? = null

    /** Set by the Swift shell: the resolved App Group ID (sideloaders rename it); null = none usable. */
    var appGroup: String? = "group.app.pillion"

    private val _state = MutableStateFlow<MirrorState>(MirrorState.Idle)
    override val state: StateFlow<MirrorState> = _state.asStateFlow()

    fun syncSettings(settings: MirrorSettings) {
        val cfg = IosStreamConfig(
            maxFps = settings.maxFps,
            quality = settings.quality,
            preset = settings.streamPreset.wireValue,
            layout = settings.scaleLayout.wireValue,
            codec = settings.codecMode.wireValue,
        )
        appGroup?.let { NSUserDefaults(suiteName = it) }?.apply {
            setInteger(cfg.maxFps.toLong(), forKey = "stream.maxFps")
            setInteger(cfg.quality.toLong(), forKey = "stream.quality")
            setObject(cfg.preset, forKey = "stream.preset")
            setObject(cfg.layout, forKey = "stream.layout")
            setObject(cfg.codec, forKey = "stream.codec")
        }
        onSettingsChanged?.invoke(cfg)
    }

    override fun start(settings: MirrorSettings) {
        syncSettings(settings)
        onToggle?.invoke()
    }

    override fun stop() {
        onToggle?.invoke()
    }

    /** Called by the Swift shell from the extension's broadcast start/finish Darwin notifications. */
    fun setActive(active: Boolean) {
        if (!active) {
            _state.value = MirrorState.Idle
        } else if (_state.value !is MirrorState.Streaming) {
            _state.value = MirrorState.Broadcasting
        }
    }

    fun setConnecting() {
        _state.value = MirrorState.Connecting
    }

    fun setError(message: String) {
        _state.value = MirrorState.Error(message)
    }

    /** Called by the Swift shell whenever the extension publishes a fresh 1 Hz telemetry snapshot. */
    fun updateStats(
        fps: Double,
        kbPerFrame: Int,
        linkKBps: Double,
        ackMs: Int,
        effectiveQuality: Int,
        codecLabel: String,
    ) {
        _state.value = MirrorState.Streaming(
            fps = fps,
            kbPerFrame = kbPerFrame,
            linkKBps = linkKBps,
            ackMs = ackMs,
            effectiveQuality = effectiveQuality,
            codecLabel = codecLabel,
            isBroadcast = true,
        )
    }
}
