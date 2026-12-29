//! Appearance rules for the live timer surfaces (`docs/core-contracts.md`
//! section 11): timer font ids, colours, background opacity, the outline
//! rule, per-surface resolution and the WCAG contrast helper.
//!
//! Each unset field (`UNSET = -1`) inherits the value the host supplies for
//! that surface. A fresh install therefore uses the platform's built-in look.

/// Marker for an unset colour, opacity or position field.
pub const UNSET: i64 = -1;

/// Timer face ids, in index order (`assets/fonts/manifest.json` timer faces,
/// id without the `timer-` prefix). Index 0 is the default.
pub const TIMER_FONT_IDS: [&str; 8] = [
    "inter",
    "flex",
    "chiron",
    "atkinson",
    "b612",
    "overpass",
    "jetbrains",
    "seg7",
];
/// Index of the default timer face (`inter`).
pub const TIMER_FONT_DEFAULT: u8 = 0;

/// Background opacity below which the digits get an outline (percent).
pub const OUTLINE_BELOW_OPACITY_PCT: i64 = 45;
/// WCAG AA threshold for normal text, as a ratio times 100.
pub const CONTRAST_LOW_X100: i64 = 450;

/// Digit colour presets `0xRRGGBBAA` (keys sky, blush, lilac, lemon, mint,
/// seal, ink). The default swatch already gives white digits on every host.
pub const DIGIT_PRESETS: [u32; 7] = [
    0x97DB_FFFF,
    0xF9BD_D6FF,
    0xC8BE_FBFF,
    0xF7ED_6CFF,
    0x7CEE_C5FF,
    0xF44F_62FF,
    0x0B1C_45FF,
];
/// Background colour presets `0xRRGGBBAA`, dark to light (keys black, navy,
/// slate, plum, forest, crimson, mist, cloud). No near-black navy: every
/// host's built-in ground is one already.
pub const GROUND_PRESETS: [u32; 8] = [
    0x0000_00FF,
    0x1229_55FF,
    0x1E29_3BFF,
    0x2D19_48FF,
    0x0F33_2BFF,
    0x3D14_24FF,
    0xDCDC_F2FF,
    0xF8F8_FEFF,
];

/// A live surface family. Each has its own stored appearance.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Surface {
    /// Floating / overlay timer (Windows, browser, Android overlay, macOS).
    Overlay = 0,
    /// Fullscreen timer (Android, iOS).
    Fullscreen = 1,
    /// iOS Picture in Picture: never see-through.
    Pip = 2,
}

impl Surface {
    /// Code to surface; anything unknown is [`Surface::Overlay`].
    pub const fn from_code(code: i64) -> Self {
        match code {
            1 => Self::Fullscreen,
            2 => Self::Pip,
            _ => Self::Overlay,
        }
    }

    /// Whether the background opacity control applies (hosts hide it for
    /// PiP, whose sample buffers are always opaque).
    pub const fn has_opacity(self) -> bool {
        !matches!(self, Self::Pip)
    }
}

/// Index of a stored timer face id; unknown text (any case mismatch, empty,
/// a removed face) gives [`TIMER_FONT_DEFAULT`]. ASCII whitespace around the
/// id is ignored.
pub fn timer_font_index(id: &str) -> u8 {
    let id = id.trim_matches(|c: char| c.is_ascii_whitespace());
    let mut index = 0u8;
    for known in TIMER_FONT_IDS {
        if known == id {
            return index;
        }
        index = index.saturating_add(1);
    }
    TIMER_FONT_DEFAULT
}

/// Stored id of a face index; out of range gives the default's id.
pub fn timer_font_id(index: i64) -> &'static str {
    usize::try_from(index)
        .ok()
        .and_then(|i| TIMER_FONT_IDS.get(i))
        .copied()
        .unwrap_or("inter")
}

/// A stored digit colour `0xRRGGBBAA` with the alpha byte forced to `FF` (see-
/// through digits are never a look, and the contrast check ignores alpha), or
/// [`UNSET`] for anything outside `u32`.
pub const fn sanitize_rgba(value: i64) -> i64 {
    if value >= 0 && value <= 0xFFFF_FFFF {
        value | 0xFF
    } else {
        UNSET
    }
}

/// A stored background colour: the same rule as [`sanitize_rgba`] (the opacity
/// setting is the only source of background transparency).
pub const fn sanitize_ground_rgba(value: i64) -> i64 {
    sanitize_rgba(value)
}

/// A stored background opacity percent: 0-100 kept, anything else [`UNSET`].
pub const fn sanitize_opacity_pct(value: i64) -> i64 {
    if value >= 0 && value <= 100 {
        value
    } else {
        UNSET
    }
}

