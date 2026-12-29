//! Where the overlay goes: monitors, work areas, scales and stored places.
//!
//! No toolkit here: the platform reports monitors in its own coordinates and
//! gets back the box to set. A stored place is the box's **top centre**, in
//! logical px from the work area's top left, kept per monitor, so a resize, a
//! scale change or another monitor's layout never moves it.

use std::{collections::BTreeMap, time::Duration};

use crate::dto::{FitAck, OverlayFit, OverlayFrame, OverlayRegion};

/// Gap between the work area's top and an overlay nobody has moved.
pub const DEFAULT_TOP: f64 = 10.0;
/// Bleed added around the reported timer box when constructing the native
/// window/input region (in physical px), keeping clicks tight to the box while
/// avoiding 1 px edge antialiasing clipping at any DPI.
pub const REGION_BLEED_PHYSICAL: i32 = 1;
/// A window manager reports a drag as a stream of moves; it is stored once
/// they stop for this long.
pub const SETTLE: Duration = Duration::from_millis(400);

/// Native window/input clip rectangle in backend units relative to the
/// overlay window's top-left.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Region {
    /// The timer itself, without the clip's ink bleed. Drag and save this same rectangle.
    pub timer: Rect,
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

const COORDINATE_LIMIT: f64 = 100_000.0;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

impl Rect {
    pub const fn new(x: i32, y: i32, w: i32, h: i32) -> Self {
        Rect { x, y, w, h }
    }

    fn sane(&self) -> bool {
        let limit = COORDINATE_LIMIT as i32;
        let near = |v: i32| (-limit..=limit).contains(&v);
        near(self.x)
            && near(self.y)
            && (1..=limit).contains(&self.w)
            && (1..=limit).contains(&self.h)
    }

    /// Squared distance from a point to the nearest pixel inside.
    fn distance(&self, x: i32, y: i32) -> i64 {
        let gap = |p: i32, start: i32, len: i32| {
            let (p, start, len) = (i64::from(p), i64::from(start), i64::from(len));
            (start - p).max(p - (start + len - 1)).max(0)
        };
        let (dx, dy) = (gap(x, self.x, self.w), gap(y, self.y, self.h));
        dx * dx + dy * dy
    }

    /// Pixels two areas share.
    pub fn overlap(&self, other: &Rect) -> i64 {
        let shared = |a: i32, a_len: i32, b: i32, b_len: i32| {
            let (a, a_len) = (i64::from(a), i64::from(a_len));
            let (b, b_len) = (i64::from(b), i64::from(b_len));
            ((a + a_len).min(b + b_len) - a.max(b)).max(0)
        };
        shared(self.x, self.w, other.x, other.w) * shared(self.y, self.h, other.y, other.h)
    }

    fn centre(&self) -> (i32, i32) {
        (self.x + self.w / 2, self.y + self.h / 2)
    }

    /// The nearest origin that keeps a `w` x `h` box inside; one that is too
    /// big keeps its top left on the area.
    pub fn clamp(&self, left: i32, top: i32, w: i32, h: i32) -> (i32, i32) {
        (
            left.clamp(self.x, self.x + (self.w - w).max(0)),
            top.clamp(self.y, self.y + (self.h - h).max(0)),
        )
    }
}

/// How this session places the overlay. Each has its own coordinates, so a
/// place from one is never read in another.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Backend {
    /// Physical px of the virtual desktop.
    Win32,
    /// GDK units of the X11 desktop.
    X11,
    /// Margins from the output's own top left, in logical px.
    LayerShell,
    /// The compositor places the window and never says where.
    Wayland,
}

