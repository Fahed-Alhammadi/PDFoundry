// The update flow against a local feed, with packages signed by the release script (scripts/tauri-update.mjs, run
// with node) and a throwaway key made here: Tauri's own check accepts them, and refuses a changed package, one signed
// for another version or with another key. The project's real key is never used.
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::net::{Shutdown, TcpListener};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};

use base64::Engine;
use serde_json::{json, Value};
use tauri::test::{mock_builder, mock_context, noop_assets, MockRuntime};
use tauri::{App, Listener};

use super::*;

const B64: base64::engine::GeneralPurpose = base64::engine::general_purpose::STANDARD;

fn script() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../scripts/tauri-update.mjs")
}

fn node(args: &[&str], key: Option<&str>) -> String {
    let mut command = Command::new("node");
    command.args(args).env_remove("UPDATE_SIGNING_KEY");
    if let Some(key) = key {
        command.env("UPDATE_SIGNING_KEY", key);
    }
    let out = command
        .output()
        .expect("node runs (the release script is a node script)");
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

/// A throwaway Ed25519 key: its private PEM, the updater pubkey value and a tauri.conf.json naming it.
struct Key {
    private: String,
    pubkey: String,
    config: PathBuf,
}

fn throwaway_key(dir: &Path, name: &str) -> Key {
    let pems: Value = serde_json::from_str(&node(
        &[
            "-e",
            "const {generateKeyPairSync} = require('node:crypto'); const k = generateKeyPairSync('ed25519');\
             console.log(JSON.stringify({ private: k.privateKey.export({ type: 'pkcs8', format: 'pem' }),\
             public: k.publicKey.export({ type: 'spki', format: 'pem' }) }))",
        ],
        None,
    ))
    .unwrap();
    let public = dir.join(format!("{name}.pem"));
    std::fs::write(&public, pems["public"].as_str().unwrap()).unwrap();
    let pubkey = node(&[script().to_str().unwrap(), "pubkey", public.to_str().unwrap()], None);
    let config = dir.join(format!("{name}.conf.json"));
    std::fs::write(
        &config,
        json!({ "plugins": { "updater": { "pubkey": pubkey } } }).to_string(),
    )
    .unwrap();
    Key {
        private: pems["private"].as_str().unwrap().to_string(),
        pubkey,
        config,
    }
}

/// Signs `file` for `version` with the release script; returns the .sig text (base64, as latest.json carries it).
fn sign(file: &Path, version: &str, key: &Key) -> String {
    node(
        &[
            script().to_str().unwrap(),
            "sign",
            file.to_str().unwrap(),
            version,
            "--config",
            key.config.to_str().unwrap(),
        ],
        Some(&key.private),
    );
    std::fs::read_to_string(format!("{}.sig", file.display())).unwrap()
}

/// Tauri's signature check, step by step as tauri-plugin-updater does it (verify_signature).
fn tauri_verifies(bytes: &[u8], signature: &str, pubkey: &str) -> Result<String, String> {
    let text = |b64: &str| String::from_utf8(B64.decode(b64).map_err(|e| e.to_string())?).map_err(|e| e.to_string());
    let key = minisign_verify::PublicKey::decode(&text(pubkey)?).map_err(|e| e.to_string())?;
    let sig = minisign_verify::Signature::decode(&text(signature)?).map_err(|e| e.to_string())?;
    // allow_legacy as Tauri passes it; the signatures are prehashed anyway.
    key.verify(bytes, &sig, true).map_err(|e| e.to_string())?;
    Ok(sig.trusted_comment().to_string())
}

#[test]
fn a_package_signed_by_the_release_script_passes_minisign_and_a_changed_one_does_not() {
    let dir = tempfile::tempdir().unwrap();
    let key = throwaway_key(dir.path(), "key");
    let file = dir.path().join("PDFoundry-2.0.1-linux-x64.AppImage");
    std::fs::write(&file, b"\x7fELF the new version").unwrap();
    let signature = sign(&file, "2.0.1", &key);

    let comment = tauri_verifies(b"\x7fELF the new version", &signature, &key.pubkey).unwrap();
    assert!(comment.ends_with("\tversion:2.0.1"), "{comment}");
    let sig = minisign_verify::Signature::decode(&String::from_utf8(B64.decode(&signature).unwrap()).unwrap()).unwrap();
    let key_only =
        minisign_verify::PublicKey::decode(&String::from_utf8(B64.decode(&key.pubkey).unwrap()).unwrap()).unwrap();
    assert!(
        key_only.verify(b"\x7fELF the new version", &sig, false).is_ok(),
        "prehashed: valid even where legacy signatures are refused"
    );

    assert!(
        tauri_verifies(b"\x7fELF the new versioN", &signature, &key.pubkey).is_err(),
        "a changed file"
    );
    let other = throwaway_key(dir.path(), "other");
    assert!(
        tauri_verifies(b"\x7fELF the new version", &signature, &other.pubkey).is_err(),
        "another key"
    );
}

#[test]
fn the_app_trusts_the_projects_update_key() {
    // tauri.conf.json's pubkey holds the project's Ed25519 update key; installed apps trust only it, so it never changes.
    let config: Value = serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
    let updater = &config["plugins"]["updater"];
    let text = String::from_utf8(B64.decode(updater["pubkey"].as_str().unwrap()).unwrap()).unwrap();
    let bin = B64.decode(text.lines().nth(1).unwrap()).unwrap();
    assert_eq!(&bin[..2], b"Ed");
    assert_eq!(B64.encode(&bin[10..]), "orsNL/e99n2fJRLpsCiYOP05T28I/pAJxw0if9Vgrr0=");
    assert_eq!(
        updater["endpoints"],
        json!(["https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/latest.json"])
    );
    assert_eq!(updater["requireSignedVersion"], true);

    // Tauri's updater takes this configuration as it is (the app would not start otherwise).
    let mut context = mock_context(noop_assets());
    context.config_mut().plugins.0.insert("updater".into(), updater.clone());
    let app = mock_builder()
        .plugin(tauri_plugin_updater::Builder::new().build())
        .build(context)
        .unwrap();
    assert!(app.handle().updater_builder().build().is_ok());
}

#[test]
fn the_state_has_the_shape_settings_reads() {
    let shapes = [
        (UpdateState::Idle, json!({ "state": "idle" })),
        (UpdateState::Checking, json!({ "state": "checking" })),
        (
            UpdateState::None { checked_at: 5 },
            json!({ "state": "none", "checkedAt": 5 }),
        ),
        (
            UpdateState::Downloading {
                version: "2.0.1".into(),
                percent: Some(40),
            },
            json!({ "state": "downloading", "version": "2.0.1", "percent": 40 }),
        ),
        (
            UpdateState::Downloading {
                version: "2.0.1".into(),
                percent: None,
            },
            json!({ "state": "downloading", "version": "2.0.1" }),
        ),
        (
            UpdateState::Ready {
                version: "2.0.1".into(),
            },
            json!({ "state": "ready", "version": "2.0.1" }),
        ),
        (
            UpdateState::Available {
                version: "2.0.1".into(),
                url: release_page("2.0.1"),
            },
            json!({ "state": "available", "version": "2.0.1",
                    "url": "https://github.com/Fahed-Alhammadi/PDFoundry/releases/tag/desktop-2.0.1" }),
        ),
        (
            UpdateState::Error { message: "No.".into() },
            json!({ "state": "error", "message": "No." }),
        ),
    ];
    for (state, expected) in shapes {
        assert_eq!(json!(state), expected);
    }
}

#[test]
fn the_windows_installer_the_mac_app_and_the_appimage_replace_themselves() {
    assert!(installable(false, "windows", false, false));
    assert!(installable(false, "macos", false, false));
    assert!(!installable(true, "macos", false, false), "a development run");
    assert!(installable(false, "linux", true, false));
    assert!(!installable(false, "linux", false, true), "the .deb");
    assert!(
        !installable(false, "linux", true, true),
        "a .deb started with APPIMAGE set"
    );
    assert!(!installable(false, "linux", false, false), "not an AppImage");
    assert!(!installable(true, "windows", false, false), "a development run");
    assert!(!installable(true, "linux", true, false), "a development run");
}

/// A tiny local web server: path -> body (404 for anything else). `hits` lists the paths asked for.
struct Server {
    url: String,
    hits: Arc<Mutex<Vec<String>>>,
}

/// Serves the files `make` writes for the server's own address.
fn served(make: impl FnOnce(&str) -> HashMap<String, Vec<u8>>) -> Server {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let files = make(&url);
    let hits = Arc::new(Mutex::new(Vec::new()));
    let seen = hits.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut first = String::new();
            let _ = reader.read_line(&mut first);
            loop {
                let mut line = String::new();
                if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                    break;
                }
            }
            let path = first.split(' ').nth(1).unwrap_or("").to_string();
            seen.lock().unwrap().push(path.clone());
            let (status, body) = match files.get(&path) {
                Some(body) => ("200 OK", body.clone()),
                None => ("404 Not Found", Vec::new()),
            };
            // Under /stream/ the length is not announced (the body simply ends when the connection closes).
            let length = if path.starts_with("/stream/") {
                String::new()
            } else {
                format!("Content-Length: {}\r\n", body.len())
            };
            let head = format!(
                "HTTP/1.1 {status}\r\n{length}Content-Type: application/octet-stream\r\nConnection: close\r\n\r\n"
            );
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&body);
            // Ends the connection in order: the app has everything before it is dropped. Windows may otherwise reset it,
            // and a body without a length then looks cut off.
            let _ = stream.shutdown(Shutdown::Write);
            let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
            let _ = std::io::copy(&mut reader, &mut std::io::sink());
        }
    });
    Server { url, hits }
}

