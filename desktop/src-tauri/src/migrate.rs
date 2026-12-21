// From the native Mac app (desktop 2.0.x, Swift, sandboxed) to this app, on its first start on a Mac.
//
// Both apps have the same bundle ID, so the native app's sandbox container is this app's own old data. What it kept
// there and what is copied over:
//   Library/Application Support/Signatures/*.png  saved signatures  -> <data>/Signatures/<id>.png
//   Library/Application Support/Initials/*.png    saved initials    -> <data>/Initials/<id>.png
//   Library/Preferences/<bundle id>.plist         appearance, autoUpdate -> <data>/settings.json
// Pinned and recent files are not: the native app kept them as security-scoped bookmarks only it can resolve.
// Nothing in the container is changed or removed.
//
// It runs only when this app has no settings yet (settings.json is written on the first start), so it happens once.
// A user who comes from the native app does not get the welcome guide again (`welcomed`).
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use serde_json::json;

const PNG_MAGIC: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];
/// The store refuses larger signatures (store.rs add_signature).
const MAX_PNG: u64 = 4_000_000;

/// What was copied over (for the log and the tests).
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Moved {
    pub signatures: usize,
    pub initials: usize,
    pub settings: bool,
}

/// The native app's container `Library` folder for a bundle ID, in the user's home folder.
pub fn container_library(home: &Path, bundle_id: &str) -> PathBuf {
    home.join("Library/Containers").join(bundle_id).join("Data/Library")
}

/// Copies the native app's signatures and settings into `data` (this app's data folder). `pref` reads one key of a
/// preferences plist as text (`/usr/bin/plutil` in the app, a fake in tests). Returns None when there is nothing to
/// do: settings exist already (not the first start), or there is no readable native container.
pub fn from_native(
    data: &Path,
    library: &Path,
    bundle_id: &str,
    pref: impl Fn(&Path, &str) -> Option<String>,
) -> Result<Option<Moved>, String> {
    if data.join("settings.json").exists() {
        return Ok(None);
    }
    let support = library.join("Application Support");
    if fs::read_dir(library).is_err() {
        return Ok(None);
    }
    fs::create_dir_all(data).map_err(|e| e.to_string())?;
    let signatures = copy_inks(&support.join("Signatures"), &data.join("Signatures"))?;
    let initials = copy_inks(&support.join("Initials"), &data.join("Initials"))?;

    let plist = library.join("Preferences").join(format!("{bundle_id}.plist"));
    let appearance = match pref(&plist, "appearance").as_deref().map(str::trim) {
        Some("light") => "light",
        Some("dark") => "dark",
        _ => "system",
    };
    // The native app's switch is on unless it was turned off.
    let auto_update = pref(&plist, "autoUpdate").as_deref().map(str::trim) != Some("false");
    let settings = json!({ "appearance": appearance, "welcomed": true, "autoUpdate": auto_update });
    let text = serde_json::to_string_pretty(&settings).map_err(|e| e.to_string())?;
    fs::write(data.join("settings.json"), text).map_err(|e| e.to_string())?;
    Ok(Some(Moved {
        signatures,
        initials,
        settings: true,
    }))
}

/// Copies every PNG in `from` into `to` under a new id, keeping each file's date (the lists are sorted by it). A
/// file that is not a PNG, too large, or unreadable is skipped. A missing `from` copies nothing.
fn copy_inks(from: &Path, to: &Path) -> Result<usize, String> {
    let Ok(entries) = fs::read_dir(from) else {
        return Ok(0);
    };
    fs::create_dir_all(to).map_err(|e| e.to_string())?;
    let mut copied = 0;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("png") {
            continue;
        }
        let Ok(meta) = entry.metadata() else { continue };
        if !meta.is_file() || meta.len() > MAX_PNG {
            continue;
        }
        let Ok(bytes) = fs::read(&path) else { continue };
        if !bytes.starts_with(&PNG_MAGIC) {
            continue;
        }
        let target = to.join(format!("{}.png", uuid::Uuid::new_v4()));
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&target).map_err(|e| e.to_string())?;
        file.write_all(&bytes).map_err(|e| e.to_string())?;
        if let Ok(modified) = meta.modified() {
            let _ = file.set_modified(modified);
        }
        copied += 1;
    }
    Ok(copied)
}

