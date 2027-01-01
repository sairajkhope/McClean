use std::{
    fs::{self, File},
    io::{Read, Write},
    os::{fd::FromRawFd, unix::fs::symlink},
    path::Path,
    process::{Command, Stdio},
    ptr, thread,
    time::{Duration, Instant},
};

fn command(root: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_mcclean"));
    cmd.arg("tui").current_dir(root).env("HOME", root);
    cmd
}

#[test]
fn dashboard_rejects_redirected_or_automated_requests() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    for args in [&[][..], &["."], &[".", "--apply"], &["--json"], &["--text"]] {
        let output = command(&root).args(args).output().unwrap();
        assert_eq!(output.status.code(), Some(2));
        if args == ["--json"] {
            let json: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
            assert_eq!(json["ok"], false);
            assert_eq!(json["error"]["code"], "usage");
        } else {
            assert!(output.stdout.is_empty());
        }
    }
}

// An actual terminal pair exercises the TTY guard without opening a window.
fn session(root: &Path, keys: &[u8]) -> String {
    let (mut master, mut slave) = (-1, -1);
    // SAFETY: Both fd outputs are writable and the name, settings and size are optional.
    let rc = unsafe {
        libc::openpty(
            &mut master,
            &mut slave,
            ptr::null_mut(),
            ptr::null_mut(),
            ptr::null_mut(),
        )
    };
    assert_eq!(rc, 0);
    // SAFETY: openpty succeeded and each newly allocated fd is consumed once.
    let (mut master, slave) = unsafe { (File::from_raw_fd(master), File::from_raw_fd(slave)) };
    let mut child = command(root)
        .stdin(slave.try_clone().unwrap())
        .stdout(slave)
        .stderr(Stdio::inherit())
        .spawn()
        .unwrap();
    master.write_all(keys).unwrap();
    let reader = thread::spawn(move || {
        let mut data = Vec::new();
        if let Err(error) = master.read_to_end(&mut data) {
            // Some Unix PTYs report EIO when the last slave closes.
            assert_eq!(error.raw_os_error(), Some(libc::EIO));
        }
        String::from_utf8(data).unwrap()
    });
    let deadline = Instant::now() + Duration::from_secs(15);
    while child.try_wait().unwrap().is_none() {
        if Instant::now() > deadline {
            let _ = child.kill();
            let _ = child.wait();
            panic!("terminal session did not exit");
        }
        thread::sleep(Duration::from_millis(10));
    }
    assert!(child.wait().unwrap().success());
    reader.join().unwrap()
}

#[test]
fn dashboard_stays_idle_then_navigates_pages_and_limits_results() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let project = root.join("Project A");
    fs::create_dir(&project).unwrap();
    let unusual = project.join("Äudio\n\x1b[31m.bin");
    File::create(&unusual).unwrap().set_len(50_000_000).unwrap();
    for i in 0..11 {
        fs::write(root.join(format!("note-{i}")), b"x").unwrap();
    }
    let idle = session(&root, b"q\n");
    assert!(!idle.contains("Project A") && !idle.contains("visited"));
    let output = session(
        &root,
        "1\nn\ng 1\np\ng 1\n2\n3\näudio\nu\n3\nNOTE-\nq\n".as_bytes(),
    );
    assert!(output.contains("11–12 of 12"));
    assert!(output.contains("visible folder number"));
    assert!(output.contains("Project A\"/"));
    assert!(output.contains("u Up"));
    assert_eq!(output.matches("1 shown of 1 matches").count(), 2);
    assert!(output.contains("10 shown of 11 matches"));
    assert!(!output.contains('\x1b'));
    assert_eq!(fs::metadata(&unusual).unwrap().len(), 50_000_000);
}

#[test]
fn dashboard_will_not_enter_a_symlink() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let other = tempfile::tempdir().unwrap();
    fs::write(other.path().join("outside-marker"), b"x").unwrap();
    symlink(other.path(), root.join("shortcut")).unwrap();
    let output = session(&root, b"1\ng 1\nq\n");
    assert!(output.contains("linked or offline"));
    assert!(!output.contains("outside-marker"));
}

#[test]
fn canceling_project_cleanup_returns_to_the_dashboard() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let project = root.join("Example");
    let target = project.join("target");
    fs::create_dir_all(&target).unwrap();
    fs::write(project.join("Cargo.toml"), b"").unwrap();
    fs::write(target.join(".rustc_info.json"), b"{}").unwrap();
    let output = session(&root, b"4\n1\n\nq\n1\nq\n");
    assert!(output.contains("Canceled. Nothing moved."), "{output}");
    assert!(output.contains("visited"));
    assert!(target.join(".rustc_info.json").is_file());
}
