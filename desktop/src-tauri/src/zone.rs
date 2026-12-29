//! The operating system's time zone: its name, its rules and their changes.
//!
//! The name picks the NTP pool and labels the zone, the rules turn a local
//! battle time into an instant. They are read apart, because the system can
//! have rules without a name (a POSIX rule in `$TZ`, a copied
//! `/etc/localtime`) and a name whose rules it does not follow (Windows with
//! automatic daylight saving off).

use std::{
    borrow::Cow,
    sync::{
        mpsc::{self, RecvTimeoutError},
        Arc, Mutex, MutexGuard, PoisonError,
    },
    thread,
    time::Duration,
};

use jiff::{
    tz::{Offset, TimeZone, TimeZoneDatabase},
    Timestamp,
};
use nanaho_core::sync::select_pool_by_tz;
use tauri::{AppHandle, Manager};

use crate::{dto::ErrorCode, schedule, sync_driver, HostResult};

// Generated. A child of this module, so nothing else depends on its format.
#[path = "windows_zones_data.rs"]
pub mod windows_zones_data;

const WATCH_INTERVAL: Duration = Duration::from_secs(1);

// -------------------------------------------------------------- the choice

/// What the system says about its zone.
#[derive(Clone, Debug, Default)]
pub struct Reading {
    /// The IANA name, or on Windows the key name of a zone CLDR does not map.
    pub name: Option<Cow<'static, str>>,
    pub rules: Option<TimeZone>,
    /// The offset the system clock shows now.
    pub os_offset: Option<Offset>,
    /// Windows' "adjust for daylight saving time automatically" is off.
    pub dst_disabled: bool,
}

/// The zone in force.
#[derive(Clone, Debug, PartialEq)]
pub struct LocalZone {
    /// The IANA name, else the zone's abbreviation.
    pub iana: String,
    /// Named on the time zone tile.
    named: bool,
    pub rules: TimeZone,
    offset: Offset,
}

impl LocalZone {
    /// The system's offset is the one at `os_now`, its own clock, so the rules
    /// are held against it there; the offset in force is the one at `now`, the
    /// disciplined clock. A device clock minutes off changes neither.
    pub fn new(reading: Reading, os_now: Timestamp, now: Timestamp) -> Self {
        let rules = choose_rules(
            reading.rules,
            reading.os_offset,
            reading.dst_disabled,
            os_now,
        );
        let offset = rules.to_offset(now);
        let named = reading
            .name
            .as_deref()
            .is_some_and(|name| cfg!(target_os = "windows") || name.contains('/'));
        let iana = match reading.name {
            Some(name) => name.into_owned(),
            None => rules.to_offset_info(now).abbreviation().to_owned(),
        };
        LocalZone {
            iana,
            named,
            rules,
            offset,
        }
    }

    pub fn offset_minutes(&self, now: Timestamp) -> i32 {
        self.rules.to_offset(now).seconds().div_euclid(60)
    }

    /// The time zone tile, the same text on every host: `tzLabel.ts`.
    pub fn label(&self, offset_minutes: i32) -> String {
        let sign = if offset_minutes < 0 { '-' } else { '+' };
        let minutes = offset_minutes.unsigned_abs();
        let offset = format!("UTC{sign}{:02}:{:02}", minutes / 60, minutes % 60);
        if self.named {
            format!("{offset} · {}", self.iana)
        } else {
            offset
        }
    }

    /// The pool family automatic detection picks here.
    pub fn detected_region(&self) -> &'static str {
        select_pool_by_tz(&self.iana).name()
    }
}

/// The zone's rules, unless the system does not follow them. With automatic
/// daylight saving off the two agree all winter, so the setting decides and
/// not only the offset now: a battle after the spring change would be an hour
/// early.
pub fn choose_rules(
    rules: Option<TimeZone>,
    os_offset: Option<Offset>,
    dst_disabled: bool,
    now: Timestamp,
) -> TimeZone {
    match (rules, os_offset) {
        (Some(rules), Some(os)) if !dst_disabled && rules.to_offset(now) == os => rules,
        (_, Some(os)) => TimeZone::fixed(os),
        (Some(rules), None) => rules,
        (None, None) => TimeZone::UTC,
    }
}

