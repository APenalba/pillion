package app.pillion.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalUriHandler
import app.pillion.core.AppInfo
import app.pillion.core.BikeConnectionInfo
import app.pillion.core.DashSetup
import app.pillion.core.DashDpi
import app.pillion.core.DashMargins
import app.pillion.core.DashMarginColor
import app.pillion.core.DashAppCatalog
import app.pillion.core.DashResolution
import app.pillion.core.MirrorController
import app.pillion.core.CastMode
import app.pillion.core.CodecMode
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.MutableStateFlow
import app.pillion.core.MirrorSettings
import app.pillion.core.NavApp
import app.pillion.core.ScaleLayoutMode
import app.pillion.core.SettingsStore
import app.pillion.core.StreamPreset
import app.pillion.core.ThemeMode
import app.pillion.core.UpdateChecker
import app.pillion.core.UpdateInfo
import app.pillion.core.WifiLink
import app.pillion.core.headunit.HeadUnitProfile
import app.pillion.core.headunit.HeadUnitRegistry

/** The public GitHub repository — shown in-app so anyone can read the source. */
const val REPO_URL = "https://github.com/alexandrevega/pillion"

/**
 * App entry point: owns the top-level UI state and routes between bike-selection (first run), Home and
 * Settings. The controller is resolved per selected [HeadUnitProfile] via [controllerFor] (DIP), so the
 * shared UI never knows whether it's driving NaviLite (Bluetooth) or SDL (USB).
 */
