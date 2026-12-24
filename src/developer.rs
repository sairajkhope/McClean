use super::*;

// Match generated directories only with positive evidence from the project.
// Never descend into an artifact once selected, even when it is incomplete.
fn classify(path: &Path, name: &str) -> Option<&'static str> {
    let parent = path.parent()?;
    let file = |p: PathBuf| fs::symlink_metadata(p).is_ok_and(|m| m.is_file());
    match name {
        "node_modules" if file(parent.join("package.json")) => Some("Node dependencies"),
        ".next" if file(parent.join("package.json")) && file(path.join("BUILD_ID")) => {
            Some("Next.js builds")
        }
        "target" if file(parent.join("Cargo.toml")) && file(path.join(".rustc_info.json")) => {
            Some("Rust builds")
        }
        ".build" if file(parent.join("Package.swift")) && file(path.join("build.db")) => {
            Some("Swift builds")
        }
        ".venv" | "venv" | "env" if file(path.join("pyvenv.cfg")) => Some("Python environments"),
        "__pycache__"
            if fs::read_dir(path).is_ok_and(|mut files| {
                files.any(|f| f.is_ok_and(|e| extension(&e.path()) == "pyc"))
            }) =>
        {
            Some("Python bytecode")
        }
        _ => None,
    }
}

// A build tree may be unchanged even after its project manifest is removed.
pub(super) fn still_generated(item: &Item) -> bool {
    match item.kind.as_str() {
        "Rust builds"
        | "Node dependencies"
        | "Next.js builds"
        | "Swift builds"
        | "Python environments"
        | "Python bytecode" => {
            item.path
                .file_name()
                .and_then(|name| name.to_str())
                .and_then(|name| classify(&item.path, name))
                == Some(item.kind.as_str())
        }
        _ => true,
    }
}

fn discover(
    scan: &Scan,
    dir: &Path,
    dev: u64,
    depth: usize,
    found: &mut Vec<(PathBuf, &'static str)>,
) {
    if depth > 96 {
        scan.skipped();
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        scan.skipped();
        return;
    };
    for entry in entries {
        scan.visit();
        let Ok(entry) = entry else {
            scan.skipped();
            continue;
        };
        let Ok(ft) = entry.file_type() else {
            scan.skipped();
            continue;
        };
        if !ft.is_dir() {
            continue;
        }
        let p = entry.path();
        let Some(name) = p.file_name().and_then(|s| s.to_str()) else {
            scan.skipped();
            continue;
        };
        if !fs::symlink_metadata(&p).is_ok_and(|m| m.dev() == dev && m.is_dir() && !placeholder(&m))
        {
            scan.skipped();
            continue;
        }
        if let Some(kind) = classify(&p, name) {
            found.push((p, kind));
        } else if !name.starts_with('.')
            && !name.ends_with(".app")
            && !matches!(
                name,
                "Library" | "node_modules" | "Pods" | "vendor" | "target" | "venv"
            )
        {
            discover(scan, &p, dev, depth + 1, found);
        }
    }
}

pub fn scan(scan: &Scan, root: &Path, models: bool) -> io::Result<Vec<Item>> {
    let dev = check_root(root)?.dev();
    let mut found = Vec::new();
    if models {
        for path in scan.optional_children(&root.join(".cache/huggingface/hub")) {
            if path
                .file_name()
                .unwrap()
                .to_string_lossy()
                .starts_with("models--")
                && check_root(&path.join("blobs")).is_ok_and(|m| m.is_dir())
            {
                found.push((path, "Hugging Face"));
            }
        }
        for dir in [".lmstudio/models", ".cache/lm-studio/models"] {
            for author in scan.optional_children(&root.join(dir)) {
                for model in scan.optional_children(&author) {
                    for path in scan.optional_children(&model) {
                        if extension(&path) == "gguf"
                            && check_root(&path).is_ok_and(|m| m.is_file())
                        {
                            found.push((path, "LM Studio"));
                        }
                    }
                }
            }
        }
    } else {
        if !root.is_dir() {
            return Err(Error::other("Choose a project folder"));
        }
        discover(scan, root, dev, 0, &mut found);
    }
    Ok(found
        .par_iter()
        .filter_map(|(p, k)| scan.item(p, k))
        .filter(|i| i.bytes > 0)
        .collect())
}
