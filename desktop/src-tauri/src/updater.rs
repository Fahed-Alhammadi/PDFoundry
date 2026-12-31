// Updates from GitHub releases, the way every desktop app of the project updates (and as the Electron app did):
// checked a minute after the start and then once a day while automatic updates are on (Settings), downloaded in the
// background, installed only when the user chooses "Restart to update". A check the user asks for always runs.
//
// The newest version is read from latest.json of the release GitHub marks as Latest (a plain download, never the
// GitHub API and its hourly limit). Tauri's updater downloads the package for this system and checks its minisign
// signature against the public key in tauri.conf.json (the project's one update key; scripts/tauri-update.mjs signs
// the packages). The signature also names the version (`requireSignedVersion`), so an older package can't be passed
// off as a newer one. Nothing that fails the check is kept or installed.
//
// While a downloaded update waits for "Restart to update", the daily check still looks: a newer release published
// meanwhile is downloaded and checked quietly and then takes the waiting one's place. Until then, and whenever that
// fails, the waiting update stays as it is.
//
// Only builds that can replace themselves download: the Windows installer (NSIS), the Mac app (a .app.tar.gz) and the
// Linux AppImage. The .deb and development runs report `available` with a link to the release page.
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::json;
use tauri::{AppHandle, Manager, Runtime};
use tauri_plugin_updater::{Error, Update, Updater, UpdaterExt};

use crate::commands::{send, AppState};

const RELEASES: &str = "https://github.com/Fahed-Alhammadi/PDFoundry/releases";
const DAY: Duration = Duration::from_secs(24 * 3600);
/// The first automatic check, after the start.
const FIRST_CHECK: Duration = Duration::from_secs(60);
/// A check that answers at once still shows "Checking…" this long, so the button never looks dead.
const VISIBLE: Duration = Duration::from_millis(700);
/// The last answer is reused this long, so repeated clicks on "Check for updates" don't each ask GitHub again.
const REUSE: Duration = Duration::from_secs(30);
const CHECK_TIMEOUT: Duration = Duration::from_secs(60);
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(30 * 60);
/// The largest package downloaded: a feed pointing at anything bigger is refused before it fills the disk.
const MAX_DOWNLOAD: u64 = 500 * 1024 * 1024;
/// Builds that only report a newer version read it from this target's entry (every latest.json has it).
const VERSION_ONLY_TARGET: &str = "linux-x86_64";

/// What Settings shows (src/ui/types.ts `UpdateState`, unchanged from the Electron app).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum UpdateState {
    Idle,
    Checking,
    /// Up to date. `checked_at` changes on every check, so a manual check is visibly acknowledged.
    None {
        checked_at: u64,
    },
    Downloading {
        version: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        percent: Option<u64>,
    },
    Ready {
        version: String,
    },
    /// A newer version, but this build can't install it: link to the release page.
    Available {
        version: String,
        url: String,
    },
    Error {
        message: String,
    },
}

/// The release page of a version (desktop releases are tagged desktop-X.Y.Z).
pub fn release_page(version: &str) -> String {
    format!("{RELEASES}/tag/desktop-{version}")
}

/// Can this build replace itself? Release builds only: the Windows installer, the Mac app (Tauri swaps the .app), and
/// on Linux the AppImage (which the system names in APPIMAGE), never the .deb (its package manager owns the files).
pub fn installable(debug: bool, os: &str, appimage: bool, deb: bool) -> bool {
    !debug && (os == "windows" || os == "macos" || (os == "linux" && appimage && !deb))
}

/// This build, as it runs.
pub fn this_build_installable() -> bool {
    let deb = matches!(
        tauri::utils::platform::bundle_type(),
        Some(tauri::utils::config::BundleType::Deb)
    );
    installable(
        cfg!(debug_assertions),
        std::env::consts::OS,
        std::env::var_os("APPIMAGE").is_some(),
        deb,
    )
}