/// One key of a preferences plist as text, read with the system's plutil ("true"/"false" for a switch).
#[cfg(target_os = "macos")]
pub fn plutil(plist: &Path, key: &str) -> Option<String> {
    let out = std::process::Command::new("/usr/bin/plutil")
        .args(["-extract", key, "raw", "-o", "-"])
        .arg(plist)
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::time::{Duration, SystemTime};

    const ID: &str = "io.pdfoundry.desktop";

    fn png(tag: u8) -> Vec<u8> {
        let mut bytes = PNG_MAGIC.to_vec();
        bytes.extend([tag; 20]);
        bytes
    }

    fn prefs(values: &[(&str, &str)]) -> impl Fn(&Path, &str) -> Option<String> {
        let map: HashMap<String, String> = values.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        move |plist: &Path, key: &str| {
            assert!(
                plist.ends_with(format!("Preferences/{ID}.plist")),
                "read {}",
                plist.display()
            );
            map.get(key).cloned()
        }
    }

    fn native(root: &Path) -> PathBuf {
        let library = container_library(root, ID);
        let support = library.join("Application Support");
        fs::create_dir_all(support.join("Signatures")).unwrap();
        fs::create_dir_all(support.join("Initials")).unwrap();
        fs::create_dir_all(library.join("Preferences")).unwrap();
        library
    }

    fn settings(data: &Path) -> serde_json::Value {
        serde_json::from_str(&fs::read_to_string(data.join("settings.json")).unwrap()).unwrap()
    }

    #[test]
    fn signatures_initials_and_settings_come_over() {
        let home = tempfile::tempdir().unwrap();
        let library = native(home.path());
        let support = library.join("Application Support");
        let old = SystemTime::UNIX_EPOCH + Duration::from_secs(1_700_000_000);
        for (name, tag) in [("1700000000000.png", 1u8), ("1700000100000.png", 2)] {
            let file = support.join("Signatures").join(name);
            fs::write(&file, png(tag)).unwrap();
            fs::File::options()
                .write(true)
                .open(&file)
                .unwrap()
                .set_modified(old)
                .unwrap();
        }
        fs::write(support.join("Initials/1700000200000.png"), png(3)).unwrap();
        fs::write(support.join("Signatures/notes.txt"), b"not a signature").unwrap();
        fs::write(support.join("Signatures/fake.png"), b"not a png").unwrap();
        let data = home.path().join("data");

        let moved = from_native(
            &data,
            &library,
            ID,
            prefs(&[("appearance", "dark\n"), ("autoUpdate", "false\n")]),
        )
        .unwrap()
        .unwrap();

        assert_eq!(
            moved,
            Moved {
                signatures: 2,
                initials: 1,
                settings: true
            }
        );
        let mut copied: Vec<Vec<u8>> = fs::read_dir(data.join("Signatures"))
            .unwrap()
            .map(|e| fs::read(e.unwrap().path()).unwrap())
            .collect();
        copied.sort();
        assert_eq!(copied, vec![png(1), png(2)]);
        for entry in fs::read_dir(data.join("Signatures")).unwrap() {
            let entry = entry.unwrap();
            let name = entry.file_name().into_string().unwrap();
            let id = name.strip_suffix(".png").unwrap();
            assert_eq!(
                uuid::Uuid::parse_str(id).unwrap().to_string(),
                id,
                "the store's id form"
            );
            assert_eq!(entry.metadata().unwrap().modified().unwrap(), old, "the date is kept");
        }
        assert_eq!(fs::read_dir(data.join("Initials")).unwrap().count(), 1);
        assert_eq!(
            settings(&data),
            json!({ "appearance": "dark", "welcomed": true, "autoUpdate": false })
        );
        // The container is left as it was.
        assert_eq!(fs::read_dir(support.join("Signatures")).unwrap().count(), 4);
    }

    #[test]
    fn the_store_lists_what_came_over() {
        let home = tempfile::tempdir().unwrap();
        let library = native(home.path());
        fs::write(library.join("Application Support/Signatures/1.png"), png(7)).unwrap();
        let data = home.path().join("data");
        from_native(&data, &library, ID, prefs(&[])).unwrap();
        let store = crate::store::Store::new(&data).unwrap();
        let found = store.list_signatures(crate::store::InkKind::Signature).unwrap();
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].png, png(7));
        let settings = store.settings();
        assert!(settings.welcomed);
        assert!(settings.auto_update);
        assert_eq!(settings.appearance, crate::store::Appearance::System);
    }

    #[test]
    fn nothing_saved_still_skips_the_welcome_and_keeps_updates_on() {
        let home = tempfile::tempdir().unwrap();
        let library = native(home.path());
        let data = home.path().join("data");
        let moved = from_native(&data, &library, ID, prefs(&[])).unwrap().unwrap();
        assert_eq!(
            moved,
            Moved {
                signatures: 0,
                initials: 0,
                settings: true
            }
        );
        assert_eq!(
            settings(&data),
            json!({ "appearance": "system", "welcomed": true, "autoUpdate": true })
        );
    }

    #[test]
    fn no_native_app_means_nothing_happens() {
        let home = tempfile::tempdir().unwrap();
        let data = home.path().join("data");
        let library = container_library(home.path(), ID);
        assert_eq!(from_native(&data, &library, ID, prefs(&[])).unwrap(), None);
        assert!(!data.exists());
    }

    #[test]
    fn runs_only_on_the_first_start() {
        let home = tempfile::tempdir().unwrap();
        let library = native(home.path());
        fs::write(library.join("Application Support/Signatures/1.png"), png(1)).unwrap();
        let data = home.path().join("data");
        fs::create_dir_all(&data).unwrap();
        fs::write(data.join("settings.json"), r#"{"appearance":"light"}"#).unwrap();
        assert_eq!(
            from_native(&data, &library, ID, prefs(&[("appearance", "dark")])).unwrap(),
            None
        );
        assert_eq!(settings(&data), json!({ "appearance": "light" }));
        assert!(!data.join("Signatures").exists());
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn plutil_reads_strings_and_switches() {
        let dir = tempfile::tempdir().unwrap();
        let plist = dir.path().join("p.plist");
        fs::write(
            &plist,
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>appearance</key><string>dark</string><key>autoUpdate</key><false/></dict></plist>"#,
        )
        .unwrap();
        // The binary form, as UserDefaults writes it.
        assert!(std::process::Command::new("/usr/bin/plutil")
            .args(["-convert", "binary1"])
            .arg(&plist)
            .status()
            .unwrap()
            .success());
        assert_eq!(plutil(&plist, "appearance").as_deref().map(str::trim), Some("dark"));
        assert_eq!(plutil(&plist, "autoUpdate").as_deref().map(str::trim), Some("false"));
        assert_eq!(plutil(&plist, "missing"), None);
        assert_eq!(plutil(&dir.path().join("none.plist"), "appearance"), None);
    }
}
