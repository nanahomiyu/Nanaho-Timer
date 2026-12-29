//! The practice PRNG (`docs/core-contracts.md` section 14.2): xoshiro128** over
//! 32-bit words, seeded per stream with SplitMix32-style draws, and an exactly
//! uniform bounded draw. Multiplication wraps at 32 bits so every host gets
//! the same sequence for a given seed and stream.

/// Golden-ratio increment of the seeding sequence.
const GOLD: u32 = 0x9E37_79B9;

/// Stream: card draws.
pub const STREAM_CARDS: u32 = 1;
/// Stream: the practice clock's start value and the call schedule.
pub const STREAM_CALLS: u32 = 2;
/// Stream: the distraction plan.
pub const STREAM_DISTRACTION: u32 = 3;

/// xoshiro128** state. Plain data (copyable), no allocation.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Xoshiro128 {
    s: [u32; 4],
}

impl Xoshiro128 {
    /// Seeds stream `stream` of `seed`: `a = seed ^ (stream * GOLD)`, then four
    /// SplitMix32-style words fill the state (an all-zero state takes `s0 = 1`).
    pub fn new(seed: u32, stream: u32) -> Self {
        let mut a = seed ^ stream.wrapping_mul(GOLD);
        let mut word = || {
            a = a.wrapping_add(GOLD);
            let mut z = a;
            z = (z ^ (z >> 16)).wrapping_mul(0x85EB_CA6B);
            z = (z ^ (z >> 13)).wrapping_mul(0xC2B2_AE35);
            z ^ (z >> 16)
        };
        // Array elements evaluate left to right: s0, s1, s2, s3.
        let s = [word(), word(), word(), word()];
        if s == [0; 4] {
            return Self { s: [1, 0, 0, 0] };
        }
        Self { s }
    }

    /// Next 32-bit output: `rotl(s1 * 5, 7) * 9`.
    pub fn next_u32(&mut self) -> u32 {
        let [mut s0, mut s1, mut s2, mut s3] = self.s;
        let r = s1.wrapping_mul(5).rotate_left(7).wrapping_mul(9);
        let t = s1 << 9;
        s2 ^= s0;
        s3 ^= s1;
        s1 ^= s2;
        s0 ^= s3;
        s2 ^= t;
        s3 = s3.rotate_left(11);
        self.s = [s0, s1, s2, s3];
        r
    }

    /// Exactly uniform draw in `0..n` (rejection below `(2^32 - n) mod n`, no
    /// floats). `n = 0` gives 0 without consuming a word.
    pub fn below(&mut self, n: u32) -> u32 {
        let Some(threshold) = 0u32.wrapping_sub(n).checked_rem(n) else {
            return 0;
        };
        loop {
            let r = self.next_u32();
            if r >= threshold {
                return r.checked_rem(n).unwrap_or(0);
            }
        }
    }
}

// Allow arbitrary starting states only for verification.
#[cfg(kani)]
impl Xoshiro128 {
    pub(crate) const fn from_state_for_proof(s: [u32; 4]) -> Self {
        Self { s }
    }
    pub(crate) const fn zero_for_proof() -> Self {
        Self { s: [0; 4] }
    }
}
