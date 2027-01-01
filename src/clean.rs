//! An invocation may select only fresh scanner results. No caller-supplied
//! paths, serialized Items or row numbers can authorize an unattended move.
use super::*;
use serde_json::json;
use sha2::{Digest, Sha256};
use std::fmt::Write as _;
use std::io::{BufRead, IsTerminal, Read, Write};

const BATCH: usize = 100;
const PAGE: usize = 20;

fn usage(message: &str) -> Error {
    Error::new(ErrorKind::InvalidInput, message)
}

struct Options {
    developer: Option<PathBuf>,
    json: bool,
    interactive: bool,
    ids: Vec<String>,
    offset: usize,
    limit: usize,
}

impl Options {
    fn parse(args: &[String]) -> io::Result<Self> {
        let mut developer = None;
        let mut ids = Vec::new();
        let (mut dry, mut yes, mut interactive) = (false, false, false);
        let (mut output, mut offset, mut limit) = (None, None, None);
        let mut args = args.iter().map(String::as_str);
        while let Some(flag) = args.next() {
            match flag {
                "--dry-run" if !dry => dry = true,
                "--interactive" if !interactive => interactive = true,
                "--yes" if !yes => yes = true,
                "--json" | "--text" if output.is_none() => output = Some(flag),
                "--developer" if developer.is_none() => {
                    let path = args
                        .next()
                        .filter(|p| !p.is_empty() && !p.starts_with('-'))
                        .ok_or_else(|| usage("Expected a project folder after --developer"))?;
                    developer = Some(env::current_dir()?.join(path));
                }
                "--limit" | "--offset" => {
                    let dest = if flag == "--limit" {
                        &mut limit
                    } else {
                        &mut offset
                    };
                    if dest.is_some() {
                        return Err(usage("Repeated pagination flag"));
                    }
                    *dest = Some(
                        args.next()
                            .and_then(|s| s.parse::<usize>().ok())
                            .ok_or_else(|| usage("Expected a nonnegative integer"))?,
                    );
                }
                "--apply" => {
                    let id = args
                        .next()
                        .ok_or_else(|| usage("Expected an ID after --apply"))?;
                    if id.len() != 64
                        || !id
                            .bytes()
                            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
                    {
                        return Err(usage("Use an exact ID from clean --dry-run, never a path"));
                    }
                    if ids.len() >= BATCH || ids.iter().any(|old| old == id) {
                        return Err(usage("Choose at most 100 distinct IDs"));
                    }
                    ids.push(id.to_owned());
                }
                _ => return Err(usage("Unknown or repeated argument to clean")),
            }
        }
        if yes == ids.is_empty() {
            return Err(usage("Moving files requires both --apply ID and --yes"));
        }
        if (interactive && yes)
            || ((interactive || yes) && (dry || limit.is_some() || offset.is_some()))
        {
            return Err(usage(
                "Choose one cleanup mode. Pagination is for previews only",
            ));
        }
        let limit = limit.unwrap_or(100);
        if limit > 1000 {
            return Err(usage("Preview at most 1000 items at a time"));
        }
        let json = output == Some("--json");
        if interactive && (json || !io::stdin().is_terminal() || !io::stdout().is_terminal()) {
            return Err(usage(
                "Interactive cleanup requires a terminal and text output",
            ));
        }
        Ok(Self {
            developer,
            json,
            interactive,
            ids,
            offset: offset.unwrap_or_default(),
            limit,
        })
    }
}

// Some sync clients also manage locations outside ~/Library/CloudStorage.
// Inspect attribute *names* only, without following links or hydrating contents.
#[cfg(target_os = "macos")]
fn local_attributes(path: &Path) -> bool {
    let Ok(name) = std::ffi::CString::new(path.as_os_str().as_encoded_bytes()) else {
        return false;
    };
    let mut names = [0u8; 4096];
    // SAFETY: name is a C string. The output buffer is writable for its given length.
    let n = unsafe {
        libc::listxattr(
            name.as_ptr(),
            names.as_mut_ptr().cast(),
            names.len(),
            libc::XATTR_NOFOLLOW,
        )
    };
    let Ok(n) = usize::try_from(n) else {
        return false;
    };
    let Some(names) = names.get_mut(..n) else {
        return false;
    };
    names.make_ascii_lowercase();
    !names.split(|b| *b == 0).any(|name| {
        [
            b"com.apple.fileprovider".as_slice(),
            b"com.apple.icloud",
            b"com.apple.clouddocs",
            b"com.apple.ubiquit",
            b"com.getdropbox",
            b"com.microsoft.onedrive",
        ]
        .iter()
        .any(|prefix| name.starts_with(prefix))
    })
}

