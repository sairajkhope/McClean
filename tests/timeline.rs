use serde_json::{Value, json};
use std::{
    fs,
    io::{BufRead, BufReader},
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
};
use tempfile::TempDir;

struct Fixture {
    _tmp: TempDir,
    home: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let home = tmp.path().canonicalize().unwrap();
        fs::create_dir(home.join("example")).unwrap();
        Self { _tmp: tmp, home }
    }
    fn cmd(&self) -> Command {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
        cmd.env("HOME", &self.home).current_dir(&self.home);
        cmd
    }
    fn write(&self, name: &str, data: &str) {
        fs::write(self.home.join(name), data).unwrap();
    }
    fn call(&self, args: &[&str], status: i32) -> Value {
        let out = self.cmd().args(args).arg("--json").output().unwrap();
        assert_eq!(out.status.code(), Some(status), "{args:?} {out:?}");
        let row: Value = serde_json::from_slice(&out.stdout).unwrap();
        assert_eq!(row["ok"], status == 0);
        assert_eq!(row["schema_version"], 1);
        if status == 0 {
            assert_eq!(row["command"], args[0])
        }
        row
    }
    fn snapshot(&self, file: &str) {
        let s = self.call(&["snapshot", "example"], 0);
        self.write(file, &s.to_string());
    }
}

#[test]
fn compares_saved_and_live_snapshots_with_bounded_output() {
    let t = Fixture::new();
    t.write("example/å", "1234");
    t.write("example/old", "old");
    t.snapshot("before.json");
    t.write("example/å", "1");
    fs::remove_file(t.home.join("example/old")).unwrap();
    t.write("example/new", "new file");
    t.snapshot("after.json");
    let report = t.call(&["diff", "before.json", "after.json"], 0);
    assert_eq!(report, t.call(&["diff", "before.json", "example"], 0));
    assert_eq!(report["before_bytes"], 7);
    assert_eq!(report["after_bytes"], 9);
    assert_eq!(report["delta_bytes"], 2);
    assert_eq!(report["items"][0]["name"], "new");
    assert!(report["items"][0]["before_bytes"].is_null());
    assert_eq!(report["items"][1]["name"], "old");
    assert!(report["items"][1]["after_bytes"].is_null());
    assert_eq!(report["items"][2]["delta_bytes"], -3);
    let summary = t.call(&["diff", "before.json", "example", "--limit", "0"], 0);
    assert_eq!(summary["returned"], 0);
    assert_eq!(summary["matched"], 3);
    assert_eq!(summary["truncated"], true);
    assert_eq!(summary["delta_bytes"], 2);
}

#[test]
fn desktop_history_matches_only_the_latest_record_for_the_exact_root() {
    let t = Fixture::new();
    let history = t
        .home
        .join("Library/Application Support/McClean/storage.json");
    t.call(&["diff", "example"], 1);
    assert!(!history.exists());
    fs::create_dir_all(history.parent().unwrap()).unwrap();
    t.write("example/one", "hello");
    let folder = t.home.join("example");
    let record = |path: &Path, n: u64| {
        json!({
            "root":path, "id":"some-id", "date":2300.0,
            "summary":{"entries":{"one":n},"other":0,"omitted":0,"skipped":0,"visited":1}
        })
    };
    let records = json!([record(&folder, 1), record(&folder, 2), record(&t.home, 3)]).to_string();
    fs::write(&history, &records).unwrap();
    fs::set_permissions(&history, fs::Permissions::from_mode(0o600)).unwrap();
    let report = t.call(&["diff", "example"], 0);
    assert_eq!(report["delta_bytes"], 3);
    assert_eq!(fs::read_to_string(&history).unwrap(), records);
    fs::set_permissions(&history, fs::Permissions::from_mode(0o644)).unwrap();
    t.call(&["diff", "example"], 1);
}

#[test]
fn omitted_or_skipped_names_never_imply_removal_and_totals_include_other() {
    let t = Fixture::new();
    t.write(
        "a",
        &json!({"entries":{"a":6,"b":2},"other":1,"omitted":1,"skipped":0,"visited":3}).to_string(),
    );
    t.write(
        "b",
        &json!({"entries":{"a":2,"c":10},"other":0,"omitted":0,"skipped":1,"visited":3})
            .to_string(),
    );
    let r = t.call(&["diff", "a", "b"], 0);
    assert_eq!(r["delta_bytes"], 3);
    assert_eq!(r["skipped"], 1);
    assert_eq!(r["uncertain"], 2);
    assert_eq!(r["items"].as_array().unwrap().len(), 1);
    assert_eq!(r["items"][0]["delta_bytes"], -4);
}

