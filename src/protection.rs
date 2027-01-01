//! Read local signature definitions at scan time. Never execute the input files.
use super::*;
use std::os::unix::fs::OpenOptionsExt;

const RULES: &str =
    "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.yara";
const LIMIT: u64 = 256 * 1024 * 1024;

#[derive(Clone, Copy, Debug, Default, Serialize)]
pub(super) struct Summary {
    pub(super) archives: u64,
    pub(super) members: u64,
    pub(super) unsupported: u64,
    pub(super) encrypted: u64,
    pub(super) limited: u64,
    pub(super) malformed: u64,
    pub(super) inaccessible: u64,
    pub(super) oversized: u64,
    pub(super) changed: u64,
    pub(super) failed: u64,
}

#[derive(Default)]
pub(super) struct Coverage(std::sync::Mutex<Summary>);
impl Coverage {
    fn totals(&self) -> std::sync::MutexGuard<'_, Summary> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub(super) fn summary(&self) -> Summary {
        *self.totals()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Skip {
    Unsupported,
    Encrypted,
    Limited,
    Malformed,
    Inaccessible,
    Oversized,
    Changed,
    Failed,
}

impl From<io::Error> for Skip {
    fn from(_: io::Error) -> Self {
        Self::Inaccessible
    }
}

// One reason per outer file, even if several archive members were skipped.
fn skip(scan: &Scan, reason: Skip) {
    scan.skipped();
    let mut totals = scan.coverage.totals();
    let count = match reason {
        Skip::Unsupported => &mut totals.unsupported,
        Skip::Encrypted => &mut totals.encrypted,
        Skip::Limited => &mut totals.limited,
        Skip::Malformed => &mut totals.malformed,
        Skip::Inaccessible => &mut totals.inaccessible,
        Skip::Oversized => &mut totals.oversized,
        Skip::Changed => &mut totals.changed,
        Skip::Failed => &mut totals.failed,
    };
    *count += 1;
}

fn compile() -> io::Result<yara::Rules> {
    let path = Path::new(RULES);
    let m = fs::metadata(path)?;
    if m.uid() != 0 || m.mode() & 0o022 != 0 || !m.is_file() {
        return Err(Error::other("Untrusted rule source"));
    }
    let rules = yara::Compiler::new()
        .map_err(Error::other)?
        .add_rules_file(path)
        .map_err(Error::other)?
        .compile_rules()
        .map_err(Error::other)?;
    if rules.get_rules().is_empty() {
        return Err(Error::other("Empty rules"));
    }
    Ok(rules)
}

pub(super) fn scan(scan: &Scan, root: &Path, since: i64) -> io::Result<Vec<Item>> {
    let rules = compile()?;
    scan.signatures
        .store(rules.get_rules().len() as u64, Relaxed);
    inspect(scan, root, since, &rules)
}

fn inspect(scan: &Scan, root: &Path, since: i64, rules: &yara::Rules) -> io::Result<Vec<Item>> {
    let meta = check_root(root)?;
    let device = meta.dev();
    let mut dirs = vec![if meta.is_file() {
        vec![root.to_path_buf()]
    } else {
        scan.children(root)?
    }];
    let mut findings = vec![];
    while let Some(entries) = dirs.pop() {
        for path in entries {
            let Ok(m) = fs::symlink_metadata(&path) else {
                skip(scan, Skip::Inaccessible);
                continue;
            };
            if m.dev() != device || placeholder(&m) || m.is_symlink() {
                skip(scan, Skip::Inaccessible);
                continue;
            }
            if m.is_dir() {
                match scan.children(&path) {
                    Ok(paths) => dirs.push(paths),
                    Err(_) => skip(scan, Skip::Inaccessible),
                }
                continue;
            }
            if !m.is_file() || m.ctime().max(m.mtime()) < since || m.len() == 0 {
                continue;
            }
            if m.len() > LIMIT {
                skip(scan, Skip::Oversized);
                continue;
            }
            check_file(scan, path, m, rules, &mut findings);
        }
    }
    Ok(findings)
}

// Handle a bounded list of file changes without walking the whole volume.
pub(super) fn batch(scan: &Scan) -> io::Result<Vec<Item>> {
    inspect_paths(scan, serde_json::from_reader(io::stdin())?, &compile()?)
}

// Line-delimited batches from the monitor. Rules live only for the current burst.
pub(super) fn stream() -> io::Result<()> {
    use std::io::{BufRead, Read, Write};
    let rules = compile()?;
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    loop {
        let mut line = Vec::new();
        if input
            .by_ref()
            .take(4 * 1024 * 1024)
            .read_until(b'\n', &mut line)?
            == 0
        {
            return Ok(());
        }
        if line.last() != Some(&b'\n') {
            return Err(Error::other("Truncated batch"));
        }
        let scan = Scan::default();
        let start = Instant::now();
        let items = inspect_paths(&scan, serde_json::from_slice(&line)?, &rules)?;
        serde_json::to_writer(
            &mut output,
            &Report {
                items,
                skipped: scan.skipped.load(Relaxed),
                visited: scan.visited.load(Relaxed),
                signatures: scan.signatures.load(Relaxed),
                reused: 0,
                protection: Some(scan.coverage.summary()),
                millis: start.elapsed().as_millis(),
            },
        )?;
        output.write_all(b"\n")?;
        output.flush()?;
    }
}

fn inspect_paths(scan: &Scan, paths: Vec<PathBuf>, rules: &yara::Rules) -> io::Result<Vec<Item>> {
    if paths.len() > 512 {
        return Err(Error::other("Batch too large"));
    }
    scan.signatures
        .store(rules.get_rules().len() as u64, Relaxed);
    let mut findings = vec![];
    for path in paths {
        let Ok(m) = check_root(&path) else {
            skip(scan, Skip::Inaccessible);
            continue;
        };
        if !m.is_file() || m.len() == 0 {
            skip(scan, Skip::Inaccessible);
            continue;
        }
        if m.len() > LIMIT {
            skip(scan, Skip::Oversized);
            continue;
        }
        check_file(scan, path, m, rules, &mut findings);
    }
    Ok(findings)
}

fn check_file(
    scan: &Scan,
    path: PathBuf,
    m: fs::Metadata,
    rules: &yara::Rules,
    findings: &mut Vec<Item>,
) {
    let matches = (|| -> Result<Vec<String>, Skip> {
        #[cfg(target_os = "macos")]
        let nofollow = libc::O_NOFOLLOW_ANY;
        #[cfg(not(target_os = "macos"))]
        let nofollow = libc::O_NOFOLLOW;
        let fd = fs::OpenOptions::new()
            .read(true)
            .custom_flags(nofollow | libc::O_NONBLOCK)
            .open(&path)?;
        let fresh = fd.metadata()?;
        if !fresh.is_file()
            || placeholder(&fresh)
            || fresh.ino() != m.ino()
            || fresh.dev() != m.dev()
            || fresh.len() != m.len()
            || (fresh.ctime(), fresh.ctime_nsec()) != (m.ctime(), m.ctime_nsec())
        {
            return Err(Skip::Changed);
        }
        let mut hits: Vec<String> = rules
            .scan_fd(&fd, 10)
            .map_err(|_| Skip::Failed)?
            .into_iter()
            .map(|h| h.identifier.to_owned())
            .collect();
        #[cfg(target_os = "macos")]
        let partial = archive::inspect(&path, &fd, m.len(), rules, &mut hits, &scan.coverage);
        let end = fd.metadata()?;
        if (end.ctime(), end.ctime_nsec()) != (m.ctime(), m.ctime_nsec()) {
            return Err(Skip::Changed);
        }
        #[cfg(target_os = "macos")]
        if let Err(reason) = partial {
            skip(scan, reason);
        }
        Ok(hits)
    })();
    match matches {
        Ok(hits) if hits.is_empty() => scan.visit(),
        Ok(hits) => {
            if let Some(mut item) = scan.measured_item(&path, &hits.join(", "), m) {
                // Inspect matches inside bundles in Finder instead of removing one component.
                if path
                    .ancestors()
                    .any(|p| matches!(extension(p).as_str(), "app" | "bundle" | "framework"))
                {
                    item.complete = false
                }
                findings.push(item);
            }
        }
        Err(reason) => skip(scan, reason),
    }
}
// The archive parser sees only a bounded snapshot of the already-open file.
// No member path is interpreted as a filesystem path. Only ZIP and plain TAR
// readers are registered with libarchive. Gzip uses a bounded, in-memory reader.
#[cfg(target_os = "macos")]
mod archive {
    use super::*;
    use std::ffi::{c_char, c_int, c_void};
    use std::os::unix::fs::FileExt;
    use std::time::Duration;