fn app(pubkey: &str) -> App<MockRuntime> {
    let mut context = mock_context(noop_assets());
    context.config_mut().plugins.0.insert(
        "updater".into(),
        json!({ "pubkey": pubkey, "endpoints": ["https://example.invalid/latest.json"], "requireSignedVersion": true }),
    );
    mock_builder()
        .plugin(tauri_plugin_updater::Builder::new().build())
        .build(context)
        .unwrap()
}

/// A feed announcing `version` whose one package (for every target) has `served` bytes and `signature`.
fn feed(version: &str, served: &[u8], signature: &str, base: &str) -> HashMap<String, Vec<u8>> {
    feed_at("/package", version, served, signature, base)
}

/// The same, with the package at `path`.
fn feed_at(path: &str, version: &str, served: &[u8], signature: &str, base: &str) -> HashMap<String, Vec<u8>> {
    let entry = json!({ "signature": signature, "url": format!("{base}{path}") });
    let latest = json!({
        "version": version,
        "pub_date": "2026-12-18T10:00:00.000Z",
        "platforms": {
            "windows-x86_64": entry, "windows-aarch64": entry, "linux-x86_64": entry, "linux-aarch64": entry,
            "darwin-aarch64": entry, "darwin-x86_64": entry,
        },
    });
    HashMap::from([
        ("/latest.json".to_string(), latest.to_string().into_bytes()),
        (path.to_string(), served.to_vec()),
    ])
}