@Composable
fun App(
    controllerFor: (HeadUnitProfile) -> MirrorController,
    updateChecker: UpdateChecker? = null,
    settingsStore: SettingsStore? = null,
    dashSetup: DashSetup? = null,
    dashAppCatalog: DashAppCatalog? = null,
    onStartDash: ((MirrorSettings) -> Unit)? = null,
    onStopDash: (() -> Unit)? = null,
    castMode: StateFlow<CastMode> = MutableStateFlow(CastMode.NONE),
    onShareLogs: (() -> Unit)? = null,
    wifiLink: WifiLink? = null,
    isIos: Boolean = false,
    appGroupStatus: String? = null,
    onStreamingSettingsChanged: ((MirrorSettings) -> Unit)? = null,
    bikeConnection: StateFlow<BikeConnectionInfo?> = MutableStateFlow(null),
    availableNavApps: List<NavApp> = emptyList(),
    onOpenNavApp: ((NavApp) -> Unit)? = null,
    onRequestNotificationPermission: (() -> Unit)? = null,
) {
    var themeMode by remember { mutableStateOf(settingsStore?.themeMode() ?: ThemeMode.SYSTEM) }
    PillionTheme(themeMode) {
        var selectedBikeId by remember { mutableStateOf(settingsStore?.selectedBikeId()) }
        var changingBike by remember { mutableStateOf(false) }
        val profile = selectedBikeId?.let { HeadUnitRegistry.byId(it) }

        // First run shows the full onboarding; "Change bike" (from Settings) jumps to the picker.
        if (profile == null) {
            OnboardingScreen(
                profiles = HeadUnitRegistry.all(),
                onSelect = { p -> settingsStore?.setSelectedBikeId(p.id); selectedBikeId = p.id; changingBike = false },
                skipIntro = changingBike,
            )
            return@PillionTheme
        }

        val controller = remember(profile.id) { controllerFor(profile) }
        val state by controller.state.collectAsState()
        val activeMode by castMode.collectAsState()
        val liveBikeConnection by bikeConnection.collectAsState()
        var quality by rememberSaveable { mutableStateOf(settingsStore?.quality() ?: 40) }
        var maxFps by rememberSaveable { mutableStateOf(settingsStore?.maxFps() ?: 15) }
        var streamPreset by remember { mutableStateOf(settingsStore?.streamPreset() ?: StreamPreset.Balanced) }
        var scaleLayout by remember { mutableStateOf(settingsStore?.scaleLayout() ?: ScaleLayoutMode.Fill) }
        var codecMode by remember { mutableStateOf(settingsStore?.codecMode() ?: CodecMode.Auto) }
        var disconnectAlertEnabled by remember { mutableStateOf(settingsStore?.disconnectAlertEnabled() ?: true) }
        var disconnectAlertSound by remember { mutableStateOf(settingsStore?.disconnectAlertSound() ?: true) }
        var preferredNavApp by remember {
            mutableStateOf(NavApp.resolvePreferred(settingsStore?.preferredNavApp(), availableNavApps))
        }
        var showSettings by rememberSaveable { mutableStateOf(false) }
        var showDashOnboarding by rememberSaveable { mutableStateOf(false) }
        var dashEnabled by remember { mutableStateOf(settingsStore?.dashEnabled() ?: false) }
        var dashResolution by remember { mutableStateOf(settingsStore?.dashResolution() ?: DashResolution.DEFAULT) }
        var dashDpi by remember { mutableStateOf(settingsStore?.dashDpi() ?: DashDpi.DEFAULT) }
        var dashMargins by remember { mutableStateOf(settingsStore?.dashMargins() ?: DashMargins()) }
        var dashMarginColor by remember { mutableStateOf(settingsStore?.dashMarginColor() ?: DashMarginColor.Black) }
        var dashAppPackage by remember { mutableStateOf(settingsStore?.dashAppPackage()) }
        val dashApps = remember(dashAppCatalog) { dashAppCatalog?.availableApps().orEmpty() }
        var dashStartError by remember { mutableStateOf<String?>(null) }
        var showDisclaimer by rememberSaveable { mutableStateOf(false) }
        var acknowledged by rememberSaveable { mutableStateOf(settingsStore?.disclaimerAcknowledged() ?: false) }
        var guideSeen by rememberSaveable {
            mutableStateOf((settingsStore?.guideSeen() ?: false) || (settingsStore?.disclaimerAcknowledged() ?: false))
        }
        var update by remember { mutableStateOf<UpdateInfo?>(null) }
        var updateDismissed by rememberSaveable { mutableStateOf(false) }
        val uriHandler = LocalUriHandler.current
        val wifiEnabled = wifiLink?.enabled?.collectAsState()?.value ?: false
        val wifiStatus = wifiLink?.status?.collectAsState()?.value

        fun currentMirrorSettings() = MirrorSettings(
            quality = quality,
            maxFps = maxFps,
            dashResolution = dashResolution,
            dashDpi = dashDpi,
            dashMargins = dashMargins,
            dashMarginColor = dashMarginColor,
            streamPreset = streamPreset,
            scaleLayout = scaleLayout,
            codecMode = codecMode,
            disconnectAlertEnabled = disconnectAlertEnabled,
            disconnectAlertSound = disconnectAlertSound,
        )

        LaunchedEffect(isIos) {
            if (isIos) onStreamingSettingsChanged?.invoke(currentMirrorSettings())
        }

        LaunchedEffect(updateChecker) { update = updateChecker?.newerThan(AppInfo.VERSION) }
        BackHandler(enabled = showSettings || showDashOnboarding) {
            if (showDashOnboarding) showDashOnboarding = false else showSettings = false
        }

        if (showDashOnboarding && dashSetup != null) {
            DashOnboarding(
                dash = dashSetup,
                onOptOut = {
                    dashEnabled = false; settingsStore?.setDashEnabled(false); showDashOnboarding = false
                },
                onFinish = {
                    dashEnabled = true; settingsStore?.setDashEnabled(true); showDashOnboarding = false
                },
                onClose = { showDashOnboarding = false },
            )
        } else if (showSettings) {
            SettingsScreen(
                quality = quality,
                onQuality = {
                    quality = it
                    settingsStore?.setQuality(it)
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                maxFps = maxFps,
                onMaxFps = {
                    maxFps = it
                    settingsStore?.setMaxFps(it)
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                iosTuningEnabled = isIos && !profile.requiresUsb,
                streamPreset = streamPreset,
                onStreamPreset = { preset ->
                    streamPreset = preset
                    maxFps = preset.defaultMaxFps
                    quality = preset.defaultQuality
                    settingsStore?.setStreamPreset(preset)
                    settingsStore?.setMaxFps(preset.defaultMaxFps)
                    settingsStore?.setQuality(preset.defaultQuality)
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                scaleLayout = scaleLayout,
                onScaleLayout = {
                    scaleLayout = it
                    settingsStore?.setScaleLayout(it)
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                codecMode = codecMode,
                onCodecMode = {
                    codecMode = it
                    settingsStore?.setCodecMode(it)
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                disconnectAlertEnabled = disconnectAlertEnabled,
                onDisconnectAlertEnabled = { enabled ->
                    disconnectAlertEnabled = enabled
                    settingsStore?.setDisconnectAlertEnabled(enabled)
                    if (enabled) onRequestNotificationPermission?.invoke()
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                disconnectAlertSound = disconnectAlertSound,
                onDisconnectAlertSound = { enabled ->
                    disconnectAlertSound = enabled
                    settingsStore?.setDisconnectAlertSound(enabled)
                    onStreamingSettingsChanged?.invoke(currentMirrorSettings())
                },
                availableNavApps = availableNavApps,
                preferredNavApp = preferredNavApp,
                onPreferredNavApp = { app ->
                    preferredNavApp = app
                    settingsStore?.setPreferredNavApp(app)
                },
                appGroupStatus = appGroupStatus,
                themeMode = themeMode,
                onThemeMode = { themeMode = it; settingsStore?.setThemeMode(it) },
                dashSupported = dashSetup != null,
                dashEnabled = dashEnabled,
                dashResolution = dashResolution,
                onDashResolution = {
                    dashResolution = it
                    settingsStore?.setDashResolution(it)
                },
                dashDpi = dashDpi,
                onDashDpi = { dashDpi = DashDpi.snap(it); settingsStore?.setDashDpi(dashDpi) },
                dashMargins = dashMargins,
                onDashMargins = { dashMargins = DashMargins.clamped(it.left, it.bottom); settingsStore?.setDashMargins(dashMargins) },
                dashMarginColor = dashMarginColor,
                onDashMarginColor = { dashMarginColor = it; settingsStore?.setDashMarginColor(it) },
                dashApps = dashApps,
                selectedDashApp = dashAppPackage,
                onDashApp = { dashAppPackage = it; settingsStore?.setDashAppPackage(it); dashStartError = null },
                onSetUpDash = { showDashOnboarding = true },
                onDisableDash = { dashEnabled = false; settingsStore?.setDashEnabled(false) },
                bikeName = profile.displayName,
                onChangeBike = { showSettings = false; changingBike = true; selectedBikeId = null },
                update = update,
                onShareLogs = onShareLogs,
                wifiSupported = wifiLink != null && profile.requiresUsb,
                wifiEnabled = wifiEnabled,
                wifiStatus = wifiStatus,
                onWifiEnabled = { wifiLink?.setEnabled(it) },
                onWifiScan = { wifiLink?.scan() },
                onBack = { showSettings = false },
            )
        } else {
            HomeScreen(
                state = if (dashStartError != null && activeMode == CastMode.NONE) app.pillion.core.MirrorState.Error(dashStartError!!) else state,
                bikeName = profile.displayName + when {
                    !profile.requiresUsb -> " · Bluetooth"
                    wifiEnabled -> " · Wi-Fi"
                    else -> " · USB"
                },
                bikeConnection = if (isIos && !profile.requiresUsb) liveBikeConnection else null,
                guideInitiallyExpanded = !guideSeen,
                onGuideCollapsed = {
                    if (!guideSeen) {
                        guideSeen = true
                        settingsStore?.setGuideSeen(true)
                    }
                },
                availableNavApps = availableNavApps,
                preferredNavApp = preferredNavApp,
                onSelectNavApp = { app ->
                    preferredNavApp = app
                    settingsStore?.setPreferredNavApp(app)
                },
                onOpenNavApp = onOpenNavApp,
                update = update,
                onOpenSettings = { showSettings = true },
                onStart = {
                    if (!guideSeen) {
                        guideSeen = true
                        settingsStore?.setGuideSeen(true)
                    }
                    if (disconnectAlertEnabled) onRequestNotificationPermission?.invoke()
                    if (acknowledged) controller.start(currentMirrorSettings())
                    else showDisclaimer = true
                },
                onStop = controller::stop,
                castMode = activeMode,
                isIos = isIos,
                showDash = onStartDash != null && !profile.requiresUsb,
                dashReady = dashEnabled,
                onStartDash = {
                    if (dashAppPackage == null) {
                        dashStartError = "Elige una app en Ajustes antes de iniciar la pantalla virtual."
                    } else if (dashApps.none { it.packageName == dashAppPackage }) {
                        dashStartError = "La app seleccionada no está disponible. Elige otra en Ajustes."
                    } else {
                        dashStartError = null
                        onStartDash?.invoke(currentMirrorSettings())
                    }
                },
                onStopDash = { onStopDash?.invoke() },
            )
        }

        if (showDisclaimer) {
            ExperimentalDialog(onDismiss = {
                showDisclaimer = false
                acknowledged = true
                guideSeen = true
                settingsStore?.setDisclaimerAcknowledged(true)
                settingsStore?.setGuideSeen(true)
                controller.start(currentMirrorSettings())
            })
        } else if (update != null && !updateDismissed) {
            UpdateDialog(
                update = update!!,
                onUpdate = { uriHandler.openUri(update!!.url); updateDismissed = true },
                onDismiss = { updateDismissed = true },
            )
        }
    }
}