    const INPUT: usize = 8 << 20;
    const MEMBER: usize = 4 << 20;
    const TOTAL: usize = 16 << 20;
    const ENTRIES: usize = 128;
    const RATIO: usize = 40;
    const BUDGET: Duration = Duration::from_secs(3);
    const EOF: c_int = 1;

    type Pointer = *mut c_void;
    // Loading libarchive eagerly pulls its dependencies into every invocation
    // of the scanner, even for a simple size query. Resolve the system library
    // once on first archive use. A missing API makes this inspection partial.
    macro_rules! archive_api {
        ($(fn $name:ident($($arg:ident: $ty:ty),*) -> $ret:ty;)+) => {
            struct ArchiveApi {
                $($name: unsafe extern "C" fn($($ty),*) -> $ret,)+
            }

            fn archive_api() -> Option<&'static ArchiveApi> {
                static API: std::sync::OnceLock<Option<ArchiveApi>> = std::sync::OnceLock::new();
                API.get_or_init(|| {
                    // SAFETY: use the fixed system install name and C ABI from
                    // archive.h and archive_entry.h. Keep the handle open for
                    // the lifetime of these function pointers, including Drop.
                    unsafe {
                        let library = libc::dlopen(
                            c"/usr/lib/libarchive.2.dylib".as_ptr(),
                            libc::RTLD_LOCAL | libc::RTLD_NOW,
                        );
                        if library.is_null() { return None; }
                        $(
                            let address = libc::dlsym(
                                library, concat!(stringify!($name), "\0").as_ptr().cast(),
                            );
                            if address.is_null() {
                                libc::dlclose(library);
                                return None;
                            }
                            let $name = std::mem::transmute::<Pointer,
                                unsafe extern "C" fn($($ty),*) -> $ret>(address);
                        )+
                        Some(ArchiveApi { $($name,)+ })
                    }
                }).as_ref()
            }
        };
    }

