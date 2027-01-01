//! Sequential, read-only Smart Scan. Each stage owns its own counters, and
//! drops its full inventory before the next stage starts.
use crate::{Item, Scan, duplicates};
use serde_json::{Value, json};
use std::{
    collections::HashSet,
    env,
    io::{self, Error, ErrorKind, Write},
    path::{Path, PathBuf},
    process::Command,
    sync::atomic::Ordering::Relaxed,
    time::{Duration, Instant},
};

struct Options {
    json: bool,
    paths: bool,
    updates: bool,
    folder: PathBuf,
    limit: usize,
}

fn usage(message: &'static str) -> Error {
    Error::new(ErrorKind::InvalidInput, message)
}

impl Options {
    fn parse(args: &[String]) -> io::Result<Self> {
        let mut flags = HashSet::new();
        let mut folder = None;
        let mut limit = 20;
        let mut input = args.iter().map(String::as_str);
        while let Some(flag) = input.next() {
            if !flags.insert(flag) {
                return Err(usage("Repeated smart --all option"));
            }
            match flag {
                "--all" | "--updates" | "--paths" | "--json" | "--text" => (),
                "--limit" => {
                    limit = input
                        .next()
                        .and_then(|s| s.parse::<usize>().ok())
                        .filter(|n| *n <= 100)
                        .ok_or_else(|| usage("Expected --limit 0 through 100"))?;
                }
                "--folder" => {
                    let path = input
                        .next()
                        .filter(|s| !s.is_empty() && !s.starts_with('-'))
                        .ok_or_else(|| usage("Expected --folder FOLDER"))?;
                    folder = Some(std::path::absolute(path)?);
                }
                _ => return Err(usage("Unsupported smart --all option")),
            }
        }
        if !flags.contains("--all") || (flags.contains("--json") && flags.contains("--text")) {
            return Err(usage("Use smart --all with at most one output format"));
        }
        let home = env::var_os("HOME")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .ok_or_else(|| Error::other("An absolute HOME is required for Smart Scan"))?;
        Ok(Self {
            folder: folder.unwrap_or_else(|| home.join("Downloads")),
            paths: flags.contains("--paths"),
            updates: flags.contains("--updates"),
            json: flags.contains("--json"),
            limit,
        })
    }
}

// Smart Scan has a working-set budget. For a larger folder the dedicated
// duplicates command can still perform its original, unbounded comparison.
fn duplicate_items(scan: &Scan, folder: &Path, capped: &mut bool) -> io::Result<Vec<Item>> {
    let mut items = Vec::new();
    let mut path_budget = 8 * 1024 * 1024usize;
    scan.walk_files(folder, 1, |path, _, metadata| {
        let bytes = path.as_os_str().len();
        if items.len() >= 65_536 || bytes > path_budget {
            *capped = true;
            scan.visit();
            scan.skipped();
        } else if let Some(item) = scan.measured_item(&path, "Duplicates", metadata) {
            path_budget -= bytes;
            items.push(item);
        }
    })?;
    Ok(duplicates::find(scan, items))
}