#[cfg(not(target_os = "macos"))]
fn local_attributes(_: &Path) -> bool {
    true
}

fn project_boundary(path: &Path) -> bool {
    let name = path
        .file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase();
    protected(path)
        || name.starts_with('.')
        || name == "library"
        || matches!(
            extension(path).as_str(),
            "photolibrary"
                | "musiclibrary"
                | "imovielibrary"
                | "fcpbundle"
                | "sparsebundle"
                | "pvm"
                | "vmwarevm"
                | "plugin"
                | "xcodeproj"
                | "pages"
                | "numbers"
                | "key"
                | "rtfd"
        )
        || [
            "dropbox",
            "onedrive",
            "google drive",
            "icloud drive",
            "box sync",
        ]
        .iter()
        .any(|provider| {
            name.strip_prefix(provider)
                .is_some_and(|suffix| suffix.is_empty() || suffix.starts_with([' ', '-', '(']))
        })
}

struct Scope {
    home: PathBuf,
    root: PathBuf,
    cwd: PathBuf,
    executable: PathBuf,
    developer: bool,
    device: u64,
}

impl Scope {
    fn new(home: PathBuf, developer: Option<&Path>) -> io::Result<Self> {
        let metadata = check_root(&home)?;
        // SAFETY: getuid has no preconditions.
        let owner = unsafe { libc::getuid() };
        if !metadata.is_dir()
            || metadata.uid() != owner
            || metadata.mode() & 0o022 != 0
            || home.parent().is_none()
            || home.ancestors().any(protected)
        {
            return Err(Error::other("Choose a local home directory"));
        }
        let home = fs::canonicalize(home)?;
        let mut scope = Self {
            root: home.clone(),
            home,
            cwd: env::current_dir()?,
            executable: env::current_exe()?,
            developer: developer.is_some(),
            device: metadata.dev(),
        };
        if let Some(path) = developer {
            if !check_root(path)?.is_dir() {
                return Err(Error::other("Choose a project folder"));
            }
            scope.root = fs::canonicalize(path)?;
            // Project-scoped clients may inspect mounted or temporary trees.
            // Outside-home rows are always locked and carry no action ID.
            if scope.root.parent().is_none()
                || scope.root.ancestors().any(protected)
                || (scope.root.starts_with(&scope.home) && !scope.local_path(&scope.root, false))
            {
                return Err(Error::other(
                    "Choose a local project folder outside synced and protected locations",
                ));
            }
        }
        Ok(scope)
    }

