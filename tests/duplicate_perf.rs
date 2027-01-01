use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Write,
    path::Path,
    process::{Command, Stdio},
};

const CLI: &str = env!("CARGO_BIN_EXE_mcclean");

fn scan(cmd: &mut Command, root: &Path) -> (Value, String, f64) {
    let start = std::time::Instant::now();
    if cmd.get_program() == CLI || cmd.get_args().any(|arg| arg == CLI) {
        cmd.args(["--json", "--limit", "10000"]);
    }
    let out = cmd
        .env("HOME", root)
        .arg("duplicates")
        .arg(root)
        .output()
        .unwrap();
    let ms = start.elapsed().as_secs_f64() * 1000.;
    let stderr = String::from_utf8(out.stderr).unwrap();
    assert!(out.status.success(), "{stderr}");
    let mut report: Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(report["skipped"], 0);
    (report["items"].take(), stderr, ms)
}

#[test]
fn only_full_file_hashes_are_returned_and_accepted() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let sizes = [1, 4096, 8191, 8192, 8193, 16384, 131073];
    for size in sizes {
        let mut data = vec![0x55; size];
        for label in ["a", "b"] {
            fs::write(root.join(format!("{size}-{label}")), &data).unwrap();
        }
        // Beyond 8192 bytes, both sampled edges match. Only the middle differs.
        data[size / 2] = 0x88;
        fs::write(root.join(format!("{size}-other")), data).unwrap();
    }
    let (mut items, _, _) = scan(&mut Command::new(CLI), &root);
    let rows = items.as_array_mut().unwrap();
    assert_eq!(rows.len(), 2 * sizes.len());
    let sha256 = |size| {
        Sha256::digest(vec![0x55; size])
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>()
    };
    for (size, pair) in sizes.into_iter().rev().zip(rows.chunks(2)) {
        let digest = sha256(size);
        for item in pair {
            assert_eq!(item["bytes"], size);
            assert_eq!(item["group"], digest);
            assert!(!item["path"].as_str().unwrap().ends_with("-other"));
        }
    }

    // A sampled digest in an otherwise valid request must fail revalidation.
    rows[0]["group"] = sha256(8192).into();
    let mut verify = Command::new(CLI)
        .env("HOME", &root)
        .arg("verify")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    verify
        .stdin
        .take()
        .unwrap()
        .write_all(items.to_string().as_bytes())
        .unwrap();
    let out = verify.wait_with_output().unwrap();
    assert!(out.status.success());
    let report: Value = serde_json::from_slice(&out.stdout).unwrap();
    items.as_array_mut().unwrap().remove(0);
    assert_eq!(report["items"], items);
}

// Run with cargo test --release --test duplicate_perf -- --ignored --nocapture.
// Set MCCLEAN_BASELINE to a previous release binary for alternating paired runs.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "manual benchmark with up to 256 MiB of temporary data"]
fn duplicate_benchmark() {
    use std::{env, path::PathBuf};
    let mut binaries = vec![PathBuf::from(CLI)];
    binaries.extend(env::var_os("MCCLEAN_BASELINE").map(PathBuf::from));
    for (workload, count, expected) in [
        ("same header", 256u64, 16),
        ("small pairs", 8192, 8192),
        ("unique sizes", 8192, 0),
        ("distinct headers", 256, 16),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        for i in 0..count {
            let data = match workload {
                "small pairs" => {
                    let mut data = vec![0; 512];
                    data[..8].copy_from_slice(&(i / 2).to_le_bytes());
                    data
                }
                "unique sizes" => vec![0; i as usize + 1],
                _ => {
                    let mut data = vec![0; 1024 * 1024];
                    let tag = if i < 16 { i / 2 } else { i };
                    let start = if workload == "same header" {
                        data.len() - 8
                    } else {
                        0
                    };
                    data[start..start + 8].copy_from_slice(&tag.to_le_bytes());
                    data
                }
            };
            fs::write(root.join(format!("{i:05}.bin")), data).unwrap();
        }
        let mut samples = vec![(Vec::new(), Vec::new()); binaries.len()];
        let mut reference = None;
        // One warmup per binary followed by nine runs. Check the entire item list
        // outside the timed section, including group digests and file identities.
        for run in 0..=9 {
            for offset in 0..binaries.len() {
                let index = (run + offset) % binaries.len();
                let cmd = &mut Command::new("/usr/bin/time");
                let (items, stderr, ms) = scan(cmd.arg("-l").arg(&binaries[index]), &root);
                assert_eq!(items.as_array().unwrap().len(), expected);
                if let Some(rows) = &reference {
                    assert!(&items == rows, "{workload} produced different results");
                } else {
                    reference = Some(items);
                }
                if run > 0 {
                    let rss: u64 = stderr
                        .lines()
                        .find(|l| l.contains("maximum resident set size"))
                        .unwrap()
                        .split_whitespace()
                        .next()
                        .unwrap()
                        .parse()
                        .unwrap();
                    samples[index].0.push(ms);
                    samples[index].1.push(rss);
                }
            }
        }
        for (bin, (mut ms, mut rss)) in binaries.iter().zip(samples) {
            ms.sort_by(f64::total_cmp);
            rss.sort_unstable();
            println!(
                "{workload} {} {:.2} ms {:.2} MiB peak RSS",
                bin.display(),
                ms[4],
                rss[4] as f64 / 1048576.
            );
        }
    }
}