/// Runs one check of `updates` against the local feed; returns every state it showed.
fn check(updates: &Updates, app: &App<MockRuntime>, base: &str) -> Vec<UpdateState> {
    let shown = Mutex::new(Vec::new());
    let handle = app.handle().clone();
    let endpoint: tauri::Url = format!("{base}/latest.json").parse().unwrap();
    updates.check(
        |installable| {
            let mut builder = handle.updater_builder().no_proxy().endpoints(vec![endpoint])?;
            if !installable {
                builder = builder.target(VERSION_ONLY_TARGET);
            }
            builder.build()
        },
        |state| shown.lock().unwrap().push(state.clone()),
    );
    shown.into_inner().unwrap()
}

struct Signed {
    dir: tempfile::TempDir,
    key: Key,
    bytes: Vec<u8>,
    signature: String,
}

impl Signed {
    /// The updates' own folder for this test.
    fn updates_folder(&self) -> PathBuf {
        self.dir.path().join("Updates")
    }
}

fn signed_package(version: &str) -> Signed {
    let dir = tempfile::tempdir().unwrap();
    let key = throwaway_key(dir.path(), "key");
    let bytes = b"MZ the 2.0.1 installer".repeat(5000);
    let file = dir.path().join("PDFoundry-2.0.1-windows-x64.exe");
    std::fs::write(&file, &bytes).unwrap();
    let signature = sign(&file, version, &key);
    Signed {
        dir,
        key,
        bytes,
        signature,
    }
}