// ----------------------------------------------------------- zone database

/// File operations for resolving the POSIX time zone.
pub trait Files {
    fn read(&self, path: &str) -> Option<Vec<u8>>;
    /// What the link points at, as written. `None` for anything but a link.
    fn read_link(&self, path: &str) -> Option<String>;
    fn real_path(&self, path: &str) -> Option<String>;
}

const LOCALTIME: &str = "/etc/localtime";
/// Debian's record of the zone name, the only one left when `/etc/localtime`
/// is a copy.
const ETC_TIMEZONE: &str = "/etc/timezone";
/// The system's zone trees, before the bundled database.
const TREES: [&str; 4] = [
    "/usr/share/zoneinfo",
    "/usr/lib/zoneinfo",
    "/usr/share/lib/zoneinfo",
    "/etc/zoneinfo",
];
/// A zone file is a few KB.
const ZONE_FILE_LIMIT: usize = 1 << 20;

fn is_zone_name(name: &str) -> bool {
    !name.is_empty()
        && name.split('/').all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"_+-".contains(&b))
        })
}

/// The zone from the database in this program.
pub fn bundled(name: &str) -> Option<TimeZone> {
    TimeZoneDatabase::bundled()
        .get(name)
        .ok()
        // It ignores case, file names do not.
        .filter(|zone| zone.iana_name() == Some(name))
}

fn read_zone(files: &dyn Files, path: &str) -> Option<Vec<u8>> {
    files
        .read(path)
        .filter(|data| data.starts_with(b"TZif") && data.len() <= ZONE_FILE_LIMIT)
}

/// Every copy of the zone in the system's trees.
fn installed<'a>(files: &'a dyn Files, name: &'a str) -> impl Iterator<Item = Vec<u8>> + 'a {
    TREES
        .iter()
        .filter_map(move |tree| read_zone(files, &format!("{tree}/{name}")))
}

fn load(files: &dyn Files, name: &str) -> Option<TimeZone> {
    if !is_zone_name(name) {
        return None;
    }
    installed(files, name)
        .find_map(|data| TimeZone::tzif(name, &data).ok())
        .or_else(|| bundled(name))
}

// ------------------------------------------------------------------- POSIX

/// The zone libc uses: `$TZ` (empty is UTC, a name, a file, a rule), else
/// `/etc/localtime`. An invalid `$TZ` gives nothing: the process does not run
/// on the machine's other zone either.
pub fn read_posix(tz: Option<&str>, files: &dyn Files) -> Reading {
    let (name, rules) = match tz.map(str::trim) {
        Some("") => (Some("UTC".to_owned()), Some(TimeZone::UTC)),
        Some(value) => from_variable(value, files),
        None => from_localtime(files),
    };
    Reading {
        name: name.map(Cow::Owned),
        rules,
        ..Reading::default()
    }
}

type NameAndRules = (Option<String>, Option<TimeZone>);

fn from_variable(value: &str, files: &dyn Files) -> NameAndRules {
    let name = value.strip_prefix(':').unwrap_or(value);
    if name.starts_with('/') {
        let key = name_of_file(files, name);
        let rules = key
            .as_deref()
            .and_then(|key| load(files, key))
            .or_else(|| TimeZone::tzif("", &read_zone(files, name)?).ok());
        return (key, rules);
    }
    if let Some(rules) = load(files, name) {
        return (Some(name.to_owned()), Some(rules));
    }
    let rule = (name.len() == value.len()).then(|| TimeZone::posix(value).ok());
    (None, rule.flatten())
}

fn from_localtime(files: &dyn Files) -> NameAndRules {
    let key = name_of_file(files, LOCALTIME);
    if let Some(rules) = key.as_deref().and_then(|key| load(files, key)) {
        return (key, Some(rules));
    }
    // A copy: libc runs on these bytes, so the rules come from them and never
    // from another revision of a zone of that name.
    let Some(data) = read_zone(files, LOCALTIME) else {
        return (key, None);
    };
    let key = key.or_else(|| recorded_name(files, &data));
    let rules = TimeZone::tzif(key.as_deref().unwrap_or(""), &data).ok();
    (key, rules)
}