#[test]
fn rejects_invalid_inputs_and_escapes_untrusted_filenames() {
    let t = Fixture::new();
    for args in [
        &["watch", "example", "--once", "--count", "3"][..],
        &["watch", "example", "--interval", "0"],
        &["watch", "example", "--count", "0"],
        &["watch", "example", "--threshold", "-1"],
        &["watch", "example", "--once", "--text"],
        &["diff", "example", "--once"],
        &["diff"],
    ] {
        t.call(args, 2);
    }
    t.snapshot("before");
    symlink(t.home.join("before"), t.home.join("alias")).unwrap();
    t.call(&["diff", "alias", "example"], 1);
    symlink(t.home.join("example"), t.home.join("link")).unwrap();
    t.call(&["watch", "link", "--once"], 1);
    t.call(&["watch", "example/..", "--once"], 1);
    t.write("invalid", "not json");
    t.call(&["diff", "invalid", "example"], 1);
    fs::File::create(t.home.join("too big"))
        .unwrap()
        .set_len(1_048_577)
        .unwrap();
    t.call(&["diff", "too big", "example"], 1);
    for entries in [json!({"../sneaky":0}), json!({"one":u64::MAX,"two":1})] {
        t.write(
            "bad",
            &json!({"entries":entries,"skipped":0,"other":0,"omitted":0,"visited":2}).to_string(),
        );
        t.call(&["diff", "bad", "example"], 1);
    }
    t.write("example/path\n\x1b[31m", "one");
    let out = t
        .cmd()
        .args(["diff", "before", "example", "--text"])
        .output()
        .unwrap();
    assert!(out.status.success());
    assert!(!out.stdout.contains(&0x1b));
    assert_eq!(String::from_utf8(out.stdout).unwrap().lines().count(), 2);
}

fn watch(t: &Fixture, args: &[&str]) -> Child {
    t.cmd()
        .args([
            "watch",
            "example",
            "--json",
            "--threshold",
            "1",
            "--interval",
            "1",
        ])
        .args(args)
        .stdout(Stdio::piped())
        .spawn()
        .unwrap()
}

#[test]
fn timed_watch_flushes_each_json_line_and_does_not_persist_history() {
    let t = Fixture::new();
    let initial = t.call(&["watch", "example", "--once"], 0);
    assert_eq!(initial["event"], "baseline");
    assert_eq!(initial["after_bytes"], 0);
    let mut child = watch(&t, &["--count", "2"]);
    let mut reader = BufReader::new(child.stdout.take().unwrap()).lines();
    let first: Value = serde_json::from_str(&reader.next().unwrap().unwrap()).unwrap();
    t.write("example/note", "hello");
    let next: Value = serde_json::from_str(&reader.next().unwrap().unwrap()).unwrap();
    assert_eq!(first, initial);
    assert_eq!(next["event"], "growth");
    assert_eq!(next["delta_bytes"], 5);
    assert!(child.wait().unwrap().success());
    assert!(reader.next().is_none());
    assert!(!t.home.join("Library").exists());
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires live macOS FSEvents on a local volume"]
fn native_watch_catches_nested_edits_and_stops_with_its_reader() {
    use std::{sync::mpsc, thread, time::Duration};
    let t = Fixture::new();
    fs::create_dir(t.home.join("example/nested")).unwrap();
    t.write("example/nested/text", "123");
    let mut child = watch(&t, &[]);
    let mut lines = BufReader::new(child.stdout.take().unwrap()).lines();
    let (send, receive) = mpsc::channel();
    thread::spawn(move || {
        for line in lines.by_ref().take(2) {
            let _ = send.send(serde_json::from_str::<Value>(&line.unwrap()).unwrap());
        }
    });
    let initial = receive.recv_timeout(Duration::from_secs(5));
    t.write("example/nested/text", "changed");
    let next = receive.recv_timeout(Duration::from_secs(5));
    for _ in 0..50 {
        if child.try_wait().unwrap().is_some() {
            break;
        }
        thread::sleep(Duration::from_millis(40));
    }
    let _ = child.kill();
    let status = child.wait().unwrap();
    assert_eq!(initial.unwrap()["after_bytes"], 3);
    assert_eq!(next.unwrap()["delta_bytes"], 4);
    assert!(status.success());
}

#[cfg(target_os = "macos")]
#[test]
fn timed_watch_exits_during_a_long_interval_when_reader_disconnects() {
    use std::{thread, time::Duration};
    let t = Fixture::new();
    let mut child = t
        .cmd()
        .args(["watch", "example", "--count", "2", "--interval", "86400"])
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let line = BufReader::new(child.stdout.take().unwrap())
        .lines()
        .next()
        .unwrap()
        .unwrap();
    let first: Value = serde_json::from_str(&line).unwrap();
    assert_eq!(first["event"], "baseline");
    for _ in 0..50 {
        if child.try_wait().unwrap().is_some() {
            break;
        }
        thread::sleep(Duration::from_millis(40));
    }
    let _ = child.kill();
    assert!(child.wait().unwrap().success());
}

#[test]
fn timed_samples_accumulate_small_changes_and_respect_configured_defaults() {
    let t = Fixture::new();
    t.call(&["config", "set", "watch-interval", "1"], 0);
    t.call(&["config", "set", "growth-bytes", "5"], 0);
    t.call(&["config", "set", "limit", "1"], 0);
    let mut child = t
        .cmd()
        .args(["watch", "example", "--count", "3", "--json"])
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut reader = BufReader::new(child.stdout.take().unwrap()).lines();
    let mut next = || serde_json::from_str::<Value>(&reader.next().unwrap().unwrap()).unwrap();
    assert_eq!(next()["event"], "baseline");
    t.write("example/small", "abc");
    let sample = next();
    assert_eq!(sample["event"], "sample");
    assert_eq!(sample["delta_bytes"], 3);
    t.write("example/smaller", "yz");
    let growth = next();
    assert_eq!(growth["event"], "growth");
    assert_eq!(growth["delta_bytes"], 5);
    assert_eq!(growth["matched"], 2);
    assert_eq!(growth["returned"], 1);
    assert_eq!(growth["items"][0]["name"], "small");
    assert!(child.wait().unwrap().success());
}