#[test]
fn a_signed_update_is_downloaded_in_the_background_and_waits_for_restart() {
    let p = signed_package("2.0.1");
    let server = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    let app = app(&p.key.pubkey);
    let updates = Updates::new(true, p.updates_folder());
    let shown = check(&updates, &app, &server.url);
    assert_eq!(shown.first(), Some(&UpdateState::Checking));
    assert_eq!(
        shown.get(1),
        Some(&UpdateState::Downloading {
            version: "2.0.1".into(),
            percent: Some(0)
        })
    );
    assert!(shown.contains(&UpdateState::Downloading {
        version: "2.0.1".into(),
        percent: Some(100)
    }));
    assert_eq!(
        shown.last(),
        Some(&UpdateState::Ready {
            version: "2.0.1".into()
        })
    );
    assert_eq!(
        updates.state(),
        UpdateState::Ready {
            version: "2.0.1".into()
        }
    );
    assert_eq!(*server.hits.lock().unwrap(), ["/latest.json", "/package"]);
    // It waits in the updates folder, not in memory.
    let file = updates.ready_file().unwrap();
    assert_eq!(file, p.updates_folder().join("PDFoundry-2.0.1.update"));
    assert_eq!(std::fs::read(&file).unwrap(), p.bytes);
    assert_eq!(names(&p.updates_folder()), ["PDFoundry-2.0.1.update"]);

    // Ready: a further check of the same release changes nothing, and nothing is installed until the user asks.
    assert!(!updates.install_requested());
    assert!(check(&updates, &app, &server.url).is_empty());
    assert!(updates.request_install());
    assert!(updates.install_requested());
    updates.cancel_install();
    assert!(
        !updates.install_requested(),
        "Cancel in the close question keeps the app running"
    );
}

#[test]
fn a_changed_package_is_refused_and_nothing_is_kept() {
    let p = signed_package("2.0.1");
    let mut changed = p.bytes.clone();
    changed[3] ^= 1;
    let server = served(|base| feed("2.0.1", &changed, &p.signature, base));
    let app = app(&p.key.pubkey);
    let updates = Updates::new(true, p.updates_folder());
    let shown = check(&updates, &app, &server.url);
    assert_eq!(
        shown.last(),
        Some(&UpdateState::Error {
            message: "The update is not signed by PDFoundry, so it was not installed.".into()
        })
    );
    assert!(!updates.request_install(), "nothing to install");
    assert_eq!(updates.install(|_| {}), Err("No update is ready.".to_string()));
    assert!(names(&p.updates_folder()).is_empty(), "the refused download is removed");
}

#[test]
fn a_package_signed_for_another_version_or_with_another_key_is_refused() {
    // Signed as 2.0.0 but announced as 2.0.1: an older package passed off as the newer version.
    let p = signed_package("2.0.0");
    let server = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    let updates = Updates::new(true, p.updates_folder());
    let shown = check(&updates, &app(&p.key.pubkey), &server.url);
    assert!(
        matches!(shown.last(), Some(UpdateState::Error { message }) if message.contains("not signed by PDFoundry"))
    );

    let p = signed_package("2.0.1");
    let other = throwaway_key(p.dir.path(), "other");
    let server = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    let updates = Updates::new(true, p.updates_folder());
    let shown = check(&updates, &app(&other.pubkey), &server.url);
    assert!(
        matches!(shown.last(), Some(UpdateState::Error { message }) if message.contains("not signed by PDFoundry"))
    );
    assert!(!updates.request_install());
}

#[test]
fn builds_that_cannot_install_link_to_the_release_page_without_downloading() {
    let p = signed_package("2.0.1");
    let server = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    let updates = Updates::new(false, p.updates_folder());
    let shown = check(&updates, &app(&p.key.pubkey), &server.url);
    assert_eq!(
        shown,
        [
            UpdateState::Checking,
            UpdateState::Available {
                version: "2.0.1".into(),
                url: release_page("2.0.1")
            }
        ]
    );
    assert_eq!(
        *server.hits.lock().unwrap(),
        ["/latest.json"],
        "the package is never downloaded"
    );
}

#[test]
fn up_to_date_says_so_every_time_and_a_quick_second_check_reuses_the_answer() {
    let p = signed_package("2.0.1");
    let server = served(|base| feed("0.0.1", &p.bytes, &p.signature, base));
    let app = app(&p.key.pubkey);
    let updates = Updates::new(true, p.updates_folder());
    let first = check(&updates, &app, &server.url);
    assert!(matches!(
        first.as_slice(),
        [UpdateState::Checking, UpdateState::None { .. }]
    ));
    std::thread::sleep(Duration::from_millis(5));
    let second = check(&updates, &app, &server.url);
    assert!(matches!(
        second.as_slice(),
        [UpdateState::Checking, UpdateState::None { .. }]
    ));
    assert_ne!(
        first[1], second[1],
        "checkedAt changes, so the check is visibly acknowledged"
    );
    assert_eq!(
        server.hits.lock().unwrap().len(),
        1,
        "GitHub is asked once within 30 seconds"
    );
}

