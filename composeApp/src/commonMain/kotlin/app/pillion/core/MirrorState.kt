package app.pillion.core

/** The single source of truth the UI renders. */
sealed interface MirrorState {
    data object Idle : MirrorState
    data object Connecting : MirrorState

    /**
     * Active streaming telemetry. Android populates [fps] and [kbPerFrame]; the iOS Broadcast
     * Extension also populates [linkKBps], [ackMs], [effectiveQuality], and [codecLabel] via the
     * shared App Group container.
     */
    data class Streaming(
        val fps: Double,
        val kbPerFrame: Int,
        val linkKBps: Double? = null,
        val ackMs: Int? = null,
        val effectiveQuality: Int? = null,
        val codecLabel: String? = null,
        val isBroadcast: Boolean = false,
    ) : MirrorState

    /**
     * An out-of-process broadcaster (the iOS ReplayKit upload extension) is mirroring the whole
     * screen. Used as fallback when live telemetry from the extension isn't available.
     */
    data object Broadcasting : MirrorState
    data class Error(val message: String) : MirrorState
}

/** Owner of the Android NaviLite casting session. */
enum class CastMode { NONE, MIRROR, DASH }
