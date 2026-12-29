//! Generation-checked handle table for the objects the C ABI and the JNI layer
//! hand out (sync engine, round clock). Shared source: `bindings/c` uses it as
//! `mod handles`, `bindings/jni` includes this file by path.
//!
//! A handle is never a pointer. It encodes a slot index, the table's kind and
//! the slot's generation; the object itself sits in a `malloc` block whose
//! address only the table knows. So a zero, forged, foreign (other kind),
//! stale (freed) or reused-slot handle is refused by comparing integers, and
//! nothing behind it is read. Each slot carries a busy bit: a call holds it
//! for its whole duration ([`Held`]), a second call on the same object waits
//! for it (no aliased `&mut`), and a free waits for the call in progress
//! before it takes the block (no use after free). Calls are short and never
//! block, so the waits are spins of a few hundred nanoseconds.
//!
//! Layout of a handle (u64): bits 0-15 slot index + 1 (0 is never a handle),
//! bits 16-23 kind, bits 32-61 generation. Slot state (u32): bit 0 live,
//! bit 1 busy, bits 2-31 generation. Only 32-bit and pointer-width atomics,
//! so no 32-bit Android ABI pulls a libatomic call.
//!
//! A generation never wraps: the free that would take a slot past its last
//! generation retires the slot instead (it stays busy and not live, so no
//! lookup, free or insert ever matches it again). A wrapped generation would
//! make a handle from 2^30 frees ago valid again, and an old free could then
//! destroy the current object. A retired slot costs one of the 128; with
//! 2^30 objects per slot the table outlives any process.

use core::ffi::c_void;
use core::marker::PhantomData;
use core::sync::atomic::{AtomicPtr, AtomicU32, Ordering};

extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(ptr: *mut c_void);
}

const LIVE: u32 = 1;
const BUSY: u32 = 2;
const GEN_SHIFT: u32 = 2;
/// Generation bits of the shipped tables (all of bits 2-31).
pub const GEN_BITS: u32 = 30;

/// Slots per table. Each native app normally keeps just one sync engine live.
pub const SLOTS: usize = 128;

struct Slot {
    state: AtomicU32,
    ptr: AtomicPtr<c_void>,
}

#[allow(clippy::declare_interior_mutable_const)]
const EMPTY: Slot = Slot {
    state: AtomicU32::new(0),
    ptr: AtomicPtr::new(core::ptr::null_mut()),
};

/// One table per object type `T`. A const `KIND` (1-255) distinguishes
/// handles while keeping the table zero-initialized in `.bss`, saving space
/// in the Android `.so`. `BITS` (1-30) sets the generation width and hence
/// how many times a slot can be reused before retirement.
pub struct Table<T, const KIND: u8, const BITS: u32 = GEN_BITS> {
    slots: [Slot; SLOTS],
    _t: PhantomData<fn() -> T>,
}

// SAFETY: the table only stores atomics; the objects behind it are reached
// through `Held`, which the busy bit makes exclusive.
unsafe impl<T, const KIND: u8, const BITS: u32> Sync for Table<T, KIND, BITS> {}

const fn encode(kind: u8, index: usize, generation: u32) -> u64 {
    ((generation as u64) << 32) | ((kind as u64) << 16) | (index as u64).wrapping_add(1)
}

/// Exclusive access to a live object for the duration of one call.
pub struct Held<'a, T> {
    state: &'a AtomicU32,
    ptr: *mut T,
}

impl<T> core::ops::Deref for Held<'_, T> {
    type Target = T;
    fn deref(&self) -> &T {
        // SAFETY: `ptr` is the live, initialised block of this slot, and the
        // busy bit held by `self` excludes every other access and the free.
        unsafe { &*self.ptr }
    }
}

impl<T> core::ops::DerefMut for Held<'_, T> {
    fn deref_mut(&mut self) -> &mut T {
        // SAFETY: as `deref`; `&mut self` makes this the only reference.
        unsafe { &mut *self.ptr }
    }
}

impl<T> Drop for Held<'_, T> {
    fn drop(&mut self) {
        self.state.fetch_and(!BUSY, Ordering::Release);
    }
}

impl<T, const KIND: u8, const BITS: u32> Table<T, KIND, BITS> {
    /// The last generation a slot of this table reaches.
    const LAST_GEN: u32 = {
        let bits = if BITS == 0 {
            1
        } else if BITS > GEN_BITS {
            GEN_BITS
        } else {
            BITS
        };
        u32::MAX.wrapping_shr(32_u32.wrapping_sub(bits))
    };