/// The words Settings shows for a failed check, download or install.
pub fn message(error: &Error) -> String {
    match error {
        Error::Minisign(_)
        | Error::Base64(_)
        | Error::SignatureUtf8(_)
        | Error::SignedVersionMismatch { .. }
        | Error::MissingSignedVersion => "The update is not signed by PDFoundry, so it was not installed.".into(),
        Error::ReleaseNotFound => "GitHub did not say which version is the newest.".into(),
        Error::TargetNotFound(_) | Error::TargetsNotFound(_) => {
            "The newest release has no update for this computer.".into()
        }
        Error::Reqwest(e) if e.is_timeout() => "GitHub did not answer in time.".into(),
        Error::Reqwest(e) if e.is_connect() => "PDFoundry could not reach GitHub.".into(),
        other => other.to_string(),
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as u64)
}

/// A downloaded, checked update waiting for "Restart to update", in the app's cache folder (not in memory).
struct Ready {
    update: Update,
    file: PathBuf,
}

/// Marks a check as running; the mark goes when the check ends, even if it panics.
struct Busy<'a>(&'a Updates);

impl Drop for Busy<'_> {
    fn drop(&mut self) {
        self.0.lock().busy = false;
    }
}

#[derive(Default)]
struct Inner {
    state: Option<UpdateState>,
    busy: bool,
    /// The last answer from GitHub and when it came (None inside: no newer version).
    last: Option<(Instant, Option<Update>)>,
    ready: Option<Ready>,
    /// The user chose "Restart to update": install once the window may close.
    install_requested: bool,
}

/// The app's update state. One check at a time; a downloaded update stays until it is installed.
pub struct Updates {
    inner: Mutex<Inner>,
    installable: bool,
    /// Where a downloaded package waits (a folder of its own in the app's cache folder).
    folder: PathBuf,
    max_download: u64,
    /// How long the last answer is reused (REUSE; tests shorten it).
    reuse: Duration,
}

impl Updates {
    /// `folder` is the updates' own folder; what an earlier run left in it (a download never installed) goes.
    pub fn new(installable: bool, folder: PathBuf) -> Self {
        clear(&folder);
        Updates {
            inner: Mutex::new(Inner::default()),
            installable,
            folder,
            max_download: MAX_DOWNLOAD,
            reuse: REUSE,
        }
    }

    #[cfg(test)]
    pub fn with_max_download(mut self, max: u64) -> Self {
        self.max_download = max;
        self
    }

    #[cfg(test)]
    pub fn with_reuse(mut self, reuse: Duration) -> Self {
        self.reuse = reuse;
        self
    }

    /// The downloaded package waiting to be installed, if any.
    #[cfg(test)]
    pub fn ready_file(&self) -> Option<PathBuf> {
        self.lock().ready.as_ref().map(|r| r.file.clone())
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        crate::commands::lock(&self.inner)
    }

    pub fn installable(&self) -> bool {
        self.installable
    }

    pub fn state(&self) -> UpdateState {
        self.lock().state.clone().unwrap_or(UpdateState::Idle)
    }

    fn set(&self, state: UpdateState, notify: &impl Fn(&UpdateState)) {
        self.lock().state = Some(state.clone());
        notify(&state);
    }

    /// One check, and the download when this build can install it. Blocking: run it on its own thread. `updater`
    /// makes Tauri's updater (told whether this build installs), `notify` gets every new state. Does nothing while
    /// another check runs. While an update is ready the check is quiet: only a newer one replacing it is shown.
    pub fn check(&self, updater: impl FnOnce(bool) -> Result<Updater, Error>, notify: impl Fn(&UpdateState)) {
        let waiting = {
            let mut inner = self.lock();
            if inner.busy {
                return;
            }
            inner.busy = true;
            inner.ready.as_ref().map(|r| r.update.version.clone())
        };
        let _busy = Busy(self);
        if let Some(waiting) = waiting {
            if let Err(e) = self.look_past(&waiting, updater, &notify) {
                eprintln!("pdfoundry: looking for an update newer than {waiting}: {e}");
            }
            return;
        }
        self.set(UpdateState::Checking, &notify);
        let started = Instant::now();
        let result = self.run(updater, &notify, started);
        let visible = VISIBLE.saturating_sub(started.elapsed());
        let state = match result {
            Ok(state) => state,
            Err(message) => {
                std::thread::sleep(visible);
                UpdateState::Error { message }
            }
        };
        self.set(state, &notify);
    }