    archive_api! {
        fn archive_read_new() -> Pointer;
        fn archive_read_free(reader: Pointer) -> c_int;
        fn archive_read_support_format_zip_streamable(reader: Pointer) -> c_int;
        fn archive_read_support_format_tar(reader: Pointer) -> c_int;
        fn archive_read_open_memory(reader: Pointer, data: *const c_void, length: usize) -> c_int;
        fn archive_read_next_header(reader: Pointer, entry: *mut Pointer) -> c_int;
        fn archive_read_header_position(reader: Pointer) -> i64;
        fn archive_entry_filetype(entry: Pointer) -> libc::mode_t;
        fn archive_entry_size_is_set(entry: Pointer) -> c_int;
        fn archive_entry_size(entry: Pointer) -> i64;
        fn archive_entry_is_encrypted(entry: Pointer) -> c_int;
        fn archive_entry_hardlink(entry: Pointer) -> *const c_char;
        fn archive_entry_sparse_count(entry: Pointer) -> c_int;
        fn archive_read_data(reader: Pointer, data: Pointer, length: usize) -> isize;
    }

    struct Reader(Pointer, &'static ArchiveApi);
    impl Drop for Reader {
        fn drop(&mut self) {
            // SAFETY: Reader owns one successful archive_read_new allocation.
            unsafe { (self.1.archive_read_free)(self.0) };
        }
    }

    #[derive(Clone, Copy, Debug, Eq, PartialEq)]
    enum Format {
        Zip,
        Tar,
        Gzip,
        Unsupported,
    }

    impl Format {
        fn identify(prefix: &[u8]) -> Option<Self> {
            match prefix {
                [b'P', b'K', 3, 4, ..] | [b'P', b'K', 5, 6, ..] => Some(Self::Zip),
                [0x1f, 0x8b, 8, ..] => Some(Self::Gzip),
                _ if prefix.get(257..262) == Some(b"ustar") => Some(Self::Tar),
                _ if prefix.starts_with(b"7z\xbc\xaf'\x1c")
                    || prefix.starts_with(b"Rar!\x1a\x07")
                    || prefix.starts_with(b"\xfd7zXZ\x00")
                    || prefix.starts_with(b"\x28\xb5\x2f\xfd")
                    || prefix.starts_with(b"xar!")
                    || matches!(prefix, [b'B', b'Z', b'h', b'1'..=b'9', ..]) =>
                {
                    Some(Self::Unsupported)
                }
                _ => None,
            }
        }

        // Use the suffix as a fallback to flag malformed, unsupported and old
        // TAR variants. Never use untrusted archive member names as paths.
        fn suffix(path: &Path) -> Option<Self> {
            match extension(path).as_str() {
                "zip" | "jar" | "docx" | "xlsx" | "pptx" | "docm" | "xlsm" | "pptm" | "odt"
                | "ods" | "odp" | "epub" | "xpi" | "war" | "apk" | "ipa" => Some(Self::Zip),
                "tar" => Some(Self::Tar),
                "gz" | "tgz" | "svgz" => Some(Self::Gzip),
                "7z" | "rar" | "bz2" | "tbz" | "tbz2" | "xz" | "txz" | "zst" | "xar" | "pkg"
                | "dmg" => Some(Self::Unsupported),
                _ => None,
            }
        }
    }

    // Streamable ZIP reads do not verify the central directory. Require a
    // matching end record and declared count before treating a scan as complete.
    fn zip_count(input: &[u8]) -> Result<usize, Skip> {
        let trailer = &input[input.len().saturating_sub(22 + u16::MAX as usize)..];
        let offset = trailer
            .windows(4)
            .rposition(|s| s == b"PK\x05\x06")
            .ok_or(Skip::Malformed)?;
        let end = &trailer[offset..];
        if end.len() < 22 {
            return Err(Skip::Malformed);
        }
        let pair = |at: usize| u16::from_le_bytes([end[at], end[at + 1]]) as usize;
        let count = pair(10);
        if pair(4) != 0 || pair(6) != 0 || pair(8) != count {
            return Err(Skip::Unsupported);
        }
        if pair(20) + 22 != end.len() {
            return Err(Skip::Malformed);
        }
        Ok(count)
    }

    pub(super) fn inspect(
        path: &Path,
        fd: &fs::File,
        len: u64,
        rules: &yara::Rules,
        hits: &mut Vec<String>,
        coverage: &Coverage,
    ) -> Result<(), Skip> {
        let len = usize::try_from(len).map_err(|_| Skip::Limited)?;
        let mut header = [0; 262];
        let header = &mut header[..len.min(262)];
        fd.read_exact_at(header, 0)?;
        let Some(format) = Format::identify(header).or_else(|| Format::suffix(path)) else {
            return Ok(());
        };
        coverage.totals().archives += 1;
        if format == Format::Unsupported {
            return Err(Skip::Unsupported);
        }
        if len > INPUT {
            return Err(Skip::Limited);
        }
        let mut inspection = Inspection::new(rules, hits);
        let mut input = vec![0; len];
        input[..header.len()].copy_from_slice(header);
        fd.read_exact_at(&mut input[header.len()..], header.len() as u64)?;
        let result = inspection.read(&input, format, 0);
        coverage.totals().members += inspection.members;
        result
    }

    // All levels of one outer file share one deadline, entry count and byte
    // budget. A child can spend only its own expansion allowance or what is
    // left of its parent's, whichever is smaller.
    struct Inspection<'a> {
        rules: &'a yara::Rules,
        hits: &'a mut Vec<String>,
        members: u64,
        entries: usize,
        remaining: usize,
        deadline: Instant,
    }

