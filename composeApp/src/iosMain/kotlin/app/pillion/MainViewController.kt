package app.pillion

import androidx.compose.ui.window.ComposeUIViewController
import app.pillion.core.MirrorController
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
    onShareDebugLog: (() -> Unit)?,
): UIViewController {
    registerBuiltInHeadUnits()
    val store = IosSettingsStore()
    return ComposeUIViewController {
        App(
            controllerFor = { profile ->
                if (profile.requiresUsb) {
                    sdlController ?: UnsupportedController("USB / SDL is unavailable on this device")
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
        )
    }
}
