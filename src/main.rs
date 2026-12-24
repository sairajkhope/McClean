//! Read-only scanner. Only the macOS front end can request a Trash operation.
mod cloud;
mod developer;
mod duplicates;
mod history;
mod protection;

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::{
    collections::hash_map::DefaultHasher,
    env, fs,
    hash::{Hash, Hasher},
    io::{self, Error, ErrorKind},
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering::Relaxed},
    time::{Instant, SystemTime, UNIX_EPOCH},
};

#[derive(Serialize, Deserialize, Debug, Clone)]
struct Item {
    path: PathBuf,
    kind: String,
    bytes: u64,
    modified: i64,
    directory: bool,
    complete: bool,
    token: String,
    identity: String,
    group: Option<String>,
}

#[derive(Default)]
struct Scan {
    artifact_dates: bool,
    skipped: AtomicU64,
    visited: AtomicU64,
    signatures: AtomicU64,
}

#[derive(Serialize)]
struct Report {
    items: Vec<Item>,
    skipped: u64,
    visited: u64,
    millis: u128,
    signatures: u64,
}

fn placeholder(m: &fs::Metadata) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::os::macos::fs::MetadataExt;
        m.st_flags() & 0x40000000 != 0 // SF_DATALESS
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = m;
        false
    }
}

fn file_identity(m: &fs::Metadata) -> String {
    format!(
        "{}-{}-{}-{}",
        m.dev() as u32,
        m.ino(),
        m.ctime(),
        m.ctime_nsec()
    )
}

fn check_root(path: &Path) -> io::Result<fs::Metadata> {
    if !path.is_absolute()
        || path.to_str().is_none()
        || path
            .components()
            .any(|c| c == std::path::Component::ParentDir)
        || path
            .ancestors()
            .any(|p| fs::symlink_metadata(p).map_or(true, |m| m.is_symlink() || placeholder(&m)))
    {
        return Err(Error::other(format!(
            "Inaccessible, linked or offline path: {}",
            path.display()
        )));
    }
    fs::symlink_metadata(path)
}

#[derive(Default)]
struct Tree {
    newest: i64,
    bytes: u64,
    fingerprint: DefaultHasher,
}

impl Scan {
    fn skipped(&self) {
        self.skipped.fetch_add(1, Relaxed);
    }
    fn visit(&self) {
        let n = self.visited.fetch_add(1, Relaxed) + 1;
        if n.is_multiple_of(10000) && env::var_os("MCCLEAN_PROGRESS").is_some() {
            eprintln!("{n}");
        }
    }

    fn children(&self, root: &Path) -> io::Result<Vec<PathBuf>> {
        check_root(root)?;
        Ok(fs::read_dir(root)?
            .filter_map(|entry| match entry {
                Ok(e) if e.file_name().to_str().is_some() => Some(e.path()),
                _ => {
                    self.skipped();
                    None
                }
            })
            .collect())
    }

    // A deterministic snapshot lets the UI detect changes deep inside a folder.
    // Links inside a tree are recorded as entries but never followed.
    fn measure(&self, path: &Path, meta: &fs::Metadata, tree: &mut Tree, depth: u16) -> bool {
        self.visit();
        tree.newest = tree.newest.max(meta.mtime());
        let h = &mut tree.fingerprint;
        (
            path,
            meta.dev(),
            meta.ino(),
            meta.mode(),
            meta.len(),
            meta.mtime(),
            meta.mtime_nsec(),
            meta.ctime(),
            meta.ctime_nsec(),
        )
            .hash(h);
        if depth > 256 || placeholder(meta) {
            self.skipped();
            return false;
        }
        if !meta.is_dir() {
            if meta.is_file() {
                tree.bytes = tree.bytes.saturating_add(meta.len());
            }
            return true;
        }
        let Ok(entries) = fs::read_dir(path) else {
            self.skipped();
            return false;
        };
        let mut complete = true;
        let mut names = Vec::new();
        for e in entries {
            match e {
                Ok(e) => names.push(e.file_name()),
                Err(_) => {
                    self.skipped();
                    complete = false;
                }
            }
        }
        names.sort_unstable();
        for name in names {
            // Generated folders can include local checkouts or project secrets.
            if self.artifact_dates
                && matches!(
                    name.to_str(),
                    Some(".git" | ".hg" | ".svn" | ".env" | ".ssh")
                )
            {
                complete = false;
            }
            let p = path.join(name);
            match fs::symlink_metadata(&p) {
                Ok(m) if m.dev() == meta.dev() => complete &= self.measure(&p, &m, tree, depth + 1),
                _ => {
                    self.skipped();
                    complete = false;
                }
            }
        }
        complete
    }

