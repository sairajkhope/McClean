//! Integration tests use a new HOME with no connection to login preferences.
use serde_json::Value;
use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::Path,
    process::{Command, Stdio},
};
use tempfile::tempdir;

const CONFIG: &str = ".config/mcclean/config.json";

fn cli(root: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
    cmd.current_dir(root)
        .env("HOME", root)
        .env("CFFIXED_USER_HOME", root)
        .arg("config");
    cmd
}

fn config(root: &Path, args: &[&str], status: i32) -> Value {
    let command = cli(root).args(args).arg("--json").output().unwrap();
    assert_eq!(command.status.code(), Some(status), "{args:?}: {command:?}");
    let json: Value = serde_json::from_slice(&command.stdout).unwrap();
    assert_eq!(json["schema_version"], 1);
    assert_eq!(json["ok"], status == 0);
    json
}

#[test]
fn defaults_and_invalid_arguments_never_create_a_file() {
    let temp = tempdir().unwrap();
    let root = &temp.path().canonicalize().unwrap();
    let response = config(root, &[], 0);
    assert_eq!(
        response["settings"],
        serde_json::json!({"limit":100,"watch-interval":60,"growth-bytes":100_000_000})
    );
    assert_eq!(response["changed"], false);
    for params in [
        &["set", "limit", "10001"][..],
        &["set", "limit", "0"],
        &["set", "watch-interval", "86401"],
        &["set", "growth-bytes", "0"],
        &["set", "growth-bytes", "9223372036854775808"],
        &["exclude", "../other"],
        &["reset", "missing"],
        &["set", "limit", "12", "--text"],
    ] {
        config(root, params, 2);
    }
    assert!(!root.join(".config").exists());
}

#[test]
fn saved_values_are_private_and_updates_preserve_nested_rules() {
    let temp = tempdir().unwrap();
    let root = &temp.path().canonicalize().unwrap();
    let response = config(root, &["set", "watch-interval", "8"], 0);
    assert_eq!(response["settings"]["watch-interval"], 8);
    assert_eq!(
        config(root, &["set", "watch-interval", "8"], 0)["changed"],
        false
    );
    config(root, &["set", "growth-bytes", "4096"], 0);
    config(root, &["set", "limit", "27"], 0);
    config(root, &["exclude", "Example app"], 0);
    config(root, &["exclude", "Example app/cache"], 0);
    assert_eq!(
        config(root, &["exclude", "example APP"], 0)["changed"],
        false
    );
    let result = config(root, &["include", "EXAMPLE APP"], 0);
    assert_eq!(
        result["exclusions"],
        serde_json::json!([root.join("Example app/cache")])
    );
    assert_eq!(
        result["settings"],
        serde_json::json!({"limit":27,"growth-bytes":4096,"watch-interval":8})
    );
    assert_eq!(
        config(root, &["reset", "limit"], 0)["settings"]["limit"],
        100
    );
    assert_eq!(
        root.join(CONFIG).metadata().unwrap().permissions().mode() & 0o777,
        0o600
    );
    symlink(root, root.join("Example app")).unwrap();
    config(root, &["exclude", "Example app/cache"], 2);
    assert_eq!(
        config(root, &["include", "Example app/cache"], 0)["changed"],
        true
    );
}

#[test]
fn locks_prevent_lost_concurrent_exclusions() {
    let temp = tempdir().unwrap();
    let root = &temp.path().canonicalize().unwrap();
    let jobs: Vec<_> = (0..8)
        .map(|n| {
            cli(root)
                .arg("exclude")
                .arg(format!("group-{n}"))
                .stdout(Stdio::null())
                .spawn()
                .unwrap()
        })
        .collect();
    for mut job in jobs {
        assert!(job.wait().unwrap().success());
    }
    assert_eq!(
        config(root, &["list"], 0)["exclusions"]
            .as_array()
            .unwrap()
            .len(),
        8
    );
}

#[test]
fn unsafe_storage_is_refused_without_overwriting_previous_content() {
    let temp = tempdir().unwrap();
    let root = &temp.path().canonicalize().unwrap();
    fs::create_dir(root.join("other")).unwrap();
    symlink(root.join("other"), root.join(".config")).unwrap();
    config(root, &["set", "limit", "15"], 1);
    assert!(!root.join("other/mcclean").exists());
    fs::remove_file(root.join(".config")).unwrap();
    config(root, &["set", "limit", "15"], 0);
    let file = root.join(CONFIG);
    fs::hard_link(&file, root.join("duplicate")).unwrap();
    config(root, &["set", "limit", "20"], 1);
    fs::remove_file(root.join("duplicate")).unwrap();
    assert_eq!(config(root, &["list"], 0)["settings"]["limit"], 15);
    fs::write(&file, b"{}").unwrap();
    config(root, &["exclude", "test"], 1);
    assert_eq!(fs::read(file).unwrap(), b"{}");
}

#[cfg(target_os = "macos")]
#[test]
fn desktop_preferences_are_read_only_and_malformed_rules_never_fall_back_to_empty() {
    let temp = tempdir().unwrap();
    let root = &temp.path().canonicalize().unwrap();
    let plist = root.join("Library/Preferences/org.mcclean.desktop.plist");
    fs::create_dir_all(plist.parent().unwrap()).unwrap();
    let valid = r#"<?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
      <key>cleanupExcludedPaths</key><array><string>/Demo app</string></array>
      <key>lastScan</key><date>2026-01-01T00:00:00Z</date>
    </dict></plist>"#;
    fs::write(&plist, valid).unwrap();
    let result = config(root, &["include", "/Demo app"], 0);
    assert_eq!(result["changed"], false);
    assert_eq!(
        result["desktop_exclusions"],
        serde_json::json!(["/Demo app"])
    );
    assert_eq!(fs::read_to_string(&plist).unwrap(), valid);
    for invalid in [
        "broken".to_owned(),
        valid.replace("/Demo app", "relative"),
        valid.replace("<string>/Demo app</string>", "<false/>"),
    ] {
        fs::write(&plist, invalid).unwrap();
        config(root, &["list"], 1);
    }
}

#[test]
fn scan_uses_configured_limit_unless_explicitly_overridden() {
    let temp = tempdir().unwrap();
    let root = &temp.path().canonicalize().unwrap();
    fs::create_dir(root.join("sample")).unwrap();
    for file in ["one", "two", "three"] {
        fs::write(root.join("sample").join(file), b"data").unwrap();
    }
    config(root, &["set", "limit", "1"], 0);
    for (extra, count) in [(&[][..], 1), (&["--limit", "2"][..], 2)] {
        let result = Command::new(env!("CARGO_BIN_EXE_mcclean"))
            .current_dir(root)
            .env("HOME", root)
            .env("CFFIXED_USER_HOME", root)
            .args(["space", "sample", "--json"])
            .args(extra)
            .output()
            .unwrap();
        assert!(result.status.success());
        let json: Value = serde_json::from_slice(&result.stdout).unwrap();
        assert_eq!(json["matched"], 3);
        assert_eq!(json["returned"], count);
    }
}
