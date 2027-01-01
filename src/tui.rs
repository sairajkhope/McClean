//! A line-oriented dashboard. No terminal modes to restore, timers or UI helpers.
use crate::{Scan, check_root, clean, cli::size, history, protected};
use std::{
    cmp::Reverse,
    collections::BinaryHeap,
    env,
    io::{self, BufRead, Error, ErrorKind, IsTerminal, Read, Write},
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    sync::atomic::Ordering::Relaxed,
};

const PAGE: usize = 10;

fn usage(message: &str) -> Error {
    Error::new(ErrorKind::InvalidInput, message)
}

// Release the stdin lock before handing control to the interactive cleanup flow.
fn prompt(out: &mut dyn Write, label: &str) -> io::Result<Option<String>> {
    write!(out, "{label} ")?;
    out.flush()?;
    let mut line = String::new();
    if io::stdin().lock().take(4096).read_line(&mut line)? == 0 {
        return Ok(None);
    }
    if !line.ends_with('\n') {
        return Err(usage("Incomplete input or line longer than 4,095 bytes"));
    }
    Ok(Some(line.trim().to_owned()))
}

struct Browser {
    root: PathBuf,
    identity: (u64, u64),
    folder: PathBuf,
    rows: Vec<(String, u64)>,
    offset: usize,
}

impl Browser {
    fn new(path: &Path) -> io::Result<Self> {
        let root: PathBuf = env::current_dir()?.join(path).components().collect();
        let meta = check_root(&root)?;
        if !meta.is_dir() || root.parent().is_none() || root.ancestors().any(protected) {
            return Err(Error::other("Choose a personal or project folder"));
        }
        Ok(Self {
            folder: root.clone(),
            root,
            identity: (meta.dev(), meta.ino()),
            rows: Vec::new(),
            offset: 0,
        })
    }

    fn check(&self, folder: &Path) -> io::Result<()> {
        let meta = check_root(folder)?;
        if !folder.starts_with(&self.root)
            || !meta.is_dir()
            || meta.dev() != self.identity.0
            || folder.ancestors().any(protected)
        {
            return Err(Error::other("Choose a folder within the starting location"));
        }
        Ok(())
    }

    fn clear(&mut self) {
        self.rows.clear();
        self.offset = 0;
    }

    fn storage(&mut self, out: &mut dyn Write) -> io::Result<()> {
        self.clear();
        writeln!(out, "Measuring {:?}…", self.folder)?;
        out.flush()?;
        let snapshot = history::snapshot(&Scan::default(), &self.folder)?;
        let total = snapshot
            .entries
            .values()
            .fold(snapshot.other, |n, b| n.saturating_add(*b));
        writeln!(
            out,
            "Storage  ·  {} logical  ·  {} visited  ·  {} skipped",
            size(total),
            snapshot.visited,
            snapshot.skipped
        )?;
        if snapshot.omitted > 0 {
            writeln!(
                out,
                "Other  ·  {} items outside this list  ·  {}",
                snapshot.omitted,
                size(snapshot.other)
            )?;
        }
        self.rows = snapshot.entries.into_iter().collect();
        self.rows
            .sort_unstable_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        self.page(out)
    }

    fn page(&self, out: &mut dyn Write) -> io::Result<()> {
        if self.rows.is_empty() {
            return writeln!(out, "No entries to show.");
        }
        let end = (self.offset + PAGE).min(self.rows.len());
        writeln!(out, "{}–{} of {}", self.offset + 1, end, self.rows.len())?;
        for i in self.offset..end {
            let (name, bytes) = &self.rows[i];
            let mark = if self.check(&self.folder.join(name)).is_ok() {
                "/"
            } else {
                ""
            };
            writeln!(out, "{:>3}  {:>10}  {name:?}{mark}", i + 1, size(*bytes))?;
        }
        Ok(())
    }

    fn enter(&mut self, value: &str) -> io::Result<()> {
        let row = value
            .trim()
            .parse::<usize>()
            .ok()
            .and_then(|i| i.checked_sub(1))
            .filter(|i| (self.offset..self.offset + PAGE).contains(i))
            .and_then(|i| self.rows.get(i))
            .ok_or_else(|| usage("Type g followed by a visible folder number"))?;
        let child = self.folder.join(&row.0);
        self.check(&child)?;
        self.folder = child;
        self.clear();
        Ok(())
    }

