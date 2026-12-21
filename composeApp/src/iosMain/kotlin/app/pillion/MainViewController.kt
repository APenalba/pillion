package app.pillion

import androidx.compose.ui.window.ComposeUIViewController
import app.pillion.core.MirrorController
import app.pillion.core.NavApp
import app.pillion.core.PreviewController
import app.pillion.core.UnsupportedController
import app.pillion.core.headunit.registerBuiltInHeadUnits
import app.pillion.ios.BroadcastMirrorController
import app.pillion.ios.IosSettingsStore
import app.pillion.ui.App
import platform.UIKit.UIViewController

/**
 * iOS entry point. The Swift shell builds the platform controllers — NaviLite over the ReplayKit
 * broadcast extension, and SDL over a native `SDLManager` CarWindow — and hands both in.
 */
fun MainViewController(
    naviliteController: BroadcastMirrorController,
    sdlController: MirrorController?,
    appGroupStatus: String?,
    availableNavAppIds: List<String>,
    onOpenNavApp: ((String) -> Unit)?,
    onRequestNotificationPermission: (() -> Unit)?,
    onShareDebugLog: (() -> Unit)?,
): UIViewController {
    registerBuiltInHeadUnits()
    val store = IosSettingsStore()
    val navApps = availableNavAppIds.mapNotNull { NavApp.fromId(it) }
    return ComposeUIViewController {
        App(
            controllerFor = { profile ->
                if (profile.requiresUsb) {
                    sdlController ?: UnsupportedController("USB / SDL no está disponible en este dispositivo")
                } else {
                    naviliteController
                }
            },
            updateChecker = null,
            settingsStore = store,
            onShareLogs = onShareDebugLog,
            isIos = true,
            appGroupStatus = appGroupStatus,
            onStreamingSettingsChanged = { settings -> naviliteController.syncSettings(settings) },
            bikeConnection = naviliteController.bikeConnection,
            availableNavApps = navApps,
            onOpenNavApp = onOpenNavApp?.let { cb -> { app -> cb(app.id) } },
            onRequestNotificationPermission = onRequestNotificationPermission,
        )
    }
}

/** UI-only preview entry (no controller wiring) — boots the shared UI to validate it on iOS. */
fun MainViewControllerPreview(): UIViewController {
    registerBuiltInHeadUnits()
    return ComposeUIViewController {
        App(
            controllerFor = { PreviewController() },
            updateChecker = null,
            settingsStore = IosSettingsStore(),
            isIos = true,
            availableNavApps = NavApp.entries,
        )
    }
}
