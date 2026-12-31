// The window's life (main.ts's window handling): its title, its place on the screen, the question before it closes,
// files the system hands over ("Open with", a second launch, a drop on the window) and the welcome guide on the first
// start.
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

use serde_json::{json, Value};
use tauri::{
    AppHandle, LogicalPosition, LogicalSize, Manager, Monitor, PhysicalPosition, Position, Runtime, WebviewWindow,
};

use crate::commands::{send, AppState, Fifo, Job, OpenDocument};
use crate::store::{resolve, Appearance, Place, Store};

/// The title bar: the open document's name (with "(edited)" where the system shows no edited mark), then the app.
pub fn window_title(file: Option<&str>, edited: bool, mac: bool) -> String {
    let name = file.map(file_name).unwrap_or_default();
    if name.is_empty() {
        return "PDFoundry".into();
    }
    let mark = if edited && !mac { " (edited)" } else { "" };
    format!("{name}{mark} - PDFoundry")
}

fn file_name(file: &str) -> String {
    Path::new(file)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// The window's size on the first start, without the frame: wide enough for the names of all Markup tools, also while
/// Apply is beside them (the self-test measures it).
pub const SIZE: (f64, f64) = (1180.0, 760.0);

/// A screen: left, top, width and height in the coordinates places are kept in, and how many of them make one point.
type Area = (f64, f64, f64, f64, f64);

/// Places are kept in the coordinates that mean the same on every screen: points on macOS, pixels elsewhere.
fn position(at: &PhysicalPosition<i32>, scale: f64) -> (f64, f64) {
    let scale = if cfg!(target_os = "macos") { scale } else { 1.0 };
    (f64::from(at.x) / scale, f64::from(at.y) / scale)
}

fn area(screen: &Monitor) -> Area {
    let (x, y) = position(screen.position(), screen.scale_factor());
    let scale = if cfg!(target_os = "macos") {
        screen.scale_factor()
    } else {
        1.0
    };
    let size = screen.size();
    let (width, height) = (f64::from(size.width) / scale, f64::from(size.height) / scale);
    (x, y, width, height, screen.scale_factor() / scale)
}

/// Can the window be seen and moved there: is enough of its top edge on one of the screens? (A window's size is kept in
/// points on every system.)
pub fn reachable(place: &Place, screens: &[Area]) -> bool {
    screens.iter().any(|&(x, y, width, height, point)| {
        let across = (place.x + place.width * point).min(x + width) - place.x.max(x);
        across >= 120.0 * point && place.y >= y - 10.0 * point && place.y <= y + height - 60.0 * point
    })
}

/// What to keep when the window closes. `now`: where it is, unless it fills the screen: then that screen and its size
/// from before are kept, for when the user makes it smaller again (a little in from the corner). Minimized or in full screen says nothing about its place.
pub fn next_place(before: Option<Place>, now: Place, hidden: bool) -> Option<Place> {
    if hidden || now.width < 1.0 || now.height < 1.0 {
        return before;
    }
    if !now.maximized {
        return Some(now);
    }
    let (width, height) = before.map_or(SIZE, |b| (b.width, b.height));
    Some(Place {
        x: now.x + 40.0,
        y: now.y + 40.0,
        width,
        height,
        maximized: true,
    })
}

/// Keeps the window's place for the next start. Not on the main thread, which answers these questions.
pub fn keep_place<R: Runtime>(state: &AppState, window: &WebviewWindow<R>) {
    let now = || -> tauri::Result<(Place, bool)> {
        let scale = window.scale_factor()?;
        let (x, y) = position(&window.outer_position()?, scale);
        let size = window.inner_size()?.to_logical::<f64>(scale);
        let place = Place {
            x,
            y,
            width: size.width,
            height: size.height,
            maximized: window.is_maximized()?,
        };
        Ok((place, window.is_minimized()? || window.is_fullscreen()?))
    };
    let Ok((now, hidden)) = now() else {
        return;
    };
    let store = state.store();
    let before = store.place();
    let next = next_place(before, now, hidden);
    if let (Some(place), true) = (next, next != before) {
        if let Err(e) = store.set_place(place) {
            eprintln!("pdfoundry: the window's place could not be kept: {e}");
        }
    }
}

/// Puts the new window (not shown yet) where it was at the last close, if that screen is still there.
pub fn restore_place<R: Runtime>(window: &WebviewWindow<R>, place: Place) -> tauri::Result<()> {
    let screens: Vec<Area> = window.available_monitors()?.iter().map(area).collect();
    if reachable(&place, &screens) {
        window.set_position(if cfg!(target_os = "macos") {
            Position::Logical(LogicalPosition::new(place.x, place.y))
        } else {
            Position::Physical(PhysicalPosition::new(place.x as i32, place.y as i32))
        })?;
        window.set_size(LogicalSize::new(place.width, place.height))?;
    }
    if place.maximized {
        window.maximize()?;
    }
    Ok(())
}

/// Runs before the page: gives it the appearance it is about to be told (app.ts), so that a dark window does not start
/// with a light page.
pub fn first_look(appearance: Appearance) -> String {
    let look = match appearance {
        Appearance::Light => "'light'",
        Appearance::Dark => "'dark'",
        Appearance::System => "matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'",
    };
    // The page's root may not exist yet.
    format!(
        "(() => {{
  const set = () => {{
    const root = document.documentElement;
    if (root && !root.dataset.theme) root.dataset.theme = {look};
    return !!root;
  }};
  if (!set()) new MutationObserver((_, seen) => set() && seen.disconnect()).observe(document, {{ childList: true }});
}})();"
    )
}