    /// The newest release if it is newer than this version: the last answer when it is recent, else GitHub's.
    fn newest(&self, updater: impl FnOnce(bool) -> Result<Updater, Error>) -> Result<Option<Update>, String> {
        let reused = match &self.lock().last {
            Some((at, found)) if at.elapsed() < self.reuse => Some(found.clone()),
            _ => None,
        };
        if let Some(found) = reused {
            return Ok(found);
        }
        let updater = updater(self.installable).map_err(|e| message(&e))?;
        let found = tauri::async_runtime::block_on(updater.check()).map_err(|e| message(&e))?;
        self.lock().last = Some((Instant::now(), found.clone()));
        Ok(found)
    }

    /// An update is ready (`waiting`): if a newer release is out, download and check it, then let it take the
    /// waiting one's place. Any failure leaves the waiting update as it is.
    fn look_past(
        &self,
        waiting: &str,
        updater: impl FnOnce(bool) -> Result<Updater, Error>,
        notify: &impl Fn(&UpdateState),
    ) -> Result<(), String> {
        let Some(update) = self.newest(updater)? else {
            return Ok(());
        };
        if !newer(&update.version, waiting) {
            return Ok(());
        }
        let file = self.download(&update, |_, _| {})?;
        let version = update.version.clone();
        let mut inner = self.lock();
        let replaced = match &mut inner.ready {
            Some(ready) if ready.update.version == waiting => Some(
                std::mem::replace(
                    ready,
                    Ready {
                        update,
                        file: file.clone(),
                    },
                )
                .file,
            ),
            // Installed (or being installed) meanwhile: the new download is not needed.
            _ => None,
        };
        let Some(old) = replaced else {
            drop(inner);
            let _ = std::fs::remove_file(&file);
            return Ok(());
        };
        let state = UpdateState::Ready { version };
        inner.state = Some(state.clone());
        drop(inner);
        let _ = std::fs::remove_file(old);
        notify(&state);
        Ok(())
    }

    fn run(
        &self,
        updater: impl FnOnce(bool) -> Result<Updater, Error>,
        notify: &impl Fn(&UpdateState),
        started: Instant,
    ) -> Result<UpdateState, String> {
        let found = self.newest(updater)?;
        std::thread::sleep(VISIBLE.saturating_sub(started.elapsed()));
        let Some(update) = found else {
            return Ok(UpdateState::None { checked_at: now_ms() });
        };
        let version = update.version.clone();
        if !self.installable {
            let url = release_page(&version);
            return Ok(UpdateState::Available { version, url });
        }
        let downloading = |percent| UpdateState::Downloading {
            version: version.clone(),
            percent: Some(percent),
        };
        self.set(downloading(0), notify);
        let mut shown = 0u64;
        let file = self.download(&update, |received, total| {
            if let Some(total) = total.filter(|t| *t > 0) {
                let percent = (received * 100 / total).min(100);
                if percent != shown {
                    shown = percent;
                    self.set(downloading(percent), notify);
                }
            }
        })?;
        self.lock().ready = Some(Ready { update, file });
        Ok(UpdateState::Ready { version })
    }

    /// Downloads the package into the updates folder, at most `max_download` bytes, and checks its signature. A
    /// ready update already there is left alone; nothing of this download is left behind when it fails.
    fn download(&self, update: &Update, progress: impl FnMut(u64, Option<u64>)) -> Result<PathBuf, String> {
        std::fs::create_dir_all(&self.folder).map_err(|e| e.to_string())?;
        let part = self.folder.join(PART);
        let _ = std::fs::remove_file(&part);
        let result = self.fetch(update, &part, progress).and_then(|()| {
            let bytes = std::fs::read(&part).map_err(|e| e.to_string())?;
            update.verify(&bytes).map_err(|e| message(&e))?;
            let file = self.folder.join(format!("PDFoundry-{}.update", update.version));
            std::fs::rename(&part, &file).map_err(|e| e.to_string())?;
            Ok(file)
        });
        if result.is_err() {
            let _ = std::fs::remove_file(&part);
        }
        result
    }