/// Whether the digits get an outline at this effective background opacity.
pub const fn digit_outline(opacity_pct: i64) -> bool {
    opacity_pct < OUTLINE_BELOW_OPACITY_PCT
}

/// The look a surface draws, after defaults and surface rules.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ResolvedLook {
    /// Timer face index (see [`TIMER_FONT_IDS`]).
    pub font: u8,
    /// Digit colour `0xRRGGBBAA` (a custom colour is always opaque).
    pub digit_rgba: u32,
    /// Background colour `0xRRGGBBAA`; the alpha byte is the effective
    /// opacity (`round(pct * 255 / 100)`, `FF` for PiP).
    pub ground_rgba: u32,
    /// Effective background opacity percent (100 for PiP).
    pub opacity_pct: u8,
    /// Digits need an outline (opacity below 45 %; never for PiP).
    pub outline: bool,
    /// WCAG contrast of the opaque digit and background colours, times 100,
    /// rounded half up (`450` = 4.5:1).
    pub contrast_x100: u16,
}

/// Stored appearance of one surface (each field may be [`UNSET`]).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StoredLook {
    pub font: u8,
    pub digit_rgba: i64,
    pub ground_rgba: i64,
    pub opacity_pct: i64,
}

/// The surface's built-in look, which an unset field falls back to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct HostLook {
    pub digit_rgba: u32,
    pub ground_rgba: u32,
    pub opacity_pct: u8,
}

/// Resolves a stored look against the surface's built-in one. Stored values
/// are sanitized here too, so a host may pass raw stored numbers.
pub fn resolve_look(surface: Surface, stored: StoredLook, host: HostLook) -> ResolvedLook {
    let digit = match sanitize_rgba(stored.digit_rgba) {
        UNSET => host.digit_rgba,
        v => to_u32(v),
    };
    let ground_rgb = match sanitize_ground_rgba(stored.ground_rgba) {
        UNSET => host.ground_rgba | 0xFF,
        v => to_u32(v),
    };
    let opacity = if surface.has_opacity() {
        match sanitize_opacity_pct(stored.opacity_pct) {
            UNSET => i64::from(host.opacity_pct.min(100)),
            v => v,
        }
    } else {
        100
    };
    let alpha = opacity
        .saturating_mul(255)
        .saturating_add(50)
        .div_euclid(100)
        .clamp(0, 255);
    let ground = (ground_rgb & 0xFFFF_FF00) | to_u32(alpha);
    ResolvedLook {
        font: if usize::from(stored.font) < TIMER_FONT_IDS.len() {
            stored.font
        } else {
            TIMER_FONT_DEFAULT
        },
        digit_rgba: digit,
        ground_rgba: ground,
        opacity_pct: u8::try_from(opacity).unwrap_or(100),
        outline: surface.has_opacity() && digit_outline(opacity),
        contrast_x100: contrast_x100(digit, ground),
    }
}

fn to_u32(v: i64) -> u32 {
    u32::try_from(v).unwrap_or(0)
}

/// WCAG 2.x contrast ratio of two colours' RGB (alpha ignored), times 100,
/// rounded half up: 100 (same colour) to 2100 (black on white).
pub fn contrast_x100(a_rgba: u32, b_rgba: u32) -> u16 {
    let la = luminance_e10(a_rgba);
    let lb = luminance_e10(b_rgba);
    let (hi, lo) = if la >= lb { (la, lb) } else { (lb, la) };
    // (hi + 0.05) / (lo + 0.05) * 100 on a 1e10 luminance scale.
    let num = hi.saturating_add(500_000_000).saturating_mul(100);
    let den = lo.saturating_add(500_000_000);
    let ratio = num
        .saturating_mul(2)
        .saturating_add(den)
        .checked_div(den.saturating_mul(2))
        .unwrap_or(100);
    u16::try_from(ratio).unwrap_or(u16::MAX)
}

/// Relative luminance on a 1e10 scale (`0.2126 R + 0.7152 G + 0.0722 B` of
/// the linearised channels, each on a 1e6 scale from [`SRGB_TO_LINEAR_E6`]).
fn luminance_e10(rgba: u32) -> i64 {
    let channel = |shift: u32| -> i64 {
        let byte = usize::try_from((rgba >> shift) & 0xFF).unwrap_or(0);
        SRGB_TO_LINEAR_E6.get(byte).copied().map_or(0, i64::from)
    };
    channel(24)
        .saturating_mul(2126)
        .saturating_add(channel(16).saturating_mul(7152))
        .saturating_add(channel(8).saturating_mul(722))
}

