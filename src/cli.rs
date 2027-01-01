//! CLI and private desktop scanner protocol. Public scans always have a bounded page.
use super::*;
use serde_json::json;
use std::{
    cmp::{Ordering, Reverse},
    collections::BinaryHeap,
    ffi::OsString,
    io::{BufWriter, IsTerminal, Write},
    process::{Command, ExitCode, Stdio},
};

const VERSION: &str = env!("CARGO_PKG_VERSION");
const SCHEMA: u32 = 1;
const DEFAULT_LIMIT: usize = 100;
const MAX_INPUT: u64 = 16 * 1024 * 1024;

pub(crate) fn verify_input(input: impl io::Read) -> io::Result<Vec<Item>> {
    use io::Read;
    use serde::de::{Deserializer, SeqAccess, Visitor};

    struct Items;
    impl<'de> Visitor<'de> for Items {
        type Value = Vec<Item>;
        fn expecting(&self, formatter: &mut std::fmt::Formatter) -> std::fmt::Result {
            formatter.write_str("an array of up to 10000 items")
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
            let mut items = Vec::new();
            while let Some(item) = seq.next_element::<Item>()? {
                if items.len() >= MAX_WINDOW {
                    return Err(serde::de::Error::custom("Too many verification items"));
                }
                items.push(item);
            }
            Ok(items)
        }
    }
    let mut bytes = Vec::new();
    input.take(MAX_INPUT + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_INPUT {
        return Err(usage("Verification input exceeds 16 MiB"));
    }
    let mut reader = serde_json::Deserializer::from_slice(&bytes);
    let rows = reader
        .deserialize_seq(Items)
        .map_err(|_| usage("Expected an array of up to 10000 scan items"))?;
    reader
        .end()
        .map_err(|_| usage("Unexpected data after verification items"))?;
    Ok(rows)
}
const MAX_WINDOW: usize = 10_000;

pub(crate) const COMMANDS: &[(&str, &str, &str)] = &[
    (
        "smart",
        "",
        "Cleanup suggestions plus installers and large downloads",
    ),
    (
        "cleanup",
        "",
        "Caches, logs, Xcode builds and device symbols",
    ),
    (
        "space",
        "FOLDER",
        "Measure the immediate children of a folder",
    ),
    (
        "snapshot",
        "FOLDER",
        "Summarize the largest 512 children and the remaining bytes",
    ),
    (
        "search",
        "FOLDER",
        "Find regular files by relative path with --query",
    ),
    (
        "large",
        "FOLDER",
        "Large files, default minimum 50,000,000 bytes",
    ),
    (
        "duplicates",
        "FOLDER",
        "Group identical local files by SHA-256",
    ),
    (
        "developer",
        "FOLDER",
        "Recognized build products and dependency folders",
    ),
    ("models", "", "Local model caches"),
    (
        "cloud",
        "FOLDER",
        "Downloaded and online-only files in a synced folder",
    ),
    (
        "cloud-duplicates",
        "FOLDER",
        "Duplicates among downloaded cloud files",
    ),
    ("malware", "PATH", "Inspect files with local XProtect rules"),
    ("apps", "", "Installed application bundles"),
    (
        "related",
        "BUNDLE_ID",
        "Exact related paths for a bundle identifier",
    ),
    ("startup", "", "Launch agents and daemons"),
    (
        "verify",
        "",
        "Recheck an array of previously returned items on stdin",
    ),
];

const OPTIONS: &str = "  --json            Versioned JSON for scripts and agents, including errors
  --text            Human-readable output, also when piped
  --limit N         Rows to return (default 100, 0 for totals)
  --offset N        Rows to skip (offset + limit at most 10000)
  --query TEXT      Case-insensitive path substring, required for search
  --kind TEXT       Exact category, ignoring case
  --min-bytes N     Inclusive size floor for search, large, duplicates and cloud scans
  --since N         Unix seconds for malware scans
  --version, -V     Show the installed version
  --help, -h        Show this guide

Examples
  mcclean search . --query .zip --limit 10
  mcclean developer ~/Projects --json --query target
  mcclean schema --json

Piped scans use bounded JSON by default. Use --text for a human-readable pipe.
Snapshot has its own fixed limit.
Sizes are logical bytes. Review incomplete results and skipped paths.";

fn uses_size(mode: &str) -> bool {
    matches!(
        mode,
        "large" | "search" | "duplicates" | "cloud" | "cloud-duplicates"
    )
}

pub(crate) fn schema() -> serde_json::Value {
    let mut entries: Vec<_> = COMMANDS.iter().map(|&(name, arg, description)| {
        let mut flags = vec!["--json", "--text"];
        if name != "snapshot" {
            flags.extend(["--query", "--kind", "--limit", "--offset"]);
        }
        if uses_size(name) {
            flags.push("--min-bytes");
        }
        if name == "malware" {
            flags.push("--since");
        }
        json!({
            "name": name, "description": description, "read_only": true,
            "arguments": if arg.is_empty() { vec![] } else { vec![arg] },
            "flags": flags, "required_flags": if name == "search" { vec!["--query"] } else { vec![] },
            "stdin": if name == "verify" { "items[]" } else { "none" },
            "output": if name == "snapshot" { "snapshot" } else { "report" }
        })
    }).collect();
    commands::extend_schema(&mut entries);
    json!({
        "ok": true, "schema_version": SCHEMA, "version": VERSION, "command": "schema",
        "read_only": false, "commands": entries, "headless":true, "mutating_commands":["clean","config","tui"],
        "verify_max_items":MAX_WINDOW,"verify_max_bytes":MAX_INPUT,
        "optional_report":["protection","verification"], "default_limit": DEFAULT_LIMIT,
        "max_offset_plus_limit": MAX_WINDOW, "exit_codes": {"0":"success", "1":"runtime", "2":"usage"},
        "flag_values": {
            "--json": null, "--text": null, "--query": "path substring", "--kind": "exact category",
            "--offset": "unsigned integer", "--limit": "unsigned integer",
            "--min-bytes": "unsigned bytes", "--since": "unsigned Unix seconds",
            "--developer":"folder", "--apply":"reviewed item ID (repeatable)",
            "--folder":"folder", "--engine":"clamav", "--source":"all | brew | npm | standalone",
            "--interval":"seconds", "--threshold":"bytes", "--count":"positive integer",
            "--all": null, "--paths": null, "--updates": null, "--dry-run": null,
            "--interactive": null, "--yes": null, "--once": null
        },
        "report":["matched", "matched_bytes", "returned", "offset", "truncated", "visited", "skipped", "millis", "signatures", "reused", "items"],
        "item":["path","kind","bytes","modified","directory","complete","token","identity","group"],
        "optional_item":["reusable"],
        "snapshot":["entries","other","omitted","visited","skipped"],
        "error":["code","message"]
    })
}

#[derive(PartialEq)]
enum Format {
    Legacy,
    Json,
    Text,
}

struct Options {
    args: Vec<String>,
    format: Format,
    min: u64,
    since: i64,
    query: Option<String>,
    kind: Option<String>,
    offset: usize,
    limit: usize,
}

fn usage(message: impl Into<String>) -> Error {
    Error::new(ErrorKind::InvalidInput, message.into())
}

impl Options {
    fn parse(arguments: Vec<OsString>, helper: bool) -> io::Result<Self> {
        let mut args = Vec::new();
        let mut flags = std::collections::BTreeMap::new();
        let mut input = arguments.into_iter().map(|arg| {
            arg.into_string()
                .map_err(|_| usage("Arguments must be UTF-8"))
        });
        while let Some(arg) = input.next() {
            let arg = arg?;
            let key = match arg.as_str() {
                "--" => {
                    for value in input {
                        args.push(value?);
                    }
                    break;
                }
                "-V" => "--version",
                "-h" => "--help",
                flag => flag,
            };
            let value = match key {
                "--json" | "--text" | "--version" | "--help" => String::new(),
                "--query" | "--kind" | "--limit" | "--offset" | "--min-bytes" | "--since" => input
                    .next()
                    .transpose()?
                    .filter(|s| !s.trim().is_empty() && !s.starts_with("--"))
                    .ok_or_else(|| usage(format!("Expected a value for {key}")))?,
                _ if key.starts_with('-') => return Err(usage(format!("Unknown flag {key}"))),
                _ => {
                    args.push(arg);
                    continue;
                }
            };
            if flags.insert(key.to_owned(), value).is_some() {
                return Err(usage(format!("Repeated flag {key}")));
            }
        }
        if flags.contains_key("--text") && flags.contains_key("--json") {
            return Err(usage("Choose either --text or --json"));
        }
        let legacy = helper && flags.is_empty() && !io::stdout().is_terminal();
        let text = flags.remove("--text").is_some();
        let format = if flags.remove("--json").is_some() {
            Format::Json
        } else if legacy {
            Format::Legacy
        } else {
            Format::Text
        };
        if flags.remove("--help").is_some()
            || (args.is_empty() && flags.is_empty())
            || (args == ["schema"] && text)
        {
            args = vec!["help".into()];
        } else if flags.remove("--version").is_some() {
            args.insert(0, "version".into());
        }
        let Some(mode) = args.first().cloned() else {
            return Err(usage("Expected a scan command"));
        };
        let arg = match mode.as_str() {
            "schema" | "version" | "help" => "",
            "open" => {
                return Err(usage(
                    "Use mcclean open by itself, without arguments or flags",
                ));
            }
            "events" | "events-stream" | "measure-paths" if legacy => "",
            "space-refresh" | "photos" if legacy => "FOLDER",
            _ => {
                COMMANDS
                    .iter()
                    .find(|(name, ..)| name == &mode)
                    .ok_or_else(|| usage(format!("Unknown command {mode}")))?
                    .1
            }
        };
        if matches!(mode.as_str(), "snapshot" | "schema" | "version" | "help") && !flags.is_empty()
        {
            return Err(usage(format!("{mode} only accepts output flags")));
        }
        if !arg.is_empty() && args.get(1).is_none_or(String::is_empty) {
            return Err(usage(format!("{mode} requires {arg}")));
        }
        if matches!(arg, "FOLDER" | "PATH") {
            let path = Path::new(&args[1]);
            let path = if path.is_absolute() {
                path.to_owned()
            } else {
                env::current_dir()?.join(path)
            };
            // Strip trailing dots and slashes, preserving '..' for check_root to reject.
            args[1] = path
                .components()
                .collect::<PathBuf>()
                .into_os_string()
                .into_string()
                .map_err(|_| usage("Folder path must be UTF-8"))?;
        }
        if args.len() == 3 && (uses_size(&mode) || mode == "malware") {
            let key = if mode == "malware" {
                "--since"
            } else {
                "--min-bytes"
            };
            if flags.insert(key.into(), args.pop().unwrap()).is_some() {
                return Err(usage(format!("Repeated {key}")));
            }
        }
        if args.len() != 1 + usize::from(!arg.is_empty()) {
            return Err(usage(format!("Unexpected argument for {mode}")));
        }
        let default_limit = if legacy
            || flags.contains_key("--limit")
            || matches!(mode.as_str(), "schema" | "help" | "version" | "snapshot")
        {
            DEFAULT_LIMIT as u64
        } else {
            preferences::settings().unwrap_or_default().limit as u64
        };
        let mut number = |flag: &str, default: u64| -> io::Result<u64> {
            flags.remove(flag).map_or(Ok(default), |s| {
                s.parse()
                    .map_err(|_| usage(format!("Expected unsigned integer for {flag}")))
            })
        };
        let offset = number("--offset", 0)? as usize;
        let limit = number("--limit", default_limit)? as usize;
        if offset.saturating_add(limit) > MAX_WINDOW {
            return Err(usage("Offset plus limit must be at most 10000"));
        }
        let min = if uses_size(&mode) {
            let min = number(
                "--min-bytes",
                match mode.as_str() {
                    "large" => 50_000_000,
                    "search" => 0,
                    _ => 1,
                },
            )?;
            if min == 0 && mode != "search" && !(legacy && mode.starts_with("cloud")) {
                return Err(usage("Minimum must be positive bytes"));
            }
            min
        } else {
            0
        };
        let since = if mode == "malware" {
            i64::try_from(number("--since", 0)?).map_err(|_| usage("Timestamp out of range"))?
        } else {
            0
        };
        let query = flags.remove("--query").map(|s| s.to_lowercase());
        let kind = flags.remove("--kind").map(|s| s.to_lowercase());
        if mode == "search" && query.is_none() {
            return Err(usage("search requires --query TEXT"));
        }
        if let Some(flag) = flags.keys().next() {
            return Err(usage(format!("{flag} is unsupported for {mode}")));
        }
        Ok(Self {
            args,
            format,
            min,
            since,
            query,
            kind,
            offset,
            limit,
        })
    }

    fn matches(&self, path: &Path, kind: &str) -> bool {
        self.kind.as_ref().is_none_or(|k| {
            k.eq_ignore_ascii_case(kind) || (!kind.is_ascii() && *k == kind.to_lowercase())
        }) && self.query.as_ref().is_none_or(|q| {
            let path = path.to_string_lossy();
            if q.is_ascii() && path.is_ascii() {
                path.as_bytes()
                    .windows(q.len())
                    .any(|w| w.eq_ignore_ascii_case(q.as_bytes()))
            } else {
                path.to_lowercase().contains(q)
            }
        })
    }
}

#[derive(Default)]
struct Page {
    items: Vec<Item>,
    matched: usize,
    matched_bytes: u64,
}

// The worst retained result is at the top of the heap. Path breaks size ties
// deterministically even when read_dir returns a different order.
struct File {
    path: PathBuf,
    kind: &'static str,
    metadata: fs::Metadata,
}
impl File {
    fn rank(&self) -> (Reverse<u64>, &Path) {
        (Reverse(self.metadata.len()), &self.path)
    }
}
impl Ord for File {
    fn cmp(&self, other: &Self) -> Ordering {
        self.rank().cmp(&other.rank())
    }
}
impl PartialOrd for File {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}
impl PartialEq for File {
    fn eq(&self, other: &Self) -> bool {
        self.rank() == other.rank()
    }
}
impl Eq for File {}

fn file_page(scan: &Scan, options: &Options) -> io::Result<Page> {
    let root = Path::new(&options.args[1]);
    let mut page = Page::default();
    let capacity = if options.limit == 0 {
        0
    } else {
        options.offset + options.limit
    };
    let mut best = BinaryHeap::new();
    scan.walk_files(root, options.min, |path, kind, metadata| {
        if !options.matches(path.strip_prefix(root).unwrap_or(&path), kind) {
            scan.visit();
            return;
        }
        page.matched += 1;
        page.matched_bytes = page.matched_bytes.saturating_add(metadata.len());
        let file = File {
            path,
            kind,
            metadata,
        };
        if best.len() < capacity {
            best.push(file);
        } else {
            if let Some(mut worst) = best.peek_mut()
                && file < *worst
            {
                *worst = file;
            }
            scan.visit();
        }
    })?;
    // Only the returned page needs fingerprints, identities and parent checks.
    for (index, file) in best.into_sorted_vec().into_iter().enumerate() {
        if index < options.offset {
            scan.visit();
        } else if let Some(item) = scan.measured_item(&file.path, file.kind, file.metadata) {
            page.items.push(item);
        }
    }
    Ok(page)
}

fn page(scan: &Scan, options: &Options) -> io::Result<Page> {
    if matches!(options.args[0].as_str(), "large" | "search") && options.format != Format::Legacy {
        return file_page(scan, options);
    }
    let mut items = scan.run(&options.args, options.min, options.since)?;
    if options.kind.is_some() || options.query.is_some() {
        items.retain(|i| options.matches(&i.path, &i.kind));
    }
    let matched = items.len();
    let matched_bytes = items.iter().fold(0u64, |n, i| n.saturating_add(i.bytes));
    let sort_key = |a: &Item, b: &Item| {
        b.bytes
            .cmp(&a.bytes)
            .then_with(|| a.group.cmp(&b.group))
            .then_with(|| a.path.cmp(&b.path))
    };
    let end = options.offset + options.limit;
    if options.format != Format::Legacy {
        if options.limit == 0 || options.offset >= matched {
            items.clear();
        } else if end < matched {
            items.select_nth_unstable_by(end, sort_key);
            items.truncate(end);
        }
    }
    items.sort_unstable_by(sort_key);
    items.drain(..options.offset.min(items.len()));
    Ok(Page {
        items,
        matched,
        matched_bytes,
    })
}

#[derive(Serialize)]
struct Response<'a> {
    schema_version: u32,
    ok: bool,
    command: &'a str,
    matched: usize,
    matched_bytes: u64,
    returned: usize,
    offset: usize,
    truncated: bool,
    #[serde(flatten)]
    report: Report,
    #[serde(skip_serializing_if = "Option::is_none")]
    verification: Option<serde_json::Value>,
}