fn files(stage: &str, options: &Options) -> Value {
    let scan = Scan::default();
    let start = Instant::now();
    let mut capped = false;
    let results = match stage {
        "cleanup" => scan.run(&["smart".into()], 0, 0),
        "duplicates" => duplicate_items(&scan, &options.folder, &mut capped),
        "protection" => match crate::check_root(&options.folder) {
            Ok(meta) if meta.is_dir() => crate::protection::scan(&scan, &options.folder, 0),
            _ => Err(Error::other("Choose an accessible folder")),
        },
        _ => unreachable!(),
    };
    let skipped = scan.skipped.load(Relaxed);
    let mut stage_report = json!({
        "visited": scan.visited.load(Relaxed),
        "skipped": skipped,
        "millis": start.elapsed().as_millis()
    });
    // Never copy arbitrary paths or operating system diagnostics to the summary.
    let Ok(mut items) = results else {
        stage_report["status"] = json!("error");
        stage_report["error"] = json!(match stage {
            "protection" => "Check the folder, permissions and local protection rules.",
            _ => "Check the folder and permissions.",
        });
        return stage_report;
    };
    let complete = skipped == 0 && items.iter().all(|item| item.complete);
    stage_report["status"] = json!(if complete { "ok" } else { "partial" });
    stage_report["matched"] = json!(items.len());
    match stage {
        "cleanup" => {
            stage_report["logical_bytes"] = json!(
                items
                    .iter()
                    .fold(0u64, |total, item| total.saturating_add(item.bytes))
            );
        }
        "duplicates" => {
            stage_report["candidate_limit_reached"] = json!(capped);
            let groups: HashSet<_> = items
                .iter()
                .filter_map(|item| item.group.as_deref())
                .collect();
            stage_report["groups"] = json!(groups.len());
        }
        "protection" => {
            stage_report["signatures"] = json!(scan.signatures.load(Relaxed));
            stage_report["coverage"] = json!(scan.coverage.summary());
        }
        _ => unreachable!(),
    }
    if options.paths {
        let ordering = |a: &Item, b: &Item| {
            b.bytes
                .cmp(&a.bytes)
                .then_with(|| a.group.cmp(&b.group))
                .then_with(|| a.path.cmp(&b.path))
        };
        if items.len() > options.limit {
            items.select_nth_unstable_by(options.limit, ordering);
            items.truncate(options.limit);
            stage_report["truncated"] = json!(true);
        } else {
            stage_report["truncated"] = json!(false);
        }
        items.sort_unstable_by(ordering);
        let mut previous = None;
        let mut group = 0;
        let rows: Vec<_> = items
            .iter()
            .map(|item| {
                let mut row = json!({
                    "path": item.path,
                    "bytes": item.bytes,
                    "kind": item.kind.chars().take(256).collect::<String>(),
                    "complete": item.complete
                });
                if let Some(hash) = item.group.as_deref() {
                    if previous != Some(hash) {
                        previous = Some(hash);
                        group += 1;
                    }
                    row["group"] = json!(group);
                }
                row
            })
            .collect();
        stage_report["items"] = Value::Array(rows);
    }
    stage_report
}

fn blockers(data: &str) -> Option<usize> {
    if !data.contains("Assertion status system-wide:") {
        return None;
    }
    let mut names = HashSet::new();
    for line in data.lines() {
        let Some(pid) = line.trim_start().strip_prefix("pid ") else {
            continue;
        };
        let Some((number, rest)) = pid.split_once('(') else {
            continue;
        };
        let Some((name, details)) = rest.split_once("):") else {
            continue;
        };
        if number.parse::<u32>().is_ok()
            && !name.is_empty()
            && details
                .split_ascii_whitespace()
                .any(|part| matches!(part, "PreventUserIdleSystemSleep" | "PreventSystemSleep"))
        {
            names.insert(name);
        }
    }
    Some(names.len())
}

fn sleep_check() -> io::Result<usize> {
    let mut command = Command::new("/usr/bin/pmset");
    command
        .args(["-g", "assertions"])
        .current_dir("/")
        .env_clear()
        .env("LC_ALL", "C");
    let (status, bytes) =
        crate::update_cli::capture(&mut command, false, Instant::now() + Duration::from_secs(3))?;
    if status != 0 {
        return Err(Error::other("Sleep check failed"));
    }
    blockers(&String::from_utf8_lossy(&bytes))
        .ok_or_else(|| Error::other("Unexpected sleep report"))
}

fn update_summary(result: io::Result<Value>) -> Value {
    if let Ok(report) = result
        && let Some(count) = report["matched"].as_u64()
    {
        return json!({
            "status": if report["complete"] == true { "ok" } else { "partial" },
            "matched": count
        });
    }
    json!({"status":"error", "error":"Update check unavailable."})
}

