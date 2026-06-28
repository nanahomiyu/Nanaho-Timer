package com.allbtimer.overlay

/**
 * Manual NTP sync-region override, mirroring the Windows
 * ``AppSettings.sync_region`` escape hatch (``core/sync.py``'s
 * ``SYNC_REGION_VALUES`` / ``resolve_provider_family``) and the Apple
 * ``SyncRegion`` enum.
 *
 * Android normally classifies correctly from the clean IANA timezone the
 * OS hands us, but VPNs, travel, and OEM-managed devices can still leave
 * auto-detection pointing at the wrong pool. The override governs the
 * **NTP pool only** — timer / battle-time math always uses the real OS
 * timezone.
 *
 * Persisted values must stay byte-for-byte identical to the Windows
 * ``sync_region`` value set and the Apple UserDefaults entry:
 * ``detect / cn / hk / mo / jp / tw / my / au / us / global``.
 */
object SyncRegion {
    const val DETECT = "detect"
    const val GLOBAL = "global"

    /** Picker order matches the Windows setup screen. */
    val VALUES: List<String> =
        listOf(DETECT, "cn", "hk", "mo", "jp", "tw", "my", "au", "us", GLOBAL)

    /** Defensive parse: anything unrecognized degrades to [DETECT]. */
    fun sanitize(value: String?): String =
        if (value != null && value in VALUES) value else DETECT

    /**
     * Pool family a persisted region value forces, or `null` for
     * auto-detect (defer to [NtpSyncClient.selectPoolByTz]). Mirrors
     * Python ``resolve_provider_family``: ``global`` maps to the
     * universal 8-server ``auto`` union; regional keys are pool
     * families themselves.
     */
    fun forcedPoolFamily(region: String): String? = when {
        region == GLOBAL -> "auto"
        region in VALUES && region != DETECT -> region
        else -> null
    }

    /**
     * The region key timezone-based detection would land on, or `null`
     * when detection falls through to the universal pool. Used to
     * render "Auto (Hong Kong)" in the picker.
     */
    fun detectedRegion(tzId: String?): String? =
        NtpSyncClient.selectPoolByTz(tzId).takeIf { it in VALUES }
}
