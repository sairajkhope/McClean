use super::*;
use sha2::{Digest, Sha256};
use std::{collections::HashMap, io::Read, os::unix::fs::OpenOptionsExt};

pub(super) fn digest(item: &Item, limit: u64) -> io::Result<String> {
    let f = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(&item.path)?;
    let m = f.metadata()?;
    if !m.is_file()
        || m.len() != item.bytes
        || file_identity(&m) != item.identity
        || placeholder(&m)
    {
        return Err(Error::other("Changed file"));
    }
    let mut r = f.take(limit.min(item.bytes));
    let mut h = Sha256::new();
    let mut buf = [0; 131072];
    loop {
        let n = r.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    if r.limit() != 0 || file_identity(&r.get_ref().metadata()?) != item.identity {
        return Err(Error::other("Changed during hashing"));
    }
    Ok(h.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

fn matching(items: Vec<Item>, key: impl Fn(&Item) -> Option<String> + Sync) -> Vec<Item> {
    let keyed: Vec<_> = items
        .into_par_iter()
        .filter_map(|i| key(&i).map(|k| (k, i)))
        .collect();
    let mut groups: HashMap<String, Vec<Item>> = HashMap::new();
    for (k, i) in keyed {
        groups.entry(k).or_default().push(i)
    }
    groups
        .into_iter()
        .filter(|(_, g)| g.len() > 1)
        .flat_map(|(k, mut g)| {
            for i in &mut g {
                i.group = Some(k.clone())
            }
            g
        })
        .collect()
}

pub(super) fn find(scan: &Scan, items: Vec<Item>) -> Vec<Item> {
    let candidates = matching(items, |i| Some(i.bytes.to_string()));
    let hash = |i: &Item, n| digest(i, n).map_err(|_| scan.skipped()).ok();
    let prefixes = matching(candidates, |i| hash(i, 8192));
    matching(prefixes, |i| hash(i, u64::MAX))
}
