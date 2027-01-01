use std::process::Command;

#[test]
fn update_checks_reject_mutations_and_invalid_arguments_before_launch() {
    for values in [
        &["--install"][..],
        &["--apply", "npm"],
        &["--source", "./my-tool"],
        &["--limit", "1001"],
        &["--source", "brew", "--source", "npm"],
        &["--text"],
        &["--limit", "-1"],
        &["--limit", "1", "--limit", "2"],
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_mcclean"))
            .arg("updates")
            .args(values)
            .arg("--json")
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(2));
        let report: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(report["ok"], false);
        assert_eq!(report["error"]["code"], "usage");
    }
}

#[test]
fn local_build_does_not_execute_an_untrusted_helper_or_start_the_desktop() {
    // Cargo's local test binary has no Developer ID. Even an installed signed
    // desktop must be rejected before contacting any app's update service.
    let fixture = tempfile::tempdir().unwrap();
    let marker = fixture.path().join("ran");
    use std::os::unix::fs::PermissionsExt;
    for name in ["open", "codesign", "daily-updates", "plutil", "brew", "npm"] {
        let fake = fixture.path().join(name);
        std::fs::write(&fake, b"#!/bin/sh\n: > \"$MARKER\"\nexit 7\n").unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o700)).unwrap();
    }
    let output = Command::new(env!("CARGO_BIN_EXE_mcclean"))
        .args([
            "updates",
            "--source",
            "standalone",
            "--json",
            "--limit",
            "0",
        ])
        .current_dir(fixture.path())
        .env("HOME", fixture.path())
        .env("PATH", fixture.path())
        .env("MARKER", &marker)
        .output()
        .unwrap();
    assert!(output.status.success());
    let report: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(report["schema_version"], 1);
    assert_eq!(report["command"], "updates");
    assert_eq!(report["complete"], false);
    assert_eq!(report["providers"][0]["status"], "unavailable");
    assert_eq!(report["returned"], 0);
    assert!(!marker.exists());
}
