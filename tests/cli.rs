use serde_json::Value;
use std::{
    ffi::OsStr,
    fs,
    io::Write,
    os::unix::{ffi::OsStrExt, fs::symlink},
    process::{Command, Output, Stdio},
};
use tempfile::{TempDir, tempdir};

fn cli(dir: &TempDir) -> Command {
    let root = dir.path().canonicalize().unwrap();
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
    cmd.current_dir(&root)
        .env("HOME", root)
        .env_remove("MCCLEAN_PROGRESS");
    cmd
}

fn check(output: Output, exit: i32) -> Value {
    assert_eq!(output.status.code(), Some(exit), "{output:?}");
    assert!(output.stderr.is_empty(), "{output:?}");
    let value: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(value["schema_version"], 1);
    assert_eq!(value["ok"], exit == 0);
    value
}

fn report(dir: &TempDir, args: &[&str]) -> Value {
    check(cli(dir).args(args).arg("--json").output().unwrap(), 0)
}

#[test]
fn discovery_works_without_access_to_home() {
    let dir = tempdir().unwrap();
    let schema = check(
        cli(&dir)
            .env_remove("HOME")
            .args(["--json", "schema"])
            .output()
            .unwrap(),
        0,
    );
    assert_eq!(schema["read_only"], false);
    fs::create_dir(dir.path().join("project")).unwrap();
    let space = report(&dir, &["space", "."]);
    assert_eq!(space["reused"], 0);
    assert_eq!(space["items"][0]["reusable"], true);
    assert!(
        schema["report"]
            .as_array()
            .unwrap()
            .contains(&Value::from("reused"))
    );
    assert!(
        schema["optional_item"]
            .as_array()
            .unwrap()
            .contains(&Value::from("reusable"))
    );
    let commands = schema["commands"].as_array().unwrap();
    assert_eq!(schema["headless"], true);
    assert_eq!(schema["verify_max_items"], 10_000);
    for cmd in commands {
        let name = cmd["name"].as_str().unwrap();
        assert_eq!(
            cmd["read_only"],
            !matches!(name, "clean" | "config" | "tui")
        );
        for flag in cmd["flags"].as_array().unwrap() {
            assert!(
                schema["flag_values"].get(flag.as_str().unwrap()).is_some(),
                "{flag}"
            );
        }
    }
    assert!(
        commands
            .iter()
            .any(|c| c["name"] == "clean" && c["default"] == "dry-run")
    );
    assert!(
        commands
            .iter()
            .any(|c| c["name"] == "smart" && c["all"]["output"] == "stages")
    );
    assert!(
        commands
            .iter()
            .any(|c| c["name"] == "search" && c["required_flags"][0] == "--query")
    );
    assert!(
        commands
            .iter()
            .any(|c| c["name"] == "verify" && c["stdin"] == "items[]")
    );
    assert!(
        !commands
            .iter()
            .any(|c| c["name"] == "events-stream" || c["name"] == "open")
    );
    assert_eq!(report(&dir, &["--help"]), schema);
    assert_eq!(
        report(&dir, &["--version"])["version"],
        env!("CARGO_PKG_VERSION")
    );
    for (flag, expected) in [("--help", "Usage"), ("-V", env!("CARGO_PKG_VERSION"))] {
        let output = cli(&dir).arg(flag).output().unwrap();
        assert!(output.status.success());
        assert!(String::from_utf8(output.stdout).unwrap().contains(expected));
    }
}

#[test]
fn doctor_reports_local_capabilities_without_paths_or_setup() {
    let dir = tempdir().unwrap();
    let doctor = check(cli(&dir).arg("doctor").output().unwrap(), 0);
    assert_eq!(doctor["command"], "doctor");
    assert_eq!(doctor["ready"], false); // isolated HOME cannot perform real Trash moves
    assert!(
        !doctor
            .to_string()
            .contains(dir.path().file_name().unwrap().to_str().unwrap())
    );
    assert!(fs::read_dir(dir.path()).unwrap().next().is_none());
    let text = cli(&dir).args(["doctor", "--text"]).output().unwrap();
    assert!(text.status.success());
    assert!(
        String::from_utf8(text.stdout)
            .unwrap()
            .contains("Local capability checks")
    );
    let bad = check(cli(&dir).args(["doctor", "--open"]).output().unwrap(), 2);
    assert_eq!(bad["error"]["code"], "usage");
}

#[test]
fn piped_search_handles_short_flags_as_values() {
    let dir = tempdir().unwrap();
    fs::write(dir.path().join("example-h-V"), b"x").unwrap();
    for query in ["-h", "-V"] {
        let r = check(
            cli(&dir)
                .args(["search", ".", "--query", query])
                .output()
                .unwrap(),
            0,
        );
        assert_eq!(r["matched"], 1);
    }
}