impl Backend {
    pub const fn name(self) -> &'static str {
        match self {
            Backend::Win32 => "win32",
            Backend::X11 => "x11",
            Backend::LayerShell => "layer-shell",
            Backend::Wayland => "wayland",
        }
    }

    /// Whether the app can place the window and learn where it is.
    pub const fn places(self) -> bool {
        !matches!(self, Backend::Wayland)
    }

    /// Backend units in one logical px. GDK already works in logical units.
    fn units(self, scale: f64) -> f64 {
        match self {
            Backend::Win32 => scale,
            _ => 1.0,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Monitor {
    /// [`assign_keys`]: the same display has the same key next time.
    pub key: String,
    /// On the desktop: tells which monitor is nearest.
    pub area: Rect,
    /// The room for windows, in the coordinates the backend places in.
    pub work: Rect,
    pub scale: f64,
    pub primary: bool,
}

/// One key per display: the backend, the system's own name for it, and a
/// number for displays that share a name, in reading order of the desktop.
pub fn assign_keys(backend: Backend, displays: &[(String, Rect)]) -> Vec<String> {
    let mut order: Vec<usize> = (0..displays.len()).collect();
    order.sort_by_key(|&i| (displays[i].1.y, displays[i].1.x, i));
    let mut seen: BTreeMap<&str, usize> = BTreeMap::new();
    let mut keys = vec![String::new(); displays.len()];
    for i in order {
        let name = match displays[i].0.trim() {
            "" => "display",
            name => name,
        };
        let count = seen.entry(name).or_insert(0);
        *count += 1;
        keys[i] = match *count {
            1 => format!("{}:{name}", backend.name()),
            n => format!("{}:{name}#{n}", backend.name()),
        };
    }
    keys
}

/// The place on one monitor, and what that monitor was then.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Spot {
    pub x: f64,
    pub y: f64,
    pub work_area: Option<Rect>,
    pub scale: Option<f64>,
}

fn sane_scale(scale: f64) -> bool {
    scale.is_finite() && (0.1..=16.0).contains(&scale)
}

/// Legacy Linux positions identify the box by its top-left corner.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LegacyPosition {
    pub mode: String,
    pub x: i32,
    pub y: i32,
}

/// Everything stored about the overlay's place.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PlacementRecord {
    /// The monitor the overlay was last put on, connected or not.
    pub monitor: Option<String>,
    pub positions: BTreeMap<String, Spot>,
    pub locked: bool,
    /// Kept until this session's geometry can convert it.
    pub legacy: Option<LegacyPosition>,
}

/// One change to store. The settings store owns the file and its fields.
#[derive(Clone, Debug, PartialEq)]
pub enum PlacementEdit {
    Move { monitor: String, spot: Spot },
    Reset { monitor: String },
    Lock(bool),
}

/// The box to set, in the backend's coordinates.
#[derive(Clone, Debug, PartialEq)]
pub struct Placed {
    pub monitor: String,
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    /// False while the user holds the box: only its size may change.
    pub position: bool,
}

/// What the native size and place were computed from. The page can report the
/// same CSS size after a move to another display or a new font.
#[derive(Clone, Debug, PartialEq)]
struct FitKey {
    monitor: String,
    work: Rect,
    scale: f64,
    look: String,
    fit: OverlayFit,
}

#[derive(Clone, Copy, Debug, Default)]
struct Drag {
    /// The pointer is still down, as far as the platform says.
    held: bool,
    /// The last reported place, not stored yet.
    at: Option<(i32, i32)>,
    due: Option<Duration>,
}

#[derive(Clone, Debug, PartialEq)]
struct Applied {
    key: FitKey,
    placed: Placed,
    frame: Option<OverlayFrame>,
}

impl Applied {
    fn timer_rect(&self, region: OverlayRegion, units: f64) -> Rect {
        Rect::new(
            (region.x * units).round() as i32,
            (region.y * units).round() as i32,
            ((region.width * units).round() as i32).clamp(1, self.placed.width),
            ((region.height * units).round() as i32).clamp(1, self.placed.height),
        )
    }
}

/// The overlay's place through fits, drags and display changes.
#[derive(Debug)]
pub struct Placer {
    backend: Backend,
    record: PlacementRecord,
    monitors: Vec<Monitor>,
    fit: OverlayFit,
    box_rect: Option<OverlayRegion>,
    look: String,
    applied: Option<Applied>,
    drag: Option<Drag>,
    edits: Vec<PlacementEdit>,
}

/// Ceil, but not for the last bit of a product like `100 * 1.1`.
fn ceil(value: f64) -> i32 {
    (value - 1e-6).ceil() as i32
}

impl Placer {
    pub fn new(backend: Backend, record: PlacementRecord) -> Self {
        Placer {
            backend,
            record,
            monitors: Vec::new(),
            fit: OverlayFit::MIN,
            box_rect: None,
            look: String::new(),
            applied: None,
            drag: None,
            edits: Vec::new(),
        }
    }

    pub fn record(&self) -> &PlacementRecord {
        &self.record
    }

    /// Take over what the settings file holds, once it could be read after
    /// all. A drag that has not settled stays and is stored on top.
    pub fn set_record(&mut self, record: PlacementRecord) {
        self.record = record;
    }

    pub fn backend(&self) -> Backend {
        self.backend
    }

    /// gtk-layer-shell can turn out unusable only when the window is built.
    pub fn set_backend(&mut self, backend: Backend) {
        if self.backend != backend {
            self.backend = backend;
            self.monitors.clear();
            self.applied = None;
            self.drag = None;
        }
    }