    // Stream matching files. Keep only the largest page, even for a broad query.
    fn files(&self, query: Option<&str>, out: &mut dyn Write) -> io::Result<()> {
        writeln!(out, "Searching files…")?;
        out.flush()?;
        let scan = Scan::default();
        let mut largest = BinaryHeap::with_capacity(PAGE);
        let mut matched = 0usize;
        let mut bytes = 0u64;
        let floor = if query.is_some() { 0 } else { 50_000_000 };
        let needle = query.map(str::to_lowercase);
        scan.walk_files(&self.folder, floor, |path, _, meta| {
            scan.visit();
            let relative = path.strip_prefix(&self.folder).unwrap_or(&path);
            if let Some(q) = &needle {
                let path = relative.to_string_lossy();
                let matches = if q.is_ascii() && path.is_ascii() {
                    path.as_bytes()
                        .windows(q.len())
                        .any(|word| word.eq_ignore_ascii_case(q.as_bytes()))
                } else {
                    path.to_lowercase().contains(q)
                };
                if !matches {
                    return;
                }
            }
            matched += 1;
            bytes = bytes.saturating_add(meta.len());
            let candidate = (Reverse(meta.len()), path);
            if largest.len() < PAGE {
                largest.push(candidate);
            } else if let Some(mut worst) = largest.peek_mut()
                && candidate < *worst
            {
                *worst = candidate;
            }
        })?;
        writeln!(
            out,
            "{} shown of {matched} matches  ·  {} logical  ·  {} skipped",
            largest.len(),
            size(bytes),
            scan.skipped.load(Relaxed)
        )?;
        for (Reverse(n), path) in largest.into_sorted_vec() {
            writeln!(
                out,
                "{:>10}  {:?}",
                size(n),
                path.strip_prefix(&self.folder).unwrap_or(&path)
            )?;
        }
        Ok(())
    }
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let path = match args {
        [] => Path::new("."),
        [path] if !path.is_empty() && !path.starts_with('-') => Path::new(path),
        _ => return Err(usage("Usage: mcclean tui [FOLDER]")),
    };
    if !io::stdin().is_terminal() || !io::stdout().is_terminal() {
        return Err(usage(
            "tui needs an interactive terminal. Use mcclean space FOLDER --json for scripts",
        ));
    }
    let mut browser = Browser::new(path)?;
    writeln!(out, "Lightning McClean  ·  Terminal")?;
    loop {
        writeln!(out, "\nFolder  {:?}", browser.folder)?;
        writeln!(
            out,
            "1 Storage   2 Files ≥ 50 MB   3 Search   4 Review project cleanup"
        )?;
        if !browser.rows.is_empty() {
            write!(out, "g N Enter folder (/)   ")?;
            if browser.offset + PAGE < browser.rows.len() {
                write!(out, "n Next page   ")?;
            }
            if browser.offset > 0 {
                write!(out, "p Previous page   ")?;
            }
        }
        if browser.folder != browser.root {
            write!(out, "u Up   ")?;
        }
        let Some(action) = prompt(out, "q Quit   ›")? else {
            return Ok(());
        };
        if action == "q" {
            return Ok(());
        }
        let root = check_root(&browser.root)?;
        if (root.dev(), root.ino()) != browser.identity {
            return Err(Error::other(
                "The starting folder changed. Restart the dashboard.",
            ));
        }
        if action == "u" && browser.folder != browser.root {
            browser.folder.pop();
            browser.clear();
            continue;
        }
        browser.check(&browser.folder)?;
        let result = match action.as_str() {
            "1" => browser.storage(out),
            "2" => {
                browser.clear();
                browser.files(None, out)
            }
            "3" => {
                let Some(query) = prompt(out, "Path contains (Enter to cancel) ›")? else {
                    return Ok(());
                };
                if query.is_empty() {
                    continue;
                }
                browser.check(&browser.folder)?;
                browser.clear();
                browser.files(Some(&query), out)
            }
            "4" => {
                browser.clear();
                writeln!(out, "Checking generated project files…")?;
                out.flush()?;
                clean::run(
                    &[
                        "--developer".into(),
                        browser.folder.to_string_lossy().into_owned(),
                        "--interactive".into(),
                    ],
                    out,
                )
            }
            "n" if browser.offset + PAGE < browser.rows.len() => {
                browser.offset += PAGE;
                browser.page(out)
            }
            "p" if browser.offset >= PAGE => {
                browser.offset -= PAGE;
                browser.page(out)
            }
            s if s.starts_with("g ") => browser.enter(&s[2..]).and_then(|()| browser.storage(out)),
            _ => writeln!(out, "Choose an available command."),
        };
        if let Err(error) = result {
            writeln!(out, "{}", error.to_string().escape_debug())?;
        }
    }
}
