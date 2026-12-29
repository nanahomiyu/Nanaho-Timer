//! Battle-time text: the canonical grammar of `docs/core-contracts.md` section 2.

use crate::text::TimerText;

/// A daily local wall-clock battle time (24-hour components).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct BattleTime {
    /// 0-23.
    pub hour: u8,
    /// 0-59.
    pub minute: u8,
}

/// Why a battle time was rejected.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BattleTimeError {
    /// Empty or whitespace-only text.
    Empty,
    /// Text outside the grammar.
    Invalid,
    /// Picker hour outside 1-12.
    Hour,
    /// Picker minute outside 0-59.
    Minute,
    /// Picker meridiem other than AM / PM.
    Meridiem,
}

impl BattleTimeError {
    /// Keep the English error text stable for callers.
    pub const fn message(self) -> &'static str {
        match self {
            Self::Empty => "battle start time is required",
            Self::Invalid => "battle start time must look like 08:00 PM or 20:00",
            Self::Hour => "hour must be between 1 and 12",
            Self::Minute => "minute must be between 00 and 59",
            Self::Meridiem => "meridiem must be AM or PM",
        }
    }
}

impl BattleTime {
    /// Canonical `hh:mm AM` / `hh:mm PM` text.
    pub fn to_text(self) -> TimerText {
        let hour12 = match self.hour % 12 {
            0 => 12,
            h => h,
        };
        let mut text = TimerText::new();
        text.push2(hour12);
        text.push(b':');
        text.push2(self.minute.min(59));
        text.push(b' ');
        text.push(if self.hour < 12 { b'A' } else { b'P' });
        text.push(b'M');
        text
    }
}

const fn is_ws(byte: u8) -> bool {
    matches!(byte, b' ' | b'\t' | b'\n' | b'\x0b' | b'\x0c' | b'\r')
}

fn trim(bytes: &[u8]) -> &[u8] {
    let start = bytes.iter().position(|b| !is_ws(*b)).unwrap_or(bytes.len());
    let end = bytes
        .iter()
        .rposition(|b| !is_ws(*b))
        .map_or(start, |i| i.saturating_add(1));
    bytes.get(start..end).unwrap_or(&[])
}

/// 1-2 ASCII digits.
fn small_number(field: &[u8]) -> Option<u8> {
    if field.is_empty() || field.len() > 2 {
        return None;
    }
    field.iter().try_fold(0u8, |acc, b| {
        b.is_ascii_digit()
            .then(|| acc.saturating_mul(10).saturating_add(b.wrapping_sub(b'0')))
    })
}

/// Parses battle-time text (section 2 grammar). Seconds are accepted and dropped.
pub fn parse_battle_time(text: &str) -> Result<BattleTime, BattleTimeError> {
    let t = trim(text.as_bytes());
    if t.is_empty() {
        return Err(BattleTimeError::Empty);
    }
    let (clock, meridiem_pm) = split_meridiem(t)?;
    let mut fields = clock.split(|b| *b == b':');
    let hour = fields
        .next()
        .and_then(small_number)
        .ok_or(BattleTimeError::Invalid)?;
    let minute = fields
        .next()
        .and_then(small_number)
        .ok_or(BattleTimeError::Invalid)?;
    if let Some(second) = fields.next() {
        if small_number(second).is_none_or(|s| s > 59) {
            return Err(BattleTimeError::Invalid);
        }
    }
    if fields.next().is_some() || minute > 59 {
        return Err(BattleTimeError::Invalid);
    }
    let hour = match meridiem_pm {
        Some(pm) => {
            if !(1..=12).contains(&hour) {
                return Err(BattleTimeError::Invalid);
            }
            (hour % 12).saturating_add(if pm { 12 } else { 0 })
        }
        None if hour <= 23 => hour,
        None => return Err(BattleTimeError::Invalid),
    };
    Ok(BattleTime { hour, minute })
}

/// Splits a trailing `AM` / `PM` (case-insensitive, at least one whitespace
/// before it) off the trimmed text.
fn split_meridiem(t: &[u8]) -> Result<(&[u8], Option<bool>), BattleTimeError> {
    let split = t
        .len()
        .checked_sub(2)
        .and_then(|at| Some((t.get(..at)?, t.get(at..)?)));
    let Some((head, tail)) = split else {
        return Ok((t, None));
    };
    let pm = if tail.eq_ignore_ascii_case(b"AM") {
        false
    } else if tail.eq_ignore_ascii_case(b"PM") {
        true
    } else {
        return Ok((t, None));
    };
    let clock = trim(head);
    if clock.len() == head.len() {
        // `8:00PM`: a meridiem glued to the clock.
        return Err(BattleTimeError::Invalid);
    }
    Ok((clock, Some(pm)))
}

/// One picker field: trimmed ASCII digits.
fn picker_number(field: &str) -> Option<u32> {
    let digits = trim(field.as_bytes());
    if digits.is_empty() || digits.len() > 9 {
        return None;
    }
    digits.iter().try_fold(0u32, |acc, b| {
        b.is_ascii_digit().then(|| {
            acc.saturating_mul(10)
                .saturating_add(u32::from(b.wrapping_sub(b'0')))
        })
    })
}

/// Builds a battle time from the three picker values (`"08"`, `"00"`, `"PM"`).
pub fn compose_battle_time(
    hour_12: &str,
    minute: &str,
    meridiem: &str,
) -> Result<BattleTime, BattleTimeError> {
    let hour = picker_number(hour_12)
        .and_then(|h| u8::try_from(h).ok())
        .filter(|h| (1..=12).contains(h))
        .ok_or(BattleTimeError::Hour)?;
    let minute = picker_number(minute)
        .and_then(|m| u8::try_from(m).ok())
        .filter(|m| *m <= 59)
        .ok_or(BattleTimeError::Minute)?;
    let suffix = trim(meridiem.as_bytes());
    let pm = if suffix.eq_ignore_ascii_case(b"AM") {
        false
    } else if suffix.eq_ignore_ascii_case(b"PM") {
        true
    } else {
        return Err(BattleTimeError::Meridiem);
    };
    Ok(BattleTime {
        hour: (hour % 12).saturating_add(if pm { 12 } else { 0 }),
        minute,
    })
}

/// The next full hour after the local wall-clock hour `local_hour` (0-23).
pub const fn default_battle_time(local_hour: u8) -> BattleTime {
    BattleTime {
        hour: (local_hour % 24).wrapping_add(1) % 24,
        minute: 0,
    }
}
