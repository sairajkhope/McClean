//! Local diagnostics. Never launch a tool, request privileges or scan a user directory.
use crate::preferences;
use serde_json::json;
use std::{
    env, fs,
    io::{self, Error, ErrorKind, Write},
    os::unix::fs::MetadataExt,
    path::Path,
};

fn executable(name: &str) -> bool {
    ["/opt/homebrew/bin", "/usr/local/bin"].iter().any(|p| {
        fs::metadata(Path::new(p).join(name)).is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0)
    })
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    if !(args.is_empty() || args == ["--json"] || args == ["--text"]) {
        return Err(Error::new(
            ErrorKind::InvalidInput,
            "Use mcclean doctor [--json | --text]",
        ));
    }
    let mut checks = Vec::new();
    let mut check = |id: &str, ok: bool, optional: bool, hint: &str| {
        let status = if ok {
            "available"
        } else if optional {
            "unavailable"
        } else {
            "attention"
        };
        checks.push(json!({"name":id,"status":status,"optional":optional,"hint":hint}));
    };
    let home = env::var_os("HOME").map(std::path::PathBuf::from);
    check(
        "home",
        home.as_deref()
            .is_some_and(|h| crate::check_root(h).is_ok_and(|m| m.is_dir())),
        false,
        "Use a readable home directory without linked path components.",
    );
    check(
        "config",
        preferences::settings().is_ok(),
        false,
        "Check the CLI settings file and its permissions.",
    );
    check(
        "exclusions",
        preferences::exclusions().is_ok(),
        false,
        "Review CLI and desktop cleanup exclusions before moving files.",
    );
    check(
        "cleanup-user",
        home.as_deref()
            .is_some_and(|h| crate::trash::account_home().is_ok_and(|path| path == h)),
        false,
        "Use your own account and home directory. This check does not attempt a Trash move.",
    );
    let rules = Path::new(
        "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.yara",
    );
    check(
        "xprotect-rules",
        fs::symlink_metadata(rules)
            .is_ok_and(|m| m.is_file() && m.len() > 0 && m.uid() == 0 && m.mode() & 0o022 == 0),
        true,
        "Local system rules are required for the default malware scanner. Run a scan to verify compilation.",
    );
    check(
        "clamav",
        executable("clamscan"),
        true,
        "Optional local second opinion. Database availability is checked at scan time.",
    );
    check(
        "homebrew",
        executable("brew"),
        true,
        "Needed for Homebrew update checks.",
    );
    check(
        "npm",
        executable("npm"),
        true,
        "Needed for global npm update checks.",
    );
    let app = "Applications/Lightning McClean.app/Contents/MacOS/daily-updates";
    check(
        "standalone-helper",
        Path::new("/").join(app).is_file() || home.is_some_and(|h| h.join(app).is_file()),
        true,
        "Standalone checks require a compatible signed installation. Trust is checked on use.",
    );
    let ready = !checks.iter().any(|c| c["status"] == "attention");
    if args == ["--json"] {
        return writeln!(
            out,
            "{}",
            json!({"schema_version":1,"command":"doctor","version":env!("CARGO_PKG_VERSION"),"ok":true,"ready":ready,"checks":checks})
        );
    }
    writeln!(
        out,
        "McClean {} · Local capability checks",
        env!("CARGO_PKG_VERSION")
    )?;
    for c in checks {
        writeln!(
            out,
            "{:<22} {}",
            c["name"].as_str().unwrap(),
            c["status"].as_str().unwrap()
        )?;
        if c["status"] != "available" {
            writeln!(out, "  {}", c["hint"].as_str().unwrap())?;
        }
    }
    writeln!(
        out,
        "Presence checks only. No network, file moves or protection scans performed."
    )
}
