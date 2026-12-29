//! A fault of WebKitGTK's CPU painting, repaired from outside.
//!
//! The app keeps a page's picture in a cairo surface and paints every update
//! of the page into it. An update has to replace what was there; WebKitGTK
//! 2.46 to 2.52 blends it over instead (`ShareableBitmap::paint` drops the
//! operator `BackingStore::incorporateUpdate` asks for). On an opaque page
//! that is the same. On a see-through one the old digits stay under the new
//! ones and a half clear ground gets darker with each frame.
//!
//! WebKit asks cairo for the surface's pixels before an update and reports
//! each painted rectangle after it. This module answers both calls in front
//! of cairo: WebKit gets an empty [`Sheet`] to paint on, where blending and
//! replacing are the same, and the painted rectangle is moved to the surface.
//! With a repaired WebKit the result is the same picture.

/// A rectangle in pixels of the surface.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Area {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

/// Pixels of four bytes, empty except while an update is painted.
#[derive(Debug, Default)]
pub struct Sheet {
    pixels: Vec<u8>,
    stride: usize,
    height: usize,
}

impl Sheet {
    /// The empty sheet for a surface of this shape.
    pub fn lay(&mut self, stride: usize, height: usize) -> &mut [u8] {
        if (self.stride, self.height) != (stride, height) {
            self.pixels = vec![0; stride * height];
            (self.stride, self.height) = (stride, height);
        }
        &mut self.pixels
    }

    /// Moves the painted `area` to `surface`, which has the sheet's shape, and
    /// leaves the sheet empty there. Parts outside do not count.
    pub fn settle(&mut self, surface: &mut [u8], area: Area) {
        let across = |v: i64| usize::try_from(v).unwrap_or(0) * 4;
        let (left, right) = (
            across(i64::from(area.x)).min(self.stride),
            across(i64::from(area.x) + i64::from(area.w)).min(self.stride),
        );
        let down = |v: i64| usize::try_from(v).unwrap_or(0).min(self.height);
        let rows = down(area.y.into())..down(i64::from(area.y) + i64::from(area.h));
        if left >= right {
            return;
        }
        for row in rows {
            let span = row * self.stride + left..row * self.stride + right;
            if let (Some(to), Some(from)) =
                (surface.get_mut(span.clone()), self.pixels.get_mut(span))
            {
                to.copy_from_slice(from);
                from.fill(0);
            }
        }
    }
}

#[cfg(target_os = "linux")]
pub(super) mod native {
    use std::{
        cell::RefCell,
        ffi::{c_int, CStr},
        slice,
        sync::OnceLock,
    };

    use gtk::{
        cairo::ffi::{self, cairo_surface_t},
        glib,
        prelude::*,
    };

    use super::{Area, Sheet};

    #[derive(Default)]
    struct Mended {
        page: Option<glib::WeakRef<gtk::Widget>>,
        sheet: Sheet,
        /// The surface whose update is on the sheet, and whether WebKit has
        /// reported a painted part of it.
        open: Option<(*mut cairo_surface_t, bool)>,
        /// WebKit no longer reports what it painted: leave it alone.
        given_up: bool,
    }

    thread_local! {
        /// The toolkit's thread is the only one with a page here.
        static MENDED: RefCell<Mended> = RefCell::default();
    }

    /// Repairs this page from now on, instead of the one before.
    pub fn mend(page: &gtk::Widget) {
        MENDED.with(|slot| {
            *slot.borrow_mut() = Mended {
                page: Some(page.downgrade()),
                ..Mended::default()
            };
        });
    }

    /// The function of this name behind ours.
    fn next(name: &CStr) -> *mut libc::c_void {
        // SAFETY: a NUL-terminated name; cairo is linked in.
        let found = unsafe { libc::dlsym(libc::RTLD_NEXT, name.as_ptr()) };
        assert!(!found.is_null(), "no {name:?} in cairo");
        found
    }

    type GetData = unsafe extern "C" fn(*mut cairo_surface_t) -> *mut u8;
    type MarkDirty = unsafe extern "C" fn(*mut cairo_surface_t, c_int, c_int, c_int, c_int);