/// An AppImage's start script sets GTK_THEME to the light or dark form of GTK's theme, as the desktop is. That wins over
/// the appearance chosen in the app, so the menu bar had dark text on a dark window. True when it has to go; a theme the
/// user asked for with APPIMAGE_GTK_THEME stays.
#[cfg(target_os = "linux")]
pub fn theme_is_fixed(var: impl Fn(&str) -> Option<std::ffi::OsString>) -> bool {
    var("APPDIR").is_some() && var("GTK_THEME").is_some() && var("APPIMAGE_GTK_THEME").is_none()
}

/// The folder the user started an AppImage in. It starts its program in a folder inside itself, where a file named
/// without its folder (`PDFoundry.AppImage letter.pdf` in a terminal) is not found, and leaves the user's folder in OWD.
/// None for every other build: it already runs in the user's folder.
pub fn folder_of_start(var: impl Fn(&str) -> Option<std::ffi::OsString>) -> Option<PathBuf> {
    var("APPDIR")?;
    var("OWD").map(PathBuf::from).filter(|folder| folder.is_dir())
}

/// The files on a command line ("Open with", a second launch): every argument after the program that names an
/// existing file, made absolute against the folder it was started in. One that is not a PDF is refused, by name, when
/// it is opened.
pub fn files_from_argv(argv: &[String], cwd: &Path) -> Vec<String> {
    files(argv.iter().skip(1).map(|arg| cwd.join(arg)))
}

/// The existing files among those the system named (macOS hands them over as file URLs: `RunEvent::Opened`).
pub fn files(paths: impl Iterator<Item = PathBuf>) -> Vec<String> {
    paths
        .filter(|path| path.is_file())
        .map(|path| resolve(path).to_string_lossy().into_owned())
        .collect()
}

/// Files the system asked the app to open. They are handed to the window once it said it can take them (`ready`):
/// until then they wait here (main.ts's `pending`).
#[derive(Debug, Default)]
pub struct Arrivals {
    ready: bool,
    pending: Vec<String>,
}

impl Arrivals {
    /// New files: the ones to hand over now (none while the window is not ready yet; they wait).
    pub fn arrive(&mut self, files: Vec<String>) -> Vec<String> {
        if self.ready {
            files
        } else {
            self.pending.extend(files);
            Vec::new()
        }
    }

    /// The window can take events: everything that waited.
    pub fn ready(&mut self) -> Vec<String> {
        self.ready = true;
        std::mem::take(&mut self.pending)
    }
}

/// `opened` for the window: the files listed as recent (so the window may read them) and what was refused.
pub fn opened(state: &AppState, files: &[String]) -> Value {
    crate::commands::open_paths(state, &json!(files))
}

/// The question asked when the window is closed (main.ts's `close` handler): waiting redaction boxes first, then
/// unsaved changes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CloseQuestion {
    Redactions,
    Save,
}

impl CloseQuestion {
    pub fn message(self, document: &OpenDocument) -> String {
        let name = document.file.as_deref().map(file_name).unwrap_or_default();
        match self {
            CloseQuestion::Redactions => format!("Apply the redactions in “{name}”?"),
            CloseQuestion::Save => {
                format!("Save the changes to “{name}”?\n\nYour changes will be lost if you don’t save them.")
            }
        }
    }

    pub fn labels(self) -> [&'static str; 3] {
        match self {
            CloseQuestion::Redactions => ["Apply", "Discard", "Cancel"],
            CloseQuestion::Save => ["Save", "Don’t Save", "Cancel"],
        }
    }
}

/// What to ask before the window may close. None: close it.
pub fn close_question(document: &OpenDocument, closing: bool) -> Option<CloseQuestion> {
    if closing {
        None
    } else if document.redactions > 0 {
        Some(CloseQuestion::Redactions)
    } else if document.edited {
        Some(CloseQuestion::Save)
    } else {
        None
    }
}