    fn item(&self, path: &Path, kind: &str) -> Option<Item> {
        let Ok(m) = check_root(path) else {
            self.skipped();
            return None;
        };
        self.measured_item(path, kind, m)
    }

    fn measured_item(&self, path: &Path, kind: &str, m: fs::Metadata) -> Option<Item> {
        let parent = fs::symlink_metadata(path.parent()?).ok()?;
        if (!m.is_file() && !m.is_dir()) || m.dev() != parent.dev() {
            self.skipped();
            return None;
        }
        let mut tree = Tree::default();
        (parent.dev(), parent.ino()).hash(&mut tree.fingerprint);
        let complete = if kind == "Online only" && m.is_file() && placeholder(&m) {
            self.visit();
            tree.bytes = m.len();
            (path, m.dev(), m.ino(), m.len(), m.ctime(), m.ctime_nsec())
                .hash(&mut tree.fingerprint);
            true
        } else {
            self.measure(path, &m, &mut tree, 0)
        };
        Some(Item {
            path: path.into(),
            kind: kind.into(),
            bytes: tree.bytes,
            modified: if self.artifact_dates {
                tree.newest
            } else {
                m.mtime()
            },
            directory: m.is_dir(),
            complete,
            identity: file_identity(&m),
            token: format!("{:016x}", tree.fingerprint.finish()),
            group: None,
        })
    }

    fn optional_children(&self, root: &Path) -> Vec<PathBuf> {
        if let Err(e) = fs::symlink_metadata(root)
            && e.kind() == ErrorKind::NotFound
        {
            return vec![];
        }
        self.children(root).unwrap_or_else(|_| {
            self.skipped();
            vec![]
        })
    }

    fn cleanup(&self, home: &Path, downloads: bool) -> Vec<Item> {
        let mut candidates = vec![];
        for (rel, kind) in [
            ("Library/Caches", "Caches"),
            ("Library/Logs", "Logs"),
            ("Library/Developer/Xcode/DerivedData", "Xcode builds"),
            (
                "Library/Developer/Xcode/iOS DeviceSupport",
                "Device symbols",
            ),
        ] {
            for p in self.optional_children(&home.join(rel)) {
                if visible(&p) {
                    candidates.push((p, kind));
                }
            }
        }
        if downloads {
            for p in self.optional_children(&home.join("Downloads")) {
                if !visible(&p) {
                    continue;
                }
                let Ok(meta) = fs::symlink_metadata(&p) else {
                    self.skipped();
                    continue;
                };
                if !meta.is_file() {
                    continue;
                }
                if matches!(extension(&p).as_str(), "dmg" | "pkg" | "mpkg" | "xip") {
                    candidates.push((p, "Installers"));
                } else if meta.len() >= 50_000_000 {
                    candidates.push((p, "Large downloads"));
                }
            }
        }
        candidates
            .par_iter()
            .filter_map(|(p, k)| self.item(p, k))
            .filter(|i| i.bytes > 0)
            .collect()
    }