#[test]
fn oversized_verify_is_rejected_before_scanning() {
    let dir = tempdir().unwrap();
    fs::write(dir.path().join("entry"), b"text").unwrap();
    let row = report(&dir, &["space", "."])["items"][0].to_string();
    let input = format!("[{}]", vec![row; 10_001].join(","));
    let mut verify = cli(&dir)
        .arg("verify")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    verify
        .stdin
        .take()
        .unwrap()
        .write_all(input.as_bytes())
        .unwrap();
    let result = check(verify.wait_with_output().unwrap(), 2);
    assert_eq!(result["error"]["code"], "usage");
}

#[test]
fn invalid_arguments_return_structured_usage_errors() {
    let dir = tempdir().unwrap();
    for args in [
        &["delete"][..],
        &["open"],
        &["open", "."],
        &["space", ".", "--open"],
        &["large"],
        &["large", ".", "--min-bytes", "0"],
        &["large", ".", "10", "--min-bytes", "20"],
        &["large", ".", "--since", "10"],
        &["search", "."],
        &["search", ".", "--query", ""],
        &["search", ".", "--query"],
        &["space", ".", "--json"],
        &["space", ".", "--text"],
        &["space", ".", "--limit", "-1"],
        &["space", ".", "--limit", "10001"],
        &["space", ".", "--offset", "10000", "--limit", "1"],
        &["space", ".", "--offset", "18446744073709551615"],
        &["malware", ".", "--since", "never"],
        &["snapshot", ".", "--limit", "1"],
        &["smart", "extra"],
        &["smart", "--unknown"],
    ] {
        let err = check(cli(&dir).args(args).arg("--json").output().unwrap(), 2);
        assert_eq!(err["error"]["code"], "usage", "{args:?}");
        assert!(err["error"]["message"].is_string());
    }
    let output = cli(&dir)
        .arg("space")
        .arg(OsStr::from_bytes(&[0xff]))
        .arg("--json")
        .output()
        .unwrap();
    assert_eq!(check(output, 2)["error"]["code"], "usage");
    let plain = cli(&dir).args(["delete", "--text"]).output().unwrap();
    assert_eq!(plain.status.code(), Some(2));
    assert!(plain.stdout.is_empty());
    assert!(String::from_utf8(plain.stderr).unwrap().contains("--help"));
}

#[test]
fn captured_relative_scans_resolve_against_the_working_directory_without_opening_files() {
    let dir = tempdir().unwrap();
    fs::create_dir(dir.path().join("open")).unwrap();
    fs::write(dir.path().join("open/example"), b"content").unwrap();

    for root in [".", "open"] {
        let output = cli(&dir).args(["space", root]).output().unwrap();
        assert!(output.status.success());
        let report: Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(report["items"][0]["bytes"], 7);
        assert_eq!(report["schema_version"], 1);
        assert!(
            report["items"][0]["path"]
                .as_str()
                .unwrap()
                .starts_with('/')
        );
    }
    let results = report(&dir, &["search", ".", "--query", "open"]);
    assert_eq!(results["matched"], 1);
    let parent = cli(&dir).args(["space", "open/.."]).output().unwrap();
    assert_eq!(parent.status.code(), Some(1));
}

#[test]
fn errors_distinguish_missing_and_disallowed_roots_from_empty_results() {
    let dir = tempdir().unwrap();
    fs::create_dir(dir.path().join("Library")).unwrap();
    symlink(dir.path(), dir.path().join("alias")).unwrap();
    for root in ["missing", "Library", "alias/", "alias/.", "Library/.."] {
        let err = check(
            cli(&dir)
                .args(["--json", "search", root, "--query", "file"])
                .output()
                .unwrap(),
            1,
        );
        assert_eq!(err["error"]["code"], "runtime");
    }
    let empty = report(&dir, &["search", ".", "--query", "file"]);
    assert_eq!(empty["matched"], 0);
    assert_eq!(empty["returned"], 0);
    assert_eq!(empty["truncated"], false);
}

#[test]
fn search_uses_relative_paths_visibility_rules_and_stable_size_ranking() {
    let dir = tempdir().unwrap();
    let root = dir.path().join("Example");
    for name in ["source", ".private", "bundle.app"] {
        fs::create_dir_all(root.join(name)).unwrap();
    }
    for (name, len) in [
        ("file-Z", 6),
        ("source/FILE-Y", 6),
        ("source/file-x", 6),
        ("file-A", 12),
        ("file-B", 2),
        ("file-C", 1),
        ("excluded", 99),
        (".private/file", 99),
        ("bundle.app/file", 99),
    ] {
        fs::write(root.join(name), vec![0; len]).unwrap();
    }
    symlink(root.join("file-A"), root.join("file-link")).unwrap();
    fs::hard_link(root.join("excluded"), root.join("file-hard")).unwrap();
    let args = ["search", "Example", "--query", "File", "--min-bytes", "2"];
    let all = report(&dir, &args);
    assert_eq!(all["matched"], 5);
    assert_eq!(all["matched_bytes"], 32);
    assert_eq!(all["skipped"], 1);
    let mut paged = args.to_vec();
    paged.extend(["--limit", "2", "--offset", "1"]);
    let page = report(&dir, &paged);
    assert_eq!(page["returned"], 2);
    assert_eq!(page["offset"], 1);
    assert_eq!(page["matched_bytes"], 32);
    assert_eq!(page["truncated"], true);
    assert_eq!(page["visited"], all["visited"]);
    assert_eq!(page["items"][0], all["items"][1]);
    assert_eq!(page["items"][1], all["items"][2]);
    assert!(
        page["items"][0]["path"]
            .as_str()
            .unwrap()
            .ends_with("file-Z")
    );
    let totals = report(
        &dir,
        &["search", "Example", "--query", "source/", "--limit", "0"],
    );
    assert_eq!(totals["matched"], 2);
    assert_eq!(totals["returned"], 0);
    assert_eq!(totals["truncated"], true);
    assert_eq!(
        report(&dir, &["search", "Example", "--query", "example"])["matched"],
        0
    );
}

