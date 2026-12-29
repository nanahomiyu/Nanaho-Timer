import Foundation

/// Manual NTP sync-region override, mirroring the Windows
/// ``sync_region`` setting (the core's
/// ``SYNC_REGION_VALUES`` / ``resolve_provider_family``).
///
/// iOS normally classifies correctly from the clean IANA timezone the OS
/// hands us (``Asia/Hong_Kong`` ≠ ``Asia/Shanghai``), but VPNs, travel,
/// and corporate-managed devices can still leave auto-detection pointing
/// at the wrong pool. The override governs the **NTP pool only** —
/// timer / battle-time math always uses the real OS timezone.
///
/// Raw values are persisted in UserDefaults and must stay byte-for-byte
/// identical to the Windows ``sync_region`` value set
/// (``detect / cn / hk / mo / jp / tw / my / au / us / global``) and the
/// Android ``ConfigStore.syncRegion`` pref.
enum SyncRegion: String, CaseIterable, Identifiable, Sendable {
    case detect
    case cn
    case hk
    case mo
    case jp
    case tw
    case my
    case au
    case us
    // Backtick-escaped defensively; the implicit raw value is still
    // the plain string "global".
    case `global`

    var id: String { rawValue }

    /// Pool family this override forces, or `nil` for auto-detect (the
    /// shared core's `forced_family`): ``global`` maps to the universal
    /// ``auto`` pool; regional keys are pool families themselves.
    var forcedPoolFamily: String? {
        let code = NanahoCore.forcedFamily(rawValue)
        return code < 0 ? nil : NanahoCore.familyName(UInt8(code))
    }

    /// Localization key for the picker label. The translated strings
    /// live in all four ``Localizable.strings`` files and match the
    /// Windows ``region_*`` catalogue entries.
    var localizationKey: String {
        switch self {
        case .detect: return "region_auto"
        case .cn: return "region_cn"
        case .hk: return "region_hk"
        case .mo: return "region_mo"
        case .jp: return "region_jp"
        case .tw: return "region_tw"
        case .my: return "region_my"
        case .au: return "region_au"
        case .us: return "region_us"
        case .global: return "region_global"
        }
    }

    /// The region the timezone-based auto-detection would land on for
    /// the supplied tz id, or `nil` when detection falls through to the
    /// universal pool. Used to render "Auto (Hong Kong)" in the picker
    /// so the user can see what detection chose before overriding it.
    static func detectedRegion(forTzId tzId: String?) -> SyncRegion? {
        let pool = NanahoCore.familyName(NanahoCore.selectPoolByTz(tzId))
        return SyncRegion(rawValue: pool)
    }
}