/// Where the offset readouts sit (setting `offset_layout`).
pub const OFFSET_LAYOUT_AUTO: i64 = 0;
pub const OFFSET_LAYOUT_BELOW: i64 = 1;
pub const OFFSET_LAYOUT_SIDES: i64 = 2;

/// Offset tags default to off. Only 1 enables tags. Both auto (0) and off (2)
/// from the three-way setting in pre-release builds map to off.
pub const OFFSET_TAGS_OFF: i64 = 0;
pub const OFFSET_TAGS_ON: i64 = 1;

/// A stored offset layout: auto / below / sides kept, anything else auto.
pub const fn sanitize_offset_layout(value: i64) -> i64 {
    if value >= OFFSET_LAYOUT_AUTO && value <= OFFSET_LAYOUT_SIDES {
        value
    } else {
        OFFSET_LAYOUT_AUTO
    }
}

/// A stored offset tag setting: on kept, anything else off.
pub const fn sanitize_offset_tags(value: i64) -> i64 {
    if value == OFFSET_TAGS_ON {
        OFFSET_TAGS_ON
    } else {
        OFFSET_TAGS_OFF
    }
}

/// Whether a surface showing `offset_count` readouts labels them (`+5s`):
/// only when the user turned tags on, on every surface. `_surface` stays in
/// the signature so the bindings keep their shape.
pub const fn offset_tags_visible(setting: i64, offset_count: i64, _surface: Surface) -> bool {
    sanitize_offset_tags(setting) == OFFSET_TAGS_ON && offset_count > 0
}

/// sRGB channel byte to linear light, times 1e6, rounded (IEC 61966-2-1:
/// `c / 12.92` up to 0.04045, else `((c + 0.055) / 1.055) ^ 2.4`). A table,
/// because `no_std` has no `powf` and every host must agree to the unit.
#[rustfmt::skip]
const SRGB_TO_LINEAR_E6: [u32; 256] = [
    0, 304, 607, 911, 1214, 1518, 1821, 2125, 2428, 2732, 3035, 3347,
    3677, 4025, 4391, 4777, 5182, 5605, 6049, 6512, 6995, 7499, 8023, 8568,
    9134, 9721, 10330, 10960, 11612, 12286, 12983, 13702, 14444, 15209, 15996, 16807,
    17642, 18500, 19382, 20289, 21219, 22174, 23153, 24158, 25187, 26241, 27321, 28426,
    29557, 30713, 31896, 33105, 34340, 35601, 36889, 38204, 39546, 40915, 42311, 43735,
    45186, 46665, 48172, 49707, 51269, 52861, 54480, 56128, 57805, 59511, 61246, 63010,
    64803, 66626, 68478, 70360, 72272, 74214, 76185, 78187, 80220, 82283, 84376, 86500,
    88656, 90842, 93059, 95307, 97587, 99899, 102242, 104616, 107023, 109462, 111932, 114435,
    116971, 119538, 122139, 124772, 127438, 130136, 132868, 135633, 138432, 141263, 144128, 147027,
    149960, 152926, 155926, 158961, 162029, 165132, 168269, 171441, 174647, 177888, 181164, 184475,
    187821, 191202, 194618, 198069, 201556, 205079, 208637, 212231, 215861, 219526, 223228, 226966,
    230740, 234551, 238398, 242281, 246201, 250158, 254152, 258183, 262251, 266356, 270498, 274677,
    278894, 283149, 287441, 291771, 296138, 300544, 304987, 309469, 313989, 318547, 323143, 327778,
    332452, 337164, 341914, 346704, 351533, 356400, 361307, 366253, 371238, 376262, 381326, 386429,
    391572, 396755, 401978, 407240, 412543, 417885, 423268, 428690, 434154, 439657, 445201, 450786,
    456411, 462077, 467784, 473531, 479320, 485150, 491021, 496933, 502886, 508881, 514918, 520996,
    527115, 533276, 539479, 545724, 552011, 558340, 564712, 571125, 577580, 584078, 590619, 597202,
    603827, 610496, 617207, 623960, 630757, 637597, 644480, 651406, 658375, 665387, 672443, 679542,
    686685, 693872, 701102, 708376, 715694, 723055, 730461, 737910, 745404, 752942, 760525, 768151,
    775822, 783538, 791298, 799103, 806952, 814847, 822786, 830770, 838799, 846873, 854993, 863157,
    871367, 879622, 887923, 896269, 904661, 913099, 921582, 930111, 938686, 947307, 955973, 964686,
    973445, 982251, 991102, 1000000,
];