pub(crate) fn size(bytes: u64) -> String {
    if bytes < 1000 {
        return format!("{bytes} B");
    }
    let mut n = bytes as f64 / 1000.0;
    for unit in ["KB", "MB", "GB", "TB", "PB", "EB"] {
        if n < 1000.0 {
            return format!("{n:.1} {unit}");
        }
        n /= 1000.0;
    }
    unreachable!()
}

fn write_json(out: &mut impl Write, value: &impl Serialize) -> io::Result<()> {
    serde_json::to_writer(&mut *out, value)?;
    writeln!(out)
}

pub(crate) fn thread_pool() -> io::Result<()> {
    rayon::ThreadPoolBuilder::new()
        .num_threads(std::thread::available_parallelism().map_or(2, |n| n.get().min(4)))
        .build_global()
        .map_err(Error::other)?;
    Ok(())
}

fn execute(options: Options, out: &mut impl Write) -> io::Result<()> {
    let mode = options.args[0].as_str();
    let format = &options.format;
    match mode {
        "schema" => return write_json(out, &schema()),
        "version" if *format == Format::Json => {
            return write_json(
                out,
                &json!({
                    "ok": true, "schema_version": SCHEMA, "command": mode, "version": VERSION
                }),
            );
        }
        "version" => return writeln!(out, "mcclean {VERSION}"),
        "help" if *format == Format::Json => return write_json(out, &schema()),
        "help" => {
            writeln!(
                out,
                "Lightning McClean {VERSION} · Storage tools for macOS\n\nUsage\n  mcclean COMMAND [ARGUMENT] [OPTIONS]\n\nCommands"
            )?;
            for (name, arg, description) in COMMANDS {
                writeln!(out, "  {name:<17} {arg:<10} {description}")?;
            }
            return writeln!(
                out,
                "  schema                       Discover commands and output fields as JSON\n\n{}\nDesktop shortcut\n  mcclean open                 Open or focus Lightning McClean (macOS only)\n  All scans run without opening the desktop app.\n\nOptions\n{OPTIONS}",
                commands::HELP
            );
        }
        "events-stream" => return protection::stream(),
        "snapshot" => {
            let snapshot = history::snapshot(&Scan::default(), Path::new(&options.args[1]))?;
            if *format == Format::Legacy {
                return write_json(out, &snapshot);
            }
            let mut data = serde_json::to_value(snapshot)?;
            if *format == Format::Json {
                data["ok"] = true.into();
                data["schema_version"] = SCHEMA.into();
                data["command"] = mode.into();
                return write_json(out, &data);
            }
            let mut entries: Vec<_> = data["entries"].as_object().unwrap().iter().collect();
            entries.sort_by_key(|(_, bytes)| Reverse(bytes.as_u64()));
            writeln!(
                out,
                "snapshot · {} visited · {} skipped",
                data["visited"], data["skipped"]
            )?;
            for (name, bytes) in entries {
                writeln!(out, "{:>10}  {:?}", size(bytes.as_u64().unwrap()), name)?;
            }
            return writeln!(
                out,
                "{:>10}  Other ({} omitted)",
                size(data["other"].as_u64().unwrap()),
                data["omitted"]
            );
        }
        "verify" if io::stdin().is_terminal() => {
            return Err(usage("Pipe an array of items into verify"));
        }
        _ => {}
    }
    if matches!(
        mode,
        "smart"
            | "cleanup"
            | "space"
            | "space-refresh"
            | "measure-paths"
            | "duplicates"
            | "cloud-duplicates"
            | "apps"
            | "verify"
            | "developer"
            | "models"
    ) {
        thread_pool()?;
    }
    let scan = Scan {
        limit_input: *format != Format::Legacy,
        artifact_dates: matches!(mode, "developer" | "models"),
        ..Scan::default()
    };
    let start = Instant::now();
    let Page {
        items,
        matched,
        matched_bytes,
    } = page(&scan, &options)?;
    let requested = scan.requested.load(Relaxed);
    let verified = scan.verified.load(Relaxed);
    let report = Report {
        protection: (mode == "malware").then(|| scan.coverage.summary()),
        items,
        skipped: scan.skipped.load(Relaxed),
        visited: scan.visited.load(Relaxed),
        signatures: scan.signatures.load(Relaxed),
        reused: scan.reused.load(Relaxed),
        millis: start.elapsed().as_millis(),
    };
    let returned = report.items.len();
    match format {
        Format::Legacy => write_json(out, &report),
        Format::Json => write_json(
            out,
            &Response {
                schema_version: SCHEMA,
                ok: true,
                command: mode,
                matched,
                matched_bytes,
                returned,
                offset: options.offset,
                truncated: returned < matched,
                report,
                verification: (mode == "verify").then(|| json!({"requested": requested, "verified": verified, "rejected": requested - verified, "complete": requested == verified})),
            },
        ),
        Format::Text => {
            writeln!(
                out,
                "{mode} · {matched} matched ({}) · {} visited · {} skipped · {} ms",
                size(matched_bytes),
                report.visited,
                report.skipped,
                report.millis
            )?;
            if mode == "verify" {
                writeln!(out, "{verified} of {requested} verified · {} rejected", requested - verified)?;
            }
            if let Some(c) = &report.protection {
                writeln!(out, "{} local signatures · {} archives · {} members", report.signatures, c.archives, c.members)?;
                if report.skipped > 0 {
                    writeln!(out, "Incomplete inspection · {} unsupported · {} encrypted · {} limited · {} malformed · {} inaccessible · {} oversized · {} changed · {} failed", c.unsupported,c.encrypted,c.limited,c.malformed,c.inaccessible,c.oversized,c.changed,c.failed)?;
                }
            }
            for item in &report.items {
                let warning = if item.complete { "" } else { " [incomplete]" };
                write!(
                    out,
                    "{:>10}  {}{}  {:?}",
                    size(item.bytes),
                    item.kind.escape_debug(),
                    warning,
                    item.path
                )?;
                if let Some(group) = &item.group {
                    write!(out, "  group {:.12}", group.escape_debug().to_string())?;
                }
                writeln!(out)?;
            }
            if returned < matched {
                writeln!(
                    out,
                    "Showing {returned} of {matched} · offset {}",
                    options.offset
                )?;
            }
            Ok(())
        }
    }
}

