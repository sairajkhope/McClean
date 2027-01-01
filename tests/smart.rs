use serde_json::Value;
use std::{
    fs,
    os::unix::fs::symlink,
    process::{Command, Output},
};
use tempfile::{TempDir, tempdir};

fn invoke(home: &TempDir, args: &[&str]) -> Output {
    let root = home.path().canonicalize().unwrap();
    Command::new(env!("CARGO_BIN_EXE_mcclean"))
        .arg("smart")
        .args(args)
        .current_dir(&root)
        .env("HOME", &root)
        .env_remove("MCCLEAN_PROGRESS")
        .output()
        .unwrap()
}

fn report(home: &TempDir, args: &[&str]) -> Value {
    let result = invoke(home, &[&["--all", "--json"][..], args].concat());
    assert!(result.status.success(), "{:?}", result.stderr);
    assert!(result.stderr.is_empty());
    let json: Value = serde_json::from_slice(&result.stdout).unwrap();
    assert_eq!(json["ok"], true);
    assert_eq!(json["command"], "smart");
    assert_eq!(json["all"], true);
    assert_eq!(json["schema_version"], 1);
    assert_eq!(json["stages"]["updates"]["status"], "disabled");
    json
}

#[test]
fn local_scan_runs_without_exposing_names_or_counting_results_twice() {
    let home = tempdir().unwrap();
    let folder = home.path().join("Downloads");
    fs::create_dir(&folder).unwrap();
    for name in ["confidential.dmg", "copy.dmg"] {
        fs::write(folder.join(name), b"harmless").unwrap();
    }
    let summary = report(&home, &[]);
    assert_eq!(summary["paths"], false);
    assert!(summary.get("total_bytes").is_none());
    let stages = &summary["stages"];
    assert_eq!(stages["cleanup"]["matched"], 2);
    assert_eq!(stages["cleanup"]["logical_bytes"], 16);
    assert_eq!(stages["duplicates"]["matched"], 2);
    assert_eq!(stages["duplicates"]["groups"], 1);
    assert!(stages["duplicates"].get("items").is_none());
    assert!(!summary.to_string().contains("confidential"));
    assert!(!summary.to_string().contains("Downloads"));
    for key in ["protection", "maintenance"] {
        match stages[key]["status"].as_str() {
            Some("ok" | "partial") => assert!(stages[key]["matched"].is_u64()),
            Some("error") => {
                assert_eq!(summary["complete"], false);
                assert!(stages[key].get("matched").is_none());
            }
            _ => panic!("Missing {key} result"),
        }
    }
    let piped = invoke(&home, &["--all"]);
    let captured: Value = serde_json::from_slice(&piped.stdout).unwrap();
    assert_eq!(captured["stages"]["duplicates"]["groups"], 1);
    assert_eq!(captured["paths"], false);
    let text = invoke(&home, &["--all", "--text"]);
    assert!(text.status.success());
    let lines = String::from_utf8(text.stdout).unwrap();
    assert!(lines.contains("Smart Scan") && lines.contains("Updates · disabled"));
    assert!(!lines.contains("confidential"));
    assert_eq!(fs::read_dir(&folder).unwrap().count(), 2);
    assert_eq!(fs::read(folder.join("copy.dmg")).unwrap(), b"harmless");
    let legacy = invoke(&home, &["--json"]);
    let single: Value = serde_json::from_slice(&legacy.stdout).unwrap();
    assert_eq!(single["matched"], 2);
    assert!(single.get("stages").is_none());
}

#[test]
fn custom_scope_limits_rows_and_escapes_terminal_controls() {
    let home = tempdir().unwrap();
    let folder = home.path().join("Other scope");
    fs::create_dir(&folder).unwrap();
    for name in ["a\n\x1b[2J", "b", "c"] {
        fs::write(folder.join(name), b"same").unwrap();
    }
    let details = report(
        &home,
        &["--folder", "Other scope", "--paths", "--limit", "2"],
    );
    let copies = &details["stages"]["duplicates"];
    assert_eq!(details["stages"]["cleanup"]["matched"], 0);
    assert_eq!(copies["matched"], 3);
    assert_eq!(copies["truncated"], true);
    let rows = copies["items"].as_array().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["group"], 1);
    assert_eq!(rows[0]["group"], rows[1]["group"]);
    assert!(rows[0].get("token").is_none());
    let text = invoke(
        &home,
        &["--all", "--folder", "Other scope", "--paths", "--text"],
    );
    assert!(text.status.success());
    assert!(!text.stdout.contains(&0x1b));
    let zero = report(
        &home,
        &["--folder", "Other scope", "--paths", "--limit", "0"],
    );
    assert!(
        zero["stages"]["duplicates"]["items"]
            .as_array()
            .unwrap()
            .is_empty()
    );
}

#[test]
fn incomplete_stages_keep_other_results_without_disclosing_paths() {
    let home = tempdir().unwrap();
    fs::create_dir_all(home.path().join("Library/Caches")).unwrap();
    fs::write(home.path().join("Library/Caches/example"), b"test").unwrap();
    fs::create_dir(home.path().join("data")).unwrap();
    symlink(home.path().join("data"), home.path().join("private-link")).unwrap();
    for root in [
        "private-missing",
        "private-link",
        "private-link/",
        "private-link/.",
    ] {
        let result = report(&home, &["--folder", root]);
        assert_eq!(result["complete"], false);
        assert_eq!(result["stages"]["cleanup"]["logical_bytes"], 4);
        assert_eq!(result["stages"]["duplicates"]["status"], "error");
        assert_eq!(result["stages"]["protection"]["status"], "error");
        assert!(!result.to_string().contains(root));
    }
    let result = report(&home, &["--folder", "."]);
    assert_eq!(result["stages"]["duplicates"]["status"], "partial");
    assert_eq!(result["complete"], false);
}

#[test]
fn invalid_flags_never_start_a_scan_or_contact_update_providers() {
    let home = tempdir().unwrap();
    for extra in [
        &["--all"][..],
        &["--folder"],
        &["--folder", "--updates"],
        &["--limit", "101"],
        &["--limit", "-1"],
        &["--updates", "--updates"],
        &["--apply"],
        &["--text"],
    ] {
        let result = invoke(&home, &[&["--all", "--json"][..], extra].concat());
        assert_eq!(result.status.code(), Some(2));
        let value: Value = serde_json::from_slice(&result.stdout).unwrap();
        assert_eq!(value["error"]["code"], "usage");
    }
}
