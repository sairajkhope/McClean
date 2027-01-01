//! Only disposable fixture homes. Never invoke real Trash on a valid ticket.
use serde_json::Value;
use std::{fs, os::unix::fs::symlink, path::Path, process::Command};

fn cli(home: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
    cmd.env("HOME", home)
        .env_remove("CFFIXED_USER_HOME")
        .current_dir(home);
    cmd
}

fn run(home: &Path, args: &[&str], status: i32) -> Value {
    let result = cli(home)
        .arg("clean")
        .args(args)
        .arg("--json")
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(status), "{args:?} {result:?}");
    let value: Value = serde_json::from_slice(&result.stdout).unwrap();
    assert_eq!(value["schema_version"], 1);
    assert_eq!(value["ok"], status == 0);
    value
}

fn fixture(home: &Path) {
    fs::create_dir_all(home.join("Code/a/target")).unwrap();
    fs::write(home.join("Code/a/Cargo.toml"), "").unwrap();
    fs::write(home.join("Code/a/target/.rustc_info.json"), "{}").unwrap();
    fs::write(home.join("Code/a/target/generated"), "file").unwrap();
}

#[test]
fn linked_project_roots_stay_locked_with_directory_suffixes() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path().canonicalize().unwrap();
    fixture(&home);
    symlink(home.join("Code"), home.join("linked")).unwrap();
    for scope in ["linked", "linked/", "linked/."] {
        let rejected = run(&home, &["--developer", scope], 1);
        assert!(rejected.get("items").is_none());
    }
}

#[test]
fn dry_run_defaults_to_local_cleanup_and_hides_locked_ids() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path().canonicalize().unwrap();
    for name in ["Library/Caches", "Library/Logs", "Downloads"] {
        fs::create_dir_all(home.join(name)).unwrap();
    }
    let name = "Library/Caches/Å\n\x1b[31m";
    fs::write(home.join(name), "text").unwrap();
    fs::write(home.join("Downloads/leave-alone.pkg"), "package").unwrap();
    fs::write(home.join("Library/Logs/log"), "log").unwrap();
    fs::hard_link(home.join("Library/Logs/log"), home.join("copy")).unwrap();
    symlink(home.join("Downloads"), home.join("Library/Caches/alias")).unwrap();

    let first = run(&home, &[], 0);
    assert_eq!(first["command"], "clean");
    assert_eq!(first["mode"], "dry-run");
    assert_eq!(first["scope"], "cleanup");
    assert_eq!(first["matched"], 2);
    assert_eq!(first["eligible"], 1);
    assert_eq!(first["eligible_bytes"], 4);
    assert_eq!(first["skipped"], 1);
    assert!(
        first["items"][0]["id"]
            .as_str()
            .is_some_and(|s| s.len() == 64)
    );
    assert!(first["items"][1]["id"].is_null());
    assert_eq!(first["items"][1]["eligible"], false);
    let page = run(&home, &["--dry-run", "--offset", "1", "--limit", "1"], 0);
    assert_eq!(page["returned"], 1);
    assert_eq!(page["truncated"], true);
    assert_eq!(page["items"][0], first["items"][1]);
    assert_eq!(run(&home, &["--limit", "0"], 0)["returned"], 0);

    let text = cli(&home).args(["clean", "--text"]).output().unwrap();
    let output = String::from_utf8(text.stdout).unwrap();
    assert!(output.contains("Preview only") && !output.contains('\x1b'));
    assert!(home.join(name).exists() && home.join("Downloads/leave-alone.pkg").exists());
}

#[test]
fn ids_are_scope_bound_and_changes_or_new_exclusions_invalidate_them() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path().canonicalize().unwrap();
    fixture(&home);
    let args = ["--developer", "Code"];
    let preview = run(&home, &args, 0);
    let id = preview["items"][0]["id"].as_str().unwrap();
    assert_eq!(preview["scope"], "developer");
    assert_eq!(preview["items"][0]["kind"], "Rust builds");
    assert_eq!(preview["items"][0]["complete"], true);
    assert_eq!(run(&home, &args, 0)["items"][0]["id"], id);
    assert_ne!(
        run(&home, &["--developer", "Code/a"], 0)["items"][0]["id"],
        id
    );
    let apply = ["--developer", "Code", "--apply", id, "--yes"];
    // Even a matching isolated HOME cannot override the account boundary.
    run(&home, &apply, 1);
    assert!(home.join("Code/a/target/generated").exists());

    fs::write(home.join("Code/a/target/generated"), "longer").unwrap();
    assert_ne!(run(&home, &args, 0)["items"][0]["id"], id);
    assert!(
        run(&home, &apply, 1)["error"]["message"]
            .as_str()
            .unwrap()
            .contains("changed ID")
    );
    let response = cli(&home)
        .args(["config", "exclude", "Code/a/target/generated", "--json"])
        .output()
        .unwrap();
    assert!(response.status.success(), "{response:?}");
    let locked = run(&home, &args, 0);
    assert_eq!(locked["eligible"], 0);
    assert_eq!(locked["items"][0]["reason"], "Excluded");
    assert!(locked["items"][0]["id"].is_null());
    assert_eq!(
        fs::read(home.join("Code/a/target/generated")).unwrap(),
        b"longer"
    );
}

#[test]
fn missing_consent_unsafe_scopes_and_tty_only_commands_are_rejected() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path().canonicalize().unwrap();
    fixture(&home);
    let id = "a".repeat(64);
    for args in [
        &["--apply"][..],
        &["--apply", "Code/a/target", "--yes"],
        &["--apply", &id],
        &["--yes"],
        &["--apply", &id, "--apply", &id, "--yes"],
        &["--apply", &id, "--yes", "--limit", "1"],
        &["--apply", &id, "--yes", "--dry-run"],
        &["--interactive"],
        &["--developer"],
        &["--limit", "1001"],
        &["--all"],
    ] {
        assert_eq!(run(&home, args, 2)["error"]["code"], "usage");
    }
    let prompted = cli(&home)
        .args(["clean", "--interactive", "--text"])
        .output()
        .unwrap();
    assert_eq!(prompted.status.code(), Some(2));
    assert!(prompted.stdout.is_empty());
    symlink(home.join("Code"), home.join("Link")).unwrap();
    fs::create_dir_all(home.join("Library/CloudStorage/Drive")).unwrap();
    for root in ["Link", "Code/..", "Library/CloudStorage/Drive"] {
        run(&home, &["--developer", root], 1);
    }
    let external = tempfile::tempdir().unwrap();
    let root = external.path().canonicalize().unwrap();
    fixture(&root);
    let result = run(&home, &["--developer", root.to_str().unwrap()], 0);
    assert_eq!(result["matched"], 1);
    assert_eq!(result["eligible"], 0);
    assert!(result["items"][0]["id"].is_null());
}