    fn cairo_get_data() -> GetData {
        static NEXT: OnceLock<GetData> = OnceLock::new();
        // SAFETY: the signature in cairo.h.
        *NEXT.get_or_init(|| unsafe {
            std::mem::transmute::<*mut libc::c_void, GetData>(next(c"cairo_image_surface_get_data"))
        })
    }

    fn cairo_mark_dirty() -> MarkDirty {
        static NEXT: OnceLock<MarkDirty> = OnceLock::new();
        // SAFETY: the signature in cairo.h.
        *NEXT.get_or_init(|| unsafe {
            std::mem::transmute::<*mut libc::c_void, MarkDirty>(next(
                c"cairo_surface_mark_dirty_rectangle",
            ))
        })
    }

    /// `(stride, height)` of an image surface as large as the page.
    ///
    /// # Safety
    /// `surface` is a live cairo surface.
    unsafe fn page_shape(
        page: &glib::WeakRef<gtk::Widget>,
        surface: *mut cairo_surface_t,
    ) -> Option<(usize, usize)> {
        // SAFETY: the caller's; all of these only read.
        let (kind, format, width, height, stride) = unsafe {
            (
                ffi::cairo_surface_get_type(surface),
                ffi::cairo_image_surface_get_format(surface),
                ffi::cairo_image_surface_get_width(surface),
                ffi::cairo_image_surface_get_height(surface),
                ffi::cairo_image_surface_get_stride(surface),
            )
        };
        if kind != ffi::SURFACE_TYPE_IMAGE || format != ffi::FORMAT_A_RGB32 {
            return None;
        }
        let page = page.upgrade()?;
        let scale = page.scale_factor();
        let same = (width, height)
            == (
                page.allocated_width() * scale,
                page.allocated_height() * scale,
            );
        same.then_some((usize::try_from(stride).ok()?, usize::try_from(height).ok()?))
    }

    /// In front of cairo's own: see the module.
    ///
    /// # Safety
    /// As in cairo.h.
    #[no_mangle]
    pub unsafe extern "C" fn cairo_image_surface_get_data(
        surface: *mut cairo_surface_t,
    ) -> *mut u8 {
        let sheet = MENDED.try_with(|slot| {
            let mut mended = slot.try_borrow_mut().ok()?;
            if mended.given_up {
                return None;
            }
            // SAFETY: the caller's.
            let (stride, height) = unsafe { page_shape(mended.page.as_ref()?, surface)? };
            if matches!(mended.open.take(), Some((_, false))) {
                mended.given_up = true;
                eprintln!("overlay: this WebKit paints in another way");
                return None;
            }
            mended.open = Some((surface, false));
            Some(mended.sheet.lay(stride, height).as_mut_ptr())
        });
        match sheet {
            Ok(Some(pixels)) => pixels,
            // SAFETY: the caller's.
            _ => unsafe { cairo_get_data()(surface) },
        }
    }

    /// In front of cairo's own: see the module.
    ///
    /// # Safety
    /// As in cairo.h.
    #[no_mangle]
    pub unsafe extern "C" fn cairo_surface_mark_dirty_rectangle(
        surface: *mut cairo_surface_t,
        x: c_int,
        y: c_int,
        w: c_int,
        h: c_int,
    ) {
        let _ = MENDED.try_with(|slot| {
            let mut mended = slot.try_borrow_mut().ok()?;
            // More rectangles of the same update may follow.
            let mended = &mut *mended;
            let (open, reported) = mended.open.as_mut()?;
            // SAFETY: the caller's.
            let shape = unsafe { page_shape(mended.page.as_ref()?, surface)? };
            if *open != surface || shape != (mended.sheet.stride, mended.sheet.height) {
                return None;
            }
            *reported = true;
            // SAFETY: a live image surface, whose pixels nobody else holds
            // here: WebKit has the sheet's.
            let pixels = unsafe {
                let data = cairo_get_data()(surface);
                if data.is_null() {
                    return None;
                }
                slice::from_raw_parts_mut(data, mended.sheet.stride * mended.sheet.height)
            };
            mended.sheet.settle(pixels, Area { x, y, w, h });
            Some(())
        });
        // SAFETY: the caller's.
        unsafe { cairo_mark_dirty()(surface, x, y, w, h) }
    }
}
