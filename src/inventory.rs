// Private protocols used by the native app. Cached rows are for visualization
// only. "verify" always remeasures from disk and never consults this module.
use super::*;
use std::{collections::HashMap, io::Read};

fn read_batch() -> io::Result<Vec<Item>> {
    let mut input = Vec::new();
    let limit = 4 * 1024 * 1024;
    io::stdin().take(limit + 1).read_to_end(&mut input)?;
    if input.len() as u64 > limit {
        return Err(Error::other("Oversized inventory"));
    }
    let rows: Vec<Item> = serde_json::from_slice(&input)?;
    if rows.len() > 1024 {
        return Err(Error::other("Too many inventory entries"));
    }
    Ok(rows)
}

pub(super) fn refresh(scan: &Scan, root: &Path) -> io::Result<Vec<Item>> {
    let cached: HashMap<_, _> = read_batch()?
        .into_iter()
        .filter(|row| {
            row.path.parent() == Some(root)
                && row.reusable
                && row.complete
                && row.directory
                && row.kind == "Storage"
                && row.group.is_none()
                && row.bytes <= i64::MAX as u64
                && row.token.len() == 16
                && row.token.bytes().all(|b| b.is_ascii_hexdigit())
        })
        .map(|item| (item.path.clone(), item))
        .collect();
    let device = check_root(root)?.dev();
    Ok(scan
        .children(root)?
        .par_iter()
        .filter_map(|p| {
            let Ok(meta) = check_root(p) else {
                scan.skipped();
                return None;
            };
            if let Some(item) = cached.get(p)
                && meta.is_dir()
                && meta.dev() == device
                && file_identity(&meta) == item.identity
                && meta.mtime() == item.modified
                && fs::read_dir(p).is_ok()
            {
                scan.reused.fetch_add(1, Relaxed);
                scan.visit();
                Some(item.clone())
            } else {
                scan.measured_item(p, "Storage", meta)
            }
        })
        .collect())
}

pub(super) fn paths(scan: &Scan, home: &Path) -> io::Result<Vec<Item>> {
    let batch = read_batch()?;
    if batch
        .iter()
        .any(|item| !item.path.starts_with(home) || item.path == home)
    {
        return Err(Error::other("Choose locations inside the home folder"));
    }
    Ok(batch
        .par_iter()
        .filter_map(|row| scan.item(&row.path, "Storage"))
        .collect())
}

pub(super) fn photos(scan: &Scan, root: &Path) -> io::Result<Vec<Item>> {
    let mut items = Vec::new();
    scan.walk_files(root, 1, |p, _, m| {
        if items.len() < 10_001
            && matches!(
                extension(&p).as_str(),
                "jpg" | "jpeg" | "png" | "heic" | "heif"
            )
        {
            if let Some(item) = scan.measured_item(&p, "Photos", m) {
                items.push(item);
            }
        } else {
            scan.visit();
        }
    })?;
    Ok(items)
}