/// The name in `/etc/timezone`, if `/etc/localtime` is that zone's own file. A
/// name left behind by a later copy can have the same offset today and other
/// rules (Phoenix copied over a Denver installation).
fn recorded_name(files: &dyn Files, localtime: &[u8]) -> Option<String> {
    let text = String::from_utf8(files.read(ETC_TIMEZONE)?).ok()?;
    let name = text.lines().next()?.trim();
    if !is_zone_name(name) {
        return None;
    }
    let same = installed(files, name).any(|data| data == localtime)
        || bundled(name).is_some_and(|zone| TimeZone::tzif(name, localtime).ok() == Some(zone));
    same.then(|| without_variant(name).to_owned())
}

/// The `posix/` and `right/` trees name the same zones as the top level.
fn without_variant(name: &str) -> &str {
    name.strip_prefix("posix/")
        .or_else(|| name.strip_prefix("right/"))
        .unwrap_or(name)
}

/// The zone a file, or a link to one, is of. The first hop names the zone the
/// system picked (`US/Pacific`, not the file behind it) and stays readable
/// when a later one leaves every zone tree.
fn name_of_file(files: &dyn Files, path: &str) -> Option<String> {
    let hop = || {
        let target = files.read_link(path)?;
        let parent = path.rsplit_once('/').map_or("", |(parent, _)| parent);
        Some(if target.starts_with('/') {
            target
        } else {
            format!("{parent}/{target}")
        })
    };
    let steps: [&dyn Fn() -> Option<String>; 3] =
        [&|| Some(path.to_owned()), &hop, &|| files.real_path(path)];
    let mut seen = Vec::new();
    for step in steps {
        let Some(candidate) = step() else { continue };
        let parts = path_parts(&candidate);
        if let Some(name) = name_in_tree(&parts) {
            return Some(name);
        }
        seen.push(parts);
    }
    // A zone tree under any other name.
    seen.iter().find_map(|parts| loadable_tail(files, parts))
}

fn path_parts(path: &str) -> Vec<String> {
    let mut parts: Vec<String> = Vec::new();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            _ => parts.push(part.to_owned()),
        }
    }
    parts
}

/// What follows the last `zoneinfo` directory. It can have a suffix:
/// `zoneinfo.default`, `zoneinfo-posix`.
fn name_in_tree(parts: &[String]) -> Option<String> {
    let tree = parts.iter().rposition(|part| {
        part.strip_prefix("zoneinfo")
            .is_some_and(|rest| rest.is_empty() || rest.starts_with(['.', '-']))
    })?;
    let name = parts[tree + 1..].join("/");
    (!name.is_empty()).then(|| without_variant(&name).to_owned())
}

/// The longest tail that is a zone. At least two parts: Debian ships a
/// `localtime` inside its tree, linked back to `/etc/localtime`.
fn loadable_tail(files: &dyn Files, parts: &[String]) -> Option<String> {
    (0..parts.len().saturating_sub(1)).find_map(|start| {
        let name = parts[start..].join("/");
        load(files, &name)?;
        Some(without_variant(&name).to_owned())
    })
}

// ----------------------------------------------------------------- Windows

/// The IANA zone of a Windows key name. `territory` is the user's home region
/// (ISO 3166), whose own row wins over the zone's primary one.
pub fn windows_to_iana(key: &str, territory: &str) -> Option<&'static str> {
    let key = key.trim();
    let territory = territory.trim();
    let mut row = windows_zones_data::WINDOWS_ZONES
        .lines()
        .map(|line| line.split(';'))
        .find_map(|mut row| (row.next() == Some(key)).then_some(row))?;
    let primary = row.next()?;
    let own = row
        .filter_map(|entry| entry.split_once('='))
        .find(|(code, _)| code.eq_ignore_ascii_case(territory))
        .map(|(_, zone)| zone);
    own.into_iter()
        .chain([primary])
        .find(|zone| bundled(zone).is_some())
}