#[test]
fn a_feed_that_is_missing_is_an_error_and_a_check_always_shows_checking_for_a_moment() {
    let server = served(|_| HashMap::new());
    let p = signed_package("2.0.1");
    let updates = Updates::new(true, p.updates_folder());
    let started = Instant::now();
    let shown = check(&updates, &app(&p.key.pubkey), &server.url);
    assert!(started.elapsed() >= VISIBLE);
    assert_eq!(
        shown,
        [
            UpdateState::Checking,
            UpdateState::Error {
                message: "GitHub did not say which version is the newest.".into()
            }
        ]
    );
    // Not busy any more: the next check runs.
    assert_eq!(
        check(&updates, &app(&p.key.pubkey), &server.url).first(),
        Some(&UpdateState::Checking)
    );
}

/// The file names in a folder (none when it does not exist), sorted.
fn names(folder: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(folder)
        .map(|entries| {
            entries
                .flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

#[test]
fn a_package_larger_than_the_limit_is_refused_announced_or_not() {
    let p = signed_package("2.0.1");
    let too_large = "The update is larger than any PDFoundry release, so it was not downloaded.";
    for path in ["/package", "/stream/package"] {
        let server = served(|base| feed_at(path, "2.0.1", &p.bytes, &p.signature, base));
        let updates = Updates::new(true, p.updates_folder()).with_max_download(10_000);
        let shown = check(&updates, &app(&p.key.pubkey), &server.url);
        assert_eq!(
            shown.last(),
            Some(&UpdateState::Error {
                message: too_large.into()
            }),
            "{path}"
        );
        assert!(names(&p.updates_folder()).is_empty(), "{path}: nothing left behind");
        assert!(!updates.request_install());
    }
    // Under the limit, without an announced length, it downloads as usual.
    let server = served(|base| feed_at("/stream/package", "2.0.1", &p.bytes, &p.signature, base));
    let updates = Updates::new(true, p.updates_folder());
    let shown = check(&updates, &app(&p.key.pubkey), &server.url);
    assert_eq!(
        shown.last(),
        Some(&UpdateState::Ready {
            version: "2.0.1".into()
        })
    );
}

#[test]
fn a_download_an_earlier_run_never_installed_is_removed_at_start_and_nothing_else() {
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path().join("Updates");
    std::fs::create_dir(&folder).unwrap();
    for name in ["download.part", "PDFoundry-2.0.1.update", "notes.txt"] {
        std::fs::write(folder.join(name), "x").unwrap();
    }
    let _updates = Updates::new(true, folder.clone());
    assert_eq!(names(&folder), ["notes.txt"]);
}

#[test]
fn only_the_start_made_by_the_update_leaves_the_files_of_the_start_before_closed() {
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path();
    let files = ["C:\\My Files\\A.pdf".to_string()];
    let note = |at: u64| {
        let note = Note {
            version: "2.0.1".into(),
            at,
            opened_with: files.to_vec(),
        };
        std::fs::write(folder.join(NOTE), serde_json::to_vec(&note).unwrap()).unwrap();
    };
    assert!(!started_by_update(folder, "2.0.1", &files), "no update");
    leave_note(folder, "2.0.1", &files);
    assert!(started_by_update(folder, "2.0.1", &files));
    assert!(!started_by_update(folder, "2.0.1", &files), "only once");
    // The installer was cancelled: the old version starts again.
    leave_note(folder, "2.0.1", &files);
    assert!(!started_by_update(folder, "2.0.0", &files));
    assert!(names(folder).is_empty(), "and the note is gone");
    // Another file was opened.
    leave_note(folder, "2.0.1", &files);
    assert!(!started_by_update(folder, "2.0.1", &["C:\\B.pdf".to_string()]));
    note(now_ms() - NOTE_LASTS - 1000);
    assert!(!started_by_update(folder, "2.0.1", &files), "an old note");
    std::fs::write(folder.join(NOTE), "{").unwrap();
    assert!(!started_by_update(folder, "2.0.1", &files), "a damaged note");
}

#[test]
fn a_check_that_panics_does_not_block_the_next_one() {
    let p = signed_package("2.0.1");
    let updates = Updates::new(true, p.updates_folder());
    let panicked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        updates.check(|_| panic!("a bug in a check"), |_| {});
    }));
    assert!(panicked.is_err());
    let server = served(|base| feed("0.0.1", &p.bytes, &p.signature, base));
    let shown = check(&updates, &app(&p.key.pubkey), &server.url);
    assert_eq!(shown.first(), Some(&UpdateState::Checking), "not stuck as busy");
}

