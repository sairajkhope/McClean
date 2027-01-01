//! End-to-end checks for the same read-only protection summary in CLI and monitor reports.
#![cfg(target_os = "macos")]

use serde_json::{Value, json};
use std::{
    fs,
    io::Write,
    os::unix::fs::symlink,
    path::Path,
    process::{Command, Stdio},
};

const RULES: &str =
    "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.yara";

// gzip.compress(b"Harmless sample for archive summary.\n", mtime=0).
const GZIP: &[u8] = &[
    31, 139, 8, 0, 0, 0, 0, 0, 0, 255, 243, 72, 44, 202, 205, 73, 45, 46, 86, 40, 78, 204, 45, 200,
    73, 85, 72, 203, 47, 82, 72, 44, 74, 206, 200, 44, 75, 85, 40, 46, 205, 205, 77, 44, 170, 212,
    227, 2, 0, 206, 114, 124, 71, 37, 0, 0, 0,
];

fn cli(root: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
    cmd.current_dir(root)
        .env("HOME", root)
        .env_remove("MCCLEAN_PROGRESS");
    cmd
}

fn summary(report: &Value) -> &Value {
    assert!(report["signatures"].as_u64().unwrap() > 0);
    let coverage = &report["protection"];
    let mut missed = 0u64;
    for reason in [
        "unsupported",
        "encrypted",
        "limited",
        "malformed",
        "inaccessible",
        "oversized",
        "changed",
        "failed",
    ] {
        missed += coverage[reason]
            .as_u64()
            .unwrap_or_else(|| panic!("Missing {reason} in {coverage}"));
    }
    assert_eq!(report["skipped"], missed);
    coverage
}

#[test]
fn malware_json_accounts_for_members_and_incomplete_inputs() {
    if !Path::new(RULES).is_file() {
        eprintln!("No local XProtect rules, skipping live protection summary check");
        return;
    }
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let compressed = root.join("archive without extension");
    fs::write(&compressed, GZIP).unwrap();
    fs::write(root.join("unsupported.rar"), b"ordinary text").unwrap();
    fs::write(root.join("truncated.zip"), b"PK\x03\x04").unwrap();
    symlink(&compressed, root.join("alias")).unwrap();
    // Sparse length exercises the early size check without writing a large payload.
    fs::File::create(root.join("oversize"))
        .unwrap()
        .set_len(256 * 1024 * 1024 + 1)
        .unwrap();

    let output = cli(&root)
        .args(["malware", ".", "--json"])
        .output()
        .unwrap();
    assert!(output.status.success(), "{output:?}");
    let report: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(report["ok"], true);
    assert_eq!(report["schema_version"], 1);
    assert_eq!(report["command"], "malware");
    assert_eq!(report["skipped"], 4);
    let coverage = summary(&report);
    assert_eq!(coverage["archives"], 3);
    assert_eq!(coverage["members"], 1);
    for reason in ["unsupported", "malformed", "inaccessible", "oversized"] {
        assert_eq!(coverage[reason], 1, "{coverage}");
    }
    assert_eq!(fs::read(&compressed).unwrap(), GZIP);
    assert_eq!(fs::read_dir(&root).unwrap().count(), 5);

    // A single-file scan must not visit neighboring inputs or ignore --since.
    for (since, expected) in [("0", 1), ("9223372036854775807", 0)] {
        let output = cli(&root)
            .arg("malware")
            .arg(&compressed)
            .args(["--since", since, "--json"])
            .output()
            .unwrap();
        assert!(output.status.success(), "{output:?}");
        let report: Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(summary(&report)["members"], expected);
        assert_eq!(report["visited"], expected);
        assert_eq!(report["skipped"], 0);
    }
}

#[test]
fn event_stream_starts_a_fresh_summary_for_each_batch() {
    if !Path::new(RULES).is_file() {
        eprintln!("No local XProtect rules, skipping monitor summary check");
        return;
    }
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let zipped = root.join("example.gz");
    let plain = root.join("example.txt");
    fs::write(&zipped, GZIP).unwrap();
    fs::write(&plain, "ordinary text").unwrap();
    // The app-only monitor protocol is available under the scanner helper name.
    let helper = root.join("scanner");
    fs::copy(env!("CARGO_BIN_EXE_mcclean"), &helper).unwrap();
    let mut child = Command::new(helper)
        .current_dir(&root)
        .env("HOME", &root)
        .env_remove("MCCLEAN_PROGRESS")
        .arg("events-stream")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    {
        let mut input = child.stdin.take().unwrap();
        writeln!(input, "{}", json!([zipped, root.join("missing")])).unwrap();
        writeln!(input, "{}", json!([plain])).unwrap();
    }
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success(), "{output:?}");
    let lines: Vec<Value> = std::str::from_utf8(&output.stdout)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    assert_eq!(lines.len(), 2);
    let first = summary(&lines[0]);
    assert_eq!(first["archives"], 1);
    assert_eq!(first["members"], 1);
    assert_eq!(first["inaccessible"], 1);
    let second = summary(&lines[1]);
    assert_eq!(second["archives"], 0);
    assert_eq!(second["members"], 0);
    assert_eq!(lines[1]["skipped"], 0);
    assert_eq!(lines[1]["visited"], 1);
}