    fn name(&self) -> &'static str {
        if self.developer {
            "developer"
        } else {
            "cleanup"
        }
    }

    fn local_path(&self, path: &Path, candidate: bool) -> bool {
        if !path.starts_with(&self.home)
            || cloud::in_drive(&self.home, path)
            || (candidate && path.parent() == Some(&self.home))
        {
            return false;
        }
        // SAFETY: getuid has no preconditions.
        let owner = unsafe { libc::getuid() };
        for p in path.ancestors().take_while(|p| *p != self.home) {
            let Ok(m) = fs::symlink_metadata(p) else {
                return false;
            };
            if m.uid() != owner
                || m.dev() != self.device
                || m.is_symlink()
                || placeholder(&m)
                || ((!candidate || p != path) && m.mode() & 0o022 != 0)
                || (!m.is_dir() && (!m.is_file() || m.nlink() != 1))
                || !local_attributes(p)
            {
                return false;
            }
            // Only a generated leaf (e.g. .venv) may be hidden.
            if protected(p) || (self.developer && !(candidate && p == path) && project_boundary(p))
            {
                return false;
            }
        }
        true
    }

    fn id(&self, row: &Item) -> String {
        let mut hash = Sha256::new();
        for value in [
            "mcclean.clean.v1",
            self.name(),
            self.root.to_str().unwrap(),
            row.path.to_str().unwrap(),
            &row.kind,
            &row.identity,
            &row.token,
        ] {
            hash.update(value.as_bytes());
            hash.update([0]);
        }
        let mut hex = String::with_capacity(64);
        for byte in hash.finalize() {
            write!(hex, "{byte:02x}").expect("writing a digest into a String");
        }
        hex
    }

    fn lock(&self, item: &Item, rules: &[PathBuf]) -> Option<&'static str> {
        if !item.complete {
            return Some("Incomplete or sensitive contents");
        }
        if preferences::blocked(&item.path, rules) {
            return Some("Excluded");
        }
        if !item.path.starts_with(&self.root) || !self.local_path(&item.path, true) {
            return Some("Protected, linked, synced or inaccessible location");
        }
        if self.cwd.starts_with(&item.path) || self.executable.starts_with(&item.path) {
            return Some("Contains the current directory or running CLI");
        }
        None
    }
}

struct Candidate {
    item: Item,
    id: Option<String>,
    reason: Option<&'static str>,
}

impl Candidate {
    fn view(&self) -> serde_json::Value {
        let i = &self.item;
        json!({"id":self.id, "path":i.path, "kind":i.kind, "bytes":i.bytes,
            "modified":i.modified, "directory":i.directory, "complete":i.complete,
            "eligible":self.id.is_some(), "reason":self.reason})
    }
}

struct Plan {
    scope: Scope,
    rows: Vec<Candidate>,
    skipped: u64,
    visited: u64,
    millis: u128,
}

// Carry completed moves through ordinary CLI error handling so a failed batch
// still exits nonzero and produces one JSON document on stdout.
#[derive(Debug)]
struct PartialReceipt(serde_json::Value);

impl std::fmt::Display for PartialReceipt {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(
            self.0["error"]["message"]
                .as_str()
                .unwrap_or("Cleanup stopped before all moves completed."),
        )
    }
}

impl std::error::Error for PartialReceipt {}

pub(crate) fn partial_receipt(error: &io::Error) -> Option<&serde_json::Value> {
    error
        .get_ref()?
        .downcast_ref::<PartialReceipt>()
        .map(|receipt| &receipt.0)
}

fn report_moves(out: &mut dyn Write, result: io::Result<Vec<PathBuf>>) -> io::Result<()> {
    let moved = result.inspect_err(|error| {
        if let Some(items) = partial_receipt(error).and_then(|r| r["items"].as_array()) {
            for item in items {
                // Preserve the original error and exit status even if writing fails.
                if let (Some(source), Some(dest)) =
                    (item["path"].as_str(), item["trash_path"].as_str())
                {
                    let _ = writeln!(out, "Moved {source:?} to {dest:?}");
                }
            }
            let _ = out.flush();
        }
    })?;
    for dest in moved {
        writeln!(out, "Moved to {:?}", dest)?;
    }
    Ok(())
}

fn sum<'a>(items: impl Iterator<Item = &'a Candidate>) -> u64 {
    items.fold(0u64, |bytes, row| bytes.saturating_add(row.item.bytes))
}

impl Plan {
    fn scan(scope: Scope, rules: &[PathBuf]) -> io::Result<Self> {
        let start = Instant::now();
        // Refuse trees containing source-control directories or credentials in either mode.
        let scan = Scan {
            artifact_dates: true,
            ..Default::default()
        };
        let mut items = if scope.developer {
            developer::scan(&scan, &scope.root, false)?
        } else {
            scan.cleanup(&scope.home, false)
        };
        items.sort_unstable_by(|a, b| b.bytes.cmp(&a.bytes).then_with(|| a.path.cmp(&b.path)));
        let rows = items
            .into_iter()
            .map(|item| {
                let reason = scope.lock(&item, rules);
                let id = reason.is_none().then(|| scope.id(&item));
                Candidate { item, id, reason }
            })
            .collect();
        Ok(Self {
            scope,
            rows,
            skipped: scan.skipped.load(Relaxed),
            visited: scan.visited.load(Relaxed),
            millis: start.elapsed().as_millis(),
        })
    }

