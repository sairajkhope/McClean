//! Read local signature definitions at scan time. Never execute the input files.
use super::*;
use std::os::unix::fs::OpenOptionsExt;

const RULES: &str =
    "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.yara";
const LIMIT: u64 = 256 * 1024 * 1024;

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
    let device = check_root(root)?.dev();
    let mut dirs = vec![scan.children(root)?];
    let mut findings = vec![];
    while let Some(entries) = dirs.pop() {
        for path in entries {
            let Ok(m) = fs::symlink_metadata(&path) else {
                scan.skipped();
                continue;
            };
            if m.dev() != device || placeholder(&m) || m.is_symlink() {
                scan.skipped();
                continue;
            }
            if m.is_dir() {
                dirs.push(scan.optional_children(&path));
                continue;
            }
            if !m.is_file() || m.ctime().max(m.mtime()) < since || m.len() == 0 {
                continue;
            }
            if m.len() > LIMIT {
                scan.skipped();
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
            scan.skipped();
            continue;
        };
        if !m.is_file() || m.len() == 0 || m.len() > LIMIT {
            scan.skipped();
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
    let matches = (|| -> io::Result<Vec<String>> {
        let fd = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(&path)?;
        let fresh = fd.metadata()?;
        if !fresh.is_file()
            || placeholder(&fresh)
            || fresh.ino() != m.ino()
            || fresh.dev() != m.dev()
            || fresh.len() != m.len()
        {
            return Err(Error::other("Changed input"));
        }
        let hits = rules.scan_fd(&fd, 10).map_err(Error::other)?;
        let end = fd.metadata()?;
        if (end.ctime(), end.ctime_nsec()) != (m.ctime(), m.ctime_nsec()) {
            return Err(Error::other("Changed during scan"));
        }
        Ok(hits.into_iter().map(|h| h.identifier.to_owned()).collect())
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
        Err(_) => scan.skipped(),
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
}
