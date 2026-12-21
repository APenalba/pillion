package app.pillion.core

/** Navigation apps supported for quick-launch while mirroring to the bike dash. */
enum class NavApp(val id: String, val label: String) {
    Waze("waze", "Waze"),
    GoogleMaps("googlemaps", "Google Maps"),
    AppleMaps("applemaps", "Apple Maps");

    companion object {
        fun fromId(id: String?): NavApp? =
            entries.firstOrNull { it.id.equals(id, ignoreCase = true) || it.name.equals(id, ignoreCase = true) }

        /** Resolves the effective favorite from installed apps (falls back to Waze -> Google Maps -> Apple Maps). */
        fun resolvePreferred(preferred: NavApp?, available: List<NavApp>): NavApp? {
            if (available.isEmpty()) return null
            if (preferred != null && preferred in available) return preferred
            return available.first()
        }
    }
}

/** Live motorcycle accessory presence detected before starting a broadcast (iOS EAAccessoryManager). */
data class BikeConnectionInfo(
    val connected: Boolean,
    val accessoryName: String? = null,
)