/// A close request (on the main thread): true when the window may close now. Otherwise the request is held and
/// `decide` is pushed on the store's queue, unless a question is on its way or on screen already. The window's own
/// reports (`setDocument`, sent when editing begins) wait on that queue behind saves and opens, so only a job queued
/// after them sees the document as the window last described it (the queue is first in, first out: a barrier).
pub fn close_requested(state: &AppState, queue: &Fifo, decide: Job) -> bool {
    if state.closing() || state.take_close_pass() {
        return true;
    }
    if !state.asking.swap(true, Ordering::SeqCst) {
        queue.push(decide);
    }
    false
}

/// On the queue, after everything the window sent before the close request: the question to ask. None: nothing to
/// ask, so the next close request goes through (the caller closes the window again).
pub fn decide_close(state: &AppState) -> Option<CloseQuestion> {
    let question = close_question(&state.document(), state.closing());
    if question.is_none() {
        state.pass_close();
        state.asking.store(false, Ordering::SeqCst);
    }
    question
}

/// May the app end at once, without closing the window first? Not while the window may still have something to say
/// (`idle`: the queue has nothing left) or there is a question to ask. Only the Mac asks (mac.rs).
#[cfg(any(target_os = "macos", test))]
pub fn may_quit(state: &AppState, idle: bool) -> bool {
    state.closing()
        || (idle && !state.asking.load(Ordering::SeqCst) && close_question(&state.document(), false).is_none())
}

/// What an answer to the close question does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CloseAction {
    /// Tell the window (it applies or drops the redactions, or saves, then calls `closeWindow` or `closeNow`).
    Send(&'static str, Value),
    /// Close without saving (`closeNow`).
    CloseNow,
    /// Cancel: the window stays, with everything in it.
    Stay,
}

pub fn close_action(question: CloseQuestion, choice: usize) -> CloseAction {
    match (question, choice) {
        (CloseQuestion::Redactions, 0) => CloseAction::Send("redactionsOnClose", json!("apply")),
        (CloseQuestion::Redactions, 1) => CloseAction::Send("redactionsOnClose", json!("discard")),
        (CloseQuestion::Save, 0) => CloseAction::Send("saveAndClose", Value::Null),
        (CloseQuestion::Save, 1) => CloseAction::CloseNow,
        _ => CloseAction::Stay,
    }
}

/// `closeNow`: the window saved (or the user chose Don't Save), so it may go. What this run kept for a crash goes
/// (records of earlier runs stay), and the next close request is let through.
pub fn close_now(state: &AppState) {
    // The store first, then the document (one order everywhere); the document's lock is held only for a moment, so
    // the main thread (which reads it when the window is closed) never waits for the disk.
    let mut store = state.store();
    let file = state.document().file.clone();
    if let Some(file) = file {
        store.drop_recovery(&file);
    }
    {
        let mut document = state.document();
        document.edited = false;
        document.redactions = 0;
    }
    state.set_closing();
}

/// The window was let go (`close_now`) and stays after all: the update could not be installed. The next close asks again,
/// and the window reports once more what is not saved in it, so it is asked about and kept for a crash as before.
pub fn stay<R: Runtime>(app: &AppHandle<R>) {
    app.state::<AppState>().clear_closing();
    send(app, "stayed", Value::Null);
}

/// Where the window may go: only its own pages, served by the app (Electron's `will-navigate` guard). The app's
/// address is `tauri://localhost` on Linux and macOS and `http://tauri.localhost` on Windows (WebView2 cannot serve a
/// custom scheme; `https` when a build asks for it). A link or script that tries to load anything else is stopped.
pub fn may_navigate(url: &tauri::Url, windows: bool) -> bool {
    let own_host = |host: &str| url.host_str() == Some(host) && url.port().is_none() && url.username().is_empty();
    match url.scheme() {
        "http" | "https" => windows && own_host("tauri.localhost"),
        "tauri" => !windows && own_host("localhost"),
        _ => false,
    }
}

pub const WELCOME_NAME: &str = "Welcome to PDFoundry.pdf";

/// The first start: a first document to try things on, kept in the app's own folder (unless files are listed
/// already), then never again. `guide` makes the welcome PDF (built with the window, src/core/pdf.ts).
pub fn welcome(store: &mut Store, guide: impl FnOnce() -> Option<Vec<u8>>) -> Result<(), String> {
    if store.settings().welcomed {
        return Ok(());
    }
    if store.recent().is_empty() {
        if let Some(bytes) = guide() {
            let file: PathBuf = store.own_folder().join(WELCOME_NAME);
            std::fs::write(&file, bytes).map_err(|e| e.to_string())?;
            store.remember(&file.to_string_lossy())?;
        }
    }
    store.update(|s| s.welcomed = true)?;
    Ok(())
}

#[cfg(test)]
#[path = "window_tests.rs"]
mod tests;
