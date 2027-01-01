//! Explicit, local second opinion. No PATH search, database downloads, daemon
//! or remediation flags. Normal scans never launch or probe this engine.
use crate::{check_root, file_identity, placeholder};
use serde::Serialize;
use std::{
    collections::BTreeMap,
    fs,
    io::{self, Error, ErrorKind, Read, Write},
    os::{fd::AsRawFd, unix::fs::MetadataExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

const MAX_FILES: usize = 512;
const MAX_FILE_BYTES: u64 = 64 << 20;
const MAX_BATCH_BYTES: u64 = 512 << 20;
const MAX_ARG_BYTES: usize = 96 << 10;
const MAX_ENTRIES: usize = 10_000;
const MAX_OUTPUT: usize = 256 << 10;
const TIMEOUT: Duration = Duration::from_secs(120);

fn options(args: &[String]) -> io::Result<(PathBuf, bool)> {
    let usage = || {
        Error::new(
            ErrorKind::InvalidInput,
            "Use malware PATH --engine clamav [--json | --text]",
        )
    };
    let (mut path, mut json, mut engine) = (None, None, false);
    let mut input = args.iter().map(String::as_str);
    while let Some(arg) = input.next() {
        match arg {
            "--engine" if !engine && input.next() == Some("clamav") => engine = true,
            "--json" | "--text" if json.is_none() => json = Some(arg == "--json"),
            p if !p.is_empty() && !p.starts_with('-') && path.is_none() => path = Some(p),
            _ => return Err(usage()),
        }
    }
    if !engine {
        return Err(usage());
    }
    // Strip trailing slashes before lstat. A trailing slash can make a link
    // to a directory look like the target directory even with lstat.
    let absolute = std::path::absolute(path.ok_or_else(usage)?)?;
    Ok((absolute.components().collect(), json.unwrap_or(false)))
}

// A Homebrew link may resolve into its versioned Cellar. Do not follow it
// into another formula, a writable shared folder, or the current project.
fn trusted_binary(prefix: &Path) -> Option<PathBuf> {
    let bin = prefix.join("bin/clamscan");
    let real = bin.canonicalize().ok()?;
    if real != bin
        && !(real.starts_with(prefix.join("Cellar/clamav")) && real.ends_with("bin/clamscan"))
    {
        return None;
    }
    // SAFETY: geteuid takes no arguments and has no failure mode.
    let uid = unsafe { libc::geteuid() };
    for p in real.ancestors().chain(bin.parent()?.ancestors()) {
        let m = fs::symlink_metadata(p).ok()?;
        let trusted_group = matches!(m.gid(), 0 | 80); // wheel and admin
        if m.is_symlink()
            || placeholder(&m)
            || (m.uid() != 0 && m.uid() != uid)
            || m.mode() & 0o002 != 0
            || (!trusted_group && m.mode() & 0o020 != 0)
            || (p == real && (!m.is_file() || m.mode() & 0o111 == 0 || m.mode() & 0o6022 != 0))
        {
            return None;
        }
    }
    Some(real)
}

#[derive(Default, Serialize)]
struct Coverage {
    visited: usize,
    skipped: usize,
    truncated: bool,
    changed: usize,
    engine_warnings: bool,
    engine_errors: bool,
    restricted: usize,
}

#[derive(Default)]
struct Batch {
    files: BTreeMap<PathBuf, String>,
    bytes: u64,
    arg_bytes: usize,
    coverage: Coverage,
}

impl Batch {
    fn collect(&mut self, path: &Path, device: u64, depth: u8, deadline: Instant) {
        if self.coverage.visited >= MAX_ENTRIES
            || self.files.len() >= MAX_FILES
            || Instant::now() >= deadline
        {
            self.coverage.truncated = true;
            return;
        }
        self.coverage.visited += 1;
        let Ok(m) = check_root(path) else {
            self.coverage.skipped += 1;
            return;
        };
        if m.dev() != device || depth > 32 {
            self.coverage.skipped += 1;
        } else if m.is_dir() {
            let Ok(entries) = fs::read_dir(path) else {
                self.coverage.skipped += 1;
                return;
            };
            for entry in entries {
                match entry {
                    Ok(e) => self.collect(&e.path(), device, depth + 1, deadline),
                    Err(_) => {
                        self.coverage.skipped += 1;
                        break;
                    }
                }
                if self.coverage.truncated {
                    break;
                }
            }
        } else if !m.is_file()
            || m.len() > MAX_FILE_BYTES
            || m.len() == 0
            || path
                .to_str()
                .is_none_or(|s| s.contains(": ") || s.chars().any(char::is_control))
        {
            // clamscan labels records as "path: verdict" on separate lines.
            self.coverage.skipped += 1;
        } else if self.bytes + m.len() > MAX_BATCH_BYTES
            || self.arg_bytes + path.as_os_str().len() + 1 > MAX_ARG_BYTES
        {
            self.coverage.truncated = true;
        } else {
            self.bytes += m.len();
            self.arg_bytes += path.as_os_str().len() + 1;
            self.files.insert(path.to_path_buf(), file_identity(&m));
        }
    }

    fn recheck(&mut self) {
        self.files.retain(|path, identity| {
            let valid =
                check_root(path).is_ok_and(|m| m.is_file() && file_identity(&m) == *identity);
            if !valid {
                self.coverage.changed += 1;
                self.coverage.skipped += 1;
            }
            valid
        });
    }
}

// Never call the scanner on an empty argument list. clamscan would scan its
// working directory instead of the user-selected local files.
fn command(binary: &Path, files: &BTreeMap<PathBuf, String>) -> Command {
    assert!(!files.is_empty());
    let mut cmd = Command::new(binary);
    cmd.env_clear()
        .env("LC_ALL", "C")
        .env("PATH", "/usr/bin:/bin")
        .current_dir("/")
        .args([
            "--stdout",
            "--no-summary",
            "--official-db-only=yes",
            "--follow-file-symlinks=0",
            "--follow-dir-symlinks=0",
            "--cross-fs=no",
            "--alert-encrypted=yes",
            "--alert-exceeds-max=yes",
            "--max-filesize=64M",
            "--max-scansize=128M",
            "--max-recursion=8",
            "--max-files=256",
            "--max-scantime=15000",
        ])
        .args(files.keys());
    cmd
}

// Use bounded, non-blocking pipes. Never hang on a full diagnostics pipe or
// trust a truncated subprocess response as evidence of a successful scan.
fn drain(pipe: &mut (impl Read + AsRawFd), data: &mut Vec<u8>) -> io::Result<()> {
    let fd = pipe.as_raw_fd();
    // SAFETY: fd belongs to this parent-side child pipe throughout both calls.
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        return Err(Error::last_os_error());
    }
    let mut buf = [0u8; 8192];
    loop {
        match pipe.read(&mut buf) {
            Ok(0) => return Ok(()),
            Ok(n) if data.len() + n <= MAX_OUTPUT => data.extend_from_slice(&buf[..n]),
            Ok(_) => {
                return Err(Error::other(
                    "ClamAV output exceeded the safety limit. Scan a smaller folder.",
                ));
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock => return Ok(()),
            Err(e) => return Err(e),
        }
    }
}

struct Output {
    code: i32,
    warnings: bool,
    text: String,
}

fn invoke(mut cmd: Command, deadline: Instant) -> io::Result<Output> {
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let (mut stdout, mut stderr) = (Vec::new(), Vec::new());
    let result = (|| {
        loop {
            let status = child.try_wait()?;
            drain(child.stdout.as_mut().unwrap(), &mut stdout)?;
            drain(child.stderr.as_mut().unwrap(), &mut stderr)?;
            if let Some(status) = status {
                let code = status
                    .code()
                    .filter(|c| matches!(c, 0..=2))
                    .ok_or_else(|| Error::other("ClamAV stopped unexpectedly."))?;
                return Ok(Output {
                    code,
                    warnings: !stderr.is_empty(),
                    text: String::from_utf8(stdout)
                        .map_err(|_| Error::other("Invalid ClamAV output."))?,
                });
            }
            if Instant::now() >= deadline {
                return Err(Error::new(
                    ErrorKind::TimedOut,
                    "ClamAV timed out. Scan a smaller folder.",
                ));
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    })();
    if result.is_err() {
        let _ = child.kill();
        let _ = child.wait();
    }
    result
}

#[derive(Serialize)]
struct Finding {
    path: PathBuf,
    signature: String,
}

fn interpret(batch: &mut Batch, output: Output) -> io::Result<(usize, Vec<Finding>)> {
    let mut findings = Vec::new();
    let mut scanned = 0;
    let c = &mut batch.coverage;
    c.engine_errors = output.code == 2;
    c.engine_warnings = output.warnings;
    for line in output.text.lines() {
        let Some((path, verdict)) = line.split_once(": ") else {
            c.engine_warnings = true;
            continue;
        };
        if !batch.files.contains_key(Path::new(path)) {
            c.engine_warnings = true;
            continue;
        }
        if let Some(signature) = verdict.strip_suffix(" FOUND") {
            if signature.starts_with("Heuristics.Limits.")
                || signature.starts_with("Heuristics.Encrypted.")
            {
                c.restricted += 1;
            }
            findings.push(Finding {
                path: PathBuf::from(path),
                signature: signature.to_owned(),
            });
        } else if verdict != "OK" {
            c.engine_errors = true;
            continue;
        }
        batch.files.remove(Path::new(path));
        scanned += 1;
    }
    c.skipped += batch.files.len();
    if scanned == 0 {
        return Err(Error::other(
            "ClamAV returned no usable results. Check clamscan and its local signature database.",
        ));
    }
    c.engine_errors |= matches!((output.code, findings.len()), (0, 1..) | (1, 0));
    Ok((scanned, findings))
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let (path, json) = options(args)?;
    let device = check_root(&path)?.dev();
    let binary = ["/opt/homebrew", "/usr/local"]
        .into_iter()
        .find_map(|prefix| trusted_binary(Path::new(prefix)))
        .ok_or_else(|| {
            Error::other(concat!(
                "Trusted clamscan unavailable. Install ClamAV and its database separately, ",
                "or omit --engine clamav to use local XProtect rules."
            ))
        })?;
    scan(&path, device, &binary, json, out)
}

fn scan(
    path: &Path,
    device: u64,
    binary: &Path,
    json: bool,
    out: &mut dyn Write,
) -> io::Result<()> {
    let start = Instant::now();
    let mut batch = Batch::default();
    batch.collect(path, device, 0, start + TIMEOUT);
    batch.recheck();
    let (scanned, findings) = if batch.files.is_empty() {
        (0, Vec::new())
    } else {
        let output = invoke(command(binary, &batch.files), start + TIMEOUT)?;
        batch.recheck();
        interpret(&mut batch, output)?
    };
    let c = &batch.coverage;
    let complete = scanned > 0
        && c.skipped == 0
        && !c.truncated
        && !c.engine_errors
        && !c.engine_warnings
        && c.restricted == 0;
    if json {
        serde_json::to_writer(
            &mut *out,
            &serde_json::json!({
                "schema_version":1,"command":"malware","ok":true,"engine":"clamav",
                "complete":complete,"visited":c.visited,"scanned":scanned,"skipped":c.skipped,
                "matched":findings.len(),"findings":findings,"coverage":c,"millis":start.elapsed().as_millis()
            }),
        )?;
        writeln!(out)
    } else {
        writeln!(
            out,
            "ClamAV · {scanned} scanned · {} alerts · {} skipped · {}",
            findings.len(),
            c.skipped,
            if complete {
                "finished"
            } else {
                "partial or empty"
            }
        )?;
        for item in findings {
            writeln!(out, "  {:?}  {}", item.path, item.signature.escape_debug())?;
        }
        writeln!(
            out,
            "A scan cannot establish safety. Encrypted files and scan limits can trigger alerts."
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    fn output(code: i32, text: &str) -> Output {
        Output {
            code,
            warnings: false,
            text: text.into(),
        }
    }

    fn batch(paths: &[&str]) -> Batch {
        Batch {
            files: paths
                .iter()
                .map(|p| (PathBuf::from(p), String::new()))
                .collect(),
            ..Batch::default()
        }
    }

    #[test]
    fn accounts_for_incomplete_results_and_limits() {
        let mut b = batch(&["/one", "/two", "/three", "/four"]);
        let response = output(
            1,
            "/one: OK\n/two: Simulated.Detection FOUND\n/three: Heuristics.Limits.Exceeded FOUND\n/elsewhere: fake FOUND\n",
        );
        let (scanned, matches) = interpret(&mut b, response).unwrap();
        assert_eq!(scanned, 3);
        assert_eq!(matches.len(), 2);
        assert_eq!(matches[0].path, Path::new("/two"));
        assert_eq!(b.coverage.skipped, 1);
        assert_eq!(b.coverage.restricted, 1);
        assert!(b.coverage.engine_warnings);
        let mut b = batch(&["/one"]);
        assert!(interpret(&mut b, output(2, "No valid database")).is_err());
        let mut b = batch(&["/one"]);
        interpret(&mut b, output(1, "/one: OK\n")).unwrap();
        assert!(b.coverage.engine_errors);
    }

    #[test]
    fn excludes_links_unsafe_names_and_replaced_files() {
        let fixture = tempfile::tempdir().unwrap();
        let root = fixture.path().canonicalize().unwrap();
        let ordinary = root.join("regular");
        fs::write(&ordinary, b"local").unwrap();
        fs::write(root.join("invalid\nline"), b"name").unwrap();
        fs::write(root.join("invalid: status"), b"name").unwrap();
        symlink(&ordinary, root.join("alias")).unwrap();
        symlink(&root, root.join("loop")).unwrap();
        let (normalized, _) = options(&[
            format!("{}/loop/", root.display()),
            "--engine".into(),
            "clamav".into(),
        ])
        .unwrap();
        assert!(check_root(&normalized).is_err());
        let mut b = Batch::default();
        b.collect(
            &root,
            root.metadata().unwrap().dev(),
            0,
            Instant::now() + TIMEOUT,
        );
        assert_eq!(b.files.len(), 1);
        assert_eq!(b.coverage.skipped, 4);
        let cmd = command(Path::new("/example/bin/clamscan"), &b.files);
        let args = cmd
            .get_args()
            .map(|s| s.to_str().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(args.last().copied(), ordinary.to_str());
        assert!(
            args.contains(&"--official-db-only=yes") && args.contains(&"--follow-file-symlinks=0")
        );
        assert!(!args.iter().any(|arg| {
            ["--remove", "--move", "--copy", "--recursive"]
                .iter()
                .any(|k| arg.starts_with(k))
        }));
        fs::rename(&ordinary, root.join("other")).unwrap();
        fs::write(&ordinary, b"replacement").unwrap();
        b.recheck();
        assert_eq!(b.coverage.changed, 1);
        assert!(b.files.is_empty());
    }

    #[test]
    fn reports_real_child_verdicts_without_installing_an_engine() {
        use std::os::unix::fs::PermissionsExt;
        let fixture = tempfile::tempdir().unwrap();
        let root = fixture.path().canonicalize().unwrap();
        let engine = root.join("fixture");
        fs::write(
            &engine,
            br#"#!/bin/sh
for arg do
  case "$arg" in
    /*) printf '%s: OK\n' "$arg" ;;
  esac
done
"#,
        )
        .unwrap();
        fs::set_permissions(&engine, fs::Permissions::from_mode(0o700)).unwrap();
        let inputs = root.join("inputs");
        fs::create_dir(&inputs).unwrap();
        fs::write(inputs.join("test file"), b"benign").unwrap();
        let report = || {
            let mut out = vec![];
            scan(
                &inputs,
                root.metadata().unwrap().dev(),
                &engine,
                true,
                &mut out,
            )
            .unwrap();
            serde_json::from_slice::<serde_json::Value>(&out).unwrap()
        };
        let v = report();
        assert_eq!(v["engine"], "clamav");
        assert_eq!(v["complete"], true);
        assert_eq!(v["scanned"], 1);
        assert_eq!(v["matched"], 0);
        symlink(&inputs, inputs.join("excluded")).unwrap();
        let v = report();
        assert_eq!(v["complete"], false);
        assert_eq!(v["skipped"], 1);
    }

    #[test]
    fn process_reads_bounded_pipes_and_terminates_on_timeout() {
        let mut cmd = Command::new("/bin/echo");
        cmd.arg("/example: OK");
        let observed = invoke(cmd, Instant::now() + Duration::from_secs(5)).unwrap();
        assert_eq!(observed.code, 0);
        assert_eq!(observed.text, "/example: OK\n");
        let mut sleep = Command::new("/bin/sleep");
        sleep.arg("4");
        let result = invoke(sleep, Instant::now() + Duration::from_millis(1));
        assert!(matches!(result, Err(e) if e.kind()==ErrorKind::TimedOut));
        let mut data = vec![0; MAX_OUTPUT];
        let (mut reader, mut writer) = std::os::unix::net::UnixStream::pair().unwrap();
        writer.write_all(b"too large").unwrap();
        assert!(drain(&mut reader, &mut data).is_err());
        assert_eq!(data.len(), MAX_OUTPUT);
    }
}