    pub fn set_locked(&mut self, locked: bool) {
        if self.record.locked != locked {
            self.record.locked = locked;
            self.edits.push(PlacementEdit::Lock(locked));
        }
    }

    /// An empty list (a dock or KVM switch reports one for a moment) keeps
    /// the last known displays.
    pub fn set_monitors(&mut self, monitors: Vec<Monitor>) {
        let usable: Vec<Monitor> = monitors
            .into_iter()
            .filter(|m| m.work.sane() && m.area.sane() && sane_scale(m.scale))
            .collect();
        if !usable.is_empty() {
            self.monitors = usable;
        }
    }

    pub fn set_fit(&mut self, fit: OverlayFit) {
        self.fit = fit;
    }

    /// Any text that changes with the font or the size setting.
    pub fn set_look(&mut self, look: String) {
        self.look = look;
    }

    /// The window is new: whatever was applied to the last one is not.
    pub fn forget_window(&mut self) {
        self.applied = None;
        self.box_rect = None;
        self.drag = None;
    }

    /// Record the real visible timer box inside the overlay window and compute
    /// the native clip/input region (with ink bleed, clamped to the window).
    /// `None` clears the native clip region (full window) while keeping the
    /// last known real box for drag anchor calculations.
    pub fn set_region(&mut self, region: Option<OverlayRegion>) -> Option<Option<Region>> {
        if let Some(r) = region {
            self.box_rect = Some(r);
        }
        let applied = self.applied.as_ref()?;
        let Some(r) = region else {
            return Some(None);
        };
        let units = self.backend.units(applied.key.scale);
        let bleed = REGION_BLEED_PHYSICAL;
        let max_w = applied.placed.width.max(1);
        let max_h = applied.placed.height.max(1);
        let x1 = ((r.x * units).floor() as i32 - bleed).clamp(0, max_w - 1);
        let y1 = ((r.y * units).floor() as i32 - bleed).clamp(0, max_h - 1);
        let x2 = (((r.x + r.width) * units).ceil() as i32 + bleed).clamp(x1 + 1, max_w);
        let y2 = (((r.y + r.height) * units).ceil() as i32 + bleed).clamp(y1 + 1, max_h);
        Some(Some(Region {
            timer: applied.timer_rect(r, units),
            x: x1,
            y: y1,
            w: x2 - x1,
            h: y2 - y1,
        }))
    }

    /// Logical frame of the currently applied window, if the backend places it.
    pub fn applied_frame(&self) -> Option<OverlayFrame> {
        self.applied.as_ref()?.frame
    }

    fn work_logical(&self, m: &Monitor) -> (f64, f64) {
        let units = self.backend.units(m.scale);
        (f64::from(m.work.w) / units, f64::from(m.work.h) / units)
    }

    /// What a spot remembers of its monitor: the area `nearest` compares.
    fn shape(&self, m: &Monitor) -> Rect {
        match self.backend {
            Backend::LayerShell => m.area,
            _ => m.work,
        }
    }

    fn nearest(&self, (x, y): (i32, i32)) -> Option<&Monitor> {
        self.monitors
            .iter()
            .min_by_key(|m| (self.shape(m).distance(x, y), !m.primary))
    }

    fn primary(&self) -> Option<&Monitor> {
        self.monitors
            .iter()
            .find(|m| m.primary)
            .or(self.monitors.first())
    }

    /// The monitor to use now and the place on it, if one was ever chosen.
    fn target(&self) -> Option<(&Monitor, Option<(f64, f64)>)> {
        let of = |m: &Monitor| self.record.positions.get(&m.key).map(|s| (s.x, s.y));
        let Some(chosen) = self.record.monitor.as_deref() else {
            let monitor = self.primary()?;
            return Some((monitor, of(monitor)));
        };
        if let Some(monitor) = self.monitors.iter().find(|m| m.key == chosen) {
            return Some((monitor, of(monitor)));
        }
        // Unplugged, or chosen under another backend, whose coordinates mean
        // nothing here.
        let gone = self
            .record
            .positions
            .get(chosen)
            .filter(|_| chosen.split(':').next() == Some(self.backend.name()));
        let Some(gone) = gone else {
            let monitor = self.primary()?;
            return Some((monitor, of(monitor)));
        };
        let Some(area) = gone.work_area else {
            let monitor = self.primary()?;
            return Some((monitor, of(monitor)));
        };
        let monitor = self.nearest(area.centre())?;
        let spot = of(monitor).unwrap_or_else(|| {
            // The same share of the width: centred stays centred.
            let before = f64::from(area.w) / self.backend.units(gone.scale.unwrap_or(1.0));
            let share = (gone.x / before).clamp(0.0, 1.0);
            (share * self.work_logical(monitor).0, gone.y)
        });
        Some((monitor, Some(spot)))
    }