    fn preview(&self, options: &Options, out: &mut dyn Write) -> io::Result<()> {
        let eligible = self.rows.iter().filter(|r| r.id.is_some());
        let eligible_bytes = sum(eligible.clone());
        let page = self.rows.iter().skip(options.offset).take(options.limit);
        if options.json {
            let items: Vec<_> = page.map(Candidate::view).collect();
            let report = json!({"schema_version":1, "ok":true,"command":"clean","mode":"dry-run",
                "scope":self.scope.name(),"root":self.scope.root, "matched":self.rows.len(),
                "matched_bytes":sum(self.rows.iter()), "eligible":eligible.count(), "eligible_bytes":eligible_bytes,
                "returned":items.len(), "offset":options.offset, "truncated":items.len()<self.rows.len(),
                "skipped":self.skipped, "visited":self.visited, "millis":self.millis,"items":items});
            serde_json::to_writer(&mut *out, &report)?;
            return writeln!(out);
        }
        writeln!(
            out,
            "Preview only · {} eligible ({} bytes) · {} skipped",
            eligible.count(),
            eligible_bytes,
            self.skipped
        )?;
        for row in page.clone() {
            writeln!(
                out,
                "{} bytes  {}  {:?}",
                row.item.bytes, row.item.kind, row.item.path
            )?;
            if let Some(id) = &row.id {
                writeln!(out, "  ID {id}")?;
            } else {
                writeln!(out, "  Locked · {}", row.reason.unwrap_or_default())?;
            }
        }
        writeln!(
            out,
            "Showing {} of {} · offset {}. Nothing moved.",
            page.count(),
            self.rows.len(),
            options.offset
        )
    }

    fn select(&self, ids: &[String]) -> io::Result<Vec<usize>> {
        ids.iter()
            .map(|id| {
                self.rows
                    .iter()
                    .position(|r| r.id.as_ref() == Some(id))
                    .ok_or_else(|| {
                        Error::other(
                            "Unknown, excluded or changed ID. Nothing moved. Preview again.",
                        )
                    })
            })
            .collect()
    }

    fn check_eligibility(&self, index: usize, rules: &[PathBuf]) -> io::Result<()> {
        let row = &self.rows[index];
        if row.id.is_none()
            || self.scope.lock(&row.item, rules).is_some()
            || !developer::still_generated(&row.item)
        {
            return Err(Error::other(
                "An item is no longer eligible. Preview again.",
            ));
        }
        Ok(())
    }

    fn verify(&self, index: usize, rules: &[PathBuf]) -> io::Result<()> {
        self.check_eligibility(index, rules)?;
        let old = &self.rows[index].item;
        let scan = Scan {
            artifact_dates: true,
            ..Default::default()
        };
        if !scan.item(&old.path, &old.kind).is_some_and(|now| {
            now.complete && old.token == now.token && now.identity == old.identity
        }) {
            return Err(Error::other(
                "An item changed, is excluded or cannot be checked. Preview again.",
            ));
        }
        Ok(())
    }

    fn receipt(&self, indices: &[usize], moved: &[PathBuf]) -> serde_json::Value {
        let completed = &indices[..moved.len()];
        let items: Vec<_> = completed
            .iter()
            .zip(moved)
            .map(|(i, destination)| {
                let mut item = self.rows[*i].view();
                item["trash_path"] = json!(destination);
                item
            })
            .collect();
        json!({
            "schema_version":1, "ok":true, "command":"clean", "mode":"apply",
            "scope":self.scope.name(), "root":self.scope.root, "moved":items.len(),
            "moved_bytes":sum(completed.iter().map(|i| &self.rows[*i])), "items":items
        })
    }