    #[allow(clippy::new_without_default)] // statics only; `Default` is not const
    pub const fn new() -> Self {
        Table {
            slots: [EMPTY; SLOTS],
            _t: PhantomData,
        }
    }

    /// Moves `value` into a fresh `malloc` block and returns its handle; 0
    /// when out of memory or out of slots (nothing is allocated then).
    pub fn insert(&self, value: T) -> u64 {
        for (index, slot) in self.slots.iter().enumerate() {
            let s = slot.state.load(Ordering::Acquire);
            if s & (LIVE | BUSY) != 0 {
                continue;
            }
            // Reserve the free slot: busy and not live, so no lookup matches it.
            if slot
                .state
                .compare_exchange(s, s | BUSY, Ordering::AcqRel, Ordering::Acquire)
                .is_err()
            {
                continue;
            }
            let generation = s >> GEN_SHIFT;
            // SAFETY: plain libc allocation; checked for null and alignment.
            let ptr = unsafe { malloc(core::mem::size_of::<T>().max(1)) }.cast::<T>();
            if ptr.is_null() || !ptr.is_aligned() {
                if !ptr.is_null() {
                    // SAFETY: from malloc above, never handed out.
                    unsafe { free(ptr.cast()) };
                }
                slot.state.store(s, Ordering::Release);
                return 0;
            }
            // SAFETY: fresh, aligned block large enough for `T`.
            unsafe { ptr.write(value) };
            slot.ptr.store(ptr.cast(), Ordering::Relaxed);
            slot.state
                .store((generation << GEN_SHIFT) | LIVE, Ordering::Release);
            return encode(KIND, index, generation);
        }
        0
    }

    /// The slot and generation `handle` names in this table, if it could be
    /// one of its handles at all.
    fn decode(&self, handle: u64) -> Option<(&Slot, u32)> {
        let index = usize::try_from(handle & 0xFFFF).ok()?.checked_sub(1)?;
        let kind = u8::try_from((handle >> 16) & 0xFF).ok()?;
        let generation = u32::try_from(handle >> 32).ok()?;
        if kind != KIND || generation > Self::LAST_GEN || handle & 0xFF00_0000 != 0 {
            return None;
        }
        Some((self.slots.get(index)?, generation))
    }

    /// Exclusive access to the object behind `handle`, waiting for a call in
    /// progress on it; `None` for anything but a live handle of this table.
    pub fn get(&self, handle: u64) -> Option<Held<'_, T>> {
        let (slot, generation) = self.decode(handle)?;
        let idle = (generation << GEN_SHIFT) | LIVE;
        loop {
            match slot.state.compare_exchange_weak(
                idle,
                idle | BUSY,
                Ordering::Acquire,
                Ordering::Relaxed,
            ) {
                Ok(_) => {
                    let ptr = slot.ptr.load(Ordering::Relaxed).cast::<T>();
                    return Some(Held {
                        state: &slot.state,
                        ptr,
                    });
                }
                Err(s) if s == idle | BUSY || s == idle => core::hint::spin_loop(),
                Err(_) => return None,
            }
        }
    }

    /// Frees the object behind `handle` once the call in progress on it (if
    /// any) returns; later uses of the handle are refused. A stale, repeated
    /// or foreign handle does nothing.
    pub fn remove(&self, handle: u64) {
        let Some((slot, generation)) = self.decode(handle) else {
            return;
        };
        let idle = (generation << GEN_SHIFT) | LIVE;
        loop {
            match slot.state.compare_exchange_weak(
                idle,
                (generation << GEN_SHIFT) | BUSY,
                Ordering::Acquire,
                Ordering::Relaxed,
            ) {
                Ok(_) => break,
                Err(s) if s == idle | BUSY || s == idle => core::hint::spin_loop(),
                Err(_) => return,
            }
        }
        // Dying (busy, not live): no lookup matches and no insert reuses it.
        let ptr = slot.ptr.swap(core::ptr::null_mut(), Ordering::Relaxed);
        if !ptr.is_null() {
            // SAFETY: the block this slot owned, initialised by `insert`; the
            // core types are plain data (no destructor to run).
            unsafe { free(ptr) };
        }
        if generation >= Self::LAST_GEN {
            // Retired: left dying (busy, not live) for good, never wrapped.
            return;
        }
        let next = generation.wrapping_add(1);
        slot.state.store(next << GEN_SHIFT, Ordering::Release);
    }
}