/// Windows has one zone for the mainland, Hong Kong and Macau, whose servers
/// differ. The home region decides, unless it contradicts the zone or is not
/// set: then the display language does. Neither is reliable alone (Hong Kong
/// users with the region set to Taiwan, or with English Windows).
fn china_zone(territory: &str, locale: &str) -> &'static str {
    let place = match territory.trim().to_ascii_uppercase().as_str() {
        "CN" => "CN",
        "HK" => "HK",
        "MO" => "MO",
        _ => {
            let locale = locale.to_ascii_uppercase().replace('_', "-");
            ["MO", "HK"]
                .into_iter()
                .find(|place| locale.split('-').skip(1).any(|part| part == *place))
                .unwrap_or("CN")
        }
    };
    match place {
        "HK" => "Asia/Hong_Kong",
        "MO" => "Asia/Macau",
        _ => "Asia/Shanghai",
    }
}

/// The zone behind the registry's key name.
pub fn read_windows(
    key: Option<&str>,
    territory: &str,
    locale: &str,
    dst_disabled: bool,
    os_offset: Option<Offset>,
) -> Reading {
    let key = key.map(str::trim).filter(|key| !key.is_empty());
    let iana = key.and_then(|key| {
        if key == "China Standard Time" {
            Some(china_zone(territory, locale))
        } else {
            windows_to_iana(key, territory)
        }
    });
    Reading {
        name: match iana {
            Some(name) => Some(Cow::Borrowed(name)),
            None => key.map(|key| Cow::Owned(key.to_owned())),
        },
        rules: iana.and_then(bundled),
        os_offset,
        dst_disabled,
    }
}

// ------------------------------------------------------------- this system

/// Read afresh every time: nothing here is cached by the system or by Jiff.
#[cfg(not(target_os = "windows"))]
pub fn read_system() -> Reading {
    struct Disk;
    impl Files for Disk {
        fn read(&self, path: &str) -> Option<Vec<u8>> {
            use std::io::Read;
            let mut data = Vec::new();
            std::fs::File::open(path)
                .ok()?
                .take(ZONE_FILE_LIMIT as u64 + 1)
                .read_to_end(&mut data)
                .ok()?;
            Some(data)
        }
        fn read_link(&self, path: &str) -> Option<String> {
            std::fs::read_link(path)
                .ok()?
                .into_os_string()
                .into_string()
                .ok()
        }
        fn real_path(&self, path: &str) -> Option<String> {
            std::fs::canonicalize(path)
                .ok()?
                .into_os_string()
                .into_string()
                .ok()
        }
    }
    let tz = std::env::var_os("TZ").map(|value| value.to_string_lossy().into_owned());
    Reading {
        os_offset: libc_offset(),
        ..read_posix(tz.as_deref(), &Disk)
    }
}

#[cfg(target_os = "linux")]
fn libc_offset() -> Option<Offset> {
    // SAFETY: `now` and `local` outlive the calls, which only fill `local`.
    // libc reads its zone once; tzset makes it look again.
    let seconds = unsafe {
        libc::tzset();
        let now = libc::time(std::ptr::null_mut());
        let mut local: libc::tm = std::mem::zeroed();
        if libc::localtime_r(&now, &mut local).is_null() {
            return None;
        }
        local.tm_gmtoff
    };
    Offset::from_seconds(i32::try_from(seconds).ok()?).ok()
}

/// Without a native offset, the zone rules alone determine the offset.
#[cfg(not(any(target_os = "linux", target_os = "windows")))]
fn libc_offset() -> Option<Offset> {
    None
}

#[cfg(target_os = "windows")]
pub fn read_system() -> Reading {
    read_windows(
        os::zone_key().as_deref(),
        &os::territory().unwrap_or_default(),
        &os::locale().unwrap_or_default(),
        os::dst_disabled().unwrap_or(false),
        os::offset(),
    )
}

#[cfg(target_os = "windows")]
mod os {
    use std::{ffi::c_void, ptr, sync::OnceLock};

