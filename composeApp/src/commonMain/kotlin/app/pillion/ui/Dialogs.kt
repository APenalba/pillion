package app.pillion.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.pillion.core.UpdateInfo

/** Safety acknowledgement for experimental, ride-time software. */
@Composable
internal fun ExperimentalDialog(onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Filled.Warning, contentDescription = null) },
        title = { Text("Software experimental") },
        text = {
            Text(
                "Pillion es experimental y se ofrece tal cual, bajo tu propia responsabilidad. " +
                    "Configura la ruta antes de iniciar la marcha y mantén la vista en la carretera; " +
                    "nunca manipules el móvil en movimiento. No está afiliado ni avalado por Yamaha ni Garmin.",
            )
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("Entendido") }
        },
    )
}

/** Shown once per launch when a newer release is available. */
@Composable
internal fun UpdateDialog(update: UpdateInfo, onUpdate: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Filled.SystemUpdate, contentDescription = null) },
        title = { Text("Actualización disponible") },
        text = {
            Column {
                Text("Pillion ${update.version} está disponible.")
                if (update.notes.isNotBlank()) {
                    Spacer(Modifier.height(10.dp))
                    Text(
                        update.notes,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        },
        confirmButton = { TextButton(onClick = onUpdate) { Text("Descargar") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Más tarde") } },
    )
}