    impl<'a> Inspection<'a> {
        fn new(rules: &'a yara::Rules, hits: &'a mut Vec<String>) -> Self {
            Self {
                rules,
                hits,
                members: 0,
                entries: ENTRIES,
                remaining: TOTAL,
                deadline: Instant::now() + BUDGET,
            }
        }

        fn check_time(&self) -> Result<(), Skip> {
            if Instant::now() >= self.deadline {
                return Err(Skip::Limited);
            }
            Ok(())
        }

        fn read(&mut self, input: &[u8], format: Format, depth: u8) -> Result<(), Skip> {
            self.check_time()?;
            if depth >= 2 {
                return Err(Skip::Limited);
            }
            let reserve = self.remaining.saturating_sub(input.len() * RATIO);
            self.remaining -= reserve;
            let result = match format {
                Format::Unsupported => Err(Skip::Unsupported),
                Format::Gzip => self.gzip(input, depth),
                Format::Zip | Format::Tar => self.container(input, format == Format::Zip, depth),
            };
            self.remaining += reserve;
            result
        }

        fn member(&mut self, bytes: &[u8], depth: u8) -> Result<(), Skip> {
            if bytes.is_empty() {
                return Ok(());
            }
            self.check_time()?;
            for hit in self.rules.scan_mem(bytes, 1).map_err(|_| Skip::Failed)? {
                let label = format!("Archive · {}", hit.identifier);
                if !self.hits.contains(&label) {
                    self.hits.push(label);
                }
            }
            self.members += 1;
            if let Some(format) = Format::identify(bytes) {
                self.read(bytes, format, depth + 1)?;
            }
            Ok(())
        }

