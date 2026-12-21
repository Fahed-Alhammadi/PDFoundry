// The window's life (main.ts's window handling): its title, the question before it closes, PDFs the system hands
// over ("Open with", a second launch, a drop on the window) and the welcome guide on the first start.
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

use serde_json::{json, Value};

use crate::commands::{AppState, Fifo, Job, OpenDocument};
use crate::store::{resolve, Store};

/// The title bar: the open document's name (with "(edited)" where the system shows no edited mark), then the app.
pub fn window_title(file: Option<&str>, edited: bool, mac: bool) -> String {
    let name = file
        .and_then(|f| Path::new(f).file_name())
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    if name.is_empty() {
        return "PDFoundry".into();
    }
    let mark = if edited && !mac { " (edited)" } else { "" };
    format!("{name}{mark} - PDFoundry")
}

fn is_pdf_name(path: &Path) -> bool {
    path.extension().is_some_and(|e| e.eq_ignore_ascii_case("pdf"))
}

/// The PDFs on a command line ("Open with", a second launch): every argument after the program that names an
/// existing `.pdf` file, made absolute against the folder it was started in.
pub fn pdfs_from_argv(argv: &[String], cwd: &Path) -> Vec<String> {
    pdfs(argv.iter().skip(1).map(|arg| cwd.join(arg)))
}

/// The PDFs among files the system named (macOS hands them over as file URLs: `RunEvent::Opened`).
pub fn pdfs(paths: impl Iterator<Item = PathBuf>) -> Vec<String> {
    paths
        .filter(|path| is_pdf_name(path) && path.is_file())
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
    pub fn message(self) -> &'static str {
        match self {
            CloseQuestion::Redactions => "Apply the redactions?",
            CloseQuestion::Save => {
                "Do you want to save the changes you made?\n\nYour changes will be lost if you don’t save them."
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
