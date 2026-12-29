//! Fixed-capacity ASCII text, so formatting never touches the heap.

/// Up to 24 ASCII bytes (enough for any `i64` readout: the widest, at
/// `i64::MAX` ms, is 15 minute digits plus `:SS:CC`, 21 bytes). `Copy`, so a
/// [`crate::Frame`] can be returned by value.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct TimerText {
    bytes: [u8; 24],
    len: u8,
}

impl TimerText {
    pub(crate) const fn new() -> Self {
        Self {
            bytes: [0; 24],
            len: 0,
        }
    }

    /// Appends one byte; silently drops it if the buffer is full (cannot happen
    /// for the formats this crate writes, but must not panic either way).
    pub(crate) fn push(&mut self, byte: u8) {
        if let Some(slot) = self.bytes.get_mut(usize::from(self.len)) {
            *slot = byte;
            self.len = self.len.saturating_add(1);
        }
    }

    /// Two zero-padded decimal digits of `value` (expected 0..=99).
    pub(crate) fn push2(&mut self, value: u8) {
        self.push(digit(value / 10));
        self.push(digit(value % 10));
    }

    /// Decimal digits of `value`, at least two (zero-padded).
    pub(crate) fn push_min2(&mut self, value: u64) {
        let mut tmp = [0u8; 20];
        let mut n = value;
        let mut count = 0usize;
        for slot in tmp.iter_mut() {
            *slot = digit((n % 10) as u8);
            n /= 10;
            count = count.saturating_add(1);
            if n == 0 {
                break;
            }
        }
        if count < 2 {
            self.push(b'0');
        }
        for byte in tmp.iter().take(count).rev() {
            self.push(*byte);
        }
    }

    /// The written bytes.
    pub fn as_bytes(&self) -> &[u8] {
        self.bytes.get(..usize::from(self.len)).unwrap_or(&[])
    }

    /// The written text (always ASCII).
    pub fn as_str(&self) -> &str {
        core::str::from_utf8(self.as_bytes()).unwrap_or("")
    }

    /// Number of bytes written.
    pub fn len(&self) -> usize {
        usize::from(self.len)
    }

    /// True when nothing was written.
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
}

impl core::fmt::Debug for TimerText {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(self.as_str())
    }
}

const fn digit(value: u8) -> u8 {
    // value is 0..=9 at every call site; `% 10` keeps it a digit regardless.
    b'0'.wrapping_add(value % 10)
}