    fn apply(
        &self,
        indices: &[usize],
        mut exclusions: impl FnMut() -> io::Result<Vec<PathBuf>>,
        mut trash: impl FnMut(&Item) -> io::Result<PathBuf>,
    ) -> io::Result<Vec<PathBuf>> {
        // Validate the whole selection before moving anything. Check later rows
        // again just before their move, as earlier traversals can take time.
        if indices.len() > 1 {
            let rules = exclusions()?;
            for &index in &indices[1..] {
                self.verify(index, &rules)?;
            }
        }
        let mut moved = Vec::with_capacity(indices.len());
        for &index in indices {
            let result = exclusions()
                .and_then(|rules| self.verify(index, &rules))
                // A deep traversal can outlast a preference or manifest change.
                .and_then(|()| self.check_eligibility(index, &exclusions()?))
                .and_then(|()| trash(&self.rows[index].item));
            match result {
                Ok(dest) => moved.push(dest),
                Err(e) => {
                    let message = format!(
                        "Moved {} of {} to Trash in selection order. Stopped. {e}",
                        moved.len(),
                        indices.len()
                    );
                    if moved.is_empty() {
                        return Err(Error::other(message));
                    }
                    let mut receipt = self.receipt(indices, &moved);
                    receipt["ok"] = json!(false);
                    receipt["error"] = json!({"code":"runtime","message":message});
                    return Err(Error::other(PartialReceipt(receipt)));
                }
            }
        }
        Ok(moved)
    }

    fn commit(&self, selected: &[usize]) -> io::Result<Vec<PathBuf>> {
        if trash::account_home()? != self.scope.home {
            return Err(Error::other(
                "Cleanup requires your actual account home. Nothing moved.",
            ));
        }
        self.apply(selected, preferences::exclusions, trash::move_to_trash)
    }

    fn interactive(
        &mut self,
        out: &mut dyn Write,
        mut input: impl BufRead,
        mut commit: impl FnMut(&Self, &[usize]) -> io::Result<Vec<PathBuf>>,
    ) -> io::Result<()> {
        let mut start = 0;
        while !self.rows.is_empty() {
            start = start.min((self.rows.len() - 1) / PAGE * PAGE);
            writeln!(
                out,
                "{} remaining · {} skipped · {} bytes eligible",
                self.rows.len(),
                self.skipped,
                sum(self.rows.iter().filter(|r| r.id.is_some()))
            )?;
            for (index, row) in self.rows.iter().enumerate().skip(start).take(PAGE) {
                write!(
                    out,
                    "{:>4}  {:>12} B  {}  {:?}",
                    index + 1,
                    row.item.bytes,
                    row.item.kind,
                    row.item.path
                )?;
                if let Some(reason) = row.reason {
                    write!(out, "  [locked · {reason}]")?;
                }
                writeln!(out)?;
            }
            let Some(reply) = prompt(
                &mut input,
                out,
                "Choose row numbers (1,3), next, prev or Enter to finish > ",
            )?
            else {
                return Ok(());
            };
            match reply.as_str() {
                "" | "quit" | "q" => return Ok(()),
                "next" | "n" => {
                    if start + PAGE < self.rows.len() {
                        start += PAGE;
                    }
                    continue;
                }
                "prev" | "p" => {
                    start = start.saturating_sub(PAGE);
                    continue;
                }
                _ => {}
            }
            let Some(indices) = selection(&reply, &self.rows) else {
                writeln!(
                    out,
                    "Choose 1 to 100 different unlocked row numbers, separated by commas."
                )?;
                continue;
            };
            let bytes = sum(indices.iter().map(|i| &self.rows[*i]));
            writeln!(
                out,
                "Move these {} items ({} bytes) to Trash?",
                indices.len(),
                bytes
            )?;
            for &i in &indices {
                writeln!(out, "  {:?}", self.rows[i].item.path)?;
            }
            let Some(confirm) = prompt(
                &mut input,
                out,
                "Type TRASH to confirm, or Enter to cancel > ",
            )?
            else {
                return Ok(());
            };
            if confirm != "TRASH" {
                writeln!(out, "Canceled. Nothing moved.")?;
                continue;
            }
            report_moves(out, commit(self, &indices))?;
            // Keep untouched rows for the next batch, revalidating when selected.
            let mut i = 0;
            self.rows.retain(|_| {
                i += 1;
                !indices.contains(&(i - 1))
            });
        }
        writeln!(out, "No remaining candidates · {} skipped", self.skipped)
    }
}