    fn fetch(&self, update: &Update, part: &Path, mut progress: impl FnMut(u64, Option<u64>)) -> Result<(), String> {
        let url = update.download_url.clone();
        let mut client = reqwest::Client::builder()
            .user_agent(concat!("PDFoundry/", env!("CARGO_PKG_VERSION")))
            .timeout(DOWNLOAD_TIMEOUT);
        if url.host_str().is_some_and(|h| h == "127.0.0.1" || h == "localhost") {
            client = client.no_proxy();
        }
        let client = client.build().map_err(|e| e.to_string())?;
        let too_large = || "The update is larger than any PDFoundry release, so it was not downloaded.".to_string();
        let failed = |e: reqwest::Error| {
            if e.is_timeout() {
                "The download took too long.".to_string()
            } else {
                format!("The update could not be downloaded: {e}")
            }
        };
        tauri::async_runtime::block_on(async {
            let mut response = client.get(url).send().await.map_err(failed)?;
            if !response.status().is_success() {
                return Err(format!(
                    "The update could not be downloaded (HTTP {}).",
                    response.status().as_u16()
                ));
            }
            let total = response.content_length();
            if total.is_some_and(|t| t > self.max_download) {
                return Err(too_large());
            }
            let mut out = std::fs::File::create(part).map_err(|e| e.to_string())?;
            let mut received = 0u64;
            while let Some(chunk) = response.chunk().await.map_err(failed)? {
                received += chunk.len() as u64;
                if received > self.max_download {
                    return Err(too_large());
                }
                out.write_all(&chunk).map_err(|e| e.to_string())?;
                progress(received, total);
            }
            out.sync_all().map_err(|e| e.to_string())
        })
    }

    /// "Restart to update": true when an update is ready (it is installed once the window may close).
    pub fn request_install(&self) -> bool {
        let mut inner = self.lock();
        inner.install_requested = inner.ready.is_some();
        inner.install_requested
    }

    /// The user kept the window open (Cancel in the close question): no install now.
    pub fn cancel_install(&self) {
        self.lock().install_requested = false;
    }

    pub fn install_requested(&self) -> bool {
        self.lock().install_requested
    }

    /// Installs the ready update (its signature is checked again first). On Windows the installer takes over and
    /// this process ends (the installer starts the new version); elsewhere (the Mac app, the AppImage) the caller restarts
    /// the app. A failure
    /// drops the download and shows why, so the user can check again.
    pub fn install(&self, notify: impl Fn(&UpdateState)) -> Result<(), String> {
        let ready = {
            let mut inner = self.lock();
            inner.install_requested = false;
            inner.ready.take()
        };
        let Some(ready) = ready else {
            return Err("No update is ready.".into());
        };
        // Read, then removed: on Windows the installer ends this process, so nothing could remove it afterwards.
        let bytes = std::fs::read(&ready.file);
        clear(&self.folder);
        if cfg!(windows) {
            let opened_with: Vec<String> = std::env::args().skip(1).collect();
            leave_note(&self.folder, &ready.update.version, &opened_with);
        }
        let installed = bytes
            .map_err(|e| e.to_string())
            .and_then(|bytes| ready.update.install(&bytes).map_err(|e| message(&e)));
        installed.inspect_err(|message| {
            let _ = std::fs::remove_file(self.folder.join(NOTE));
            self.set(
                UpdateState::Error {
                    message: message.clone(),
                },
                &notify,
            );
        })
    }
}

/// The .app folder a Mac program runs from, or nothing when it doesn't run from one (a development build).
#[cfg(target_os = "macos")]
pub fn bundle_of(program: &Path) -> Option<&Path> {
    let macos = program.parent()?;
    let contents = macos.parent()?;
    let bundle = contents.parent()?;
    (macos.ends_with("Contents/MacOS") && bundle.extension().is_some_and(|e| e == "app")).then_some(bundle)
}

/// Runs `command` once the process `id` has ended (after 30 seconds in any case). Returns at once: a small shell of its
/// own waits, which outlives this process. The command is tried again when it fails: the system may need a moment to
/// notice that the old one is gone, and without a new try the app would stay closed.
#[cfg(target_os = "macos")]
pub fn start_after(id: u32, command: &std::process::Command) -> std::io::Result<()> {
    use std::os::unix::process::CommandExt;
    use std::process::Stdio;
    // The program and its arguments are handed over as arguments, never put into the script.
    let wait = r#"id=$1; shift; n=0; while kill -0 "$id" 2>/dev/null && [ $n -lt 300 ]; do sleep 0.1; n=$((n+1)); done; n=0; until "$@"; do n=$((n+1)); [ $n -ge 10 ] && exit 1; sleep 0.5; done"#;
    std::process::Command::new("/bin/sh")
        .args(["-c", wait, "sh", &id.to_string()])
        .arg(command.get_program())
        .args(command.get_args())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .map(|_| ())
}