#[test]
fn restart_to_update_is_dropped_when_the_window_stays_after_its_close_question() {
    // "Restart to update", then Save in the close question, and the save is cancelled or fails: the window calls
    // closeCancelled, so a later ordinary close does not install and restart.
    let p = signed_package("2.0.1");
    let server = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    let app = app(&p.key.pubkey);
    let data = p.dir.path().join("data");
    app.manage(crate::commands::AppState::new(crate::store::Store::new(&data).unwrap()));
    app.manage(Updates::new(true, p.updates_folder()));
    let updates = app.state::<Updates>();
    check(&updates, &app, &server.url);
    assert!(updates.request_install());
    let answer = crate::commands::call(app.handle().clone(), "closeCancelled".into(), json!([]));
    assert_eq!(answer, Ok(Value::Null));
    assert!(!updates.install_requested());
    assert!(
        updates.ready_file().is_some(),
        "the download stays for the next Restart to update"
    );
    assert!(updates.request_install(), "and can be asked for again");
}

#[test]
fn when_the_update_cannot_be_installed_the_window_reports_its_unsaved_changes_again() {
    // "Restart to update", Don't Save, and then the install fails: the window stays with the changes in it.
    let app = app("");
    let dir = tempfile::tempdir().unwrap();
    app.manage(crate::commands::AppState::new(
        crate::store::Store::new(&dir.path().join("data")).unwrap(),
    ));
    let window = tauri::WebviewWindowBuilder::new(&app, "main", Default::default())
        .build()
        .unwrap();
    let (sender, events) = std::sync::mpsc::channel();
    window.listen("pdfoundry:event", move |event| {
        let _ = sender.send(event.payload().to_string());
    });
    let state = app.state::<crate::commands::AppState>();
    crate::window::close_now(&state);
    assert!(state.closing());
    crate::window::stay(app.handle());
    assert!(!state.closing(), "the next close asks again");
    let sent: Value = serde_json::from_str(&events.recv_timeout(Duration::from_secs(5)).unwrap()).unwrap();
    assert_eq!(sent, json!({ "event": "stayed", "data": null }));
}

/// A package for `version`, its own bytes, signed with `key`.
fn package_for(dir: &Path, version: &str, key: &Key) -> (Vec<u8>, String) {
    let bytes = format!("MZ the {version} installer").repeat(5000).into_bytes();
    let file = dir.join(format!("PDFoundry-{version}-windows-x64.exe"));
    std::fs::write(&file, &bytes).unwrap();
    let signature = sign(&file, version, key);
    (bytes, signature)
}

#[test]
fn a_newer_release_published_while_an_update_waits_replaces_it_once_it_is_checked() {
    let p = signed_package("2.0.1");
    let app = app(&p.key.pubkey);
    let updates = Updates::new(true, p.updates_folder()).with_reuse(Duration::ZERO);
    let first = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    check(&updates, &app, &first.url);
    assert_eq!(
        updates.state(),
        UpdateState::Ready {
            version: "2.0.1".into()
        }
    );

    // The same release again: nothing is downloaded and "Restart to update" stays as it was.
    let shown = check(&updates, &app, &first.url);
    assert!(shown.is_empty(), "{shown:?}");
    assert_eq!(
        *first.hits.lock().unwrap(),
        ["/latest.json", "/package", "/latest.json"]
    );
    assert_eq!(names(&p.updates_folder()), ["PDFoundry-2.0.1.update"]);

    // 2.0.2 is published but its package was changed: the waiting 2.0.1 stays, untouched.
    let (bytes, signature) = package_for(p.dir.path(), "2.0.2", &p.key);
    let mut changed = bytes.clone();
    changed[3] ^= 1;
    let broken = served(|base| feed("2.0.2", &changed, &signature, base));
    let shown = check(&updates, &app, &broken.url);
    assert!(shown.is_empty(), "the waiting update is still shown: {shown:?}");
    assert_eq!(
        updates.state(),
        UpdateState::Ready {
            version: "2.0.1".into()
        }
    );
    assert_eq!(names(&p.updates_folder()), ["PDFoundry-2.0.1.update"]);
    assert_eq!(std::fs::read(updates.ready_file().unwrap()).unwrap(), p.bytes);

    // A signed 2.0.2: it is downloaded, checked and takes the place of 2.0.1.
    let newer = served(|base| feed("2.0.2", &bytes, &signature, base));
    let shown = check(&updates, &app, &newer.url);
    assert_eq!(
        shown,
        [UpdateState::Ready {
            version: "2.0.2".into()
        }]
    );
    assert_eq!(names(&p.updates_folder()), ["PDFoundry-2.0.2.update"]);
    assert_eq!(std::fs::read(updates.ready_file().unwrap()).unwrap(), bytes);
    assert!(updates.request_install(), "Restart to update installs 2.0.2");
}