#[test]
fn output_limits_do_not_affect_legacy_or_verification() {
    let dir = tempdir().unwrap();
    for n in 0..113 {
        fs::write(dir.path().join(format!("entry-{n:03}")), vec![0; n + 1]).unwrap();
    }
    let bare = cli(&dir).args(["large", ".", "1"]).output().unwrap();
    let report_json = check(bare, 0);
    assert_eq!(report_json["returned"], 100);
    assert_eq!(report_json["truncated"], true);
    let separate = tempdir().unwrap();
    let app = separate.path().join("scanner");
    fs::copy(env!("CARGO_BIN_EXE_mcclean"), &app).unwrap();
    let legacy = Command::new(&app)
        .env("HOME", dir.path().canonicalize().unwrap())
        .arg("large")
        .arg(dir.path().canonicalize().unwrap())
        .arg("1")
        .output()
        .unwrap();
    assert!(legacy.status.success());
    let full: Value = serde_json::from_slice(&legacy.stdout).unwrap();
    assert_eq!(full["items"].as_array().unwrap().len(), 113);
    assert!(full.get("schema_version").is_none());
    fs::remove_file(app).unwrap();
    let compact = report(&dir, &["large", ".", "--min-bytes", "1"]);
    assert_eq!(compact["returned"], 100);
    assert_eq!(compact["matched"], 113);
    assert_eq!(compact["visited"], full["visited"]);
    assert_eq!(
        compact["items"].as_array().unwrap(),
        &full["items"].as_array().unwrap()[..100]
    );
    let snapshot = report(&dir, &["snapshot", "."]);
    assert_eq!(snapshot["entries"]["entry-112"], 113);
    let space = report(
        &dir,
        &[
            "space", ".", "--query", "ENTRY-1", "--kind", "storage", "--limit", "2",
        ],
    );
    assert_eq!(space["matched"], 13);
    assert_eq!(space["items"][0]["bytes"], 113);
    fs::write(dir.path().join("entry-112"), b"changed").unwrap();
    let mut input = space["items"].as_array().unwrap().clone();
    for (field, mismatch) in [
        ("identity", Value::from("changed")),
        ("directory", Value::from(true)),
        ("bytes", Value::from(500u64)),
    ] {
        let mut bad = input[1].clone();
        bad[field] = mismatch;
        input.push(bad);
    }
    let mut verify = cli(&dir)
        .args(["verify", "--json"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    verify
        .stdin
        .take()
        .unwrap()
        .write_all(Value::Array(input).to_string().as_bytes())
        .unwrap();
    let verified = check(verify.wait_with_output().unwrap(), 0);
    assert_eq!(verified["returned"], 1);
    assert_eq!(
        verified["verification"],
        serde_json::json!({"requested":5,"verified":1,"rejected":4,"complete":false})
    );
    assert_eq!(verified["items"][0], space["items"][1]);
}

#[test]
fn terminal_output_escapes_controls_and_json_preserves_paths() {
    let dir = tempdir().unwrap();
    let name = "Äudio\n\x1b[31m.wav";
    fs::write(dir.path().join(name), b"secret").unwrap();
    let result = report(&dir, &["search", ".", "--query", "äUDIO"]);
    assert!(result["items"][0]["path"].as_str().unwrap().ends_with(name));
    let text = cli(&dir).args(["space", ".", "--text"]).output().unwrap();
    assert!(text.status.success());
    let text = String::from_utf8(text.stdout).unwrap();
    assert_eq!(text.lines().count(), 2);
    assert!(!text.contains('\x1b'));
    assert!(text.contains("6 B"));
}

#[test]
fn an_early_pipe_close_is_successful() {
    let dir = tempdir().unwrap();
    for n in 0..400 {
        fs::write(dir.path().join(format!("file-{n}")), b"x").unwrap();
    }
    let mut reader = cli(&dir)
        .args(["space", ".", "--json", "--limit", "400"])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    drop(reader.stdout.take());
    let result = reader.wait_with_output().unwrap();
    assert!(result.status.success(), "{result:?}");
    assert!(result.stderr.is_empty(), "{result:?}");
}
