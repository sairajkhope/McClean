// Bounded summaries for dated comparisons. Stream entries without sorting
// every directory, opening file contents or building removal fingerprints.
use super::*;
use std::cmp::Reverse;
use std::collections::BinaryHeap;

#[derive(Serialize, Deserialize)]
pub struct Snapshot {
    pub(crate) entries: std::collections::BTreeMap<String, u64>,
    pub(crate) other: u64,
    pub(crate) omitted: usize,
    pub(crate) skipped: u64,
    pub(crate) visited: u64,
}

fn measure(scan: &Scan, path: &Path, dev: u64, depth: u16) -> Option<u64> {
    scan.visit();
    let meta = fs::symlink_metadata(path).ok()?;
    if meta.dev() != dev || placeholder(&meta) || depth > 256 {
        return None;
    }
    if meta.is_file() {
        return Some(meta.len());
    }
    if !meta.is_dir() {
        return Some(0);
    }
    let mut bytes = 0u64;
    for entry in fs::read_dir(path).ok()? {
        match entry
            .ok()
            .and_then(|e| measure(scan, &e.path(), dev, depth + 1))
        {
            Some(n) => bytes = bytes.saturating_add(n),
            None => scan.skipped(),
        }
    }
    Some(bytes)
}

pub fn snapshot(scan: &Scan, root: &Path) -> io::Result<Snapshot> {
    let dev = check_root(root)?.dev();
    let mut largest = BinaryHeap::new();
    let mut other = 0u64;
    let mut omitted = 0;
    for entry in fs::read_dir(root)? {
        let Ok(entry) = entry else {
            scan.skipped();
            continue;
        };
        let Ok(name) = entry.file_name().into_string() else {
            scan.skipped();
            continue;
        };
        let Some(bytes) = measure(scan, &entry.path(), dev, 0) else {
            scan.skipped();
            continue;
        };
        largest.push(Reverse((bytes, name)));
        if largest.len() > 512 {
            let Reverse((n, _)) = largest.pop().unwrap();
            other = other.saturating_add(n);
            omitted += 1;
        }
    }
    Ok(Snapshot {
        entries: largest
            .into_sorted_vec()
            .into_iter()
            .map(|Reverse((b, s))| (s, b))
            .collect(),
        other,
        omitted,
        skipped: scan.skipped.load(Relaxed),
        visited: scan.visited.load(Relaxed),
    })
}