    fn files(&self, root: &Path, duplicates: bool, min: u64) -> io::Result<Vec<Item>> {
        let device = check_root(root)?.dev();
        if root.ancestors().any(protected) {
            return Err(Error::other(
                "Choose a personal folder outside system and app locations.",
            ));
        }
        let mut stack = vec![self.children(root)?];
        let mut results = vec![];
        let cutoff = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs() as i64
            - 180 * 86400;
        let library = env::var_os("HOME").map(|p| PathBuf::from(p).join("Library"));
        if library.as_ref().is_some_and(|dir| root.starts_with(dir)) {
            return Err(Error::other("Choose a folder outside your Library."));
        }
        while let Some(paths) = stack.pop() {
            for p in paths {
                if !visible(&p)
                    || protected(&p)
                    || Some(&p) == library.as_ref()
                    || matches!(
                        extension(&p).as_str(),
                        "app"
                            | "bundle"
                            | "framework"
                            | "photoslibrary"
                            | "photolibrary"
                            | "musiclibrary"
                            | "imovielibrary"
                            | "fcpbundle"
                            | "xcodeproj"
                            | "rtfd"
                            | "pages"
                            | "numbers"
                            | "key"
                            | "sparsebundle"
                            | "pvm"
                            | "vmwarevm"
                            | "plugin"
                            | "download"
                    )
                {
                    continue;
                }
                let Ok(m) = fs::symlink_metadata(&p) else {
                    self.skipped();
                    continue;
                };
                if m.is_symlink() || placeholder(&m) || m.dev() != device {
                    self.skipped();
                    continue;
                }
                if m.is_dir() {
                    self.visit();
                    stack.push(self.optional_children(&p));
                } else if m.is_file() && m.len() >= min && m.nlink() == 1 {
                    let kind = if duplicates {
                        "Duplicates"
                    } else if m.mtime() < cutoff {
                        "Older than 180 days"
                    } else {
                        "Recent"
                    };
                    if let Some(item) = self.measured_item(&p, kind, m) {
                        results.push(item)
                    }
                } else {
                    self.visit();
                }
            }
        }
        if duplicates {
            Ok(duplicates::find(self, results))
        } else {
            Ok(results)
        }
    }

    fn run(&self, args: &[String]) -> io::Result<Vec<Item>> {
        let home = PathBuf::from(env::var_os("HOME").ok_or_else(|| Error::other("Missing HOME"))?);
        let mode = args[0].as_str();
        let root = || {
            args.get(1)
                .map(Path::new)
                .ok_or_else(|| Error::other("Choose an absolute folder path."))
        };
        let items = match mode {
            "developer" => developer::scan(self, root()?, false)?,
            "models" => developer::scan(self, &home, true)?,
            "events" => protection::batch(self)?,
            "malware" => protection::scan(
                self,
                root()?,
                args.get(2)
                    .map(|s| s.parse::<i64>())
                    .transpose()
                    .map_err(Error::other)?
                    .unwrap_or(0),
            )?,
            "cloud" | "cloud-duplicates" => cloud::scan(
                self,
                &home,
                root()?,
                args.get(2)
                    .map(|s| s.parse::<u64>())
                    .transpose()
                    .map_err(Error::other)?
                    .unwrap_or(1)
                    .max(1),
                mode == "cloud-duplicates",
            )?,
            "smart" | "cleanup" => self.cleanup(&home, mode == "smart"),
            "large" | "duplicates" => {
                let min = match args.get(2) {
                    Some(s) => s
                        .parse::<u64>()
                        .ok()
                        .filter(|n| *n > 0)
                        .ok_or_else(|| Error::other("Minimum must be positive bytes."))?,
                    None => {
                        if mode == "large" {
                            50_000_000
                        } else {
                            1
                        }
                    }
                };
                self.files(root()?, mode == "duplicates", min)?
            }
            "space" => self
                .children(root()?)?
                .par_iter()
                .filter_map(|p| self.item(p, "Storage"))
                .collect(),
            "apps" => [PathBuf::from("/Applications"), home.join("Applications")]
                .iter()
                .flat_map(|dir| self.optional_children(dir))
                .filter(|p| extension(p) == "app" && visible(p))
                .collect::<Vec<_>>()
                .par_iter()
                .filter_map(|p| self.item(p, "Applications"))
                .collect(),
            "startup" => [
                home.join("Library/LaunchAgents"),
                "/Library/LaunchAgents".into(),
                "/Library/LaunchDaemons".into(),
            ]
            .iter()
            .flat_map(|dir| self.optional_children(dir))
            .filter(|p| extension(p) == "plist")
            .filter_map(|p| {
                self.item(
                    &p,
                    if p.starts_with(&home) {
                        "User agents"
                    } else {
                        "System-wide"
                    },
                )
            })
            .collect(),
            "related" => {
                let id = args
                    .get(1)
                    .ok_or_else(|| Error::other("Missing app identifier"))?;
                if !id.contains('.')
                    || id.split('.').any(str::is_empty)
                    || !id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"-._".contains(&b))
                {
                    return Err(Error::other("Invalid app identifier"));
                }
                [
                    "Caches",
                    "Logs",
                    "Application Support",
                    "Preferences",
                    "Saved Application State",
                ]
                .iter()
                .filter_map(|dir| {
                    let suffix = match *dir {
                        "Preferences" => ".plist",
                        "Saved Application State" => ".savedState",
                        _ => "",
                    };
                    let path = home.join("Library").join(dir).join(format!("{id}{suffix}"));
                    if path.try_exists().unwrap_or(false) {
                        self.item(&path, dir)
                    } else {
                        None
                    }
                })
                .collect()
            }
            "verify" => {
                let input: Vec<Item> = serde_json::from_reader(io::stdin())?;
                input
                    .par_iter()
                    .filter_map(|old| {
                        let now = if old.kind == "Online only" && cloud::in_drive(&home, &old.path)
                        {
                            check_root(old.path.parent()?).ok()?;
                            let m = fs::symlink_metadata(&old.path).ok()?;
                            if !placeholder(&m) || !m.is_file() {
                                return None;
                            }
                            self.measured_item(&old.path, &old.kind, m)?
                        } else {
                            self.item(&old.path, &old.kind)?
                        };
                        if !old.complete
                            || !now.complete
                            || old.token != now.token
                            || !developer::still_generated(old)
                        {
                            return None;
                        }
                        if let Some(ref group) = old.group
                            && duplicates::digest(&now, u64::MAX).ok().as_ref() != Some(group)
                        {
                            return None;
                        }
                        Some(old.clone())
                    })
                    .collect()
            }
            _ => return Err(Error::other("Unknown scan. Try mcclean --help.")),
        };
        Ok(items)
    }
}