    use jiff::tz::Offset;
    use windows_sys::{
        core::{w, PCWSTR},
        Win32::{
            Foundation::ERROR_SUCCESS,
            Globalization::GetUserDefaultLocaleName,
            System::{
                Registry::{
                    RegGetValueW, HKEY_LOCAL_MACHINE, REG_ROUTINE_FLAGS, RRF_RT_REG_DWORD,
                    RRF_RT_REG_SZ,
                },
                Time::{GetTimeZoneInformation, TIME_ZONE_INFORMATION},
            },
        },
    };

    const ZONE_KEY: PCWSTR = w!("SYSTEM\\CurrentControlSet\\Control\\TimeZoneInformation");

    fn text(buffer: &[u16]) -> Option<String> {
        let end = buffer.iter().position(|c| *c == 0)?;
        String::from_utf16(&buffer[..end]).ok()
    }

    /// The value's size in bytes. RegGetValueW terminates a string itself.
    fn registry(name: PCWSTR, kind: REG_ROUTINE_FLAGS, out: &mut [u16]) -> Option<u32> {
        let mut size = u32::try_from(size_of_val(out)).ok()?;
        // SAFETY: the names are terminated and `size` is the size of `out`.
        let status = unsafe {
            RegGetValueW(
                HKEY_LOCAL_MACHINE,
                ZONE_KEY,
                name,
                kind,
                ptr::null_mut(),
                out.as_mut_ptr().cast::<c_void>(),
                &mut size,
            )
        };
        (status == ERROR_SUCCESS).then_some(size)
    }

    /// The English key name, whatever the display language.
    pub fn zone_key() -> Option<String> {
        let mut buffer = [0_u16; 256];
        registry(w!("TimeZoneKeyName"), RRF_RT_REG_SZ, &mut buffer)?;
        text(&buffer)
    }

    pub fn dst_disabled() -> Option<bool> {
        let mut value = [0_u16; 2];
        registry(
            w!("DynamicDaylightTimeDisabled"),
            RRF_RT_REG_DWORD,
            &mut value,
        )?;
        Some(value != [0, 0])
    }

    pub fn offset() -> Option<Offset> {
        const STANDARD: u32 = 1;
        const DAYLIGHT: u32 = 2;
        const INVALID: u32 = u32::MAX;
        // SAFETY: plain data, for which all zeroes is a value; filled below.
        let mut info: TIME_ZONE_INFORMATION = unsafe { std::mem::zeroed() };
        // SAFETY: `info` is a valid out pointer.
        let extra = match unsafe { GetTimeZoneInformation(&mut info) } {
            INVALID => return None,
            STANDARD => info.StandardBias,
            DAYLIGHT => info.DaylightBias,
            _ => 0,
        };
        // Minutes to add to local time to get UTC.
        let bias = info.Bias.checked_add(extra)?;
        Offset::from_seconds(bias.checked_mul(-60)?).ok()
    }

    pub fn locale() -> Option<String> {
        let mut buffer = [0_u16; 85];
        // SAFETY: the length is the buffer's.
        let length = unsafe { GetUserDefaultLocaleName(buffer.as_mut_ptr(), buffer.len() as i32) };
        (length > 0).then(|| text(&buffer)).flatten()
    }

    type GeoName = unsafe extern "system" fn(*mut u16, i32) -> i32;

    /// Looked up at run time: Windows 10 before 1709 does not have it, and an
    /// import would keep the program from starting there.
    fn geo_name() -> Option<GeoName> {
        #[link(name = "kernel32")]
        extern "system" {
            fn GetModuleHandleW(name: *const u16) -> *mut c_void;
            fn GetProcAddress(module: *mut c_void, name: *const u8) -> *mut c_void;
        }
        static FOUND: OnceLock<Option<GeoName>> = OnceLock::new();
        *FOUND.get_or_init(|| {
            // SAFETY: both names are terminated and kernel32 is always loaded.
            // The address, if any, is of the function with this signature.
            unsafe {
                let module = GetModuleHandleW(w!("kernel32.dll"));
                if module.is_null() {
                    return None;
                }
                let found = GetProcAddress(module, c"GetUserDefaultGeoName".as_ptr().cast());
                (!found.is_null()).then(|| std::mem::transmute::<*mut c_void, GeoName>(found))
            }
        })
    }