// Older McClean.app builds share this app's bundle ID. Ask Launch Services
// for the current name and never pass user input, selections or stdin.
fn open_desktop() -> io::Result<()> {
    if !cfg!(target_os = "macos") {
        return Err(Error::other("The desktop shortcut requires macOS."));
    }
    let status = Command::new("/usr/bin/open")
        .args(["-a", "Lightning McClean"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()?;
    if !status.success() {
        return Err(Error::other(
            "Couldn’t open Lightning McClean. Install the desktop app and open it once from Finder in a logged-in Mac session. CLI scans work without it.",
        ));
    }
    Ok(())
}

fn dispatch(
    arguments: Vec<OsString>,
    out: &mut impl Write,
    launch: impl FnOnce() -> io::Result<()>,
) -> io::Result<()> {
    // Only this exact invocation may launch UI. Keep the shortcut out of
    // scanner discovery, the helper protocol, and the agent tool list.
    let helper = is_helper();
    if !helper {
        if arguments == ["open"] {
            return launch();
        }
        if let Some(result) = commands::route(&arguments, out) {
            return result;
        }
    }
    execute(Options::parse(arguments, helper)?, out)
}

fn is_helper() -> bool {
    env::current_exe()
        .ok()
        .is_some_and(|p| p.file_name().is_some_and(|n| n == "scanner"))
}

pub(super) fn main() -> ExitCode {
    let mut arguments: Vec<_> = env::args_os().skip(1).collect();
    // Only the private scanner executable returns complete, unpaged app reports.
    // Scripts get the same versioned envelope even on a usage or runtime error.
    let head = arguments.first().and_then(|arg| arg.to_str());
    if !io::stdout().is_terminal()
        && !is_helper()
        && !arguments.is_empty()
        && !matches!(
            head,
            Some("help" | "version" | "completions" | "open" | "tui")
        )
        && !arguments
            .iter()
            .take_while(|v| *v != "--")
            .enumerate()
            .any(|(i, v)| {
                match v.to_str() {
                    Some("-h" | "-V") => {
                        // A literal search term can itself be a short option.
                        i == 0 || !matches!(arguments[i - 1].to_str(), Some("--query" | "--kind"))
                    }
                    Some("--json" | "--text" | "--interactive" | "--help" | "--version") => true,
                    _ => false,
                }
            })
    {
        arguments.insert(0, "--json".into());
    }
    let json = arguments
        .iter()
        .take_while(|s| *s != "--")
        .any(|s| s == "--json");
    let mut out = BufWriter::with_capacity(64 * 1024, io::stdout().lock());
    let result = dispatch(arguments, &mut out, open_desktop).and_then(|_| out.flush());
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) if error.kind() == ErrorKind::BrokenPipe => ExitCode::SUCCESS,
        Err(error) => {
            let usage = error.kind() == ErrorKind::InvalidInput;
            let (code, status) = if usage { ("usage", 2) } else { ("runtime", 1) };
            if json {
                if let Some(receipt) = clean::partial_receipt(&error) {
                    let _ = write_json(&mut out, receipt);
                } else {
                    let _ = write_json(
                        &mut out,
                        &json!({
                            "schema_version": SCHEMA, "ok": false,
                            "error": {"code": code, "message": error.to_string()}
                        }),
                    );
                }
            } else {
                let _ = writeln!(
                    io::stderr().lock(),
                    "mcclean: {}",
                    error.to_string().escape_debug()
                );
                if usage {
                    let _ = writeln!(io::stderr().lock(), "Try mcclean --help.");
                }
            }
            ExitCode::from(status)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_standalone_open_verb_can_launch_a_window() {
        let mut output = Vec::new();
        let mut launches = 0;
        let mut launch = || {
            launches += 1;
            Ok(())
        };
        for args in [
            &[][..],
            &["--help"],
            &["open", "--help"],
            &["schema", "--json"],
            &["--version"],
        ] {
            dispatch(
                args.iter().map(OsString::from).collect(),
                &mut output,
                &mut launch,
            )
            .unwrap();
        }
        for args in [
            &["--open"][..],
            &["--", "open"],
            &["open", "smart"],
            &["open", "--json"],
            &["--text", "open"],
            &["open", "--", "a.dmg"],
            &["space", ".", "--open"],
        ] {
            let error = dispatch(
                args.iter().map(OsString::from).collect(),
                &mut output,
                &mut launch,
            )
            .unwrap_err();
            assert_eq!(error.kind(), ErrorKind::InvalidInput);
        }
        assert_eq!(launches, 0);
        output.clear();
        dispatch(vec!["open".into()], &mut output, || {
            launches += 1;
            Ok(())
        })
        .unwrap();
        assert_eq!(launches, 1);
        assert!(output.is_empty());
        assert!(
            dispatch(vec!["open".into()], &mut output, || Err(Error::other(
                "Unavailable"
            )))
            .is_err()
        );
    }
}
