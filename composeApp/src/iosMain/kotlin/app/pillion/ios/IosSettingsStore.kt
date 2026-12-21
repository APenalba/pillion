package app.pillion.ios

import app.pillion.core.CodecMode
import app.pillion.core.DashResolution
import app.pillion.core.NavApp
import app.pillion.core.ScaleLayoutMode
import app.pillion.core.SettingsStore
import app.pillion.core.StreamPreset
import app.pillion.core.ThemeMode
import platform.Foundation.NSUserDefaults

/** [SettingsStore] backed by NSUserDefaults with iOS-tuned streaming defaults. */
class IosSettingsStore : SettingsStore {
    private val defaults = NSUserDefaults.standardUserDefaults

    override fun themeMode(): ThemeMode =
        runCatching { ThemeMode.valueOf(defaults.stringForKey(THEME_KEY) ?: ThemeMode.SYSTEM.name) }
            .getOrDefault(ThemeMode.SYSTEM)

    override fun setThemeMode(mode: ThemeMode) {
        defaults.setObject(mode.name, forKey = THEME_KEY)
    }

    override fun dashEnabled(): Boolean = defaults.boolForKey(DASH_ENABLED_KEY)

    override fun setDashEnabled(enabled: Boolean) {
        defaults.setBool(enabled, forKey = DASH_ENABLED_KEY)
    }

    override fun dashResolution(): DashResolution =
        DashResolution.fromName(defaults.stringForKey(DASH_RES_KEY))

    override fun setDashResolution(resolution: DashResolution) {
        defaults.setObject(resolution.name, forKey = DASH_RES_KEY)
    }

    override fun quality(): Int {
        val stored = defaults.integerForKey(QUALITY_KEY).toInt()
        return if (stored in 10..80) stored else DEFAULT_IOS_QUALITY
    }

    override fun setQuality(quality: Int) {
        defaults.setInteger(quality.coerceIn(10, 80).toLong(), forKey = QUALITY_KEY)
    }

    override fun maxFps(): Int {
        val stored = defaults.integerForKey(MAX_FPS_KEY).toInt()
        return if (stored in 5..30) stored else DEFAULT_IOS_MAX_FPS
    }

    override fun setMaxFps(maxFps: Int) {
        defaults.setInteger(maxFps.coerceIn(5, 30).toLong(), forKey = MAX_FPS_KEY)
    }

    override fun streamPreset(): StreamPreset =
        StreamPreset.fromWire(defaults.stringForKey(PRESET_KEY))

    override fun setStreamPreset(preset: StreamPreset) {
        defaults.setObject(preset.wireValue, forKey = PRESET_KEY)
    }

    override fun scaleLayout(): ScaleLayoutMode =
        ScaleLayoutMode.fromWire(defaults.stringForKey(LAYOUT_KEY))

    override fun setScaleLayout(layout: ScaleLayoutMode) {
        defaults.setObject(layout.wireValue, forKey = LAYOUT_KEY)
    }

    override fun codecMode(): CodecMode =
        CodecMode.fromWire(defaults.stringForKey(CODEC_KEY))

    override fun setCodecMode(mode: CodecMode) {
        defaults.setObject(mode.wireValue, forKey = CODEC_KEY)
    }

    override fun disclaimerAcknowledged(): Boolean = defaults.boolForKey(DISCLAIMER_KEY)

    override fun setDisclaimerAcknowledged(acknowledged: Boolean) {
        defaults.setBool(acknowledged, forKey = DISCLAIMER_KEY)
    }

    override fun guideSeen(): Boolean = defaults.boolForKey(GUIDE_SEEN_KEY)

    override fun setGuideSeen(seen: Boolean) {
        defaults.setBool(seen, forKey = GUIDE_SEEN_KEY)
    }

    override fun preferredNavApp(): NavApp? = NavApp.fromId(defaults.stringForKey(NAV_APP_KEY))

    override fun setPreferredNavApp(app: NavApp) {
        defaults.setObject(app.id, forKey = NAV_APP_KEY)
    }

    override fun disconnectAlertEnabled(): Boolean =
        if (defaults.objectForKey(DISCONNECT_ALERT_KEY) == null) true
        else defaults.boolForKey(DISCONNECT_ALERT_KEY)

    override fun setDisconnectAlertEnabled(enabled: Boolean) {
        defaults.setBool(enabled, forKey = DISCONNECT_ALERT_KEY)
    }

    override fun disconnectAlertSound(): Boolean =
        if (defaults.objectForKey(DISCONNECT_SOUND_KEY) == null) true
        else defaults.boolForKey(DISCONNECT_SOUND_KEY)

    override fun setDisconnectAlertSound(enabled: Boolean) {
        defaults.setBool(enabled, forKey = DISCONNECT_SOUND_KEY)
    }

    override fun selectedBikeId(): String? = defaults.stringForKey(BIKE_KEY)

    override fun setSelectedBikeId(id: String) {
        defaults.setObject(id, forKey = BIKE_KEY)
    }

    private companion object {
        const val DEFAULT_IOS_QUALITY = 55
        const val DEFAULT_IOS_MAX_FPS = 20
        const val THEME_KEY = "theme_mode"
        const val DASH_ENABLED_KEY = "dash_enabled"
        const val DASH_RES_KEY = "dash_resolution"
        const val QUALITY_KEY = "stream_quality"
        const val MAX_FPS_KEY = "stream_max_fps"
        const val PRESET_KEY = "stream_preset"
        const val LAYOUT_KEY = "stream_layout"
        const val CODEC_KEY = "stream_codec"
        const val DISCLAIMER_KEY = "disclaimer_acknowledged"
        const val GUIDE_SEEN_KEY = "guide_seen"
        const val NAV_APP_KEY = "preferred_nav_app"
        const val DISCONNECT_ALERT_KEY = "disconnect_alert_enabled"
        const val DISCONNECT_SOUND_KEY = "disconnect_alert_sound"
        const val BIKE_KEY = "selected_bike_id"
    }
}