    /// "Country or region" in Settings: where the user is, not what they read.
    pub fn territory() -> Option<String> {
        let geo_name = geo_name()?;
        let mut buffer = [0_u16; 16];
        // SAFETY: the length is the buffer's.
        let length = unsafe { geo_name(buffer.as_mut_ptr(), buffer.len() as i32) };
        (length > 0).then(|| text(&buffer)).flatten()
    }
}

// -------------------------------------------------------------------- port

/// The zone and how often it changed.
#[derive(Clone, Debug)]
pub struct Current {
    pub revision: u64,
    pub zone: LocalZone,
}

impl std::ops::Deref for Current {
    type Target = LocalZone;

    fn deref(&self) -> &LocalZone {
        &self.zone
    }
}

/// Holds the zone in force and compares it with each new reading.
pub struct Watch {
    current: Mutex<Arc<Current>>,
}

impl Watch {
    pub fn new(zone: LocalZone) -> Self {
        Watch {
            current: Mutex::new(Arc::new(Current { revision: 1, zone })),
        }
    }

    fn lock(&self) -> MutexGuard<'_, Arc<Current>> {
        self.current.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn current(&self) -> Arc<Current> {
        Arc::clone(&self.lock())
    }

    /// The zone before the change, if the reading is one: another name, other
    /// rules (a replaced file, the daylight saving setting) or another offset
    /// (a daylight saving change).
    pub fn update(&self, read: impl FnOnce() -> LocalZone) -> Option<Arc<Current>> {
        let mut current = self.lock();
        let zone = read();
        if zone == current.zone {
            return None;
        }
        let revision = current.revision + 1;
        Some(std::mem::replace(
            &mut *current,
            Arc::new(Current { revision, zone }),
        ))
    }
}

struct State {
    watch: Watch,
    stop: Mutex<Option<mpsc::Sender<()>>>,
}

/// The zone at the instant the schedule and the timer read too. Before the
/// first sync that clock is the system's own.
fn read_zone_now(app: &AppHandle) -> LocalZone {
    let os_now = Timestamp::now();
    let now = sync_driver::clock(app)
        .ok()
        .and_then(|clock| {
            let raw_ns = clock.model().utc_ns(clock.mono_ns);
            Timestamp::from_nanosecond(raw_ns.into()).ok()
        })
        .unwrap_or(os_now);
    LocalZone::new(read_system(), os_now, now)
}

pub fn init(app: &AppHandle) -> HostResult<()> {
    let (stop, stopped) = mpsc::channel();
    app.manage(State {
        watch: Watch::new(read_zone_now(app)),
        stop: Mutex::new(Some(stop)),
    });
    let app = app.clone();
    thread::Builder::new()
        .name("nanaho-zone".to_owned())
        .spawn(move || {
            while stopped.recv_timeout(WATCH_INTERVAL) == Err(RecvTimeoutError::Timeout) {
                // This wait resumes within a second of the device, the sync
                // driver's own may be a minute long.
                sync_driver::wake(&app);
                refresh(&app);
            }
        })
        .map_err(|_| ErrorCode::Internal)?;
    Ok(())
}

pub fn stop(app: &AppHandle) {
    if let Some(state) = app.try_state::<State>() {
        state
            .stop
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
    }
}

pub fn current(app: &AppHandle) -> HostResult<Arc<Current>> {
    let state = app.try_state::<State>().ok_or(ErrorCode::NotReady)?;
    Ok(state.watch.current())
}

/// Read the system's zone again and publish a change to the sync driver and
/// every window. Also for the OS's own time zone notifications.
pub fn refresh(app: &AppHandle) {
    let Some(state) = app.try_state::<State>() else {
        return;
    };
    let Some(before) = state.watch.update(|| read_zone_now(app)) else {
        return;
    };
    let current = state.watch.current();
    if before.iana != current.iana {
        sync_driver::zone_changed(app, &current.iana);
    }
    if let Err(error) = schedule::changed(app) {
        eprintln!("zone: schedule not published: {error}");
    }
}
