//! Never invoke a live installed engine in CI. The private adapter tests
//! exercise output handling against generated data and harmless subprocesses.
use serde_json::Value;
use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::Path,
    process::Command,
};

#[test]
fn secondary_engine_is_explicit_and_not_selected_by_path_or_arguments() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let fake = root.join("clamscan");
    fs::write(&fake, b"#!/bin/sh\nexit 0\n").unwrap();
    fs::set_permissions(&fake, fs::Permissions::from_mode(0o755)).unwrap();
    let sample = root.join("example");
    fs::write(&sample, b"plain sample").unwrap();
    symlink(&sample, root.join("link")).unwrap();
    let run = |args: &[&str], status| {
        let r = Command::new(env!("CARGO_BIN_EXE_mcclean"))
            .current_dir(&root)
            .env("PATH", &root)
            .env("HOME", &root)
            .args(args)
            .arg("--json")
            .output()
            .unwrap();
        assert_eq!(r.status.code(), Some(status), "{args:?}");
        let value: Value = serde_json::from_slice(&r.stdout).unwrap();
        assert_eq!(value["ok"], false);
        assert_eq!(value["schema_version"], 1);
        value
    };
    for invalid in [
        &["malware", "example", "--engine", "other"][..],
        &["malware", "example", "--engine", "clamav", "--remove"],
        &["malware", "example", "--engine", "clamav", "extra"],
        &[
            "malware", "example", "--engine", "clamav", "--engine", "clamav",
        ],
        &["malware", "example", "--engine", "clamav", "--since", "1"],
    ] {
        assert_eq!(run(invalid, 2)["error"]["code"], "usage");
    }
    assert_eq!(
        run(&["malware", "link", "--engine", "clamav"], 1)["error"]["code"],
        "runtime"
    );
    if !["/opt/homebrew/bin/clamscan", "/usr/local/bin/clamscan"]
        .iter()
        .any(|p| Path::new(p).exists())
    {
        let result = run(&["malware", "example", "--engine", "clamav"], 1);
        assert!(
            result["error"]["message"]
                .as_str()
                .unwrap()
                .contains("unavailable")
        );
    }
    assert_eq!(fs::read(&sample).unwrap(), b"plain sample");
}
