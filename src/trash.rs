//! Final transport for explicitly reviewed, freshly revalidated CLI selections.
//! No shell, Finder, daemon, cross-volume copy or permanent deletion fallback.
use crate::Item;
use std::{
    ffi::{CStr, OsStr},
    io::{self, Error, ErrorKind},
    mem::MaybeUninit,
    os::unix::ffi::OsStrExt,
    path::PathBuf,
};

fn denied(message: &'static str) -> Error {
    Error::new(ErrorKind::PermissionDenied, message)
}

fn user() -> io::Result<libc::uid_t> {
    // SAFETY: these functions read the process credentials and take no pointers.
    let (uid, euid, gid, egid) = unsafe {
        (
            libc::getuid(),
            libc::geteuid(),
            libc::getgid(),
            libc::getegid(),
        )
    };
    if uid == 0 || uid != euid || gid != egid {
        return Err(denied("Run cleanup as your signed-in user, without sudo."));
    }
    Ok(uid)
}

/// Derive the action boundary from account records, never from an environment
/// variable, the current directory, a client-supplied path or a scan report.
pub(crate) fn account_home() -> io::Result<PathBuf> {
    let uid = user()?;
    let mut record = MaybeUninit::<libc::passwd>::uninit();
    let mut result = std::ptr::null_mut();
    let mut scratch = vec![0_u8; 16 * 1024];
    // SAFETY: record, scratch and result are valid writable buffers. Copy pw_dir
    // into owned storage before the strings in scratch go out of scope.
    let path = unsafe {
        let status = libc::getpwuid_r(
            uid,
            record.as_mut_ptr(),
            scratch.as_mut_ptr().cast(),
            scratch.len(),
            &mut result,
        );
        if status != 0 {
            return Err(Error::from_raw_os_error(status));
        }
        if result.is_null() || (*result).pw_uid != uid || (*result).pw_dir.is_null() {
            return Err(denied("Cannot identify your home directory."));
        }
        PathBuf::from(OsStr::from_bytes(
            CStr::from_ptr((*result).pw_dir).to_bytes(),
        ))
    };
    if !path.is_absolute() || path.parent().is_none() {
        return Err(denied("No personal home directory."));
    }
    Ok(path)
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn move_to_trash(_: &Item) -> io::Result<PathBuf> {
    Err(Error::new(ErrorKind::Unsupported, "Trash requires macOS."))
}

#[cfg(target_os = "macos")]
pub(crate) fn move_to_trash(item: &Item) -> io::Result<PathBuf> {
    mac::move_in(&account_home()?, item)
}

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use crate::{file_identity, placeholder};
    use std::{
        ffi::CString,
        fs::{File, OpenOptions},
        os::{
            fd::{AsRawFd, FromRawFd},
            unix::fs::{MetadataExt, OpenOptionsExt},
        },
        path::{Component, Path},
    };

    // Darwin sys/stdio.h. libc currently exposes only RENAME_EXCL and RENAME_SWAP.
    const RENAME_NOFOLLOW_ANY: u32 = 0x10;

    fn entry(parent: &File, name: &CStr, mode: i32) -> io::Result<File> {
        // SAFETY: name is a single NUL-terminated component and parent remains
        // open. Never use O_CREAT. Transfer only a successfully opened fd.
        let fd = unsafe {
            libc::openat(
                parent.as_raw_fd(),
                name.as_ptr(),
                mode | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err(Error::last_os_error());
        }
        // SAFETY: openat returned a new descriptor owned by this function.
        Ok(unsafe { File::from_raw_fd(fd) })
    }

    fn local(home: &File) -> io::Result<()> {
        let mut storage = MaybeUninit::<libc::statfs>::uninit();
        // SAFETY: fstatfs initializes storage on success for the open home fd.
        unsafe {
            if libc::fstatfs(home.as_raw_fd(), storage.as_mut_ptr()) != 0 {
                return Err(Error::last_os_error());
            }
            if storage.assume_init().f_flags & libc::MNT_LOCAL as u32 == 0 {
                return Err(denied("Cleanup requires a local home directory."));
            }
        }
        Ok(())
    }

    fn destination(name: &str, collision: bool) -> String {
        if !collision && !name.starts_with('.') {
            return name.into();
        }
        // A folder such as .venv would otherwise be hidden in Finder's Trash.
        // Leave room for the prefix and suffix on filesystems with NAME_MAX=255.
        let prefix = if name.starts_with('.') {
            "McClean "
        } else {
            ""
        };
        let stem = &name[..name.floor_char_boundary(220)];
        if collision || stem != name {
            // SAFETY: arc4random takes no arguments. Exclusivity is enforced
            // by renameatx_np, never by relying on this suffix being unique.
            format!("{prefix}{stem} (McClean {:08x})", unsafe {
                libc::arc4random()
            })
        } else {
            format!("{prefix}{stem}")
        }
    }

    pub(super) fn move_in(home: &Path, item: &Item) -> io::Result<PathBuf> {
        let uid = user()?;
        let relative = item
            .path
            .strip_prefix(home)
            .map_err(|_| denied("Outside the account home."))?;
        let parents = relative
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .ok_or_else(|| denied("Home and its top-level entries are protected."))?;
        let name = relative
            .file_name()
            .and_then(OsStr::to_str)
            .ok_or_else(|| denied("Expected one local item."))?;
        if !item.complete || item.identity.is_empty() {
            return Err(denied("A complete, verified scan is required."));
        }
        let leaf = CString::new(name)?;
        let mut parent = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW_ANY)
            .open(home)?;
        local(&parent)?;
        let account = parent.metadata()?;
        let safe = |m: &std::fs::Metadata| {
            m.is_dir()
                && m.dev() == account.dev()
                && m.uid() == uid
                && m.mode() & 0o022 == 0
                && !placeholder(m)
        };
        if !safe(&account) {
            return Err(denied("The account home is not a private local directory."));
        }
        // Traverse without listing Trash or opening any existing contents.
        let trash = entry(&parent, c".Trash", libc::O_SEARCH).map_err(|e| {
            Error::new(
                e.kind(),
                format!("Cannot open Trash. Check that it exists and the terminal has access. {e}"),
            )
        })?;
        let trash_meta = trash.metadata()?;
        if !safe(&trash_meta) || trash_meta.mode() & 0o077 != 0 {
            return Err(denied("The user's private Trash is unavailable."));
        }
        for part in parents.components() {
            let Component::Normal(component) = part else {
                return Err(denied("Unsafe parent component."));
            };
            parent = entry(
                &parent,
                &CString::new(component.as_bytes())?,
                libc::O_SEARCH,
            )?;
            let m = parent.metadata()?;
            if !safe(&m) || m.ino() == trash_meta.ino() {
                return Err(denied("Linked, shared, offline or protected directory."));
            }
        }

        for retry in 0..4 {
            let target = destination(name, retry != 0);
            let new_name = CString::new(target.as_str())?;
            // Pin the reviewed inode and recheck it immediately before each
            // rename. A changed name must not be accepted on a collision retry.
            let pinned = entry(&parent, &leaf, libc::O_EVTONLY | libc::O_NONBLOCK)?;
            let m = pinned.metadata()?;
            if m.uid() != uid
                || m.dev() != account.dev()
                || placeholder(&m)
                || m.is_dir() != item.directory
                || !(m.is_dir() || (m.is_file() && m.nlink() == 1))
                || file_identity(&m) != item.identity
            {
                return Err(denied(
                    "Selected item changed or is not eligible for Trash.",
                ));
            }
            // SAFETY: both directory descriptors and both individual names
            // remain valid across the syscall. Never replace an existing entry.
            let rc = unsafe {
                libc::renameatx_np(
                    parent.as_raw_fd(),
                    leaf.as_ptr(),
                    trash.as_raw_fd(),
                    new_name.as_ptr(),
                    libc::RENAME_EXCL | RENAME_NOFOLLOW_ANY,
                )
            };
            if rc != 0 {
                let error = Error::last_os_error();
                if error.kind() == ErrorKind::AlreadyExists {
                    continue;
                }
                return Err(error);
            }
            // Darwin has no atomic compare-and-rename by inode. Do not claim
            // success if a concurrent last-component substitution won the race.
            let path = home.join(".Trash").join(target);
            if !entry(&trash, &new_name, libc::O_EVTONLY | libc::O_NONBLOCK)
                .and_then(|f| f.metadata())
                .is_ok_and(|now| now.dev() == m.dev() && now.ino() == m.ino())
            {
                return Err(Error::other(format!(
                    "Move occurred but identity could not be confirmed. Inspect {path:?}."
                )));
            }
            return Ok(path);
        }
        Err(Error::new(
            ErrorKind::AlreadyExists,
            "Could not reserve a name in Trash.",
        ))
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::{Item, mac::move_in};
    use std::{
        fs,
        os::unix::fs::{PermissionsExt, symlink},
        path::{Path, PathBuf},
    };

    fn fixture() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().canonicalize().unwrap();
        for folder in ["", ".Trash", "project"] {
            let path = home.join(folder);
            fs::create_dir_all(&path).unwrap();
            fs::set_permissions(path, fs::Permissions::from_mode(0o700)).unwrap();
        }
        (dir, home)
    }

    fn reviewed(path: &Path) -> Item {
        let m = fs::symlink_metadata(path).unwrap();
        Item {
            path: path.to_owned(),
            identity: crate::file_identity(&m),
            kind: "Caches".into(),
            directory: m.is_dir(),
            bytes: m.len(),
            complete: true,
            token: "fixture".into(),
            modified: 0,
            group: None,
            reusable: false,
        }
    }

    #[test]
    fn moves_only_selected_entries_and_never_replaces_existing_trash() {
        let (_dir, home) = fixture();
        let old = home.join(".Trash/target");
        fs::write(&old, b"retained").unwrap();
        let source = home.join("project/target");
        fs::create_dir(&source).unwrap();
        fs::write(source.join("output"), b"new").unwrap();
        let path = move_in(&home, &reviewed(&source)).unwrap();
        assert_eq!(path.parent(), Some(home.join(".Trash").as_path()));
        assert_eq!(fs::read(old).unwrap(), b"retained");
        assert_eq!(fs::read(path.join("output")).unwrap(), b"new");
        assert!(!source.exists());
        let hidden = home.join("project/.venv");
        fs::create_dir(&hidden).unwrap();
        let dest = move_in(&home, &reviewed(&hidden)).unwrap();
        assert_eq!(dest, home.join(".Trash/McClean .venv"));
        assert!(dest.is_dir());
        let source = home.join("project/Üñicode file");
        fs::write(&source, b"ok").unwrap();
        let result = move_in(&home, &reviewed(&source)).unwrap();
        assert_eq!(fs::read(result).unwrap(), b"ok");
    }

    #[test]
    fn concurrently_trashed_projects_remain_independently_recoverable() {
        let (_dir, home) = fixture();
        let home = &home;
        std::thread::scope(|scope| {
            for value in 0..8 {
                scope.spawn(move || {
                    let project = home.join(format!("project-{value}"));
                    fs::create_dir(&project).unwrap();
                    fs::set_permissions(&project, fs::Permissions::from_mode(0o700)).unwrap();
                    let source = project.join("target");
                    fs::write(&source, [value]).unwrap();
                    let result = move_in(home, &reviewed(&source)).unwrap();
                    assert_eq!(fs::read(result).unwrap(), [value]);
                });
            }
        });
        assert_eq!(fs::read_dir(home.join(".Trash")).unwrap().count(), 8);
    }

    #[test]
    fn rejects_changed_incomplete_linked_and_untrusted_paths() {
        let (_dir, home) = fixture();
        let file = home.join("project/source");
        fs::write(&file, b"before").unwrap();
        let mut stale = reviewed(&file);
        fs::rename(&file, home.join("project/original")).unwrap();
        fs::write(&file, b"changed").unwrap();
        assert!(move_in(&home, &stale).is_err());
        stale = reviewed(&file);
        stale.complete = false;
        assert!(move_in(&home, &stale).is_err());
        symlink(&file, home.join("project/link")).unwrap();
        let mut link = reviewed(&file);
        link.path = home.join("project/link");
        assert!(move_in(&home, &link).is_err());
        symlink(home.join("project"), home.join("alias")).unwrap();
        assert!(move_in(&home, &reviewed(&home.join("alias/source"))).is_err());
        assert!(move_in(&home, &reviewed(&home.join("project/../project/source"))).is_err());
        fs::hard_link(&file, home.join("project/hard")).unwrap();
        assert!(move_in(&home, &reviewed(&file)).is_err());
        assert_eq!(fs::read(file).unwrap(), b"changed");
        assert_eq!(fs::read_dir(home.join(".Trash")).unwrap().count(), 0);
    }

    #[test]
    fn protects_home_and_rejects_replaced_trash() {
        let (_dir, home) = fixture();
        let other = tempfile::tempdir().unwrap();
        let trash = home.join(".Trash");
        let file = home.join("project/file");
        fs::write(&file, b"source").unwrap();
        fs::write(trash.join("file"), b"content").unwrap();
        fs::set_permissions(home.join("project"), fs::Permissions::from_mode(0o775)).unwrap();
        assert!(move_in(&home, &reviewed(&file)).is_err());
        fs::set_permissions(home.join("project"), fs::Permissions::from_mode(0o700)).unwrap();
        assert!(move_in(&home, &reviewed(&home)).is_err());
        assert!(move_in(&home, &reviewed(&home.join("project"))).is_err());
        assert!(move_in(&home, &reviewed(&trash.join("file"))).is_err());
        assert!(move_in(&home, &reviewed(other.path())).is_err());
        fs::set_permissions(&trash, fs::Permissions::from_mode(0o777)).unwrap();
        assert!(move_in(&home, &reviewed(&file)).is_err());
        fs::rename(&trash, home.join("moved")).unwrap();
        assert!(move_in(&home, &reviewed(&file)).is_err());
        symlink(other.path(), &trash).unwrap();
        assert!(move_in(&home, &reviewed(&file)).is_err());
        assert_eq!(fs::read(file).unwrap(), b"source");
        assert_eq!(fs::read_dir(other.path()).unwrap().count(), 0);
    }
}
