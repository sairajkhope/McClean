//! Read-only storage deltas. Reuse the bounded desktop snapshot format.
//! No state files, login jobs or live filesystem observers in other commands.
use crate::{
    Scan, check_root,
    history::{self, Snapshot},
    preferences,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeSet,
    env, fs,
    io::{self, Error, ErrorKind, Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

fn usage(msg: &str) -> Error {
    Error::new(ErrorKind::InvalidInput, msg)
}

fn numeric(value: Option<&String>, min: u64, max: u64, message: &str) -> io::Result<u64> {
    value
        .and_then(|s| s.parse().ok())
        .filter(|n| (min..=max).contains(n))
        .ok_or_else(|| usage(message))
}

struct Options {
    json: bool,
    limit: usize,
    count: Option<u64>,
    interval: Duration,
    threshold: u64,
    paths: Vec<PathBuf>,
}

impl Options {
    fn parse(watching: bool, args: &[String]) -> io::Result<Self> {
        let settings = preferences::settings()?;
        let mut opts = Self {
            json: false,
            limit: settings.limit,
            count: None,
            interval: Duration::from_secs(settings.watch_interval),
            threshold: settings.growth_bytes,
            paths: vec![],
        };
        let mut seen = BTreeSet::new();
        let mut args = args.iter();
        let mut positional = false;
        while let Some(arg) = args.next() {
            if positional || !arg.starts_with('-') {
                if arg.is_empty() {
                    return Err(usage("Expected a path"));
                }
                opts.paths
                    .push(env::current_dir()?.join(arg).components().collect());
                continue;
            }
            if !seen.insert(arg) {
                return Err(usage("Repeated flag"));
            }
            match arg.as_str() {
                "--" => positional = true,
                "--json" => opts.json = true,
                "--text" => {}
                "--limit" => {
                    opts.limit =
                        numeric(args.next(), 0, 10_000, "Expected --limit 0..10000")? as usize
                }
                "--once" if watching && opts.count.is_none() => opts.count = Some(1),
                "--count" if watching && opts.count.is_none() => {
                    opts.count = Some(numeric(
                        args.next(),
                        1,
                        10_000,
                        "Expected --count 1..10000",
                    )?)
                }
                "--threshold" if watching => {
                    opts.threshold = numeric(
                        args.next(),
                        1,
                        i64::MAX as u64,
                        "Expected --threshold in positive bytes",
                    )?
                }
                "--interval" if watching => {
                    opts.interval = Duration::from_secs(numeric(
                        args.next(),
                        1,
                        86400,
                        "Expected --interval 1..86400 seconds",
                    )?)
                }
                _ => return Err(usage("Unsupported or conflicting flag")),
            }
        }
        if opts.json && seen.iter().any(|s| s.as_str() == "--text") {
            return Err(usage("Choose either --text or --json"));
        }
        match (watching, opts.paths.len()) {
            (true, 1) | (false, 1..=2) => Ok(opts),
            (true, _) => Err(usage("Expected watch FOLDER")),
            _ => Err(usage(
                "Expected diff FOLDER or diff BEFORE.json AFTER.json|FOLDER",
            )),
        }
    }
}

fn read_file(path: &Path, cap: u64, private: bool) -> io::Result<Vec<u8>> {
    let metadata = check_root(path)?;
    if !metadata.is_file() || metadata.len() > cap {
        return Err(Error::other("Expected a bounded regular snapshot file"));
    }
    #[cfg(target_os = "macos")]
    let nofollow = libc::O_NOFOLLOW_ANY;
    #[cfg(not(target_os = "macos"))]
    let nofollow = libc::O_NOFOLLOW;
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(nofollow | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(path)?;
    let current = file.metadata()?;
    if !current.is_file()
        || (metadata.dev(), metadata.ino()) != (current.dev(), current.ino())
        || (private
            && (current.uid() != unsafe { libc::getuid() }
                || current.nlink() != 1
                || current.mode() & 0o077 != 0))
    {
        return Err(Error::other("Unsafe storage history file"));
    }
    let mut data = Vec::new();
    file.take(cap + 1).read_to_end(&mut data)?;
    if data.len() as u64 > cap {
        return Err(Error::other("Snapshot is too large"));
    }
    Ok(data)
}

fn validate(snapshot: Snapshot) -> io::Result<Snapshot> {
    if snapshot.entries.len() > 512
        || (snapshot.omitted == 0 && snapshot.other != 0)
        || snapshot.entries.keys().any(|k| {
            k.is_empty() || k == "." || k == ".." || k.contains(['/', '\0']) || k.len() > 1024
        })
    {
        return Err(Error::other("Invalid snapshot entries"));
    }
    total(&snapshot)?;
    Ok(snapshot)
}

fn saved(path: &Path) -> io::Result<Snapshot> {
    #[derive(Deserialize)]
    struct File {
        #[serde(flatten)]
        summary: Snapshot,
        ok: Option<bool>,
        schema_version: Option<u32>,
        command: Option<String>,
    }
    let file: File = serde_json::from_slice(&read_file(path, 1 << 20, false)?)
        .map_err(|_| Error::other("Expected JSON from mcclean snapshot"))?;
    match (file.ok, file.schema_version, file.command.as_deref()) {
        (None, None, None) | (Some(true), Some(1), Some("snapshot")) => validate(file.summary),
        _ => Err(Error::other("Expected a successful version 1 snapshot")),
    }
}

fn latest(root: &Path) -> io::Result<Snapshot> {
    #[derive(Deserialize)]
    struct Record {
        root: PathBuf,
        summary: Snapshot,
    }
    let path = PathBuf::from(env::var_os("HOME").ok_or_else(|| Error::other("Missing HOME"))?)
        .join("Library/Application Support/McClean/storage.json");
    let missing = || {
        Error::other(
            "No saved history for this folder. Save a baseline with mcclean snapshot FOLDER --json and use diff BEFORE.json FOLDER.",
        )
    };
    if !path.try_exists()? {
        return Err(missing());
    }
    let records: Vec<Record> = serde_json::from_slice(&read_file(&path, 16 << 20, true)?)
        .map_err(|_| Error::other("Invalid storage history"))?;
    if records.len() > 30 {
        return Err(Error::other("Unexpected history length"));
    }
    validate(
        records
            .into_iter()
            .rev()
            .find(|r| r.root == root)
            .ok_or_else(missing)?
            .summary,
    )
}

fn total(s: &Snapshot) -> io::Result<u64> {
    s.entries
        .values()
        .try_fold(s.other, |sum, &bytes| sum.checked_add(bytes))
        .ok_or_else(|| Error::other("Snapshot total exceeds 64 bits"))
}

fn folder_id(root: &Path) -> io::Result<(u64, u64)> {
    let m = check_root(root)?;
    if !m.is_dir() {
        return Err(Error::other("Expected a folder"));
    }
    Ok((m.dev(), m.ino()))
}

fn capture(root: &Path, expected: (u64, u64)) -> io::Result<Snapshot> {
    let check = || {
        if folder_id(root)? != expected {
            Err(Error::other("Folder was replaced"))
        } else {
            Ok(())
        }
    };
    check()?;
    let snapshot = history::snapshot(&Scan::default(), root)?;
    check()?;
    validate(snapshot)
}

#[derive(Serialize)]
struct Change<'a> {
    name: &'a str,
    before_bytes: Option<u64>,
    after_bytes: Option<u64>,
    delta_bytes: i128,
}

#[derive(Serialize)]
struct Output<'a> {
    ok: bool,
    schema_version: u32,
    command: &'static str,
    event: &'static str,
    before_bytes: Option<u64>,
    after_bytes: u64,
    delta_bytes: Option<i128>,
    visited: u64,
    skipped: u64,
    skipped_before: u64,
    skipped_after: u64,
    omitted_before: usize,
    omitted_after: usize,
    uncertain: usize,
    matched: usize,
    returned: usize,
    truncated: bool,
    items: Vec<Change<'a>>,
}

impl<'a> Output<'a> {
    fn compare(
        before: Option<&'a Snapshot>,
        after: &'a Snapshot,
        opts: &Options,
        watching: bool,
    ) -> io::Result<Self> {
        let before_bytes = before.map(total).transpose()?;
        let after_bytes = total(after)?;
        let delta_bytes = before_bytes.map(|v| i128::from(after_bytes) - i128::from(v));
        let skipped_before = before.map_or(0, |s| s.skipped);
        let event = match delta_bytes {
            None => "baseline",
            Some(_) if !watching => "diff",
            _ if skipped_before != after.skipped => "coverage",
            Some(d) if d >= i128::from(opts.threshold) => "growth",
            Some(d) if d <= -i128::from(opts.threshold) => "shrink",
            _ => "sample",
        };
        let mut items = Vec::new();
        let mut uncertain = 0;
        if let Some(before) = before {
            let names: BTreeSet<_> = before.entries.keys().chain(after.entries.keys()).collect();
            for name in names {
                let old = before.entries.get(name).copied();
                let new = after.entries.get(name).copied();
                if old == new {
                    continue;
                }
                // A row can fall off the top-512 list without being deleted.
                if (old.is_none() && (before.omitted > 0 || before.skipped > 0))
                    || (new.is_none() && (after.omitted > 0 || after.skipped > 0))
                {
                    uncertain += 1;
                    continue;
                }
                items.push(Change {
                    name,
                    before_bytes: old,
                    after_bytes: new,
                    delta_bytes: i128::from(new.unwrap_or(0)) - i128::from(old.unwrap_or(0)),
                });
            }
        }
        let matched = items.len();
        if opts.limit == 0 {
            items.clear();
        } else {
            items.sort_unstable_by_key(|r| {
                (std::cmp::Reverse(r.delta_bytes.unsigned_abs()), r.name)
            });
            items.truncate(opts.limit);
        }
        Ok(Self {
            ok: true,
            schema_version: 1,
            command: if watching { "watch" } else { "diff" },
            event,
            before_bytes,
            after_bytes,
            delta_bytes,
            visited: after.visited,
            skipped: skipped_before.saturating_add(after.skipped),
            skipped_before,
            skipped_after: after.skipped,
            omitted_before: before.map_or(0, |s| s.omitted),
            omitted_after: after.omitted,
            uncertain,
            matched,
            returned: items.len(),
            truncated: matched > items.len(),
            items,
        })
    }

    fn emit(&self, out: &mut dyn Write, json: bool) -> io::Result<()> {
        if json {
            serde_json::to_writer(&mut *out, self)?;
            writeln!(out)?;
        } else {
            write!(out, "{} · {} bytes", self.event, self.after_bytes)?;
            if let Some(delta) = self.delta_bytes {
                write!(out, " ({delta:+})")?;
            }
            writeln!(
                out,
                " · {} visited · {} skipped across samples",
                self.visited, self.skipped
            )?;
            if self.omitted_before > 0 || self.omitted_after > 0 || self.uncertain > 0 {
                writeln!(
                    out,
                    "Top-level entries omitted before/after: {}/{} · {} uncertain changes withheld",
                    self.omitted_before, self.omitted_after, self.uncertain
                )?;
            }
            if self.skipped > 0 {
                writeln!(
                    out,
                    "Partial measurement. Check folder permissions and availability."
                )?;
            }
            for row in &self.items {
                let kind = if row.before_bytes.is_none() {
                    "added"
                } else if row.after_bytes.is_none() {
                    "removed"
                } else {
                    "changed"
                };
                writeln!(out, "{:+} B  {kind}  {:?}", row.delta_bytes, row.name)?;
            }
            if self.truncated {
                writeln!(out, "Showing {} of {} changes", self.returned, self.matched)?;
            }
        }
        out.flush()
    }
}

pub(crate) fn run(verb: &str, args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let watching = verb == "watch";
    let opts = Options::parse(watching, args)?;
    let path = opts.paths.last().unwrap();
    if !watching {
        let (before, after) = if let [before, after] = opts.paths.as_slice() {
            let before = saved(before)?;
            let after = if check_root(after)?.is_dir() {
                capture(after, folder_id(after)?)?
            } else {
                saved(after)?
            };
            (before, after)
        } else {
            let id = folder_id(path)?;
            (latest(path)?, capture(path, id)?)
        };
        return Output::compare(Some(&before), &after, &opts, false)?.emit(out, opts.json);
    }
    let id = folder_id(path)?;
    // Subscribe before the first walk to catch writes made during it. A finite
    // --count requests timed samples, so those calls need no event framework.
    if opts.count == Some(1) {
        return Output::compare(None, &capture(path, id)?, &opts, true)?.emit(out, opts.json);
    }
    let events = native::Events::start(path, opts.count.is_none())?;
    let mut baseline = capture(path, id)?;
    Output::compare(None, &baseline, &opts, true)?.emit(out, opts.json)?;
    let mut remaining = opts.count.map(|n| n - 1);
    let mut next = Instant::now() + opts.interval;
    while remaining != Some(0) {
        if !events.wait(next)? {
            break;
        }
        let current = capture(path, id)?;
        next = Instant::now() + opts.interval;
        let result = Output::compare(Some(&baseline), &current, &opts, true)?;
        if result.event != "sample" || opts.count.is_some() {
            result.emit(out, opts.json)?;
            remaining = remaining.map(|n| n - 1);
        }
        if result.event != "sample" {
            baseline = current;
        }
    }
    Ok(())
}

#[cfg(target_os = "macos")]
mod native {
    use super::*;
    use std::{
        ffi::{CString, c_char, c_void},
        os::{
            fd::{AsFd, AsRawFd, FromRawFd, OwnedFd},
            unix::fs::FileTypeExt,
        },
        ptr::{null, null_mut},
        sync::{Arc, OnceLock},
    };
    type Ptr = *mut c_void;
    type Callback = unsafe extern "C" fn(Ptr, Ptr, usize, Ptr, *const u32, *const u64);
    #[repr(C)]
    struct Context {
        version: isize,
        info: Ptr,
        retain: unsafe extern "C" fn(Ptr) -> Ptr,
        release: unsafe extern "C" fn(Ptr),
        description: Option<unsafe extern "C" fn(Ptr) -> Ptr>,
    }

    // The stream owns an Arc for as long as it can deliver callbacks.
    unsafe extern "C" fn retain(info: Ptr) -> Ptr {
        unsafe { Arc::<OwnedFd>::increment_strong_count(info.cast()) };
        info
    }
    unsafe extern "C" fn release(info: Ptr) {
        unsafe { Arc::<OwnedFd>::decrement_strong_count(info.cast()) };
    }
    unsafe extern "C" fn changed(
        _: Ptr,
        info: Ptr,
        _: usize,
        _: Ptr,
        _: *const u32,
        _: *const u64,
    ) {
        // The kernel coalesces batches into a single pending bit.
        let queue = unsafe { &*info.cast::<OwnedFd>() };
        let event = libc::kevent {
            fflags: libc::NOTE_TRIGGER,
            ..event(libc::EVFILT_USER, 0)
        };
        unsafe {
            libc::kevent(queue.as_raw_fd(), &event, 1, null_mut(), 0, null());
        }
    }
    fn event(filter: i16, ident: usize) -> libc::kevent {
        libc::kevent {
            ident,
            filter,
            flags: 0,
            fflags: 0,
            data: 0,
            udata: null_mut(),
        }
    }
    fn notifications() -> io::Result<Arc<OwnedFd>> {
        // An edge-triggered write filter lets a quiet watch notice an exited
        // pipe reader without waking up periodically or writing heartbeats.
        let pipe = fs::File::from(io::stdout().as_fd().try_clone_to_owned()?)
            .metadata()?
            .file_type()
            .is_fifo();
        let flags = libc::EV_ADD | libc::EV_CLEAR;
        let list = [
            libc::kevent {
                flags,
                ..event(libc::EVFILT_USER, 0)
            },
            libc::kevent {
                flags,
                ..event(libc::EVFILT_WRITE, libc::STDOUT_FILENO as usize)
            },
        ];
        // SAFETY: kqueue returns a new descriptor and kevent consumes only
        // the specified entries from list before it returns.
        unsafe {
            let fd = libc::kqueue();
            if fd < 0 {
                return Err(Error::last_os_error());
            }
            let queue = Arc::new(OwnedFd::from_raw_fd(fd));
            if libc::kevent(
                fd,
                list.as_ptr(),
                if pipe { 2 } else { 1 },
                null_mut(),
                0,
                null(),
            ) < 0
            {
                return Err(Error::last_os_error());
            }
            Ok(queue)
        }
    }
    unsafe extern "C" {
        fn dispatch_queue_create(label: *const c_char, attr: Ptr) -> Ptr;
        fn dispatch_release(queue: Ptr);
    }

    // Resolve only when starting a continuous watch. This keeps CoreFoundation
    // and FSEvents out of the process for short CLI calls and timed samples.
    fn unavailable() -> Error {
        Error::other(
            "Filesystem events unavailable. Try a local folder or timed samples with --count.",
        )
    }

    // Each field declares its C ABI once. Missing symbols fail startup
    // instead of quietly falling back to a permanent polling loop.
    macro_rules! framework_api {
        ($cf:ident, $fs:ident; $($field:ident: $lib:ident.$name:ident => $ty:ty),* $(,)?) => {
            struct Api { $($field: $ty,)* }
            fn api() -> io::Result<&'static Api> {
                static API: OnceLock<Option<Api>> = OnceLock::new();
                API.get_or_init(|| {
                    // SAFETY: fixed SDK install names and signatures from FSEvents.h,
                    // CFArray.h and CFString.h. Handles live for the whole process.
                    unsafe {
                        let flags = libc::RTLD_LOCAL | libc::RTLD_NOW;
                        let $cf = libc::dlopen(c"/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation".as_ptr(), flags);
                        let $fs = libc::dlopen(c"/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/FSEvents.framework/Versions/A/FSEvents".as_ptr(), flags);
                        if $cf.is_null() || $fs.is_null() { return None; }
                        $(
                            let address = libc::dlsym($lib,
                                concat!(stringify!($name), "\0").as_ptr().cast());
                            if address.is_null() { return None; }
                            let $field = std::mem::transmute::<Ptr, $ty>(address);
                        )*
                        Some(Api { $($field,)* })
                    }
                }).as_ref().ok_or_else(unavailable)
            }
        }
    }
    framework_api! {
        cf, fs;
        string: cf.CFStringCreateWithFileSystemRepresentation => unsafe extern "C" fn(Ptr, *const c_char) -> Ptr,
        array: cf.CFArrayCreate => unsafe extern "C" fn(Ptr, *const Ptr, isize, Ptr) -> Ptr,
        release: cf.CFRelease => unsafe extern "C" fn(Ptr),
        create: fs.FSEventStreamCreate => unsafe extern "C" fn(Ptr, Callback, *mut Context, Ptr, u64, f64, u32) -> Ptr,
        schedule: fs.FSEventStreamSetDispatchQueue => unsafe extern "C" fn(Ptr, Ptr),
        start: fs.FSEventStreamStart => unsafe extern "C" fn(Ptr) -> u8,
        stop: fs.FSEventStreamStop => unsafe extern "C" fn(Ptr),
        invalidate: fs.FSEventStreamInvalidate => unsafe extern "C" fn(Ptr),
        destroy: fs.FSEventStreamRelease => unsafe extern "C" fn(Ptr),
    }

    struct Stream {
        api: &'static Api,
        stream: Ptr,
        queue: Ptr,
        string: Ptr,
        array: Ptr,
        started: bool,
    }
    impl Drop for Stream {
        fn drop(&mut self) {
            // SAFETY: start schedules every non-null stream before returning.
            unsafe {
                if self.started {
                    (self.api.stop)(self.stream);
                }
                if !self.stream.is_null() {
                    (self.api.invalidate)(self.stream);
                    (self.api.destroy)(self.stream);
                }
                if !self.queue.is_null() {
                    dispatch_release(self.queue);
                }
                if !self.array.is_null() {
                    (self.api.release)(self.array);
                }
                if !self.string.is_null() {
                    (self.api.release)(self.string);
                }
            }
        }
    }
    impl Stream {
        fn start(path: &Path, signals: &Arc<OwnedFd>) -> io::Result<Self> {
            let api = api()?;
            let mut context = Context {
                version: 0,
                info: Arc::as_ptr(signals).cast_mut().cast(),
                retain,
                release,
                description: None,
            };
            let name = CString::new(path.as_os_str().as_encoded_bytes())?;
            let mut result = Self {
                api,
                stream: null_mut(),
                queue: null_mut(),
                string: null_mut(),
                array: null_mut(),
                started: false,
            };
            // SAFETY: hold both CF objects until destruction. IgnoreSelf
            // avoids rescan loops when terminal output is redirected. A
            // dropped batch or root change is also a request for a full walk.
            unsafe {
                result.string = (api.string)(null_mut(), name.as_ptr());
                if result.string.is_null() {
                    return Err(unavailable());
                }
                result.array = (api.array)(null_mut(), &result.string, 1, null_mut());
                result.queue = dispatch_queue_create(c"org.mcclean.watch".as_ptr(), null_mut());
                if result.array.is_null() || result.queue.is_null() {
                    return Err(unavailable());
                }
                const WATCH_ROOT: u32 = 4;
                const IGNORE_SELF: u32 = 8;
                result.stream = (api.create)(
                    null_mut(),
                    changed,
                    &mut context,
                    result.array,
                    u64::MAX,
                    0.3,
                    WATCH_ROOT | IGNORE_SELF,
                );
                if result.stream.is_null() {
                    return Err(unavailable());
                }
                (api.schedule)(result.stream, result.queue);
                result.started = (api.start)(result.stream) != 0;
                if !result.started {
                    return Err(unavailable());
                }
            }
            Ok(result)
        }
    }

    pub(super) struct Events {
        stream: Option<Stream>,
        signals: Arc<OwnedFd>,
    }

    impl Events {
        pub(super) fn start(path: &Path, continuous: bool) -> io::Result<Self> {
            let signals = notifications()?;
            let stream = continuous
                .then(|| Stream::start(path, &signals))
                .transpose()?;
            Ok(Self { stream, signals })
        }
        pub(super) fn wait(&self, next: Instant) -> io::Result<bool> {
            // Timed samples have a deadline even when there was no change.
            let mut pending = self.stream.is_none();
            loop {
                let mut signal = event(0, 0);
                let delay;
                let timeout = if pending {
                    let rest = next.saturating_duration_since(Instant::now());
                    if rest.is_zero() {
                        return Ok(true);
                    }
                    delay = libc::timespec {
                        tv_sec: rest.as_secs() as _,
                        tv_nsec: rest.subsec_nanos() as _,
                    };
                    &delay
                } else {
                    null()
                };
                // SAFETY: both signal and any deadline live across kevent.
                let n = unsafe {
                    libc::kevent(self.signals.as_raw_fd(), null(), 0, &mut signal, 1, timeout)
                };
                if n < 0 {
                    let err = Error::last_os_error();
                    if err.kind() == ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(err);
                }
                if n == 0 {
                    return Ok(true);
                }
                if signal.flags & libc::EV_EOF != 0 {
                    return Ok(false);
                }
                if signal.flags & libc::EV_ERROR != 0 {
                    return Err(unavailable());
                }
                pending |= signal.filter == libc::EVFILT_USER;
            }
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod native {
    use super::*;
    pub(super) struct Events;
    impl Events {
        pub(super) fn start(_: &Path, continuous: bool) -> io::Result<Self> {
            if !continuous {
                return Ok(Self);
            }
            Err(Error::other(
                "Continuous watch requires macOS. Use --count for timed samples.",
            ))
        }
        pub(super) fn wait(&self, next: Instant) -> io::Result<bool> {
            std::thread::sleep(next.saturating_duration_since(Instant::now()));
            Ok(true)
        }
    }
}