fn protected(p: &Path) -> bool {
    matches!(
        p.to_str(),
        Some(
            "/System"
                | "/usr"
                | "/Applications"
                | "/Library"
                | "/bin"
                | "/sbin"
                | "/opt"
                | "/dev"
                | "/private/etc"
                | "/private/var/db"
        )
    ) || matches!(
        extension(p).as_str(),
        "app" | "photoslibrary" | "framework" | "bundle"
    )
}

fn visible(p: &Path) -> bool {
    p.file_name()
        .is_some_and(|s| !s.as_encoded_bytes().starts_with(b"."))
}
fn extension(p: &Path) -> String {
    p.extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

fn main() -> io::Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help") {
        println!(
            "McClean • read-only JSON scans\n  mcclean smart | cleanup | apps | startup\n  mcclean malware /folder [changed_since_unix_seconds]\n  mcclean cloud | cloud-duplicates /synced/folder [minimum_bytes]\n  mcclean developer /folder | models\n  mcclean snapshot /folder\n  mcclean space /folder\n  mcclean large | duplicates /folder [minimum_bytes]\n  mcclean related bundle.identifier\n  mcclean verify < items.json"
        );
        return Ok(());
    }
    if args[0] == "snapshot" {
        let root = args.get(1).ok_or_else(|| Error::other("Choose a folder"))?;
        serde_json::to_writer(
            io::stdout().lock(),
            &history::snapshot(&Scan::default(), Path::new(root))?,
        )?;
        return Ok(());
    }
    if args[0] == "events-stream" {
        return protection::stream();
    }
    if args[0] != "events" {
        rayon::ThreadPoolBuilder::new()
            .num_threads(std::thread::available_parallelism().map_or(2, |n| n.get().min(4)))
            .build_global()
            .unwrap();
    }
    let scan = Scan {
        artifact_dates: matches!(args[0].as_str(), "developer" | "models"),
        ..Scan::default()
    };
    let start = Instant::now();
    let mut items = scan.run(&args)?;
    items.sort_unstable_by(|a, b| {
        b.bytes
            .cmp(&a.bytes)
            .then_with(|| a.group.cmp(&b.group))
            .then_with(|| a.path.cmp(&b.path))
    });
    serde_json::to_writer(
        io::stdout().lock(),
        &Report {
            items,
            skipped: scan.skipped.load(Relaxed),
            visited: scan.visited.load(Relaxed),
            signatures: scan.signatures.load(Relaxed),
            millis: start.elapsed().as_millis(),
        },
    )?;
    Ok(())
}
