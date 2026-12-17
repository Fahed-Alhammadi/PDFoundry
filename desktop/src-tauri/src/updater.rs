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
// Only builds that can replace themselves download: the Windows installer (NSIS) and the Linux AppImage. The .deb and
// development runs report `available` with a link to the release page.
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Serialize;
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

/// Can this build replace itself? Release builds only: the Windows installer, and on Linux the AppImage (which the
/// system names in APPIMAGE), never the .deb (its package manager owns the files).
pub fn installable(debug: bool, os: &str, appimage: bool, deb: bool) -> bool {
    !debug && (os == "windows" || (os == "linux" && appimage && !deb))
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

/// A downloaded, checked update waiting for "Restart to update".
struct Ready {
    update: Update,
    bytes: Vec<u8>,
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
}

impl Updates {
    pub fn new(installable: bool) -> Self {
        Updates {
            inner: Mutex::new(Inner::default()),
            installable,
        }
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
    /// another check runs or an update is ready.
    pub fn check(&self, updater: impl FnOnce(bool) -> Result<Updater, Error>, notify: impl Fn(&UpdateState)) {
        {
            let mut inner = self.lock();
            if inner.busy || inner.ready.is_some() {
                return;
            }
            inner.busy = true;
        }
        self.set(UpdateState::Checking, &notify);
        let started = Instant::now();
        let result = self.run(updater, &notify, started);
        let visible = VISIBLE.saturating_sub(started.elapsed());
        let state = match result {
            Ok(state) => state,
            Err(e) => {
                std::thread::sleep(visible);
                UpdateState::Error { message: message(&e) }
            }
        };
        self.set(state, &notify);
        self.lock().busy = false;
    }

    fn run(
        &self,
        updater: impl FnOnce(bool) -> Result<Updater, Error>,
        notify: &impl Fn(&UpdateState),
        started: Instant,
    ) -> Result<UpdateState, Error> {
        let reused = match &self.lock().last {
            Some((at, found)) if at.elapsed() < REUSE => Some(found.clone()),
            _ => None,
        };
        let found = match reused {
            Some(found) => found,
            None => {
                let found = tauri::async_runtime::block_on(updater(self.installable)?.check())?;
                self.lock().last = Some((Instant::now(), found.clone()));
                found
            }
        };
        std::thread::sleep(VISIBLE.saturating_sub(started.elapsed()));
        let Some(mut update) = found else {
            return Ok(UpdateState::None { checked_at: now_ms() });
        };
        let version = update.version.clone();
        if !self.installable {
            let url = release_page(&version);
            return Ok(UpdateState::Available { version, url });
        }
        update.timeout = Some(DOWNLOAD_TIMEOUT);
        let downloading = |percent| UpdateState::Downloading {
            version: version.clone(),
            percent: Some(percent),
        };
        self.set(downloading(0), notify);
        let (mut received, mut shown) = (0u64, 0u64);
        let bytes = tauri::async_runtime::block_on(update.download(
            |chunk, total| {
                received += chunk as u64;
                if let Some(total) = total.filter(|t| *t > 0) {
                    let percent = (received * 100 / total).min(100);
                    if percent != shown {
                        shown = percent;
                        self.set(downloading(percent), notify);
                    }
                }
            },
            || {},
        ))?;
        self.lock().ready = Some(Ready { update, bytes });
        Ok(UpdateState::Ready { version })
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
    /// this process ends (the installer starts the new version); elsewhere the caller restarts the app. A failure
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
        ready.update.install(&ready.bytes).map_err(|e| {
            let message = message(&e);
            self.set(
                UpdateState::Error {
                    message: message.clone(),
                },
                &notify,
            );
            message
        })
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