/// Is `version` newer than `than`? (A version that is not semver is never newer.)
fn newer(version: &str, than: &str) -> bool {
    match (semver::Version::parse(version), semver::Version::parse(than)) {
        (Ok(version), Ok(than)) => version > than,
        _ => false,
    }
}

/// On Windows the installer starts the new version with the files this one was once opened with, and the updater has no
/// way to leave them out. So this version leaves a note in the updates folder, and the new one opens nothing then.
#[derive(Serialize, Deserialize)]
struct Note {
    version: String,
    at: u64,
    opened_with: Vec<String>,
}

const NOTE: &str = "restart.json";
/// An installer takes seconds. A note older than this is from one that was stopped.
const NOTE_LASTS: u64 = 10 * 60 * 1000;

fn leave_note(folder: &Path, version: &str, opened_with: &[String]) {
    let note = Note {
        version: version.into(),
        at: now_ms(),
        opened_with: opened_with.to_vec(),
    };
    let written = serde_json::to_vec(&note)
        .map_err(std::io::Error::from)
        .and_then(|note| std::fs::write(folder.join(NOTE), note));
    if let Err(e) = written {
        eprintln!("pdfoundry: the files of this start may open again after the update: {e}");
    }
}

/// Was this start (`version`, with `args`) made by the installer of an update just now? Asked once at every start: the
/// note is gone afterwards. Anything that does not fit is an ordinary start, whose files must open.
pub fn started_by_update(folder: &Path, version: &str, args: &[String]) -> bool {
    let file = folder.join(NOTE);
    let Ok(note) = std::fs::read(&file) else {
        return false;
    };
    let _ = std::fs::remove_file(&file);
    serde_json::from_slice::<Note>(&note).is_ok_and(|note| {
        note.version == version && now_ms().saturating_sub(note.at) < NOTE_LASTS && note.opened_with == args
    })
}

/// The download in progress, in the updates folder.
const PART: &str = "download.part";

/// Removes the files a download leaves in the updates folder (only those: never anything else that may be there).
fn clear(folder: &Path) {
    let Ok(entries) = std::fs::read_dir(folder) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name == PART || (name.starts_with("PDFoundry-") && name.ends_with(".update")) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// Tauri's updater as the app uses it: the feed and key from tauri.conf.json.
fn app_updater<R: Runtime>(app: &AppHandle<R>, installable: bool) -> Result<Updater, Error> {
    let mut builder = app.updater_builder().timeout(CHECK_TIMEOUT);
    if !installable {
        builder = builder.target(VERSION_ONLY_TARGET);
    }
    builder.build()
}

/// A check now, on its own thread ("Check for updates", and the daily check).
pub fn check_now<R: Runtime>(app: &AppHandle<R>) {
    let app = app.clone();
    let _ = std::thread::Builder::new()
        .name("pdfoundry-update".into())
        .spawn(move || {
            let updates = app.state::<Updates>();
            updates.check(
                |installable| app_updater(&app, installable),
                |state| send(&app, "update", json!(state)),
            );
        });
}

/// The automatic checks: a minute after the start, then once a day, while automatic updates are on.
pub fn start<R: Runtime>(app: &AppHandle<R>) {
    let app = app.clone();
    let _ = std::thread::Builder::new()
        .name("pdfoundry-update-timer".into())
        .spawn(move || {
            std::thread::sleep(FIRST_CHECK);
            loop {
                let automatic = app
                    .try_state::<AppState>()
                    .is_some_and(|state| state.settings().auto_update);
                if automatic {
                    check_now(&app);
                }
                std::thread::sleep(DAY);
            }
        });
}

#[cfg(test)]
#[path = "updater_tests.rs"]
mod tests;
