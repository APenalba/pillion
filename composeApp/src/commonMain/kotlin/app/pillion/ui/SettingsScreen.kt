package app.pillion.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillion.core.AppInfo
import app.pillion.core.CodecMode
import app.pillion.core.DashApp
import app.pillion.core.DashDpi
import app.pillion.core.DashMarginColor
import app.pillion.core.DashMargins
import app.pillion.core.DashResolution
import app.pillion.core.NavApp
import app.pillion.core.ScaleLayoutMode
import app.pillion.core.StreamPreset
import app.pillion.core.ThemeMode
import app.pillion.core.UpdateInfo
import app.pillion.resources.Res
import app.pillion.resources.app_icon
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.painterResource

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SettingsScreen(
    quality: Int,
    onQuality: (Int) -> Unit,
    maxFps: Int,
    onMaxFps: (Int) -> Unit,
    iosTuningEnabled: Boolean = false,
    streamPreset: StreamPreset = StreamPreset.Balanced,
    onStreamPreset: (StreamPreset) -> Unit = {},
    scaleLayout: ScaleLayoutMode = ScaleLayoutMode.Fill,
    onScaleLayout: (ScaleLayoutMode) -> Unit = {},
    codecMode: CodecMode = CodecMode.Auto,
    onCodecMode: (CodecMode) -> Unit = {},
    disconnectAlertEnabled: Boolean = true,
    onDisconnectAlertEnabled: (Boolean) -> Unit = {},
    disconnectAlertSound: Boolean = true,
    onDisconnectAlertSound: (Boolean) -> Unit = {},
    availableNavApps: List<NavApp> = emptyList(),
    preferredNavApp: NavApp? = null,
    onPreferredNavApp: (NavApp) -> Unit = {},
    appGroupStatus: String? = null,
    themeMode: ThemeMode,
    onThemeMode: (ThemeMode) -> Unit,
    dashSupported: Boolean = false,
    dashEnabled: Boolean = false,
    dashResolution: DashResolution = DashResolution.DEFAULT,
    onDashResolution: (DashResolution) -> Unit = {},
    dashDpi: Int = DashDpi.DEFAULT,
    onDashDpi: (Int) -> Unit = {},
    dashMargins: DashMargins = DashMargins(),
    onDashMargins: (DashMargins) -> Unit = {},
    dashMarginColor: DashMarginColor = DashMarginColor.Black,
    onDashMarginColor: (DashMarginColor) -> Unit = {},
    dashApps: List<DashApp> = emptyList(),
    selectedDashApp: String? = null,
    onDashApp: (String?) -> Unit = {},
    onSetUpDash: () -> Unit = {},
    onDisableDash: () -> Unit = {},
    bikeName: String = "",
    onChangeBike: () -> Unit = {},
    update: UpdateInfo?,
    onShareLogs: (() -> Unit)? = null,
    wifiSupported: Boolean = false,
    wifiEnabled: Boolean = false,
    wifiStatus: String? = null,
    onWifiEnabled: (Boolean) -> Unit = {},
    onWifiScan: () -> Unit = {},
    onBack: () -> Unit,
) {
    val uriHandler = LocalUriHandler.current
    var advancedExpanded by rememberSaveable { mutableStateOf(false) }

    Column(
        modifier = Modifier.fillMaxSize()
            .safeDrawingPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 12.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(
                    Icons.AutoMirrored.Filled.ArrowBack,
                    contentDescription = "Volver",
                    tint = MaterialTheme.colorScheme.onSurface,
                )
            }
            Spacer(Modifier.width(4.dp))
            Text("Ajustes", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        }

        if (update != null) {
            SectionHeader("Actualizaciones")
            SettingsGroup {
                Row(
                    Modifier.fillMaxWidth().padding(vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(update.version, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                        Text(
                            "Hay una nueva versión disponible",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Button(
                        onClick = { uriHandler.openUri(update.url) },
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = MaterialTheme.colorScheme.primary,
                            contentColor = MaterialTheme.colorScheme.onPrimary,
                        ),
                    ) {
                        Text("Descargar", fontWeight = FontWeight.SemiBold)
                    }
                }
                if (update.notes.isNotBlank()) {
                    GroupDivider()
                    Text(
                        update.notes,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(vertical = 12.dp),
                    )
                }
            }
            Spacer(Modifier.height(20.dp))
        }

        if (iosTuningEnabled) {
            SectionHeader("Rendimiento")
            SettingsGroup {
                StreamPreset.entries.forEachIndexed { idx, preset ->
                    val selected = streamPreset == preset
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onStreamPreset(preset) }
                            .padding(vertical = 13.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                preset.label,
                                style = MaterialTheme.typography.bodyLarge,
                                fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                preset.description,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (selected) {
                            Spacer(Modifier.width(8.dp))
                            Icon(
                                Icons.Filled.Check,
                                contentDescription = "Seleccionado",
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(22.dp),
                            )
                        }
                    }
                    if (idx < StreamPreset.entries.lastIndex) GroupDivider()
                }
            }

            Spacer(Modifier.height(20.dp))
            SectionHeader("Pantalla y navegador")
            SettingsGroup {
                Column(Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
                    Text("Encuadre en el cuadro", style = MaterialTheme.typography.bodyLarge)
                    Spacer(Modifier.height(8.dp))
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        val layouts = ScaleLayoutMode.entries
                        layouts.forEachIndexed { idx, layout ->
                            SegmentedButton(
                                selected = scaleLayout == layout,
                                onClick = { onScaleLayout(layout) },
                                shape = SegmentedButtonDefaults.itemShape(idx, layouts.size),
                            ) { Text(layout.label, maxLines = 1) }
                        }
                    }
                }
                if (availableNavApps.isNotEmpty()) {
                    GroupDivider()
                    val activeNav = NavApp.resolvePreferred(preferredNavApp, availableNavApps)
                    Column(Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
                        Text("Navegador favorito", style = MaterialTheme.typography.bodyLarge)
                        Spacer(Modifier.height(8.dp))
                        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                            availableNavApps.forEachIndexed { idx, app ->
                                SegmentedButton(
                                    selected = activeNav == app,
                                    onClick = { onPreferredNavApp(app) },
                                    shape = SegmentedButtonDefaults.itemShape(idx, availableNavApps.size),
                                ) { Text(app.label, maxLines = 1) }
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(20.dp))
            SectionHeader("Avisos en ruta")
            SettingsGroup {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable { onDisconnectAlertEnabled(!disconnectAlertEnabled) }
                        .padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("Aviso si se desconecta la moto", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            "Envía una notificación si se corta el enlace iAP2 en ruta.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    Switch(checked = disconnectAlertEnabled, onCheckedChange = onDisconnectAlertEnabled)
                }
                if (disconnectAlertEnabled) {
                    GroupDivider()
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable { onDisconnectAlertSound(!disconnectAlertSound) }
                            .padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text("Sonido y vibración", style = MaterialTheme.typography.bodyLarge)
                            Text(
                                "Útil para oír el aviso en el intercomunicador.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Switch(checked = disconnectAlertSound, onCheckedChange = onDisconnectAlertSound)
                    }
                }
            }

            Spacer(Modifier.height(20.dp))
            SettingsGroup {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { advancedExpanded = !advancedExpanded }
                        .padding(vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("Avanzado", style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
                        Text(
                            "Calidad $quality · Máx. $maxFps fps · ${codecMode.label}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(
                        if (advancedExpanded) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore,
                        contentDescription = if (advancedExpanded) "Ocultar avanzado" else "Mostrar avanzado",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                AnimatedVisibility(visible = advancedExpanded) {
                    Column(Modifier.fillMaxWidth()) {
                        GroupDivider()
                        SettingSlider("Calidad de imagen", "$quality", quality.toFloat(), 10f, 80f) {
                            onQuality(it.roundToInt())
                        }
                        GroupDivider()
                        SettingSlider("FPS máximos", "$maxFps fps", maxFps.toFloat(), 5f, 30f, steps = 24) {
                            onMaxFps(it.roundToInt())
                        }
                        GroupDivider()
                        Column(Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
                            Text("Codificador JPEG", style = MaterialTheme.typography.bodyMedium)
                            Spacer(Modifier.height(6.dp))
                            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                                val modes = CodecMode.entries
                                modes.forEachIndexed { idx, mode ->
                                    SegmentedButton(
                                        selected = codecMode == mode,
                                        onClick = { onCodecMode(mode) },
                                        shape = SegmentedButtonDefaults.itemShape(idx, modes.size),
                                    ) { Text(mode.label, maxLines = 1) }
                                }
                            }
                        }
                        if (appGroupStatus != null) {
                            GroupDivider()
                            Column(Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
                                Text("Enlace con la extensión (App Group)", style = MaterialTheme.typography.bodyMedium)
                                Text(
                                    appGroupStatus,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
            Text(
                "Los cambios se aplican al instante durante la emisión. Auto Turbo reduce ~60 % el tamaño manteniendo las calles nítidas y hace fallback automático si el cuadro lo rechaza.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 6.dp, top = 8.dp, end = 6.dp),
            )
            Spacer(Modifier.height(20.dp))
        } else {
            SectionHeader("Emisión")
            SettingsGroup {
                SettingSlider("Calidad de imagen", "$quality", quality.toFloat(), 10f, 80f) { onQuality(it.roundToInt()) }
                GroupDivider()
                SettingSlider("FPS máximos", "$maxFps fps", maxFps.toFloat(), 5f, 30f, steps = 24) { onMaxFps(it.roundToInt()) }
            }
            Text(
                "Más calidad se ve más nítido pero consume más ancho de banda Bluetooth.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 6.dp, top = 8.dp, end = 6.dp),
            )
            Spacer(Modifier.height(20.dp))
        }

        SectionHeader("Apariencia")
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
            val options = listOf(
                ThemeMode.SYSTEM to "Sistema",
                ThemeMode.LIGHT to "Claro",
                ThemeMode.DARK to "Oscuro",
            )
            options.forEachIndexed { index, (mode, label) ->
                SegmentedButton(
                    selected = themeMode == mode,
                    onClick = { onThemeMode(mode) },
                    shape = SegmentedButtonDefaults.itemShape(index, options.size),
                ) {
                    Text(label)
                }
            }
        }

        Spacer(Modifier.height(20.dp))
        SectionHeader("Motocicleta")
        SettingsGroup {
            Row(
                Modifier.fillMaxWidth().clickable(onClick = onChangeBike).padding(vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(bikeName.ifEmpty { "Sin seleccionar" }, style = MaterialTheme.typography.bodyLarge)
                    Text(
                        "Pulsa para cambiar de cuadro",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text(
                    "Cambiar",
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary,
                )
            }
        }

        if (wifiSupported) {
            Spacer(Modifier.height(20.dp))
            SectionHeader("Enlace Wi-Fi (experimental)")
            SettingsGroup {
                Row(
                    Modifier.fillMaxWidth().clickable { onWifiEnabled(!wifiEnabled) }.padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("Conectar por Wi-Fi", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            "Usa el Wi-Fi de la moto en lugar del cable USB.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(checked = wifiEnabled, onCheckedChange = onWifiEnabled)
                }
                GroupDivider()
                Row(
                    Modifier.fillMaxWidth().clickable(onClick = onWifiScan).padding(vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("Buscar Wi-Fi de la moto", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            wifiStatus ?: "Sin escanear aún",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Text(
                        "Buscar",
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
            }
        }

        if (dashSupported) {
            Spacer(Modifier.height(20.dp))
            SectionHeader("Pantalla virtual dedicada (experimental)")
            SettingsGroup {
                Row(
                    Modifier.fillMaxWidth().padding(vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            if (dashEnabled) "Activada" else "Desactivada",
                            style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold,
                        )
                        Text(
                            "Mantén el navegador en el cuadro con la pantalla del móvil apagada.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    if (dashEnabled) {
                        OutlinedButton(onClick = onDisableDash, shape = RoundedCornerShape(12.dp)) { Text("Desactivar") }
                    } else {
                        Button(onClick = onSetUpDash, shape = RoundedCornerShape(12.dp)) { Text("Configurar") }
                    }
                }
                if (dashEnabled) {
                    GroupDivider()
                    LinkRow("Volver a configurar (tras reiniciar)") { onSetUpDash() }
                }
                GroupDivider()
                DashResolutionSelector(dashResolution, onDashResolution)
                GroupDivider()
                DashDpiSelector(dashDpi, onDashDpi)
                GroupDivider()
                PixelMarginSelector("Margen izquierdo", dashMargins.left, DashMargins.MAX_LEFT) { onDashMargins(dashMargins.copy(left = it)) }
                GroupDivider()
                PixelMarginSelector("Margen inferior", dashMargins.bottom, DashMargins.MAX_BOTTOM) { onDashMargins(dashMargins.copy(bottom = it)) }
                GroupDivider()
                MarginColorSelector(dashMarginColor, onDashMarginColor)
                GroupDivider()
                DashAppSelector(dashApps, selectedDashApp, onDashApp)
            }
        }

        Spacer(Modifier.height(20.dp))
        SectionHeader("Acerca de")
        SettingsGroup {
            AppRow()
            GroupDivider()
            LinkRow("Código fuente") { uriHandler.openUri(REPO_URL) }
            GroupDivider()
            LinkRow("Informar de un problema") { uriHandler.openUri("$REPO_URL/issues") }
            GroupDivider()
            if (onShareLogs != null) {
                LinkRow("Compartir registros de diagnóstico") { onShareLogs() }
                GroupDivider()
            }
            LinkRow("Historial de cambios") { uriHandler.openUri("$REPO_URL/blob/main/CHANGELOG.md") }
            GroupDivider()
            LinkRow("Avisos de terceros") { uriHandler.openUri("$REPO_URL/blob/main/THIRD-PARTY-NOTICES.md") }
        }

        Spacer(Modifier.height(28.dp))
        MadeByCredit { uriHandler.openUri("https://github.com/alexandrevega") }
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun SectionHeader(text: String) {
    Text(
        text.uppercase(),
        style = MaterialTheme.typography.labelMedium,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.primary,
        letterSpacing = 0.8.sp,
        modifier = Modifier.padding(start = 6.dp, top = 8.dp, bottom = 8.dp),
    )
}

@Composable
private fun SettingsGroup(content: @Composable ColumnScope.() -> Unit) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceVariant,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), content = content)
    }
}

@Composable
private fun GroupDivider() {
    HorizontalDivider(
        color = MaterialTheme.colorScheme.outline.copy(alpha = 0.5f),
        modifier = Modifier.padding(vertical = 2.dp),
    )
}

@Composable
private fun SettingSlider(
    label: String,
    value: String,
    current: Float,
    min: Float,
    max: Float,
    steps: Int = 0,
    onChange: (Float) -> Unit,
) {
    Column(Modifier.padding(vertical = 4.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(label, style = MaterialTheme.typography.bodyMedium)
            Text(
                value,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Slider(value = current, onValueChange = onChange, valueRange = min..max, steps = steps)
    }
}

@Composable
private fun DashDpiSelector(dpi: Int, onDpi: (Int) -> Unit) {
    val value = DashDpi.snap(dpi)
    Column(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("DPI", style = MaterialTheme.typography.bodyLarge)
            Text("$value dpi", style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { onDpi(DashDpi.snap(value - DashDpi.STEP)) },
                enabled = value > DashDpi.MIN, modifier = Modifier.size(40.dp)) {
                Icon(Icons.Filled.Remove, contentDescription = "Reducir DPI en 10")
            }
            Slider(value = value.toFloat(),
                onValueChange = { onDpi(DashDpi.snap(it.roundToInt())) },
                valueRange = DashDpi.MIN.toFloat()..DashDpi.MAX.toFloat(),
                steps = (DashDpi.MAX - DashDpi.MIN) / DashDpi.STEP - 1,
                modifier = Modifier.weight(1f))
            IconButton(onClick = { onDpi(DashDpi.snap(value + DashDpi.STEP)) },
                enabled = value < DashDpi.MAX, modifier = Modifier.size(40.dp)) {
                Icon(Icons.Filled.Add, contentDescription = "Aumentar DPI en 10")
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("${DashDpi.MIN} dpi", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("${DashDpi.MAX} dpi", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun PixelMarginSelector(label: String, px: Int, maximum: Int, onChange: (Int) -> Unit) {
    val value = px.coerceIn(0, maximum)
    Column(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(label, style = MaterialTheme.typography.bodyLarge)
            Text("$value px", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { onChange((value - 1).coerceAtLeast(0)) }, enabled = value > 0, modifier = Modifier.size(40.dp)) {
                Icon(Icons.Filled.Remove, contentDescription = "Reducir $label")
            }
            Slider(value = value.toFloat(), onValueChange = { onChange(it.roundToInt().coerceIn(0, maximum)) },
                valueRange = 0f..maximum.toFloat(), modifier = Modifier.weight(1f))
            IconButton(onClick = { onChange((value + 1).coerceAtMost(maximum)) }, enabled = value < maximum, modifier = Modifier.size(40.dp)) {
                Icon(Icons.Filled.Add, contentDescription = "Aumentar $label")
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("0 px", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("$maximum px", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun MarginColorSelector(selected: DashMarginColor, onSelect: (DashMarginColor) -> Unit) {
    var choosing by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().clickable { choosing = true }.padding(vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text("Color del margen", style = MaterialTheme.typography.bodyLarge)
            Text(selected.label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Text("Cambiar", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
    }
    if (choosing) AlertDialog(onDismissRequest = { choosing = false }, title = { Text("Color del margen") },
        text = { Column { DashMarginColor.values().forEachIndexed { i, option ->
            Row(Modifier.fillMaxWidth().clickable { onSelect(option); choosing = false }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(option.label, modifier = Modifier.weight(1f))
                if (selected == option) Icon(Icons.Filled.Check, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
            }
            if (i < DashMarginColor.values().lastIndex) HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f))
        } } },
        confirmButton = { TextButton(onClick = { choosing = false }) { Text("Cancelar") } })
}

@Composable
private fun DashResolutionSelector(
    selected: DashResolution,
    onSelect: (DashResolution) -> Unit,
) {
    var choosing by remember { mutableStateOf(false) }

    Row(
        Modifier.fillMaxWidth().clickable { choosing = true }.padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text("Tamaño del mapa", style = MaterialTheme.typography.bodyLarge)
            Text(
                "${selected.label} — La imagen siempre se ajusta al cuadro.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text(
            "Cambiar",
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.primary,
        )
    }

    if (choosing) {
        AlertDialog(
            onDismissRequest = { choosing = false },
            title = { Text("Tamaño del mapa") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    DashResolution.values().forEachIndexed { index, option ->
                        ResolutionDialogRow(
                            option = option,
                            selected = option == selected,
                            onClick = {
                                onSelect(option)
                                choosing = false
                            },
                        )
                        if (index != DashResolution.values().lastIndex) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f))
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { choosing = false }) {
                    Text("Cancelar")
                }
            },
        )
    }
}

@Composable
private fun DashAppSelector(
    apps: List<DashApp>,
    selectedPackage: String?,
    onSelect: (String?) -> Unit,
) {
    var choosing by remember { mutableStateOf(false) }
    val selected = apps.firstOrNull { it.packageName == selectedPackage }
    Row(
        Modifier.fillMaxWidth().clickable { choosing = true }.padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text("App a mostrar", style = MaterialTheme.typography.bodyLarge)
            Text(
                selected?.label ?: if (selectedPackage != null) "No disponible — elige otra app" else "Sin seleccionar",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text("Cambiar", style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
    }
    if (choosing) {
        AlertDialog(
            onDismissRequest = { choosing = false },
            title = { Text("App a mostrar") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    if (apps.isEmpty()) Text("No se encontraron aplicaciones.")
                    apps.forEach { app ->
                        Row(
                            Modifier.fillMaxWidth().clickable {
                                onSelect(app.packageName)
                                choosing = false
                            }.padding(vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(app.label, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                            if (app.packageName == selectedPackage)
                                Icon(Icons.Filled.Check, contentDescription = null,
                                    tint = MaterialTheme.colorScheme.primary)
                        }
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.2f))
                    }
                }
            },
            confirmButton = { TextButton(onClick = { choosing = false }) { Text("Cancelar") } },
        )
    }
}

@Composable
private fun ResolutionDialogRow(
    option: DashResolution,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            when (option) {
                DashResolution.Scale1 -> "${option.label} — Bajo detalle · menos batería"
                DashResolution.Balanced -> "${option.label} — Recomendado"
                DashResolution.Scale3 -> "${option.label} — Alto detalle · más batería"
                else -> option.label
            },
            modifier = Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
        )
        if (selected) {
            Icon(
                Icons.Filled.Check,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(20.dp),
            )
        }
    }
}

@Composable
private fun AppRow() {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Image(
            painter = painterResource(Res.drawable.app_icon),
            contentDescription = "Pillion",
            modifier = Modifier.size(44.dp).clip(RoundedCornerShape(12.dp)),
        )
        Spacer(Modifier.width(14.dp))
        Column {
            Text("Pillion", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text(
                "Versión ${AppInfo.VERSION}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun LinkRow(title: String, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(title, style = MaterialTheme.typography.bodyLarge)
        Icon(
            Icons.AutoMirrored.Filled.OpenInNew,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp),
        )
    }
}

@Composable
private fun MadeByCredit(onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 6.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("Hecho con ", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Icon(
            Icons.Filled.Favorite,
            contentDescription = null,
            tint = Color(0xFFFF5C8A),
            modifier = Modifier.size(13.dp),
        )
        Text(" por ", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(
            "@alexandrevega",
            style = MaterialTheme.typography.bodySmall,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.primary,
        )
    }
}