#[test]
fn a_failed_look_for_a_newer_release_keeps_the_waiting_update() {
    let p = signed_package("2.0.1");
    let app = app(&p.key.pubkey);
    let updates = Updates::new(true, p.updates_folder()).with_reuse(Duration::ZERO);
    let first = served(|base| feed("2.0.1", &p.bytes, &p.signature, base));
    check(&updates, &app, &first.url);
    let gone = served(|_| HashMap::new());
    assert!(check(&updates, &app, &gone.url).is_empty());
    assert_eq!(
        updates.state(),
        UpdateState::Ready {
            version: "2.0.1".into()
        }
    );
    assert_eq!(names(&p.updates_folder()), ["PDFoundry-2.0.1.update"]);
    // A newer package whose download fails (not there): still 2.0.1.
    let (_, signature) = package_for(p.dir.path(), "2.0.2", &p.key);
    let missing = served(|base| {
        let mut files = feed("2.0.2", b"", &signature, base);
        files.remove("/package");
        files
    });
    assert!(check(&updates, &app, &missing.url).is_empty());
    assert_eq!(names(&p.updates_folder()), ["PDFoundry-2.0.1.update"]);
    assert!(updates.request_install());
}

#[cfg(target_os = "macos")]
#[test]
fn the_new_version_starts_only_when_the_old_one_has_ended() {
    // The Dock gives a second copy an icon of its own beside the one kept in the Dock.
    let folder = tempfile::tempdir().unwrap();
    let started = folder.path().join("started 'here'");
    let mut old = std::process::Command::new("/bin/sleep").arg("30").spawn().unwrap();
    let mut new = std::process::Command::new("/usr/bin/touch");
    new.arg(&started);
    start_after(old.id(), &new).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(600));
    assert!(!started.exists(), "the old one still runs");
    old.kill().unwrap();
    old.wait().unwrap();
    let end = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while !started.exists() && std::time::Instant::now() < end {
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    assert!(started.exists(), "started once it had ended");
}

#[cfg(target_os = "macos")]
#[test]
fn a_start_that_fails_is_tried_again() {
    let folder = tempfile::tempdir().unwrap();
    let tried = folder.path().join("tried");
    let mut old = std::process::Command::new("/usr/bin/true").spawn().unwrap();
    let id = old.id();
    old.wait().unwrap();
    // Fails the first time and works the second.
    let mut new = std::process::Command::new("/bin/sh");
    new.args(["-c", r#"echo x >> "$0"; [ $(wc -l < "$0") -ge 2 ]"#])
        .arg(&tried);
    start_after(id, &new).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(2500));
    assert_eq!(std::fs::read_to_string(&tried).unwrap(), "x\nx\n");
}

#[cfg(target_os = "macos")]
#[test]
fn only_a_program_in_an_app_is_opened_as_one() {
    let bundle = |path: &str| bundle_of(Path::new(path)).map(|p| p.to_string_lossy().into_owned());
    assert_eq!(
        bundle("/Applications/PDFoundry.app/Contents/MacOS/pdfoundry").as_deref(),
        Some("/Applications/PDFoundry.app")
    );
    assert_eq!(bundle("/work/target/debug/pdfoundry"), None);
    assert_eq!(bundle(""), None);
}