    /// The measured box on `monitor`, shrunk evenly if it has no room.
    fn size_on(&self, monitor: &Monitor) -> (i32, i32) {
        let units = self.backend.units(monitor.scale);
        let (w, h) = (self.fit.width * units, self.fit.height * units);
        let (room_w, room_h) = (f64::from(monitor.work.w), f64::from(monitor.work.h));
        let shrink = (room_w / w).min(room_h / h).min(1.0);
        let whole = |v: f64, room: i32| ceil(v * shrink).clamp(1, room);
        (whole(w, monitor.work.w), whole(h, monitor.work.h))
    }

    /// The box to set now, or `None` if the last one still holds.
    pub fn place(&mut self) -> Option<Placed> {
        self.convert_legacy();
        let held = self.drag.is_some_and(|d| d.held);
        if self.drag.is_some_and(|d| d.at.is_some()) {
            // The new size goes around where the user has it now.
            self.commit();
        }
        let (key, placed, frame) = {
            let (monitor, spot) = self.target()?;
            let units = self.backend.units(monitor.scale);
            let (width, height) = self.size_on(monitor);
            let (x, y) = spot.unwrap_or((self.work_logical(monitor).0 / 2.0, DEFAULT_TOP));
            let left = monitor.work.x + (x * units - f64::from(width) / 2.0).round() as i32;
            let top = monitor.work.y + (y * units).round() as i32;
            let (left, top) = monitor.work.clamp(left, top, width, height);
            let key = FitKey {
                monitor: monitor.key.clone(),
                work: monitor.work,
                scale: monitor.scale,
                look: self.look.clone(),
                fit: self.fit,
            };
            let placed = Placed {
                monitor: monitor.key.clone(),
                left,
                top,
                width,
                height,
                position: self.backend.places() && !held,
            };
            let frame = self.backend.places().then(|| OverlayFrame {
                x: f64::from(left - monitor.work.x) / units,
                y: f64::from(top - monitor.work.y) / units,
                anchor_x: x,
                anchor_y: y,
                work_w: f64::from(monitor.work.w) / units,
                work_h: f64::from(monitor.work.h) / units,
            });
            (key, placed, frame)
        };
        if let Some(last) = &self.applied {
            if last.key == key && last.placed == placed {
                return None;
            }
        }
        if !held {
            // Moves from here on are ours until the next drag.
            self.drag = None;
        }
        self.applied = Some(Applied {
            key,
            placed: placed.clone(),
            frame,
        });
        Some(placed)
    }

    /// The last box, unless the user is moving it.
    pub fn applied_unless_held(&self) -> Option<Placed> {
        self.applied().filter(|_| self.drag.is_none()).cloned()
    }

    /// Logical size and work-area frame geometry of the currently applied box,
    /// in logical px from the monitor's work area top-left.
    pub fn applied_fit(&self, region_available: bool) -> Option<FitAck> {
        let applied = self.applied.as_ref()?;
        let units = self.backend.units(applied.key.scale);
        Some(FitAck {
            width: f64::from(applied.placed.width) / units,
            height: f64::from(applied.placed.height) / units,
            frame: applied.frame,
            region_available,
        })
    }

    /// Logical size of the currently applied box (the viewport size the page
    /// will see after the host places the window, clamped to the monitor).
    pub fn applied_logical_size(&self) -> Option<(f64, f64)> {
        self.applied_fit(false).map(|ack| (ack.width, ack.height))
    }

    fn applied(&self) -> Option<&Placed> {
        self.applied.as_ref().map(|a| &a.placed)
    }

    /// The user took hold of the box. Until it moves this is only a click.
    pub fn begin_drag(&mut self) {
        if self.backend.places() {
            let pending = self.drag.unwrap_or_default();
            self.drag = Some(Drag {
                held: true,
                ..pending
            });
        }
    }

    /// The platform reports the box's top left. Counts only during a drag:
    /// resizes, clamps and the window manager's own placement move it too.
    pub fn moved(&mut self, left: i32, top: i32, now: Duration) -> bool {
        let unmoved = self
            .applied()
            .is_some_and(|p| (p.left - left).abs() <= 1 && (p.top - top).abs() <= 1);
        let Some(drag) = &mut self.drag else {
            return false;
        };
        if drag.at.is_none() && unmoved {
            return false;
        }
        drag.at = Some((left, top));
        drag.due = Some(now + SETTLE);
        true
    }