fn text(out: &mut dyn Write, stages: &Value) -> io::Result<()> {
    writeln!(out, "Smart Scan · read-only · results can overlap")?;
    for (key, name) in [
        ("cleanup", "Cleanup"),
        ("duplicates", "Duplicates"),
        ("protection", "Protection"),
        ("maintenance", "Sleep blockers"),
        ("updates", "Updates"),
    ] {
        let report = &stages[key];
        write!(
            out,
            "{name} · {}",
            report["status"].as_str().unwrap_or("error")
        )?;
        if let Some(message) = report["error"].as_str() {
            write!(out, " · {message}")?;
        } else if key == "duplicates" {
            write!(out, " · {} groups", report["groups"])?;
        } else if let Some(n) = report["matched"].as_u64() {
            write!(out, " · {n}")?;
            if key == "cleanup" {
                write!(out, " · {} bytes to review", report["logical_bytes"])?;
            }
            if key == "protection" {
                write!(out, " possible matches · {} rules", report["signatures"])?;
            }
        }
        if let Some(visited) = report["visited"].as_u64() {
            write!(out, " · {visited} checked · {} skipped", report["skipped"])?;
        }
        if report["candidate_limit_reached"] == true {
            write!(out, " · candidate limit reached")?;
        }
        if report["truncated"] == true {
            write!(out, " · showing a subset")?;
        }
        writeln!(out)?;
        if let Some(items) = report["items"].as_array() {
            for item in items {
                write!(
                    out,
                    "  {} B  {}  {}",
                    item["bytes"],
                    item["kind"].as_str().unwrap_or("").escape_debug(),
                    item["path"].as_str().unwrap_or("").escape_debug()
                )?;
                if let Some(group) = item["group"].as_u64() {
                    write!(out, "  group {group}")?;
                }
                writeln!(out)?;
            }
        }
    }
    Ok(())
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let options = Options::parse(args)?;
    let mut stages = json!({});
    for key in ["cleanup", "duplicates", "protection"] {
        stages[key] = files(key, &options);
    }
    stages["maintenance"] = match sleep_check() {
        Ok(count) => json!({"status":"ok", "matched":count}),
        Err(_) => json!({"status":"error", "error":"Sleep assertions unavailable."}),
    };
    stages["updates"] = if options.updates {
        update_summary(crate::update_cli::check())
    } else {
        json!({"status":"disabled"})
    };
    if !options.json {
        return text(out, &stages);
    }
    let complete = stages
        .as_object()
        .unwrap()
        .values()
        .all(|stage| stage["status"] == "ok" || stage["status"] == "disabled");
    let response = json!({
        "ok": true, "schema_version": 1, "command": "smart", "all": true,
        "complete": complete, "paths": options.paths, "stages": stages
    });
    serde_json::to_writer(&mut *out, &response)?;
    writeln!(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sleep_blockers_count_distinct_names_only() {
        let output = "Assertion status system-wide:\n\
          PreventSystemSleep 1\n\
          pid 123(Example): [0x1] 00:04:01 PreventSystemSleep named: \"Example task\"\n\
          pid 123(Example): [0x2] 00:02:01 PreventUserIdleSystemSleep named: \"Second task\"\n\
          pid 345(Other app): [0x3] 00:07:01 PreventUserIdleSystemSleep\n\
          pid 678(Observer): [0x4] 00:02:01 PreventSystemSleepSecurityIndicator";
        assert_eq!(blockers(output), Some(2));
        assert_eq!(blockers("Assertion status system-wide:\n"), Some(0));
        assert_eq!(blockers("unexpected output"), None);
    }

    #[test]
    fn update_results_reveal_only_totals() {
        let result = update_summary(Ok(json!({
            "matched":4, "complete":false, "items":[{"name":"Sensitive","path":"/example"}]
        })));
        assert_eq!(result, json!({"status":"partial","matched":4}));
        let failed = update_summary(Err(Error::other("/private/package")));
        assert_eq!(failed["status"], "error");
        assert!(!failed.to_string().contains("private"));
    }
}
