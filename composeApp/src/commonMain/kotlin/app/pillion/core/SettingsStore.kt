package app.pillion.core

/**
 * Persists user preferences across launches. The UI depends on this abstraction (DIP); platforms
 * provide it (Android: SharedPreferences, iOS: NSUserDefaults). A null store simply means "use defaults".
 */
interface SettingsStore {
    fun themeMode(): ThemeMode
    fun setThemeMode(mode: ThemeMode)

    /** Whether the user has opted into "dedicated dash display" mode (completed onboarding). */
    fun dashEnabled(): Boolean
    fun setDashEnabled(enabled: Boolean)

    /** Virtual display resolution for the dedicated dash helper. */
    fun dashResolution(): DashResolution
    fun setDashResolution(resolution: DashResolution)

    fun dashDpi(): Int = DashDpi.DEFAULT
    fun setDashDpi(dpi: Int) {}
    fun dashMargins(): DashMargins = DashMargins()
    fun setDashMargins(margins: DashMargins) {}
    fun dashMarginColor(): DashMarginColor = DashMarginColor.Black
    fun setDashMarginColor(color: DashMarginColor) {}

    /** Package selected for dedicated VD. Null means no choice yet. */
    fun dashAppPackage(): String? = null
    fun setDashAppPackage(packageName: String?) {}

    /** Streaming parameters persisted across launches. */
    fun quality(): Int = 40
    fun setQuality(quality: Int) {}
    fun maxFps(): Int = 15
    fun setMaxFps(maxFps: Int) {}
    fun streamPreset(): StreamPreset = StreamPreset.Balanced
    fun setStreamPreset(preset: StreamPreset) {}
    fun scaleLayout(): ScaleLayoutMode = ScaleLayoutMode.Fill
    fun setScaleLayout(layout: ScaleLayoutMode) {}
    fun codecMode(): CodecMode = CodecMode.Auto
    fun setCodecMode(mode: CodecMode) {}
    fun disclaimerAcknowledged(): Boolean = false
    fun setDisclaimerAcknowledged(acknowledged: Boolean) {}
    fun guideSeen(): Boolean = false
    fun setGuideSeen(seen: Boolean) {}
    fun preferredNavApp(): NavApp? = null
    fun setPreferredNavApp(app: NavApp) {}
    fun disconnectAlertEnabled(): Boolean = true
    fun setDisconnectAlertEnabled(enabled: Boolean) {}
    fun disconnectAlertSound(): Boolean = true
    fun setDisconnectAlertSound(enabled: Boolean) {}

    /** The head-unit the user picked at onboarding ([app.pillion.core.headunit.HeadUnitProfile.id]),
     *  or null if they haven't chosen yet (→ show the bike-selection screen). */
    fun selectedBikeId(): String?
    fun setSelectedBikeId(id: String)
}
