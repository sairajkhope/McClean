use serde_json::Value;
use std::{
    fs,
    io::Write,
    os::unix::fs::symlink,
    path::{Path, PathBuf},
    process::{Command, Stdio},
};
use tempfile::TempDir;

struct Fixture {
    _dir: TempDir,
    root: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        Self {
            root: dir.path().canonicalize().unwrap(),
            _dir: dir,
        }
    }
    fn file(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let p = self.root.join(name);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(&p, bytes).unwrap();
        p
    }
    fn cmd(&self, mode: &str) -> Command {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
        cmd.env("HOME", &self.root).arg(mode);
        cmd
    }
    fn scan(&self, mode: &str) -> Value {
        let mut cmd = self.cmd(mode);
        if matches!(mode, "duplicates" | "space" | "large") {
            cmd.arg(&self.root);
        }
        run(&mut cmd)
    }
    fn verify(&self, items: &Value) -> Value {
        let mut proc = self
            .cmd("verify")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        proc.stdin
            .take()
            .unwrap()
            .write_all(items.to_string().as_bytes())
            .unwrap();
        let result = proc.wait_with_output().unwrap();
        assert!(result.status.success());
        serde_json::from_slice::<Value>(&result.stdout).unwrap()["items"].clone()
    }
}
fn run(cmd: &mut Command) -> Value {
    let out = cmd.output().unwrap();
    assert!(
        out.status.success(),
        "{:?}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).unwrap()
}

#[test]
fn smart_is_scoped_and_read_only() {
    let f = Fixture::new();
    let keep = f.file("Library/Caches/tool/state", b"some cached data");
    f.file("Library/Logs/output", b"log");
    f.file("Library/Application Support/store", b"private");
    f.file("Downloads/example.DMG", b"installer");
    f.file("Downloads/data.txt", b"note");
    f.file("Downloads/.secret.pkg", b"hidden");
    f.file(
        "Library/Developer/Xcode/DerivedData/project/output",
        b"build",
    );
    assert_eq!(f.scan("cleanup")["items"].as_array().unwrap().len(), 3);
    let report = f.scan("smart");
    assert_eq!(report["items"].as_array().unwrap().len(), 4);
    assert_eq!(report["items"][0]["bytes"], 16);
    assert_eq!(fs::read(keep).unwrap(), b"some cached data");
}

#[test]
fn never_follow_symlinks_or_count_hardlinked_copies() {
    let f = Fixture::new();
    let original = f.file("dir/file", b"one");
    f.file("other", b"one");
    fs::hard_link(&original, f.root.join("hard")).unwrap();
    symlink(&original, f.root.join("alias")).unwrap();
    symlink(&f.root, f.root.join("dir/loop")).unwrap();
    let report = f.scan("space");
    assert_eq!(report["items"].as_array().unwrap().len(), 3);
    assert_eq!(report["items"][0]["bytes"], 3);
    assert!(f.scan("duplicates")["items"].as_array().unwrap().is_empty());
    assert!(
        !f.cmd("large")
            .arg(f.root.join("dir/loop"))
            .output()
            .unwrap()
            .status
            .success()
    );
}

#[test]
fn equal_prefix_does_not_make_a_duplicate() {
    let f = Fixture::new();
    let mut bytes = vec![1; 16384];
    f.file("a", &bytes);
    f.file("some folder/b", &bytes);
    bytes[10000] = 2;
    f.file("c", &bytes);
    f.file(".ignored", &bytes);
    f.file("Skip.app/Contents/d", &bytes);
    let items = &f.scan("duplicates")["items"];
    assert_eq!(items.as_array().unwrap().len(), 2);
    assert_eq!(items[0]["group"], items[1]["group"]);
    assert_eq!(items[0]["group"].as_str().unwrap().len(), 64);
    assert_eq!(f.verify(items), *items);
    let mut changed = items.clone();
    changed[0]["group"] = "mismatch".into();
    assert_eq!(f.verify(&changed).as_array().unwrap().len(), 1);
}

#[test]
fn reject_changed_nested_entries_and_replaced_roots() {
    let f = Fixture::new();
    let p = f.file("Library/Caches/example/sub/file", b"abc");
    let items = &f.scan("cleanup")["items"];
    assert_eq!(f.verify(items), *items);
    fs::write(p, b"updated").unwrap();
    assert_eq!(f.verify(items), serde_json::json!([]));
    let items = &f.scan("cleanup")["items"];
    let path = f.root.join("Library/Caches");
    fs::rename(&path, f.root.join("backup")).unwrap();
    symlink(f.root.join("backup"), &path).unwrap();
    assert_eq!(f.verify(items), serde_json::json!([]));
    assert_eq!(f.scan("cleanup")["items"], serde_json::json!([]));
}

#[test]
fn exact_related_identifiers_only() {
    let f = Fixture::new();
    f.file("Library/Preferences/org.example.tool.plist", b"config");
    f.file("Library/Caches/org.example.toolkit/data", b"unrelated");
    let res = run(f.cmd("related").arg("org.example.tool"));
    assert_eq!(res["items"].as_array().unwrap().len(), 1);
    assert!(
        !f.cmd("related")
            .arg("../data")
            .output()
            .unwrap()
            .status
            .success()
    );
}

#[test]
fn threshold_inclusive_and_paths_preserved() {
    let f = Fixture::new();
    let p = f.file("space ü/sub\nname", b"123");
    f.file("small", b"ab");
    let res = run(f.cmd("large").arg(&f.root).arg("3"));
    assert_eq!(res["items"].as_array().unwrap().len(), 1);
    assert_eq!(Path::new(res["items"][0]["path"].as_str().unwrap()), p);
}

#[test]
fn cloud_roots_thresholds_duplicates_and_verification() {
    let f = Fixture::new();
    let base = "Library/Mobile Documents/com~apple~CloudDocs";
    let dir = f.root.join(base);
    f.file(&format!("{base}/folder/v1"), b"match");
    f.file(&format!("{base}/v2"), b"match");
    f.file(&format!("{base}/tiny"), b"x");
    f.file(&format!("{base}/hidden.app/data"), b"match");
    f.file("Library/CloudStorage/Drive/file", b"example");
    let c = run(f.cmd("cloud").arg(&dir).arg("5"));
    assert_eq!(c["items"].as_array().unwrap().len(), 2);
    assert_eq!(c["items"][0]["kind"], "Downloaded");
    assert_eq!(f.verify(&c["items"]), c["items"]);
    let dup = run(f.cmd("cloud-duplicates").arg(&dir));
    assert_eq!(dup["items"].as_array().unwrap().len(), 2);
    assert!(dup["items"][0]["group"].is_string());
    assert_eq!(
        run(f
            .cmd("cloud")
            .arg(f.root.join("Library/CloudStorage/Drive")))["items"][0]["bytes"],
        7
    );
    for bad in [
        f.root.clone(),
        dir.join(".."),
        f.root.join("Library/CloudStorage"),
    ] {
        assert!(!f.cmd("cloud").arg(bad).output().unwrap().status.success())
    }
}

#[test]
fn developer_requires_markers_prunes_subtrees_and_rechecks() {
    let f = Fixture::new();
    f.file("a/package.json", b"{}");
    let dep = f.file("a/node_modules/nested/.venv/pyvenv.cfg", b"test");
    f.file("b/Cargo.toml", b"");
    f.file("b/target/.rustc_info.json", b"rust");
    f.file("c/.venv/pyvenv.cfg", b"python");
    f.file("bad/target/important", b"keep");
    f.file("bad/node_modules/data", b"keep");
    f.file(".git/x/.venv/pyvenv.cfg", b"ignore");
    symlink(f.root.join("a"), f.root.join("linked")).unwrap();
    let report = run(f.cmd("developer").arg(&f.root));
    let items = &report["items"];
    assert_eq!(items.as_array().unwrap().len(), 3);
    assert_eq!(f.verify(items).as_array().unwrap().len(), 3);
    fs::write(dep, b"changed").unwrap();
    assert_eq!(f.verify(items).as_array().unwrap().len(), 2);
    f.file(".cache/huggingface/hub/models--a--b/blobs/x", b"one");
    f.file(".lmstudio/models/owner/name/x.gguf", b"two");
    f.file(".lmstudio/models/owner/name/keep.txt", b"other");
    assert_eq!(f.scan("models")["items"].as_array().unwrap().len(), 2);
}

#[test]
fn snapshots_are_bounded_and_never_follow_links() {
    let f = Fixture::new();
    f.file("project/output", &[1; 100]);
    symlink(f.root.join("project"), f.root.join("alias")).unwrap();
    for i in 0..520 {
        f.file(&format!("small-{i}"), b"1");
    }
    let report = run(f.cmd("snapshot").arg(&f.root));
    let rows = report["entries"].as_object().unwrap();
    assert_eq!(rows.len(), 512);
    assert_eq!(rows["project"], 100);
    assert_eq!(report["other"], 9);
    assert_eq!(report["omitted"], 10);
}

#[test]
fn rejects_parent_components_even_when_the_destination_exists() {
    let f = Fixture::new();
    f.file("child/content", b"abc");
    let outcome = f
        .cmd("space")
        .arg(f.root.join("child/.."))
        .output()
        .unwrap();
    assert!(!outcome.status.success());
}

#[test]
fn developer_keeps_nested_repositories_for_review() {
    let f = Fixture::new();
    f.file("project/package.json", b"{}");
    f.file(
        "project/node_modules/local/.git/HEAD",
        b"ref: refs/heads/main",
    );
    let report = run(f.cmd("developer").arg(&f.root));
    assert_eq!(report["items"][0]["complete"], false);
    assert_eq!(f.verify(&report["items"]).as_array().unwrap().len(), 0);
}

#[test]
fn rust_cleanup_requires_a_current_project_and_compiler_marker() {
    let f = Fixture::new();
    let manifest = f.file("workspace/Cargo.toml", b"[workspace]");
    f.file("workspace/target/.rustc_info.json", b"{}");
    f.file("workspace/target/debug/example", b"generated");
    f.file("notes/target/.rustc_info.json", b"without manifest");
    f.file("scratch/Cargo.toml", b"");
    f.file("scratch/target/manual", b"no marker");
    let report = run(f.cmd("developer").arg(&f.root));
    let items = &report["items"];
    assert_eq!(items.as_array().unwrap().len(), 1);
    assert_eq!(items[0]["kind"], "Rust builds");
    assert_eq!(f.verify(items).as_array().unwrap().len(), 1);
    fs::remove_file(manifest).unwrap();
    assert_eq!(f.verify(items).as_array().unwrap().len(), 0);
}
