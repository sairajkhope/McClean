//! Explicit, read-only update checks. No desktop launch, installers or prompts.
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    env, fs,
    io::{self, Error, ErrorKind, Read, Write},
    os::unix::{fs::MetadataExt, io::AsRawFd, process::CommandExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

const PROVIDERS: [&str; 3] = ["brew", "npm", "standalone"];
const OUTPUT_LIMIT: usize = 4 * 1024 * 1024;
const DEFAULT_LIMIT: usize = 100;
const SYSTEM_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin";

fn options(args: &[String]) -> io::Result<(&str, usize, bool)> {
    let mut source = None;
    let mut limit = None;
    let mut json = None;
    let mut args = args.iter().map(String::as_str);
    let invalid = |s| Error::new(ErrorKind::InvalidInput, s);
    while let Some(arg) = args.next() {
        match arg {
            "--source" if source.is_none() => {
                let message = "Choose --source all, brew, npm or standalone";
                source = Some(
                    args.next()
                        .filter(|s| *s == "all" || PROVIDERS.contains(s))
                        .ok_or_else(|| invalid(message))?,
                );
            }
            "--limit" if limit.is_none() => {
                limit = Some(
                    args.next()
                        .and_then(|s| s.parse::<usize>().ok())
                        .filter(|n| *n <= 1000)
                        .ok_or_else(|| invalid("Expected --limit 0 through 1000"))?,
                );
            }
            "--json" | "--text" if json.is_none() => json = Some(arg == "--json"),
            _ => {
                return Err(invalid(
                    "Expected updates [--source all|brew|npm|standalone] [--limit N] [--json|--text]",
                ));
            }
        }
    }
    Ok((
        source.unwrap_or("all"),
        limit.unwrap_or(DEFAULT_LIMIT),
        json.unwrap_or(false),
    ))
}

// Separate process groups allow the watchdog to stop grandchildren too.
// The CLI runs providers serially. Restore its normal signal handling afterward.
static STOP: AtomicBool = AtomicBool::new(false);
extern "C" fn cancel(_: libc::c_int) {
    STOP.store(true, Ordering::Relaxed);
}
struct Signals(libc::sighandler_t, libc::sighandler_t);
impl Signals {
    fn install() -> io::Result<Self> {
        STOP.store(false, Ordering::Relaxed);
        // SAFETY: the handler performs only an atomic store.
        unsafe {
            let handler = cancel as *const () as libc::sighandler_t;
            let interrupt = libc::signal(libc::SIGINT, handler);
            if interrupt == libc::SIG_ERR {
                return Err(Error::last_os_error());
            }
            let terminate = libc::signal(libc::SIGTERM, handler);
            if terminate == libc::SIG_ERR {
                let error = Error::last_os_error();
                libc::signal(libc::SIGINT, interrupt);
                return Err(error);
            }
            Ok(Self(interrupt, terminate))
        }
    }
}
impl Drop for Signals {
    fn drop(&mut self) {
        // SAFETY: these are the previous handlers returned by signal().
        unsafe {
            libc::signal(libc::SIGINT, self.0);
            libc::signal(libc::SIGTERM, self.1);
        }
    }
}

fn active(deadline: Instant) -> io::Result<()> {
    if STOP.load(Ordering::Relaxed) {
        return Err(Error::new(ErrorKind::Interrupted, "Update check canceled"));
    }
    if Instant::now() >= deadline {
        return Err(ErrorKind::TimedOut.into());
    }
    Ok(())
}

pub(super) fn capture(
    cmd: &mut Command,
    stderr: bool,
    deadline: Instant,
) -> io::Result<(i32, Vec<u8>)> {
    active(deadline)?;
    let mut child = cmd
        .stdin(Stdio::null())
        .process_group(0)
        .stdout(if stderr {
            Stdio::null()
        } else {
            Stdio::piped()
        })
        .stderr(if stderr {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .spawn()?;
    let mut pipe: Box<dyn Pipe> = if stderr {
        Box::new(child.stderr.take().unwrap())
    } else {
        Box::new(child.stdout.take().unwrap())
    };
    let result = (|| {
        let mut data = Vec::new();
        let mut buffer = [0u8; 16384];
        let mut fd = libc::pollfd {
            fd: pipe.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        loop {
            active(deadline)?;
            // SAFETY: one initialized descriptor, kept open while polling.
            match unsafe { libc::poll(&mut fd, 1, 200) } {
                -1 => {
                    let error = Error::last_os_error();
                    if error.kind() == ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(error);
                }
                0 => continue,
                _ => {}
            }
            let n = pipe.read(&mut buffer)?;
            if n == 0 {
                break;
            }
            if data.len() + n > OUTPUT_LIMIT {
                return Err(ErrorKind::FileTooLarge.into());
            }
            data.extend_from_slice(&buffer[..n]);
        }
        loop {
            active(deadline)?;
            if let Some(status) = child.try_wait()? {
                return Ok((status.code().unwrap_or(-1), data));
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    })();
    if result.is_err() {
        // SAFETY: child is the unreaped leader of its own process group.
        unsafe {
            libc::killpg(child.id() as i32, libc::SIGKILL);
        }
        let _ = child.wait();
    }
    result
}
trait Pipe: Read + AsRawFd {}
impl<T: Read + AsRawFd> Pipe for T {}

fn command(path: &Path, home: &Path) -> Command {
    let mut cmd = Command::new(path);
    cmd.env_clear()
        .current_dir("/")
        .env("HOME", home)
        .env("PATH", SYSTEM_PATH)
        .env("LANG", "en_US.UTF-8")
        .env("NONINTERACTIVE", "1")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("SUDO_ASKPASS", "/usr/bin/false")
        .env("BROWSER", "/usr/bin/false");
    cmd
}

fn executable(path: &Path, prefix: &Path) -> bool {
    let Ok(real) = path.canonicalize() else {
        return false;
    };
    // SAFETY: geteuid takes no arguments and cannot fail.
    let uid = unsafe { libc::geteuid() };
    real.starts_with(prefix)
        && real.ancestors().all(|p| {
            fs::metadata(p).is_ok_and(|m| {
                (m.uid() == 0 || m.uid() == uid)
                    && m.mode() & 2 == 0
                    && (p != real || m.is_file() && m.mode() & 0o111 != 0)
            })
        })
}

fn manager(name: &str, home: &Path) -> Option<Command> {
    for prefix in [Path::new("/opt/homebrew"), Path::new("/usr/local")] {
        let bin = prefix.join("bin");
        let path = bin.join(name);
        if !executable(&path, prefix) || (name == "npm" && !executable(&bin.join("node"), prefix)) {
            continue;
        }
        let mut cmd = command(&path, home);
        cmd.env("PATH", format!("{}:{SYSTEM_PATH}", bin.display()));
        match name {
            "brew" => {
                cmd.args(["outdated", "--json=v2"])
                    .env("HOMEBREW_NO_AUTO_UPDATE", "1")
                    .env("HOMEBREW_NO_ANALYTICS", "1")
                    .env("HOMEBREW_NO_INSTALL_CLEANUP", "1")
                    .env("HOMEBREW_NO_ENV_HINTS", "1");
            }
            "npm" => {
                cmd.args([
                    "outdated",
                    "--global",
                    "--json",
                    "--ignore-scripts",
                    "--fetch-retries=1",
                    "--maxsockets=2",
                    "--no-update-notifier",
                ])
                .env("NODE_OPTIONS", "--max-semi-space-size=2");
            }
            _ => return None,
        }
        return Some(cmd);
    }
    None
}

fn signer(data: &[u8]) -> Option<&str> {
    std::str::from_utf8(data)
        .ok()?
        .lines()
        .find_map(|line| line.strip_prefix("TeamIdentifier="))
        .filter(|s| {
            s.len() == 10
                && s.bytes()
                    .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
        })
}

// Never select helpers from the working directory, PATH, or a sibling of
// the CLI. Verify two Developer ID signatures and their common team before
// handing off to the separately installed, headless update checker.
fn standalone(home: &Path, deadline: Instant) -> Option<Command> {
    let candidates = [
        PathBuf::from("/Applications/Lightning McClean.app"),
        home.join("Applications/Lightning McClean.app"),
    ];
    let app = candidates
        .into_iter()
        .find(|p| p.is_dir() && p.canonicalize().as_ref().ok() == Some(p))?;
    let helper = app.join("Contents/MacOS/daily-updates");
    if helper.canonicalize().ok()? != helper || !executable(&helper, &app) {
        return None;
    }
    let cli = env::current_exe().ok()?;
    let codesign = || command(Path::new("/usr/bin/codesign"), home);
    let (0, details) = capture(
        codesign().args(["-d", "--verbose=2"]).arg(&cli),
        true,
        deadline,
    )
    .ok()?
    else {
        return None;
    };
    let team = signer(&details)?;
    // Apple's Developer ID Application certificate and issuing authority.
    let requirement = format!(
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"{team}\""
    );
    for (target, extra) in [
        (&cli, ""),
        (&app, " and identifier \"org.mcclean.desktop\""),
        (&helper, ""),
    ] {
        let (code, _) = capture(
            codesign()
                .args(["--verify", "--strict", "--deep"])
                .arg(format!("-R={requirement}{extra}"))
                .arg(target),
            false,
            deadline,
        )
        .ok()?;
        if code != 0 {
            return None;
        }
    }
    let (code, marker) = capture(
        command(Path::new("/usr/bin/plutil"), home)
            .args([
                "-extract",
                "McCleanStandaloneReportVersion",
                "raw",
                "-expect",
                "integer",
            ])
            .arg(app.join("Contents/Info.plist")),
        false,
        deadline,
    )
    .ok()?;
    if code != 0 || marker.trim_ascii() != b"1" {
        return None;
    }
    let mut cmd = command(&helper, home);
    // Old helpers recognize --preview and would otherwise enter their daily job.
    cmd.args(["--preview", "--standalone-json"]);
    Some(cmd)
}

#[derive(Deserialize)]
struct Brew {
    formulae: Vec<Package>,
    casks: Vec<Package>,
}
#[derive(Deserialize)]
struct Package {
    name: String,
    current_version: String,
    installed_versions: Vec<String>,
    pinned: Option<bool>,
}
#[derive(Deserialize)]
struct Npm {
    current: Option<String>,
    latest: Option<String>,
}
#[derive(Deserialize)]
struct Standalone {
    checked: usize,
    failed: usize,
    items: Vec<Release>,
}
#[derive(Deserialize)]
struct Release {
    name: String,
    current: String,
    latest: String,
}

#[derive(Default)]
struct Report {
    providers: Vec<Value>,
    items: Vec<Value>,
    matched: usize,
    limit: usize,
}

impl Report {
    fn add(&mut self, source: &str, name: &str, current: &str, latest: &str, pinned: bool) -> bool {
        if [name, current, latest].iter().any(|s| {
            s.trim().is_empty()
                || s.len() > 512
                || s.chars().any(|c| {
                    c.is_control() || matches!(c, '\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
                })
        }) {
            return false;
        }
        self.matched += 1;
        if self.items.len() < self.limit {
            self.items.push(json!({"source":source,"name":name,"current":current,"latest":latest,"pinned":pinned}));
        }
        true
    }
    fn checked(&mut self, name: &str, code: i32, data: &[u8]) -> Option<Value> {
        let before = self.matched;
        let mut missing = 0;
        let mut checked = None;
        match name {
            "brew" if code == 0 => {
                let brew: Brew = serde_json::from_slice(data).ok()?;
                for (source, packages) in [("formula", brew.formulae), ("cask", brew.casks)] {
                    for p in packages {
                        if !self.add(
                            source,
                            &p.name,
                            &p.installed_versions.join(", "),
                            &p.current_version,
                            p.pinned == Some(true),
                        ) {
                            missing += 1;
                        }
                    }
                }
            }
            "npm" if matches!(code, 0 | 1) => {
                let packages: BTreeMap<String, Npm> = serde_json::from_slice(data).ok()?;
                if packages.contains_key("error") || (code == 1 && packages.is_empty()) {
                    return None;
                }
                for (key, p) in packages {
                    match (p.current, p.latest) {
                        (Some(current), Some(latest)) if current == latest => {}
                        (Some(current), Some(latest))
                            if self.add(name, &key, &current, &latest, false) => {}
                        _ => missing += 1,
                    }
                }
            }
            "standalone" if code == 0 => {
                let result: Standalone = serde_json::from_slice(data).ok()?;
                if result.failed > result.checked
                    || result.items.len() > result.checked - result.failed
                {
                    return None;
                }
                checked = Some(result.checked);
                missing = result.failed;
                for release in result.items {
                    if !self.add(
                        name,
                        &release.name,
                        &release.current,
                        &release.latest,
                        false,
                    ) {
                        missing += 1;
                    }
                }
            }
            _ => return None,
        }
        let mut provider = json!({"name":name,"matched":self.matched-before,"failed":missing,
            "status":if missing>0 {"partial"} else {"ok"}});
        if let Some(count) = checked {
            provider["checked"] = count.into();
        }
        Some(provider)
    }
    fn finish(self) -> Value {
        let complete = self.providers.iter().all(|p| p["status"] == "ok");
        json!({"schema_version":1,"command":"updates","ok":true,"complete":complete,
            "providers":self.providers,"matched":self.matched,"returned":self.items.len(),
            "truncated":self.matched>self.items.len(),"items":self.items})
    }
}

fn collect(source: &str, limit: usize) -> io::Result<Value> {
    let home = crate::trash::account_home()
        .map_err(|_| Error::other("Run updates as your signed-in user without sudo."))?;
    let _signals = Signals::install()?;
    let mut report = Report {
        limit,
        ..Default::default()
    };
    for name in PROVIDERS {
        if source != "all" && source != name {
            continue;
        }
        let deadline = Instant::now() + Duration::from_secs(90);
        let command = if name == "standalone" {
            standalone(&home, deadline)
        } else {
            manager(name, &home)
        };
        let status = match command {
            None => json!({"name":name,"status":"unavailable","matched":0}),
            Some(mut cmd) => capture(&mut cmd, false, deadline)
                .ok()
                .and_then(|(code, data)| report.checked(name, code, &data))
                .unwrap_or_else(|| json!({"name":name,"status":"failed","matched":0})),
        };
        if STOP.load(Ordering::Relaxed) {
            return Err(Error::new(ErrorKind::Interrupted, "Update check canceled"));
        }
        report.providers.push(status);
    }
    Ok(report.finish())
}

pub(crate) fn check() -> io::Result<Value> {
    collect("all", DEFAULT_LIMIT)
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let (source, limit, json) = options(args)?;
    let report = collect(source, limit)?;
    if json {
        serde_json::to_writer(&mut *out, &report)?;
        return writeln!(out);
    }
    writeln!(out, "{} updates reported · check only", report["matched"])?;
    for provider in report["providers"].as_array().unwrap() {
        let name = provider["name"].as_str().unwrap();
        let state = provider["status"].as_str().unwrap();
        let detail = match (state, name) {
            ("unavailable", "standalone") => {
                " · requires matching Developer ID builds of Lightning McClean and the CLI"
            }
            ("unavailable", _) => " · trusted tool not found",
            ("failed", _) => " · check the network and provider",
            ("partial", _) => " · some results were unavailable",
            _ => "",
        };
        writeln!(
            out,
            "{name} · {state} · {} reported{detail}",
            provider["matched"]
        )?;
    }
    for item in report["items"].as_array().unwrap() {
        let field = |key: &str| item[key].as_str().unwrap().escape_debug();
        writeln!(
            out,
            "{}  {}  {} → {}{}",
            field("source"),
            field("name"),
            field("current"),
            field("latest"),
            if item["pinned"] == true {
                "  [pinned]"
            } else {
                ""
            }
        )?;
    }
    if report["truncated"] == true {
        writeln!(
            out,
            "Showing {} of {}",
            report["returned"], report["matched"]
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_provider_has_distinct_ownership_and_a_shared_row_limit() {
        let mut report = Report {
            limit: 2,
            ..Default::default()
        };
        let brew = report.checked("brew",0,br#"{"formulae":[{"name":"ripgrep","installed_versions":["13","14"],"current_version":"15","pinned":true}],"casks":[{"name":"demo","installed_versions":["1"],"current_version":"2"}]}"#).unwrap();
        assert_eq!(brew["matched"], 2);
        report.providers.push(brew);
        let npm = report.checked("npm",1,br#"{"@scope/tool":{"current":"1.0.0","latest":"2.0.0","location":"/private/test","wanted":"1.0.1"}}"#).unwrap();
        assert_eq!(npm["matched"], 1);
        report.providers.push(npm);
        let apps = report.checked("standalone",0,br#"{"checked":5,"failed":1,"items":[{"name":"Demo","current":"1.2","latest":"Signed update"}]}"#).unwrap();
        assert_eq!(apps["status"], "partial");
        report.providers.push(apps);
        let result = report.finish();
        assert_eq!(result["matched"], 4);
        assert_eq!(result["returned"], 2);
        assert_eq!(result["truncated"], true);
        assert_eq!(result["complete"], false);
        assert_eq!(result["items"][0]["current"], "13, 14");
        assert_eq!(result["items"][0]["pinned"], true);
        assert_eq!(result["items"][1]["source"], "cask");
        assert!(!result.to_string().contains("/private"));
    }

    #[test]
    fn errors_are_never_reported_as_up_to_date() {
        let mut report = Report::default();
        assert!(
            report
                .checked("npm", 1, br#"{"error":{"code":"HTTP"}}"#)
                .is_none()
        );
        assert!(report.checked("npm", 1, b"{}").is_none());
        assert!(report.checked("brew", 0, b"{}").is_none());
        assert!(
            report
                .checked("brew", 1, br#"{"formulae":[],"casks":[]}"#)
                .is_none()
        );
        assert!(
            report
                .checked("standalone", 1, br#"{"checked":0,"failed":1,"items":[]}"#)
                .is_none()
        );
        assert!(report.checked("standalone",0,br#"{"checked":0,"failed":0,"items":[{"name":"X","current":"1","latest":"2"}]}"#).is_none());
        let npm=report.checked("npm",0,br#"{"bad\u001bname":{"current":"2","latest":"3"},"missing":{},"fine":{"current":"1","latest":"2"}}"#).unwrap();
        assert_eq!(npm["status"], "partial");
        assert_eq!(npm["failed"], 2);
        assert_eq!(npm["matched"], 1);
        assert_eq!(report.finish()["returned"], 0);
    }

    #[test]
    fn trust_checks_reject_ad_hoc_or_injected_team_values() {
        assert_eq!(signer(b"TeamIdentifier=not set\n"), None);
        assert_eq!(signer(b"TeamIdentifier=XX09YX074\""), None);
        assert_eq!(
            signer(b"Identifier=mcclean\nTeamIdentifier=B12345678A\n"),
            Some("B12345678A")
        );
        assert!(!executable(
            Path::new("/usr/bin/true"),
            Path::new("/opt/homebrew")
        ));
    }

    #[test]
    fn watchdog_caps_runtime_and_output() {
        let short = Instant::now() + Duration::from_millis(100);
        let result = capture(Command::new("/bin/sleep").arg("10"), false, short);
        assert_eq!(result.unwrap_err().kind(), ErrorKind::TimedOut);
        let result = capture(
            &mut Command::new("/usr/bin/yes"),
            false,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(result.unwrap_err().kind(), ErrorKind::FileTooLarge);
        let result = capture(
            Command::new("/bin/echo").arg("ready"),
            false,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(result.unwrap(), (0, b"ready\n".to_vec()));
    }
}
