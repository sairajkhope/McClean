use super::*;

pub(super) fn in_drive(home: &Path, path: &Path) -> bool {
    path.starts_with(home.join("Library/Mobile Documents/com~apple~CloudDocs"))
        || path
            .strip_prefix(home.join("Library/CloudStorage"))
            .is_ok_and(|p| p.components().next().is_some())
}

pub(super) fn scan(
    scan: &Scan,
    home: &Path,
    root: &Path,
    min: u64,
    duplicates: bool,
) -> io::Result<Vec<Item>> {
    if !in_drive(home, root)
        || root
            .components()
            .any(|c| matches!(c, std::path::Component::ParentDir))
        || root.ancestors().any(protected)
    {
        return Err(Error::other(
            "Choose an iCloud Drive or File Provider folder",
        ));
    }
    let device = check_root(root)?.dev();
    let mut stack = vec![scan.children(root)?];
    let mut results = vec![];
    while let Some(entries) = stack.pop() {
        for p in entries {
            if !visible(&p)
                || protected(&p)
                || matches!(
                    extension(&p).as_str(),
                    "photoslibrary"
                        | "photolibrary"
                        | "musiclibrary"
                        | "fcpbundle"
                        | "sparsebundle"
                        | "pvm"
                        | "vmwarevm"
                        | "download"
                        | "xcodeproj"
                )
            {
                continue;
            }
            let Ok(m) = fs::symlink_metadata(&p) else {
                scan.skipped();
                continue;
            };
            if m.is_symlink() || m.dev() != device {
                scan.skipped();
                continue;
            }
            if m.is_dir() {
                if placeholder(&m) {
                    scan.skipped();
                    continue;
                }
                if matches!(extension(&p).as_str(), "pages" | "numbers" | "key" | "rtfd") {
                    continue;
                }
                stack.push(scan.optional_children(&p));
                continue;
            }
            if !m.is_file() || m.len() < min || m.nlink() != 1 {
                continue;
            }
            if placeholder(&m) && duplicates {
                scan.skipped();
                continue;
            }
            let kind = if placeholder(&m) {
                "Online only"
            } else {
                "Downloaded"
            };
            if let Some(item) = scan.measured_item(&p, kind, m) {
                results.push(item)
            }
        }
    }
    if duplicates {
        Ok(duplicates::find(scan, results))
    } else {
        Ok(results)
    }
}
