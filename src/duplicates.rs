use super::*;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    fmt::Write,
    io::Read,
    os::unix::fs::{FileExt, OpenOptionsExt},
};

const EDGE: usize = 4096;
const SAMPLE: u64 = (EDGE * 2) as u64;
type Fingerprint = [u8; 32];

// Sample hashes are an internal rejection filter only. Never expose them as
// duplicate group identifiers or use them when revalidating a cleanup request.
fn hash(item: &Item, sample: bool) -> io::Result<Fingerprint> {
    let mut f = fs::OpenOptions::new()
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
    let mut h = Sha256::new();
    if sample && item.bytes > SAMPLE {
        let mut buf = [0; EDGE];
        for offset in [0, item.bytes - EDGE as u64] {
            f.read_exact_at(&mut buf, offset)?;
            h.update(&buf[..]);
        }
    } else if item.bytes <= SAMPLE {
        let mut buf = [0; SAMPLE as usize];
        let bytes = &mut buf[..item.bytes as usize];
        f.read_exact(bytes)?;
        h.update(bytes);
    } else {
        let mut reader = (&f).take(item.bytes);
        let mut buf = [0; 131072];
        while reader.limit() > 0 {
            let n = reader.read(&mut buf)?;
            if n == 0 {
                return Err(Error::other("Changed during hashing"));
            }
            h.update(&buf[..n]);
        }
    }
    let m = f.metadata()?;
    if file_identity(&m) != item.identity || m.len() != item.bytes || placeholder(&m) {
        return Err(Error::other("Changed during hashing"));
    }
    Ok(h.finalize().into())
}

fn hex(sum: Fingerprint) -> String {
    let mut text = String::with_capacity(sum.len() * 2);
    for b in sum {
        write!(text, "{b:02x}").unwrap();
    }
    text
}

pub(super) fn digest(item: &Item) -> io::Result<String> {
    hash(item, false).map(hex)
}

// Count collisions without allocating a string and a vector per unique key.
fn retain_repeated<T, K: Eq + Hash>(items: &mut Vec<T>, key: impl Fn(&T) -> K) {
    let mut repeated = HashMap::new();
    for item in items.iter() {
        repeated
            .entry(key(item))
            .and_modify(|v| *v = true)
            .or_insert(false);
    }
    items.retain(|item| repeated[&key(item)]);
}

pub(super) fn find(scan: &Scan, mut items: Vec<Item>) -> Vec<Item> {
    retain_repeated(&mut items, |i| i.bytes);
    let checked = |index: usize, sample| {
        hash(&items[index], sample)
            .map(|sum| (index, sum))
            .map_err(|_| scan.skipped())
            .ok()
    };
    // Keep compact indices during both passes. Equal edges on files of different
    // sizes must never send them into a potentially expensive full read.
    let key = |&(index, sum): &(usize, Fingerprint)| (items[index].bytes, sum);
    let mut candidates: Vec<_> = (0..items.len())
        .into_par_iter()
        .filter_map(|i| checked(i, true))
        .collect();
    retain_repeated(&mut candidates, key);
    if candidates.iter().any(|&(i, _)| items[i].bytes > SAMPLE) {
        candidates = candidates
            .into_par_iter()
            .filter_map(|(i, sum)| {
                if items[i].bytes <= SAMPLE {
                    // Already a full hash, including the identity checks.
                    Some((i, sum))
                } else {
                    checked(i, false)
                }
            })
            .collect();
        retain_repeated(&mut candidates, key);
    }
    for (i, sum) in candidates {
        items[i].group = Some(hex(sum));
    }
    items.retain(|item| item.group.is_some());
    items
}