        // Independently bound actual expansion, including inputs with a false
        // size or no size. Ask for one extra byte to force end/CRC checks.
        fn payload(
            &mut self,
            buffer: &mut Vec<u8>,
            expected: Option<usize>,
            mut next: impl FnMut(&mut [u8]) -> Result<usize, Skip>,
        ) -> Result<(), Skip> {
            let limit = self.remaining.min(MEMBER);
            if expected.is_some_and(|n| n > limit) {
                return Err(Skip::Limited);
            }
            let max = expected.unwrap_or(limit);
            buffer.clear();
            let mut used = 0;
            loop {
                self.check_time()?;
                if used == max {
                    // Don't grow a full 4 MiB buffer just to probe for EOF.
                    if next(&mut [0])? == 0 {
                        break;
                    }
                    return Err(if expected.is_some() {
                        Skip::Malformed
                    } else {
                        Skip::Limited
                    });
                }
                let end = max.min(used + (64 << 10));
                buffer.resize(end, 0);
                let n = next(&mut buffer[used..])?;
                if n == 0 {
                    break;
                }
                // Charge as we go, including for a nested stream whose CRC
                // or final size fails verification after earlier chunks.
                self.remaining -= n;
                used += n;
            }
            if expected.is_some_and(|size| size != used) {
                return Err(Skip::Malformed);
            }
            buffer.truncate(used);
            Ok(())
        }

        fn gzip(&mut self, input: &[u8], depth: u8) -> Result<(), Skip> {
            use std::io::Read;
            self.entries = self.entries.checked_sub(1).ok_or(Skip::Limited)?;
            let mut decoder = flate2::bufread::GzDecoder::new(input);
            let mut bytes = vec![];
            self.payload(&mut bytes, None, |chunk| {
                decoder.read(chunk).map_err(|_| Skip::Malformed)
            })?;
            self.member(&bytes, depth)?;
            if !decoder.into_inner().is_empty() {
                return Err(Skip::Unsupported);
            }
            Ok(())
        }