    /// The pointer went up.
    pub fn end_drag(&mut self) {
        if let Some(drag) = &mut self.drag {
            drag.held = false;
            if drag.at.is_none() {
                self.drag = None;
            }
        }
    }

    /// When [`Placer::settle`] has something to do.
    pub fn due(&self) -> Option<Duration> {
        self.drag.and_then(|d| d.due)
    }

    pub fn settle(&mut self, now: Duration) {
        if self.due().is_some_and(|due| due <= now) {
            self.commit();
        }
    }

    /// The window goes away: a drag still settling counts.
    pub fn finish(&mut self) {
        self.commit();
        self.drag = None;
    }

    fn commit(&mut self) {
        let Some(drag) = &mut self.drag else { return };
        drag.due = None;
        let Some((left, top)) = drag.at.take() else {
            return;
        };
        if !drag.held {
            self.drag = None;
        }
        let Some(last) = &self.applied else {
            return;
        };
        let last_monitor = last.placed.monitor.clone();
        let last_units = self.backend.units(last.key.scale);
        let timer = self.box_rect.map_or_else(
            || Rect::new(0, 0, last.placed.width, last.placed.height),
            |r| last.timer_rect(r, last_units),
        );
        let (real_left, real_top) = (left + timer.x, top + timer.y);
        let (real_w, real_h) = (timer.w, timer.h);
        let monitor = match self.backend {
            // Margins say nothing about other outputs.
            Backend::LayerShell => self.monitors.iter().find(|m| m.key == last_monitor),
            _ => self.nearest((real_left + real_w / 2, real_top)),
        };
        let Some(monitor) = monitor.cloned() else {
            return;
        };
        let (store_left, store_top) = if self.box_rect.is_some() {
            monitor.work.clamp(real_left, real_top, real_w, real_h)
        } else {
            (real_left, real_top)
        };
        let spot = self.store(&monitor, store_left, store_top, real_w);
        if let Some(last) = &mut self.applied {
            (last.placed.left, last.placed.top) = (left, top);
            let units = self.backend.units(monitor.scale);
            last.frame = self.backend.places().then(|| OverlayFrame {
                x: f64::from(left - monitor.work.x) / units,
                y: f64::from(top - monitor.work.y) / units,
                anchor_x: spot.x,
                anchor_y: spot.y,
                work_w: f64::from(monitor.work.w) / units,
                work_h: f64::from(monitor.work.h) / units,
            });
        }
    }

    fn store(&mut self, monitor: &Monitor, left: i32, top: i32, width: i32) -> Spot {
        let units = self.backend.units(monitor.scale);
        let spot = Spot {
            x: (f64::from(left - monitor.work.x) + f64::from(width) / 2.0) / units,
            y: f64::from(top - monitor.work.y) / units,
            work_area: Some(self.shape(monitor)),
            scale: Some(monitor.scale),
        };
        self.record.positions.insert(monitor.key.clone(), spot);
        self.record.monitor = Some(monitor.key.clone());
        self.record.legacy = None;
        self.edits.push(PlacementEdit::Move {
            monitor: monitor.key.clone(),
            spot,
        });
        spot
    }

    /// The old Linux place, once the monitors and the box's width are known.
    fn convert_legacy(&mut self) {
        let matches = |old: &LegacyPosition| old.mode == self.backend.name();
        if !self.backend.places() || !self.record.legacy.as_ref().is_some_and(matches) {
            return;
        }
        let monitor = match (&self.record.legacy, self.backend) {
            (Some(_), Backend::LayerShell) => self.primary(),
            (Some(old), _) => self.nearest((old.x, old.y)),
            (None, _) => None,
        };
        let Some(monitor) = monitor.cloned() else {
            return;
        };
        let width = self.size_on(&monitor).0;
        if let Some(old) = self.record.legacy.take() {
            if self.record.positions.is_empty() {
                self.store(&monitor, old.x, old.y, width);
            }
        }
    }

    /// Back to the default place on the monitor the overlay is on.
    pub fn reset(&mut self) {
        self.drag = None;
        let monitor = self.target().map(|(m, _)| m.key.clone());
        if let Some(monitor) = monitor {
            self.record.positions.remove(&monitor);
            self.record.monitor = Some(monitor.clone());
            self.edits.push(PlacementEdit::Reset { monitor });
        }
        self.record.legacy = None;
        self.applied = None;
    }

    /// What there is to store, each change once.
    pub fn take_edits(&mut self) -> Vec<PlacementEdit> {
        std::mem::take(&mut self.edits)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_product_is_not_rounded_up_for_its_last_bit() {
        assert_eq!(ceil(100.0 * 1.1), 110);
        assert_eq!(ceil(171.0 * 1.25), 214);
    }
}