fn prompt(input: &mut impl BufRead, out: &mut dyn Write, text: &str) -> io::Result<Option<String>> {
    write!(out, "{text}")?;
    out.flush()?;
    let mut line = String::new();
    if input.by_ref().take(8193).read_line(&mut line)? == 0 {
        return Ok(None);
    }
    if line.len() > 8192 || !line.ends_with('\n') {
        return Err(usage("Incomplete or oversized terminal input"));
    }
    Ok(Some(line.trim().to_owned()))
}

fn selection(line: &str, rows: &[Candidate]) -> Option<Vec<usize>> {
    let mut indices = Vec::new();
    for text in line.split(',') {
        let i = text.trim().parse::<usize>().ok()?.checked_sub(1)?;
        if rows.get(i)?.id.is_none() || indices.contains(&i) || indices.len() >= BATCH {
            return None;
        }
        indices.push(i);
    }
    Some(indices)
}

pub(crate) fn run(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let options = Options::parse(args)?;
    let home = env::var_os("HOME").ok_or_else(|| Error::other("Missing HOME"))?;
    let scope = Scope::new(home.into(), options.developer.as_deref())?;
    let mut plan = Plan::scan(scope, &preferences::exclusions()?)?;
    if options.interactive {
        return plan.interactive(out, io::stdin().lock(), Plan::commit);
    }
    if options.ids.is_empty() {
        return plan.preview(&options, out);
    }
    let selected = plan.select(&options.ids)?;
    let result = plan.commit(&selected);
    if options.json {
        let receipt = plan.receipt(&selected, &result?);
        serde_json::to_writer(&mut *out, &receipt)?;
        writeln!(out)
    } else {
        report_moves(out, result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn projects() -> (tempfile::TempDir, Plan) {
        fixture(&["a", "b"])
    }

    fn fixture(names: &[&str]) -> (tempfile::TempDir, Plan) {
        let tmp = tempfile::tempdir().unwrap();
        let home = tmp.path().canonicalize().unwrap();
        let root = home.join("Code");
        for name in names {
            let project = root.join(name);
            fs::create_dir_all(project.join("target")).unwrap();
            fs::write(project.join("Cargo.toml"), "").unwrap();
            fs::write(project.join("target/.rustc_info.json"), "{}").unwrap();
        }
        let scope = Scope::new(home, Some(&root)).unwrap();
        let plan = Plan::scan(scope, &[]).unwrap();
        assert_eq!(plan.rows.len(), names.len());
        assert!(plan.rows.iter().all(|row| row.id.is_some()));
        (tmp, plan)
    }

    #[test]
    fn stale_last_row_aborts_the_batch_before_any_move() {
        for change in ["nested", "manifest"] {
            let (_tmp, plan) = projects();
            let path = &plan.rows[1].item.path;
            if change == "nested" {
                fs::write(path.join(".rustc_info.json"), "changed").unwrap();
            } else {
                fs::remove_file(path.parent().unwrap().join("Cargo.toml")).unwrap();
            }
            let result = plan.apply(&[0, 1], || Ok(vec![]), |_| panic!("unexpected move"));
            assert!(result.is_err());
        }
    }

    #[test]
    fn exclusion_added_during_revalidation_protects_the_parent() {
        let (_tmp, plan) = projects();
        let nested = plan.rows[0].item.path.join(".rustc_info.json");
        let mut exclusions = [vec![], vec![nested]].into_iter();
        let result = plan.apply(
            &[0],
            || Ok(exclusions.next().unwrap()),
            |_| panic!("unexpected move"),
        );
        assert!(result.is_err());
        assert_eq!(exclusions.len(), 0);
    }

    #[test]
    fn transport_failure_reports_the_moved_prefix_in_selection_order() {
        let (_tmp, plan) = projects();
        let mut called = vec![];
        let result = plan.apply(
            &[1, 0],
            || Ok(vec![]),
            |item| {
                called.push(item.path.clone());
                if called.len() > 1 {
                    return Err(Error::other("mock failure"));
                }
                Ok(plan.scope.home.join("mock-destination"))
            },
        );
        assert_eq!(
            called,
            [
                plan.rows[1].item.path.clone(),
                plan.rows[0].item.path.clone()
            ]
        );
        let error = result.unwrap_err();
        let message = error.to_string();
        assert!(message.contains("Moved 1 of 2") && message.contains("mock failure"));
        assert_eq!(error.kind(), ErrorKind::Other);
        let receipt = partial_receipt(&error).unwrap();
        assert_eq!(receipt["schema_version"], 1);
        assert_eq!(receipt["ok"], false);
        assert_eq!(receipt["command"], "clean");
        assert_eq!(receipt["mode"], "apply");
        assert_eq!(
            receipt["error"],
            json!({"code":"runtime", "message":message})
        );
        assert_eq!(receipt["moved"], 1);
        assert_eq!(receipt["moved_bytes"], plan.rows[1].item.bytes);
        assert_eq!(receipt["items"].as_array().unwrap().len(), 1);
        let mut expected = plan.rows[1].view();
        expected["trash_path"] = json!(plan.scope.home.join("mock-destination"));
        assert_eq!(receipt["items"][0], expected);
        assert!(partial_receipt(&Error::other("other CLI error")).is_none());
    }

    #[test]
    fn interactive_failure_keeps_all_completed_destinations_and_stops_at_failure() {
        let (_tmp, mut plan) = fixture(&["a", "b", "c", "d"]);
        let mut output = vec![];
        let mut calls = 0;
        let result = plan.interactive(&mut output, &b"3,1,4,2\nTRASH\n"[..], |plan, indices| {
            plan.apply(
                indices,
                || Ok(vec![]),
                |_| {
                    calls += 1;
                    if calls == 3 {
                        return Err(Error::other("mock failure"));
                    }
                    Ok(plan.scope.home.join(format!("mock-\n{calls}")))
                },
            )
        });
        let error = result.unwrap_err();
        assert_eq!(calls, 3);
        let receipt = partial_receipt(&error).unwrap();
        let items = receipt["items"].as_array().unwrap();
        let text = String::from_utf8(output).unwrap();
        assert_eq!(items.len(), 2);
        assert_eq!(receipt["moved"], 2);
        assert_eq!(
            receipt["moved_bytes"],
            plan.rows[2].item.bytes + plan.rows[0].item.bytes
        );
        for (i, row) in [2, 0].into_iter().enumerate() {
            let source = &plan.rows[row].item.path;
            let dest = plan.scope.home.join(format!("mock-\n{}", i + 1));
            assert_eq!(items[i]["id"], json!(plan.rows[row].id));
            assert_eq!(items[i]["path"], json!(source));
            assert_eq!(items[i]["trash_path"], json!(dest));
            assert!(text.contains(&format!("Moved {source:?} to {dest:?}")));
        }
    }

    #[test]
    fn a_canceled_selection_and_two_confirmed_batches_use_one_plan() {
        let (_tmp, mut plan) = projects();
        let input = b"1,1\n1\nno\n1\nTRASH\n1\nTRASH\n";
        let mut output = vec![];
        let mut moved = vec![];
        let expected: Vec<_> = plan.rows.iter().map(|r| r.item.path.clone()).collect();
        plan.interactive(&mut output, &input[..], |plan, indices| {
            plan.apply(
                indices,
                || Ok(vec![]),
                |item| {
                    moved.push(item.path.clone());
                    let destination = plan.scope.home.join(format!("mock-{}", moved.len()));
                    fs::rename(&item.path, &destination)?;
                    Ok(destination)
                },
            )
        })
        .unwrap();
        let text = String::from_utf8(output).unwrap();
        assert!(text.contains("different unlocked") && text.contains("Canceled"));
        assert_eq!(moved, expected);
        assert!(plan.rows.is_empty());
    }
}