        fn container(&mut self, input: &[u8], zip: bool, depth: u8) -> Result<(), Skip> {
            let count = if zip {
                let count = zip_count(input)?;
                if count > self.entries {
                    return Err(Skip::Limited);
                }
                Some(count)
            } else {
                if !input.len().is_multiple_of(512) || !input.ends_with(&[0; 1024]) {
                    return Err(Skip::Malformed);
                }
                None
            };
            let api = archive_api().ok_or(Skip::Failed)?;
            let mut buffer = Vec::<u8>::new();
            let mut result = Ok(());
            // SAFETY: input is borrowed without mutation until the reader is dropped.
            // Each entry belongs to the reader and is used only before its next header.
            // All writable pointer ranges are initialized slices of the specified size.
            unsafe {
                let ptr = (api.archive_read_new)();
                if ptr.is_null() {
                    return Err(Skip::Failed);
                }
                let _reader = Reader(ptr, api);
                let ok = if zip {
                    (api.archive_read_support_format_zip_streamable)(ptr)
                } else {
                    (api.archive_read_support_format_tar)(ptr)
                };
                if ok != 0 {
                    return Err(Skip::Failed);
                }
                if (api.archive_read_open_memory)(ptr, input.as_ptr().cast(), input.len()) != 0 {
                    return Err(Skip::Malformed);
                }
                for i in 0..=ENTRIES {
                    self.check_time()?;
                    let mut entry = std::ptr::null_mut();
                    let status = (api.archive_read_next_header)(ptr, &mut entry);
                    if status == EOF {
                        if count.is_some_and(|n| n != i) {
                            return Err(Skip::Malformed);
                        }
                        return result;
                    }
                    if status != 0 || entry.is_null() {
                        return Err(Skip::Malformed);
                    }
                    self.entries = self.entries.checked_sub(1).ok_or(Skip::Limited)?;
                    if (api.archive_entry_is_encrypted)(entry) != 0 {
                        return Err(Skip::Encrypted);
                    }
                    if !(api.archive_entry_hardlink)(entry).is_null()
                        || (api.archive_entry_sparse_count)(entry) != 0
                    {
                        return Err(Skip::Unsupported);
                    }
                    if zip {
                        // Other codecs may reserve oversized dictionaries.
                        let position = usize::try_from((api.archive_read_header_position)(ptr))
                            .map_err(|_| Skip::Malformed)?;
                        let local = input
                            .get(position..)
                            .and_then(|tail| tail.get(..10))
                            .ok_or(Skip::Malformed)?;
                        if !local.starts_with(b"PK\x03\x04") {
                            return Err(Skip::Malformed);
                        }
                        if local[6] & 1 != 0 {
                            return Err(Skip::Encrypted);
                        }
                        if !matches!(&local[8..10], [0, 0] | [8, 0]) {
                            return Err(Skip::Unsupported);
                        }
                    }
                    let kind = (api.archive_entry_filetype)(entry);
                    let size = if (api.archive_entry_size_is_set)(entry) != 0 {
                        Some(
                            usize::try_from((api.archive_entry_size)(entry))
                                .map_err(|_| Skip::Malformed)?,
                        )
                    } else {
                        // ZIP data descriptors can follow the payload. The
                        // stream is still subject to the actual byte limit.
                        None
                    };
                    if kind == libc::S_IFDIR && size == Some(0) {
                        continue;
                    }
                    if kind != libc::S_IFREG || (size.is_none() && !zip) {
                        return Err(Skip::Unsupported);
                    }
                    self.payload(&mut buffer, size, |chunk| {
                        usize::try_from((api.archive_read_data)(
                            ptr,
                            chunk.as_mut_ptr().cast(),
                            chunk.len(),
                        ))
                        .map_err(|_| Skip::Malformed)
                    })?;
                    // A partial nested scan need not hide later sibling matches.
                    if let Err(reason) = self.member(&buffer, depth) {
                        result = result.and(Err(reason));
                    }
                }
            }
            Err(Skip::Limited)
        }
    }

    #[cfg(test)]
    #[test]
    fn expired_budget_stops_before_reading_a_member() {
        let rules = yara::Compiler::new()
            .unwrap()
            .add_rules_str("rule Empty { condition: true }")
            .unwrap()
            .compile_rules()
            .unwrap();
        let mut hits = vec![];
        let mut inspection = Inspection::new(&rules, &mut hits);
        inspection.deadline = Instant::now();
        assert_eq!(
            inspection.read(&[0; 1024], Format::Tar, 0),
            Err(Skip::Limited)
        );
    }

    #[cfg(test)]
    #[test]
    fn a_failed_nested_stream_does_not_refund_expanded_bytes() {
        let rules = yara::Compiler::new()
            .unwrap()
            .add_rules_str("rule Empty { condition: true }")
            .unwrap()
            .compile_rules()
            .unwrap();
        let mut hits = vec![];
        let mut inspection = Inspection::new(&rules, &mut hits);
        inspection.remaining = 16;
        let mut buffer = vec![];
        let mut reads = [Ok(12), Err(Skip::Malformed)].into_iter();
        let result = inspection.payload(&mut buffer, None, |_| reads.next().unwrap());
        assert_eq!(result, Err(Skip::Malformed));
        assert_eq!(inspection.remaining, 4);
        assert_eq!(
            inspection.payload(&mut buffer, Some(5), |_| unreachable!()),
            Err(Skip::Limited)
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn harmless_custom_rule_detects_only_matching_data() {
        let rules = yara::Compiler::new()
            .unwrap()
            .add_rules_str(r#"rule Fixture { strings: $a = "mcclean-test-marker" condition: $a }"#)
            .unwrap()
            .compile_rules()
            .unwrap();
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().canonicalize().unwrap();
        fs::write(p.join("ordinary"), "ordinary input").unwrap();
        fs::write(p.join(".hidden"), "mcclean-test-marker").unwrap();
        std::os::unix::fs::symlink(p.join(".hidden"), p.join("link")).unwrap();
        let scan = Scan::default();
        let result = inspect(&scan, &p, 0, &rules).unwrap();
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].kind, "Fixture");
        assert_eq!(scan.visited.load(Relaxed), 2);
        assert_eq!(scan.skipped.load(Relaxed), 1);
        assert!(inspect(&scan, &p, i64::MAX, &rules).unwrap().is_empty());
    }

    #[test]
    fn replaced_file_cannot_inherit_an_earlier_scan_record() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().canonicalize().unwrap().join("input");
        fs::write(&path, "original").unwrap();
        let meta = fs::symlink_metadata(&path).unwrap();
        fs::rename(&path, path.with_extension("old")).unwrap();
        fs::write(&path, "replaced").unwrap();
        let rules = yara::Compiler::new()
            .unwrap()
            .add_rules_str("rule Marker { condition: true }")
            .unwrap()
            .compile_rules()
            .unwrap();
        let scan = Scan::default();
        let mut items = vec![];
        check_file(&scan, path, meta, &rules, &mut items);
        assert!(items.is_empty());
        assert_eq!(scan.coverage.summary().changed, 1);
        assert_eq!(scan.skipped.load(Relaxed), 1);
    }
    #[cfg(target_os = "macos")]
    mod archive_tests {
        use super::*;

