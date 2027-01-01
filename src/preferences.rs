//! CLI settings are local to this user. Desktop cleanup exclusions are an
//! additional read-only source of protection, never a target for CLI writes.
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::{
    env,
    ffi::CString,
    fs::{File, OpenOptions},
    io::{self, Error, ErrorKind, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Component, Path, PathBuf},
};

const MAX_BYTES: u64 = 1024 * 1024;
#[cfg(target_os = "macos")]
const NO_LINKS: libc::c_int = libc::O_NOFOLLOW_ANY;
#[cfg(not(target_os = "macos"))]
const NO_LINKS: libc::c_int = libc::O_NOFOLLOW;
const MAX_RULES: usize = 4096;
const CONFIG: &str = ".config/mcclean/config.json";

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "kebab-case")]
pub(crate) struct Settings {
    pub(crate) limit: usize,
    pub(crate) watch_interval: u64,
    pub(crate) growth_bytes: u64,
}
impl Default for Settings {
    fn default() -> Self {
        Self {
            limit: 100,
            watch_interval: 60,
            growth_bytes: 100_000_000,
        }
    }
}
impl Settings {
    fn valid(self) -> bool {
        (1..=10_000).contains(&self.limit)
            && (1..=86_400).contains(&self.watch_interval)
            && (1..=i64::MAX as u64).contains(&self.growth_bytes)
    }

    fn change(&mut self, key: &str, value: Option<&str>) -> io::Result<()> {
        let defaults = Self::default();
        let n = value
            .map(|s| s.parse::<u64>())
            .transpose()
            .map_err(|_| usage("Expected a positive integer"))?;
        match key {
            "limit" => self.limit = n.map_or(defaults.limit, |n| n as usize),
            "watch-interval" => self.watch_interval = n.unwrap_or(defaults.watch_interval),
            "growth-bytes" => self.growth_bytes = n.unwrap_or(defaults.growth_bytes),
            _ => return Err(usage("Choose limit, watch-interval or growth-bytes")),
        }
        if !self.valid() {
            return Err(usage(
                "Use 1–10000 rows, 1–86400 seconds or 1–9223372036854775807 bytes",
            ));
        }
        Ok(())
    }
}

#[derive(Default, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Config {
    settings: Settings,
    exclusions: Vec<PathBuf>,
}

fn usage(message: &str) -> Error {
    Error::new(ErrorKind::InvalidInput, message.to_owned())
}
fn unsafe_state() -> Error {
    Error::other("Unsafe or unreadable preferences. Check McClean config and desktop exclusions.")
}

fn valid_path(path: &Path) -> bool {
    path.is_absolute()
        && path.to_str().is_some_and(|s| !s.contains('\0'))
        && !path.components().any(|c| c == Component::ParentDir)
}

fn home() -> io::Result<PathBuf> {
    env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| valid_path(p) && p.parent().is_some())
        .ok_or_else(|| Error::other("Set HOME to an absolute user directory"))
}

