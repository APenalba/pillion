package app.pillion.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Navigation
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillion.core.BikeConnectionInfo
import app.pillion.core.CastMode
import app.pillion.core.MirrorState
import app.pillion.core.NavApp
import app.pillion.core.UpdateInfo
import app.pillion.resources.Res
import app.pillion.resources.app_icon
import org.jetbrains.compose.resources.painterResource

private val BikeReadyGreen = Color(0xFF2ECC71)
private val BikeWaitingAmber = Color(0xFFF39C12)

@Composable
internal fun HomeScreen(
    state: MirrorState,
    bikeName: String,
    update: UpdateInfo?,
    onOpenSettings: () -> Unit,
    onStart: () -> Unit,
    onStop: () -> Unit,
    castMode: CastMode = CastMode.NONE,
    isIos: Boolean = false,
    bikeConnection: BikeConnectionInfo? = null,
    guideInitiallyExpanded: Boolean = true,
    onGuideCollapsed: () -> Unit = {},
    availableNavApps: List<NavApp> = emptyList(),
    preferredNavApp: NavApp? = null,
    onSelectNavApp: (NavApp) -> Unit = {},
    onOpenNavApp: ((NavApp) -> Unit)? = null,
    showDash: Boolean = false,
    dashReady: Boolean = false,
    onStartDash: () -> Unit = {},
    onStopDash: () -> Unit = {},
) {
    var guideExpanded by rememberSaveable(guideInitiallyExpanded) { mutableStateOf(guideInitiallyExpanded) }

    Column(
        modifier = Modifier.fillMaxSize()
            .safeDrawingPadding()
            .padding(horizontal = 24.dp, vertical = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (update != null) {
            UpdateReminder(update.version, onClick = onOpenSettings)
            Spacer(Modifier.height(12.dp))
        }
        Box(Modifier.fillMaxWidth()) {
            Box(Modifier.align(Alignment.TopCenter)) { Wordmark(bikeName) }
            IconButton(
                onClick = onOpenSettings,
                modifier = Modifier.align(Alignment.TopEnd).size(48.dp),
            ) {
                Icon(
                    Icons.Filled.Settings,
                    contentDescription = "Ajustes",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(26.dp),
                )
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (state is MirrorState.Idle) {
                Column(
                    modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    if (bikeConnection != null) {
                        BikeStatusCard(bikeConnection)
                        Spacer(Modifier.height(16.dp))
                    }
                    CollapsibleConnectGuide(
                        isIos = isIos,
                        expanded = guideExpanded,
                        onToggle = {
                            val next = !guideExpanded
                            guideExpanded = next
                            if (!next) onGuideCollapsed()
                        },
                    )
                }
            } else {
                Column(
                    modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    StatusDisplay(
                        state = state,
                        availableNavApps = availableNavApps,
                        preferredNavApp = preferredNavApp,
                        onSelectNavApp = onSelectNavApp,
                        onOpenNavApp = onOpenNavApp,
                    )
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        PrimaryButton(
            state = state,
            onStart = onStart,
            onStop = onStop,
            castMode = castMode,
            buttonMode = CastMode.MIRROR,
            startLabel = "Iniciar emisión",
            stopLabel = "Detener emisión",
            standalone = !showDash,
        )
        if (showDash) {
            Spacer(Modifier.height(10.dp))
            Text(
                if (dashReady) "Pantalla virtual" else "Configura la pantalla virtual en Ajustes",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(6.dp))
            PrimaryButton(
                state = state,
                onStart = onStartDash,
                onStop = onStopDash,
                castMode = castMode,
                buttonMode = CastMode.DASH,
                startLabel = "Iniciar pantalla virtual",
                stopLabel = "Detener pantalla virtual",
                available = dashReady,
            )
        }
    }
}

@Composable
private fun BikeStatusCard(info: BikeConnectionInfo) {
    val dotColor = if (info.connected) BikeReadyGreen else BikeWaitingAmber
    val bgColor = if (info.connected) {
        BikeReadyGreen.copy(alpha = 0.14f)
    } else {
        MaterialTheme.colorScheme.surfaceVariant
    }
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = bgColor,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(14.dp).clip(CircleShape).background(dotColor))
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    text = if (info.connected) "Moto conectada" else "Moto no detectada",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Spacer(Modifier.height(2.dp))
                Text(
                    text = if (info.connected) {
                        val name = info.accessoryName?.takeIf { it.isNotBlank() }
                        if (name != null) "$name · Lista para emitir" else "Lista para emitir al cuadro"
                    } else {
                        "Enciende el contacto y pon el cuadro en Navegación"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun UpdateReminder(version: String, onClick: () -> Unit) {
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = MaterialTheme.colorScheme.primary.copy(alpha = 0.14f),
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                "Actualización disponible — $version",
                style = MaterialTheme.typography.bodySmall,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.primary,
            )
            Icon(
                Icons.AutoMirrored.Filled.KeyboardArrowRight,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(20.dp),
            )
        }
    }
}

@Composable
private fun Wordmark(bikeName: String) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Image(
            painter = painterResource(Res.drawable.app_icon),
            contentDescription = "Pillion",
            modifier = Modifier.size(56.dp).clip(RoundedCornerShape(14.dp)),
        )
        Spacer(Modifier.height(8.dp))
        Text(
            "Pillion",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
            letterSpacing = 0.5.sp,
        )
        Text(
            "tu pantalla, en el cuadro de la moto",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            bikeName,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.primary,
        )
    }
}

@Composable
private fun StatusDisplay(
    state: MirrorState,
    availableNavApps: List<NavApp>,
    preferredNavApp: NavApp?,
    onSelectNavApp: (NavApp) -> Unit,
    onOpenNavApp: ((NavApp) -> Unit)?,
) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        when (state) {
            MirrorState.Idle -> Unit
            MirrorState.Connecting -> {
                CircularProgressIndicator(
                    color = MaterialTheme.colorScheme.primary,
                    strokeWidth = 3.dp,
                    modifier = Modifier.size(38.dp),
                )
                Spacer(Modifier.height(16.dp))
                Text("Conectando con el cuadro…", style = MaterialTheme.typography.titleMedium)
            }
            is MirrorState.Streaming -> {
                Text(
                    formatFps(state.fps),
                    fontSize = 72.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.primary,
                )
                Text(
                    "fps",
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(10.dp))
                Text(
                    buildStreamingSubtitle(state),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
                if (state.isBroadcast) {
                    Spacer(Modifier.height(22.dp))
                    NavLauncherSection(
                        availableNavApps = availableNavApps,
                        preferredNavApp = preferredNavApp,
                        onSelectNavApp = onSelectNavApp,
                        onOpenNavApp = onOpenNavApp,
                    )
                }
            }
            MirrorState.Broadcasting -> {
                StatusDot(MaterialTheme.colorScheme.primary)
                Spacer(Modifier.height(14.dp))
                Text("Emitiendo al cuadro", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(20.dp))
                NavLauncherSection(
                    availableNavApps = availableNavApps,
                    preferredNavApp = preferredNavApp,
                    onSelectNavApp = onSelectNavApp,
                    onOpenNavApp = onOpenNavApp,
                )
            }
            is MirrorState.Error -> {
                StatusDot(MaterialTheme.colorScheme.error)
                Spacer(Modifier.height(14.dp))
                Text("Desconectado", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(4.dp))
                Text(
                    state.message,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun NavLauncherSection(
    availableNavApps: List<NavApp>,
    preferredNavApp: NavApp?,
    onSelectNavApp: (NavApp) -> Unit,
    onOpenNavApp: ((NavApp) -> Unit)?,
) {
    val activeNav = NavApp.resolvePreferred(preferredNavApp, availableNavApps)
    if (activeNav != null && onOpenNavApp != null) {
        FilledTonalButton(
            onClick = { onOpenNavApp(activeNav) },
            modifier = Modifier.fillMaxWidth().height(62.dp),
            shape = RoundedCornerShape(16.dp),
            colors = ButtonDefaults.filledTonalButtonColors(
                containerColor = MaterialTheme.colorScheme.primary.copy(alpha = 0.18f),
                contentColor = MaterialTheme.colorScheme.primary,
            ),
        ) {
            Icon(
                Icons.Filled.Navigation,
                contentDescription = null,
                modifier = Modifier.size(24.dp),
            )
            Spacer(Modifier.width(10.dp))
            Text(
                "Abrir ${activeNav.label}",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold,
            )
        }
        if (availableNavApps.size > 1) {
            Spacer(Modifier.height(10.dp))
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                modifier = Modifier.fillMaxWidth(),
            ) {
                availableNavApps.forEach { app ->
                    FilterChip(
                        selected = app == activeNav,
                        onClick = { onSelectNavApp(app) },
                        label = { Text(app.label, maxLines = 1) },
                    )
                }
            }
        }
    } else {
        Text(
            "Abre Waze o Google Maps: ya se ve en el cuadro.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun StatusDot(color: Color) {
    Box(Modifier.size(12.dp).clip(CircleShape).background(color))
}

@Composable
private fun CollapsibleConnectGuide(
    isIos: Boolean,
    expanded: Boolean,
    onToggle: () -> Unit,
) {
    val steps = listOf(
        "Empareja el móvil con la moto en los ajustes de Bluetooth (solo la primera vez).",
        "Coloca el móvil en horizontal y activa el giro automático para llenar el cuadro.",
        "En la moto, pon el cuadro en modo Navegación.",
        if (isIos) "Pulsa Iniciar emisión y elige «Pillion Mirror» → Iniciar transmisión."
        else "Pulsa Iniciar emisión, elige «Toda la pantalla» y acepta la captura.",
        "Abre Waze, Google Maps o Apple Maps: aparecerá en el cuadro.",
    )
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.7f),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onToggle)
                    .padding(horizontal = 18.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    "Antes de salir",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                Icon(
                    if (expanded) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore,
                    contentDescription = if (expanded) "Ocultar guía" else "Mostrar guía",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            AnimatedVisibility(visible = expanded) {
                Column(Modifier.fillMaxWidth().padding(start = 18.dp, end = 18.dp, bottom = 14.dp)) {
                    steps.forEachIndexed { index, step -> StepRow(index + 1, step) }
                }
            }
        }
    }
}

@Composable
private fun StepRow(number: Int, text: String) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Box(
            modifier = Modifier.size(24.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primary),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                "$number",
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onPrimary,
            )
        }
        Spacer(Modifier.size(12.dp))
        Text(
            text,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun PrimaryButton(
    state: MirrorState,
    onStart: () -> Unit,
    onStop: () -> Unit,
    castMode: CastMode,
    buttonMode: CastMode,
    startLabel: String,
    stopLabel: String,
    available: Boolean = true,
    standalone: Boolean = false,
) {
    val active = if (standalone) {
        state is MirrorState.Connecting || state is MirrorState.Streaming || state is MirrorState.Broadcasting
    } else {
        castMode == buttonMode
    }
    Button(
        onClick = if (active) onStop else onStart,
        enabled = active || (available && castMode == CastMode.NONE),
        modifier = Modifier.fillMaxWidth().height(64.dp),
        shape = RoundedCornerShape(18.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = if (active) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary,
            contentColor = MaterialTheme.colorScheme.onPrimary,
        ),
    ) {
        Text(
            if (active) stopLabel else startLabel,
            style = MaterialTheme.typography.titleLarge,
            fontSize = 18.sp,
            fontWeight = FontWeight.Bold,
        )
    }
}

private fun formatFps(fps: Double): String {
    val rounded = (fps * 10).toInt()
    return "${rounded / 10}.${rounded % 10}"
}

private fun buildStreamingSubtitle(state: MirrorState.Streaming): String {
    val parts = mutableListOf("${state.kbPerFrame} KB/f")
    state.linkKBps?.let { parts += "${it.toInt()} KB/s" }
    state.ackMs?.let { parts += "ACK ${it}ms" }
    state.effectiveQuality?.let { parts += "Q$it" }
    state.codecLabel?.let { parts += it }
    return parts.joinToString(" · ")
}