        // A single DEFLATE entry with the same harmless text as the outer test.
        const FIXTURE: &[u8] =
            b"PK\x03\x04\x14\x00\x00\x00\x08\x00\x00\x00\x21\x00\x6a\x4a\x78\x22\
          \x15\x00\x00\x00\x13\x00\x00\x00\x0a\x00\x00\x00sample.txt\
          \xcb\x4d\x4e\xce\x49\x4d\xcc\xd3\x2d\x49\x2d\x2e\xd1\xcd\x4d\x2c\xca\x4e\x2d\x02\x00\
          PK\x01\x02\x14\x03\x14\x00\x00\x00\x08\x00\x00\x00\x21\x00\x6a\x4a\x78\x22\
          \x15\x00\x00\x00\x13\x00\x00\x00\x0a\x00\x00\x00\x00\x00\x00\x00\x00\x00\
          \x00\x00\x80\x01\x00\x00\x00\x00sample.txtPK\x05\x06\x00\x00\x00\x00\x01\x00\
          \x01\x00\x38\x00\x00\x00\x3d\x00\x00\x00\x00\x00";

        fn rules() -> yara::Rules {
            yara::Compiler::new().unwrap()
                .add_rules_str(r#"rule Member { strings: $a = "mcclean-test-marker" condition: filesize == 19 and $a }"#)
                .unwrap().compile_rules().unwrap()
        }

        fn gzip(bytes: &[u8]) -> Vec<u8> {
            use std::io::Write;
            let mut writer = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
            writer.write_all(bytes).unwrap();
            writer.finish().unwrap()
        }

        #[test]
        fn renamed_archives_and_nested_members_match_without_claiming_deeper_coverage() {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().canonicalize().unwrap();
            let rules = rules();
            for (name, data, members, limited) in [
                ("renamed.bin", FIXTURE.to_vec(), 1, 0),
                ("backup", gzip(FIXTURE), 2, 0),
                ("deep.gz", gzip(&gzip(FIXTURE)), 2, 1),
            ] {
                let path = root.join(name);
                fs::write(&path, data).unwrap();
                let scan = Scan::default();
                let found = inspect(&scan, &path, 0, &rules).unwrap();
                let summary = scan.coverage.summary();
                assert_eq!(summary.archives, 1);
                assert_eq!(summary.members, members);
                assert_eq!(summary.limited, limited);
                assert_eq!(scan.skipped.load(Relaxed), limited);
                if limited == 0 {
                    assert_eq!(found[0].kind, "Archive · Member");
                    assert_eq!(found[0].path, path);
                } else {
                    assert!(found.is_empty());
                }
            }
            assert_eq!(fs::read_dir(root).unwrap().count(), 3);
        }

        #[test]
        fn compressed_streams_enforce_crc_ratio_and_single_stream_limits() {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().canonicalize().unwrap();
            let data = gzip(b"mcclean-test-marker");
            let mut corrupt = data.clone();
            let crc = data.len() - 8;
            corrupt[crc] ^= 1;
            fs::write(root.join("bad.gz"), corrupt).unwrap();
            fs::write(root.join("large.gz"), gzip(&vec![0; 256 << 10])).unwrap();
            let path = root.join("multiple.gz");
            fs::write(&path, [&data[..], &data[..]].concat()).unwrap();
            let scan = Scan::default();
            let found = inspect(&scan, &root, 0, &rules()).unwrap();
            assert_eq!(scan.skipped.load(Relaxed), 3);
            let summary = scan.coverage.summary();
            assert_eq!(summary.malformed, 1);
            assert_eq!(summary.limited, 1);
            assert_eq!(summary.unsupported, 1);
            assert_eq!(summary.members, 1);
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].path, path);
        }