fn read_file(path: &Path, private: bool) -> io::Result<Option<Vec<u8>>> {
    let flags = NO_LINKS | libc::O_NONBLOCK;

    let file = match OpenOptions::new().read(true).custom_flags(flags).open(path) {
        Ok(f) => f,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(unsafe_state()),
    };
    let m = file.metadata()?;
    // SAFETY: getuid takes no arguments.
    if !m.is_file()
        || m.uid() != unsafe { libc::getuid() }
        || m.nlink() != 1
        || m.mode() & (if private { 0o077 } else { 0o022 }) != 0
        || m.len() > MAX_BYTES
    {
        return Err(unsafe_state());
    }
    let mut bytes = Vec::new();
    file.take(MAX_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_BYTES {
        return Err(unsafe_state());
    }
    Ok(Some(bytes))
}

fn load(home: &Path) -> io::Result<Config> {
    let Some(bytes) = read_file(&home.join(CONFIG), true)? else {
        return Ok(Config::default());
    };
    let config: Config = serde_json::from_slice(&bytes).map_err(|_| unsafe_state())?;
    if !config.settings.valid()
        || config.exclusions.len() > MAX_RULES
        || config.exclusions.iter().any(|p| !valid_path(p))
    {
        return Err(unsafe_state());
    }
    Ok(config)
}

pub(crate) fn settings() -> io::Result<Settings> {
    Ok(load(&home()?)?.settings)
}

pub(crate) fn exclusions() -> io::Result<Vec<PathBuf>> {
    let root = home()?;
    let mut rules = load(&root)?.exclusions;
    rules.extend(desktop::rules(&root)?);
    Ok(rules)
}

fn same(a: &str, b: &str) -> io::Result<bool> {
    if a.is_ascii() && b.is_ascii() {
        Ok(a.eq_ignore_ascii_case(b))
    } else {
        desktop::same(a, b)
    }
}

// Compare whole path components in both directions. A protected child also
// protects a proposed cleanup of its parent. Unusable input always locks.
pub(crate) fn blocked(path: &Path, rules: &[PathBuf]) -> bool {
    !valid_path(path)
        || rules.iter().any(|rule| {
            !valid_path(rule)
                || path
                    .iter()
                    .zip(rule.iter())
                    .all(|(a, b)| match (a.to_str(), b.to_str()) {
                        (Some(x), Some(y)) => same(x, y).unwrap_or(true),
                        _ => true,
                    })
        })
}

fn rule_path(raw: &str, adding: bool) -> io::Result<PathBuf> {
    if raw.is_empty() {
        return Err(usage("Expected a path"));
    }
    let path = env::current_dir()?.join(raw);
    if !valid_path(&path) {
        return Err(usage("Choose a path without parent components"));
    }
    let path: PathBuf = path.components().collect();
    if !adding {
        // A removed project may since have become an inaccessible link.
        // Including a path only removes its exact stored name.
        return Ok(path);
    }
    // A rule can be recorded before the item is created. Do not silently
    // protect the lexical name of a link instead of the real scan location.
    let mut prefix = PathBuf::new();
    for component in path.components() {
        prefix.push(component);
        match prefix.symlink_metadata() {
            Ok(m) if m.is_symlink() => {
                return Err(usage("Choose the physical path instead of a link"));
            }
            Ok(_) => (),
            Err(e) if e.kind() == ErrorKind::NotFound => break,
            Err(e) => return Err(e),
        }
    }
    Ok(path)
}

// Serialize read-modify-write across CLI instances using the directory inode.
// The lock survives atomic replacement of the config file and needs no lock file.
fn lock_dir(home: &Path) -> io::Result<File> {
    let flags = libc::O_DIRECTORY | NO_LINKS | libc::O_CLOEXEC;

    let mut dir = OpenOptions::new()
        .read(true)
        .custom_flags(flags)
        .open(home)?;
    for name in [c".config", c"mcclean"] {
        // SAFETY: names are fixed, single components. Keep the parent open
        // until the owned child descriptor has been obtained and checked.
        unsafe {
            if libc::mkdirat(dir.as_raw_fd(), name.as_ptr(), 0o700) != 0 {
                let error = Error::last_os_error();
                if error.kind() != ErrorKind::AlreadyExists {
                    return Err(error);
                }
            }
            let fd = libc::openat(dir.as_raw_fd(), name.as_ptr(), flags);
            if fd < 0 {
                return Err(unsafe_state());
            }
            dir = File::from_raw_fd(fd);
            let m = dir.metadata()?;
            if m.uid() != libc::getuid() || m.mode() & 0o022 != 0 {
                return Err(unsafe_state());
            }
        }
    }
    dir.lock()?;
    Ok(dir)
}

fn store(dir: &File, config: &Config) -> io::Result<()> {
    let bytes = serde_json::to_vec_pretty(config)?;
    if bytes.len() as u64 > MAX_BYTES || config.exclusions.len() > MAX_RULES {
        return Err(Error::other("Too many saved exclusions"));
    }
    let name = CString::new(format!(".pending-{}", std::process::id())).unwrap();
    let fd = dir.as_raw_fd();
    // SAFETY: both paths are single components relative to our locked
    // directory. O_EXCL refuses collisions and renameat never follows a link.
    let file = unsafe {
        libc::openat(
            fd,
            name.as_ptr(),
            libc::O_CLOEXEC | libc::O_CREAT | libc::O_EXCL | libc::O_WRONLY,
            0o600 as libc::c_int,
        )
    };
    if file < 0 {
        return Err(Error::last_os_error());
    }
    // SAFETY: only this File owns the successful openat result.
    let mut file = unsafe { File::from_raw_fd(file) };
    let saved = (|| {
        file.write_all(&bytes)?;
        file.sync_all()?;
        // SAFETY: directory and both names live through this call.
        if unsafe { libc::renameat(fd, name.as_ptr(), fd, c"config.json".as_ptr()) } != 0 {
            return Err(Error::last_os_error());
        }
        Ok(())
    })();
    if saved.is_err() {
        // SAFETY: only the temporary name created above can be unlinked.
        unsafe {
            libc::unlinkat(fd, name.as_ptr(), 0);
        }
    }
    saved
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let mut format = None;
    let mut words = Vec::new();
    for arg in args {
        match arg.as_str() {
            "--json" | "--text" if format.is_none() => format = Some(arg == "--json"),
            s if s.starts_with('-') => return Err(usage("Unknown or duplicate config option")),
            s => words.push(s),
        }
    }
    let root = home()?;
    let (action, key, value) = match words.as_slice() {
        [] | ["list"] => ("list", "", None),
        [act @ ("include" | "exclude" | "reset"), key] => (*act, *key, None),
        ["set", key, val] => ("set", *key, Some(*val)),
        _ => {
            return Err(usage(
                "Use config list, exclude PATH, include PATH, set KEY VALUE or reset KEY",
            ));
        }
    };
    let desktop = desktop::rules(&root)?;
    let rule = if matches!(action, "include" | "exclude") {
        Some(rule_path(key, action == "exclude")?)
    } else {
        None
    };
    if matches!(action, "set" | "reset") {
        Settings::default().change(key, value)?;
    }
    let lock = (action != "list").then(|| lock_dir(&root)).transpose()?;
    let mut config = load(&root)?;
    let mut changed = false;
    if let Some(dir) = lock {
        if let Some(path) = rule {
            let mut found = None;
            for (i, p) in config.exclusions.iter().enumerate() {
                if same(p.to_str().unwrap(), path.to_str().unwrap())? {
                    found = Some(i);
                    break;
                }
            }
            if action == "exclude" && found.is_none() {
                config.exclusions.push(path);
                changed = true;
            } else if action == "include"
                && let Some(i) = found
            {
                config.exclusions.remove(i);
                changed = true;
            }
        } else {
            let previous = config.settings;
            config.settings.change(key, value)?;
            changed = config.settings != previous;
        }
        if changed {
            store(&dir, &config)?;
        }
    }
    if format.unwrap_or(false) {
        let response = json!({"schema_version":1,"ok":true,"command":"config","action":action,
            "changed":changed,"settings":config.settings,"exclusions":config.exclusions,"desktop_exclusions":desktop});
        serde_json::to_writer(&mut *out, &response)?;
        return writeln!(out);
    }
    let s = config.settings;
    writeln!(
        out,
        "limit {}\nwatch-interval {}\ngrowth-bytes {}",
        s.limit, s.watch_interval, s.growth_bytes
    )?;
    if action != "list" {
        writeln!(
            out,
            "{}",
            if changed {
                "Saved CLI preferences"
            } else {
                "CLI preferences unchanged"
            }
        )?;
    }
    writeln!(out, "CLI exclusions ({})", config.exclusions.len())?;
    for path in &config.exclusions {
        writeln!(out, "  {path:?}")?;
    }
    writeln!(
        out,
        "Desktop exclusions ({} · edit in the desktop app)",
        desktop.len()
    )?;
    for path in desktop {
        writeln!(out, "  {path:?}")?;
    }
    Ok(())
}

#[cfg(not(target_os = "macos"))]
mod desktop {
    use super::*;
    pub(super) fn same(a: &str, b: &str) -> io::Result<bool> {
        Ok(a.to_lowercase() == b.to_lowercase())
    }
    pub(super) fn rules(_: &Path) -> io::Result<Vec<PathBuf>> {
        Ok(Vec::new())
    }
}

#[cfg(target_os = "macos")]
mod desktop {
    use super::*;
    use std::{ffi::c_void, ptr::null, ptr::null_mut, sync::OnceLock};

    // Keep CoreFoundation out of startup, ordinary scans and watch iterations.
    // Use its native compare for case folding and canonical Unicode equivalence.
    type Ref = *const c_void;
    #[repr(C)]
    struct Range {
        location: isize,
        length: isize,
    }

    macro_rules! symbols {
        ($($field:ident : $symbol:ident ($($arg:ty),*) -> $ret:ty;)+) => {
            struct Api {
                $($field: unsafe extern "C" fn($($arg),*) -> $ret,)+
            }
            fn api() -> io::Result<&'static Api> {
                static CF: OnceLock<Option<Api>>=OnceLock::new();
                CF.get_or_init(||{
                    // SAFETY: fixed system library and declarations from the
                    // Apple SDK's CoreFoundation headers. Never unload a live API.
                    unsafe {
                        let handle=libc::dlopen(c"/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation".as_ptr(),libc::RTLD_LOCAL|libc::RTLD_NOW);
                        if handle.is_null(){return None;}
                        $(
                            let addr=libc::dlsym(handle,concat!(stringify!($symbol),"\0").as_ptr().cast());
                            if addr.is_null() {libc::dlclose(handle);return None;}
                            let $field=std::mem::transmute::<*mut c_void,unsafe extern "C" fn($($arg),*) -> $ret>(addr);
                        )+
                        Some(Api {$($field,)+})
                    }
                }).as_ref().ok_or_else(unsafe_state)
            }
        };
    }
    symbols! {
        release:CFRelease(Ref)->();
        type_id:CFGetTypeID(Ref)->usize;
        string:CFStringCreateWithBytes(Ref,*const u8,isize,u32,u8)->Ref;
        compare:CFStringCompare(Ref,Ref,usize)->isize;
        string_id:CFStringGetTypeID()->usize;
        length:CFStringGetLength(Ref)->isize;
        chars:CFStringGetCharacters(Ref,Range,*mut u16)->();
        data:CFDataCreate(Ref,*const u8,isize)->Ref;
        parse:CFPropertyListCreateWithData(Ref,Ref,usize,*mut isize,*mut Ref)->Ref;
        dict_id:CFDictionaryGetTypeID()->usize;
        value:CFDictionaryGetValue(Ref,Ref)->Ref;
        array_id:CFArrayGetTypeID()->usize;
        count:CFArrayGetCount(Ref)->isize;
        get:CFArrayGetValueAtIndex(Ref,isize)->Ref;
        sync:CFPreferencesAppSynchronize(Ref)->u8;
        preference:CFPreferencesCopyAppValue(Ref,Ref)->Ref;
    }

    struct Owned(Ref, &'static Api);
    impl Owned {
        fn new(value: Ref, cf: &'static Api) -> io::Result<Self> {
            if value.is_null() {
                return Err(unsafe_state());
            }
            Ok(Self(value, cf))
        }
        fn string(s: &str) -> io::Result<Self> {
            let cf = api()?;
            // SAFETY: valid UTF-8 bytes for the specified length, copied on creation.
            Self::new(
                unsafe { (cf.string)(null(), s.as_ptr(), s.len() as isize, 0x08000100, 0) },
                cf,
            )
        }
    }
    impl Drop for Owned {
        fn drop(&mut self) {
            // SAFETY: each nonnull Create/Copy reference is released once.
            unsafe { (self.1.release)(self.0) }
        }
    }

    pub(super) fn same(a: &str, b: &str) -> io::Result<bool> {
        let a = Owned::string(a)?;
        let b = Owned::string(b)?;
        // SAFETY: both objects are retained CFStrings. Case-insensitive and nonliteral.
        Ok(unsafe { (a.1.compare)(a.0, b.0, 1 | 16) } == 0)
    }

    // SAFETY: pass only a live, immutable CF property-list object or null.
    unsafe fn paths(array: Ref, rules: &mut Vec<PathBuf>) -> io::Result<()> {
        if array.is_null() {
            return Ok(());
        }
        let cf = api()?;
        // SAFETY: check dynamic types before each array/string access. The
        // caller keeps the array and its contents live for the entire loop.
        unsafe {
            if (cf.type_id)(array) != (cf.array_id)() {
                return Err(unsafe_state());
            }
            let n = (cf.count)(array);
            if !(0..=MAX_RULES as isize).contains(&n) {
                return Err(unsafe_state());
            }
            let mut total = 0;
            for i in 0..n {
                let s = (cf.get)(array, i);
                if s.is_null() || (cf.type_id)(s) != (cf.string_id)() {
                    return Err(unsafe_state());
                }
                let length = (cf.length)(s);
                if !(1..=4096).contains(&length) {
                    return Err(unsafe_state());
                }
                total += length;
                if total > MAX_BYTES as isize {
                    return Err(unsafe_state());
                }
                let mut chars = vec![0u16; length as usize];
                (cf.chars)(
                    s,
                    Range {
                        location: 0,
                        length,
                    },
                    chars.as_mut_ptr(),
                );
                let p = PathBuf::from(String::from_utf16(&chars).map_err(|_| unsafe_state())?);
                if !valid_path(&p) {
                    return Err(unsafe_state());
                }
                rules.push(p);
            }
        }
        Ok(())
    }

    pub(super) fn rules(home: &Path) -> io::Result<Vec<PathBuf>> {
        let disk = read_file(
            &home.join("Library/Preferences/org.mcclean.desktop.plist"),
            false,
        )?;
        // Resolve case variants before deciding whether to consult the login
        // defaults daemon. An isolated fixture HOME uses its own plist only.
        let live = crate::trash::account_home()? == home.canonicalize()?;
        if !live && disk.is_none() {
            return Ok(Vec::new());
        }
        let cf = api()?;
        let key = Owned::string("cleanupExcludedPaths")?;
        let mut rules = Vec::new();
        // Union both views. A newly flushed preference and a pending defaults
        // change must each protect the file. Never interpret bad data as empty.
        // SAFETY: CFData copies the bytes, and each borrowed value is read only
        // for the lifetime of its owning dictionary or Copy result.
        unsafe {
            if let Some(bytes) = disk {
                let data = Owned::new((cf.data)(null(), bytes.as_ptr(), bytes.len() as isize), cf)?;
                let dict = Owned::new((cf.parse)(null(), data.0, 0, null_mut(), null_mut()), cf)?;
                if (cf.type_id)(dict.0) != (cf.dict_id)() {
                    return Err(unsafe_state());
                }
                paths((cf.value)(dict.0, key.0), &mut rules)?;
            }
            if live {
                if let Some(path) = env::var_os("CFFIXED_USER_HOME")
                    && Path::new(&path) != home
                {
                    return Err(unsafe_state());
                }
                let domain = Owned::string("org.mcclean.desktop")?;
                if (cf.sync)(domain.0) == 0 {
                    return Err(unsafe_state());
                }
                let value = (cf.preference)(key.0, domain.0);
                if !value.is_null() {
                    let array = Owned::new(value, cf)?;
                    paths(array.0, &mut rules)?;
                }
            }
        }
        rules.sort_unstable();
        rules.dedup();
        Ok(rules)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn protects_containers_and_descendants_across_component_boundaries() {
        let rules = [PathBuf::from("/a/b"), PathBuf::from("/z/")];
        for p in ["/", "/A", "/a/B", "/A/b/c", "/z", "relative", "/c/../d"] {
            assert!(blocked(Path::new(p), &rules), "{p}");
        }
        for p in ["/a/b2", "/a/c", "/z-old"] {
            assert!(!blocked(Path::new(p), &rules), "{p}");
        }
        assert!(blocked(Path::new("/any/project"), &[PathBuf::from("/")]));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn unicode_exclusions_match_the_desktop() {
        let rules = [PathBuf::from("/f/ß"), PathBuf::from("/café")];
        for p in ["/F/SS", "/F/ss/example", "/CAFE\u{301}/data"] {
            assert!(blocked(Path::new(p), &rules), "{p}");
        }
        for p in ["/F/SSS", "/Cafe"] {
            assert!(!blocked(Path::new(p), &rules), "{p}");
        }
    }
}