        #[test]
        fn streamed_zip_with_a_size_descriptor_is_read_within_limits() {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().canonicalize().unwrap();
            let mut zip = FIXTURE.to_vec();
            // Move CRC and sizes from local header to trailing descriptor.
            let central = 61;
            zip[6] |= 8;
            zip[central + 8] |= 8;
            zip[14..26].fill(0);
            let offset = zip.len() - 6;
            zip[offset..offset + 4].copy_from_slice(&77u32.to_le_bytes());
            zip.splice(central..central, [b"PK\x07\x08", &FIXTURE[14..26]].concat());
            fs::write(root.join("example.docm"), zip).unwrap();
            let scan = Scan::default();
            let found = inspect(&scan, &root, 0, &rules()).unwrap();
            assert_eq!(
                scan.skipped.load(Relaxed),
                0,
                "{:?}",
                scan.coverage.summary()
            );
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].kind, "Archive · Member");
        }

        #[test]
        fn compressed_zip_reports_only_the_container() {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().canonicalize().unwrap();
            let path = root.join("Sample.ZIP");
            fs::write(&path, FIXTURE).unwrap();
            let scan = Scan::default();
            let found = inspect(&scan, &root, 0, &rules()).unwrap();
            assert_eq!(scan.skipped.load(Relaxed), 0);
            assert_eq!(scan.visited.load(Relaxed), 1);
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].kind, "Archive · Member");
            assert_eq!(found[0].path, path);
            assert_eq!(fs::read_dir(&root).unwrap().count(), 1);
            assert_eq!(fs::read(&path).unwrap(), FIXTURE);
        }

        #[test]
        fn malformed_encrypted_and_unsupported_archives_are_counted() {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().canonicalize().unwrap();
            fs::write(root.join("damaged.zip"), &FIXTURE[..60]).unwrap();
            let mut encrypted = FIXTURE.to_vec();
            encrypted[6] |= 1;
            fs::write(root.join("locked.zip"), encrypted).unwrap();
            let mut excessive = FIXTURE.to_vec();
            excessive[22..26].copy_from_slice(&1_000_000u32.to_le_bytes());
            fs::write(root.join("too-large.zip"), excessive).unwrap();
            fs::write(root.join("example.rar"), "mcclean-test-marker").unwrap();
            let scan = Scan::default();
            let found = inspect(&scan, &root, 0, &rules()).unwrap();
            assert_eq!(scan.skipped.load(Relaxed), 4);
            let summary = scan.coverage.summary();
            assert_eq!(summary.encrypted, 1);
            assert_eq!(summary.malformed, 1);
            assert_eq!(summary.limited, 1);
            assert_eq!(summary.unsupported, 1);
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].kind, "Member");
        }

        #[test]
        fn tar_payloads_are_scanned_without_member_paths() {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().canonicalize().unwrap();
            let mut tar = vec![0u8; 2048];
            tar[..10].copy_from_slice(b"sample.txt");
            tar[100..108].copy_from_slice(b"0000600\0");
            tar[124..136].copy_from_slice(b"00000000023\0");
            tar[148..156].fill(b' ');
            tar[156] = b'0';
            tar[257..263].copy_from_slice(b"ustar\0");
            tar[263..265].copy_from_slice(b"00");
            let checksum: u64 = tar[..512].iter().map(|&v| v as u64).sum();
            tar[148..156].copy_from_slice(format!("{checksum:06o}\0 ").as_bytes());
            tar[512..531].copy_from_slice(b"mcclean-test-marker");
            fs::write(root.join("sample.tar"), &tar).unwrap();
            fs::write(root.join("sample.tgz"), gzip(&tar)).unwrap();
            let scan = Scan::default();
            let found = inspect(&scan, &root, 0, &rules()).unwrap();
            assert_eq!(scan.skipped.load(Relaxed), 0);
            assert_eq!(scan.coverage.summary().members, 3);
            assert_eq!(found.len(), 2);
            assert_eq!(found[0].kind, "Archive · Member");
            assert_eq!(fs::read_dir(&root).unwrap().count(), 2);
        }
    }
}
