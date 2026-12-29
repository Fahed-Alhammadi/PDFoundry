// The window's calls (src/ui/bridge.ts). Calls without bytes arrive as JSON through `call(name, args)`; the calls that
// carry bytes have their own commands with a raw binary body or answer, never JSON number arrays: `read_bytes`,
// `open_document` (raw answers), `save_bytes` (raw body; file and flag in headers), `write_recovery_bytes`,
// `add_signature_bytes`, `save_parts_bytes` (raw body; other arguments as JSON in a header), `recover_bytes`,
// `signatures_bytes` (packed answers, see `pack`). The calls that show a system dialog (`pick`, `save_as_bytes`) are
// taken apart by `route` (dialogs.rs) before they reach a command. A name the app does not know is refused with
// "Not available yet: <name>" (for example `devAnswer` in a release build).
//
// The window may read or write only files on the recent list (the store's allow-list), the document it has open and new
// files in a folder the user picked. It cannot add a file to that list by naming it: files join it only from a dialog, a drop on the window,
// "Open with" or a second launch (all handled here, in Rust), or by Save As.
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use percent_encoding::percent_decode_str;
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::http::HeaderMap;
use tauri::ipc::{Invoke, InvokeBody, Request, Response};
use tauri::{AppHandle, Emitter, Manager, Runtime, State, Theme, WebviewWindow};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_opener::OpenerExt;

use crate::dialogs::{self, Question};
use crate::menu::{self, Available};
use crate::store::{resolve, Appearance, InkKind, Part, Settings, Store};
use crate::updater::{self, Updates};
use crate::window::{self, Arrivals};

pub const MAIN_WINDOW: &str = "main";
const EVENT: &str = "pdfoundry:event";
const REPO: &str = "https://github.com/Fahed-Alhammadi/PDFoundry";
const WEBSITE: &str = "https://fahed-alhammadi.github.io/PDFoundry/";

/// The links the window may open (About and Settings), by name. Anything else is ignored.
pub fn link(name: &str) -> Option<String> {
    Some(match name {
        "website" => WEBSITE.to_string(),
        "privacy" => format!("{WEBSITE}privacy.html"),
        "help" => format!("{REPO}#readme"),
        "feedback" => format!("{REPO}/issues"),
        "releases" => format!("{REPO}/releases/latest"),
        "license" => format!("{REPO}/blob/main/LICENSE"),
        "source" => REPO.to_string(),
        _ => return None,
    })
}

/// A web or mail address from a document, as it is handed to the system once the user said Open. Only http, https and
/// mailto: anything else (a file, a script, another app's scheme) is refused.
pub fn document_link(address: &str) -> Result<String, String> {
    tauri::Url::parse(address)
        .ok()
        .filter(|url| match url.scheme() {
            "http" | "https" => url.has_host(),
            "mailto" => true,
            _ => false,
        })
        .map(String::from)
        .ok_or_else(|| "PDFoundry can’t open this link.".to_string())
}

/// The window theme an appearance asks for: none follows the system.
pub fn theme(appearance: Appearance) -> Option<Theme> {
    match appearance {
        Appearance::System => None,
        Appearance::Light => Some(Theme::Light),
        Appearance::Dark => Some(Theme::Dark),
    }
}

/// The document open in the window, as it reports it (`setDocument`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct OpenDocument {
    pub file: Option<String>,
    pub edited: bool,
    pub redactions: u32,
}

/// What the app keeps while it runs: the store (recent files, settings, signatures, recovery on disk), the folders
/// the user picked for Split's parts (the only folders the window may look into or write new files in), the
/// document the window has open, and whether the window may close now (after `closeNow`) or a close question is on
/// screen. (Files the system asked to open before the window was ready wait in `Mutex<Arrivals>`, managed from the
/// start so a very early second launch finds it.)
pub struct AppState {
    pub store: Mutex<Store>,
    pub picked_folders: Mutex<HashSet<PathBuf>>,
    pub document: Mutex<OpenDocument>,
    closing: AtomicBool,
    pub asking: AtomicBool,
    /// Set on the queue when a close request needs no question (window::decide_close): the close it then makes goes
    /// through once.
    close_pass: AtomicBool,
    /// Debug builds: the self-test's answers to the next save, pick, folder or image dialog (`devAnswer`).
    dev_answers: Mutex<HashMap<String, String>>,
}

pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

impl AppState {
    pub fn new(store: Store) -> Self {
        AppState {
            store: Mutex::new(store),
            picked_folders: Mutex::new(HashSet::new()),
            document: Mutex::new(OpenDocument::default()),
            closing: AtomicBool::new(false),
            asking: AtomicBool::new(false),
            close_pass: AtomicBool::new(false),
            dev_answers: Mutex::new(HashMap::new()),
        }
    }

    /// The store. Take it before `document` when both are needed (one order everywhere, so no deadlock).
    pub fn store(&self) -> MutexGuard<'_, Store> {
        lock(&self.store)
    }

    pub fn document(&self) -> MutexGuard<'_, OpenDocument> {
        lock(&self.document)
    }

    /// Set by `closeNow`: the next close request closes the window without asking.
    pub fn closing(&self) -> bool {
        self.closing.load(Ordering::SeqCst)
    }

    pub fn set_closing(&self) {
        self.closing.store(true, Ordering::SeqCst);
    }

    /// The window stays after all (an update could not be installed): the next close asks again.
    pub fn clear_closing(&self) {
        self.closing.store(false, Ordering::SeqCst);
    }

    /// The queue found nothing to ask: the next close request goes through (once).
    pub fn pass_close(&self) {
        self.close_pass.store(true, Ordering::SeqCst);
    }

    /// Takes the pass `pass_close` left, if any.
    pub fn take_close_pass(&self) -> bool {
        self.close_pass.swap(false, Ordering::SeqCst)
    }

    /// A folder the user picked (it must be resolved): the window may look into it and write new files there.
    pub fn pick_folder(&self, folder: PathBuf) {
        lock(&self.picked_folders).insert(folder);
    }

    /// The self-test's stand-in answers for the next dialogs (`devAnswer`). Release builds have none.
    #[cfg(debug_assertions)]
    pub fn set_dev_answers(&self, answers: &Value) {
        let mut kept = lock(&self.dev_answers);
        for key in ["save", "pick", "folder", "image"] {
            if let Some(answer) = answers.get(key).and_then(Value::as_str) {
                kept.insert(key.to_string(), answer.to_string());
            }
        }
    }

    /// The stand-in answer for one dialog, used once.
    pub fn take_dev_answer(&self, key: &str) -> Option<String> {
        if !cfg!(debug_assertions) {
            return None;
        }
        lock(&self.dev_answers).remove(key)
    }

    pub fn settings(&self) -> Settings {
        self.store().settings()
    }

    /// A folder the user picked in the folder dialog (Split, Export as Images); anything else is refused.
    pub fn picked_folder(&self, folder: &Value) -> Result<PathBuf, String> {
        let folder = folder.as_str().map(resolve).ok_or("Choose a folder first.")?;
        if lock(&self.picked_folders).contains(&folder) {
            Ok(folder)
        } else {
            Err("Choose a folder first.".into())
        }
    }
}

/// The platform as Node names it (the window was written against Electron's `process.platform`).
pub fn platform() -> &'static str {
    match std::env::consts::OS {
        "windows" => "win32",
        "macos" => "darwin",
        _ => "linux",
    }
}

/// The window's background before its page draws: the app's own dark and light paper.
pub fn background(dark: bool) -> tauri::window::Color {
    if dark {
        tauri::window::Color(0x12, 0x14, 0x1c, 0xff)
    } else {
        tauri::window::Color(0xf4, 0xf0, 0xea, 0xff)
    }
}

/// `info`: what the window needs to start. `env` reads the self-test switches, which only debug builds honour.
pub fn app_info(version: &str, settings: &Settings, dark: bool, env: impl Fn(&str) -> Option<String>) -> Value {
    let dev = cfg!(debug_assertions);
    let switch = |name: &str| if dev { env(name) } else { None };
    json!({
        "version": version,
        "platform": platform(),
        "packaged": !dev,
        "settings": settings,
        "update": { "state": "idle" },
        "canUpdate": false,
        "dark": dark,
        "shortcuts": menu::shortcuts(),
        "selfTest": switch("PDFOUNDRY_SELFTEST"),
        "shots": switch("PDFOUNDRY_SHOTS"),
    })
}

pub fn not_yet(name: &str) -> String {
    format!("Not available yet: {name}")
}

fn arg(args: &Value, index: usize) -> &Value {
    args.get(index).unwrap_or(&Value::Null)
}

/// Sends an event to the window (`api.on`): `{ event, data }` on `pdfoundry:event`.
pub fn send<R: Runtime>(app: &AppHandle<R>, event: &str, data: Value) {
    let _ = app.emit_to(MAIN_WINDOW, EVENT, json!({ "event": event, "data": data }));
}

pub fn is_dark<R: Runtime>(window: &WebviewWindow<R>) -> bool {
    matches!(window.theme(), Ok(Theme::Dark))
}

/// Applies an appearance to the window and tells the window which theme it now shows.
pub fn apply_appearance<R: Runtime>(window: &WebviewWindow<R>, appearance: Appearance) {
    let _ = window.set_theme(theme(appearance));
    let dark = is_dark(window);
    let _ = window.set_background_color(Some(background(dark)));
    send(window.app_handle(), "theme", Value::Bool(dark));
}

#[tauri::command]
pub fn call<R: Runtime>(app: AppHandle<R>, name: String, args: Value) -> Result<Value, String> {
    let state = app.state::<AppState>();
    if let Some(answer) = store_call(&state, &name, &args) {
        return answer;
    }
    let window = app.get_webview_window(MAIN_WINDOW);
    match name.as_str() {
        "info" => {
            let dark = window.as_ref().is_some_and(is_dark);
            let version = app.package_info().version.to_string();
            if cfg!(debug_assertions) {
                eprintln!("pdfoundry: info: version {version}, {}, dark {dark}", platform());
            }
            let mut info = app_info(&version, &state.settings(), dark, |key| std::env::var(key).ok());
            if let Some(updates) = app.try_state::<Updates>() {
                info["update"] = json!(updates.state());
                info["canUpdate"] = json!(updates.installable());
            }
            Ok(info)
        }
        // The window stayed after the close question (its save or redaction step did not happen): a "Restart to
        // update" waiting on that close is dropped, so a later, ordinary close does not install and restart.
        "closeCancelled" => {
            if let Some(updates) = app.try_state::<Updates>() {
                updates.cancel_install();
            }
            Ok(Value::Null)
        }
        // A check the user asked for always runs (on its own thread; the states arrive as `update` events).
        "checkForUpdates" => {
            updater::check_now(&app);
            Ok(Value::Null)
        }
        // "Restart to update": the window closes as usual (asking about unsaved changes first), then the update is
        // installed and the new version started (lib.rs, close_requested).
        "installUpdate" => {
            let ready = app.try_state::<Updates>().is_some_and(|u| u.request_install());
            if let (true, Some(window)) = (ready, window) {
                let _ = window.close();
            }
            Ok(Value::Null)
        }
        "open" => {
            if let Some(url) = arg(&args, 0).as_str().and_then(link) {
                app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())?;
            }
            Ok(Value::Null)
        }
        "openLink" => {
            let url = document_link(arg(&args, 0).as_str().unwrap_or(""))?;
            app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())?;
            Ok(Value::Null)
        }
        "copyText" => {
            let text = arg(&args, 0)
                .as_str()
                .filter(|t| t.encode_utf16().count() <= 200)
                .ok_or("Nothing to copy.")?;
            app.clipboard().write_text(text).map_err(|e| e.to_string())?;
            Ok(Value::Null)
        }
        "setAppearance" => {
            let appearance = Appearance::parse(arg(&args, 0))?;
            let settings = state.store().update(|s| s.appearance = appearance)?;
            if let Some(window) = window {
                apply_appearance(&window, appearance);
            }
            Ok(json!(settings))
        }
        // Which commands of the menu bar can be chosen now.
        "setMenu" => {
            let available = Available::deserialize(arg(&args, 0)).map_err(|e| e.to_string())?;
            menu::show_available(&app, available);
            Ok(Value::Null)
        }
        // A shortcut of the menu bar pressed in the web view (Windows).
        "shortcut" => {
            menu::press(&app, arg(&args, 0).as_str().unwrap_or("").to_string());
            Ok(Value::Null)
        }
        // The window can take events now: hand over what the system asked to open meanwhile.
        "ready" => {
            let files = lock(&app.state::<Mutex<Arrivals>>()).ready();
            if !files.is_empty() {
                send(&app, "opened", window::opened(&state, &files));
            }
            #[cfg(debug_assertions)]
            crate::dev::window_ready(&app);
            Ok(Value::Null)
        }
        // The open document, as the window reports it: kept on the recent list (so it can always be saved), the only
        // one whose unsaved bytes are kept for a crash, shown in the title bar and asked about before closing.
        "setDocument" => {
            set_document(&state, arg(&args, 0), arg(&args, 1), arg(&args, 2));
            if let Some(window) = window {
                let document = state.document().clone();
                let title = window::window_title(document.file.as_deref(), document.edited, cfg!(target_os = "macos"));
                let _ = window.set_title(&title);
            }
            Ok(Value::Null)
        }
        // The window saved (or the user chose Don't Save) after the close question, and may go now.
        "closeNow" => {
            window::close_now(&state);
            if let Some(window) = window {
                let _ = window.close();
            }
            Ok(Value::Null)
        }
        // Closes the window, asking about unsaved changes as closing it does (after the redaction question).
        "closeWindow" => {
            if let Some(window) = window {
                let _ = window.close();
            }
            Ok(Value::Null)
        }
        "reveal" => {
            if let Some(file) = arg(&args, 0).as_str() {
                if state.store().knows(file) {
                    app.opener()
                        .reveal_item_in_dir(resolve(file))
                        .map_err(|e| e.to_string())?;
                }
            }
            Ok(Value::Null)
        }
        // Development only: the answer the next save, pick, folder or image dialog gives, without showing it.
        #[cfg(debug_assertions)]
        "devAnswer" => {
            state.set_dev_answers(arg(&args, 0));
            Ok(Value::Null)
        }
        // Development only: a picture of the window, and the end of the self-test (dev.rs).
        #[cfg(debug_assertions)]
        "devCapture" | "devDone" | "devEdited" | "devMenu" | "devStay" | "devStep" => {
            crate::dev::call(&app, &name, &args).unwrap_or_else(|| Err(not_yet(&name)))
        }
        _ => Err(not_yet(&name)),
    }
}

fn strings(value: &Value) -> Vec<String> {
    value
        .as_array()
        .map(|list| list.iter().filter_map(|v| v.as_str().map(str::to_string)).collect())
        .unwrap_or_default()
}

fn file_arg(args: &Value, index: usize) -> Result<&str, String> {
    arg(args, index)
        .as_str()
        .ok_or_else(|| "That file could not be found.".to_string())
}

/// The calls that only touch the window or the system and never wait for a file. Everything else of the app's own
/// commands goes through the store's queue. `devAnswer` (debug builds only) is answered at once so the dialog the
/// self-test asks for next (routed when it arrives) finds it.
#[cfg(debug_assertions)]
const QUICK_CALLS: &[&str] = &[
    "open",
    "openLink",
    "copyText",
    "checkForUpdates",
    "setMenu",
    "devAnswer",
];
#[cfg(not(debug_assertions))]
const QUICK_CALLS: &[&str] = &["open", "openLink", "copyText", "checkForUpdates", "setMenu"];

/// The app's commands that touch files or the store (in development builds also the self-test's, dev.rs).
#[cfg(debug_assertions)]
const DEV_COMMANDS: &[&str] = &["dev_bytes", "dev_read"];
#[cfg(not(debug_assertions))]
const DEV_COMMANDS: &[&str] = &[];
const STORE_COMMANDS: [&str; 9] = [
    "call",
    "read_bytes",
    "open_document",
    "save_bytes",
    "write_recovery_bytes",
    "add_signature_bytes",
    "save_parts_bytes",
    "recover_bytes",
    "signatures_bytes",
];

/// Does this request go through the store's queue? All of the app's commands but the quick calls; plugin and event
/// requests never do.
pub fn queued(command: &str, payload: &InvokeBody) -> bool {
    if DEV_COMMANDS.contains(&command) {
        return true;
    }
    if !STORE_COMMANDS.contains(&command) {
        return false;
    }
    if command != "call" {
        return true;
    }
    let name = match payload {
        InvokeBody::Json(json) => json.get("name").and_then(Value::as_str),
        InvokeBody::Raw(_) => None,
    };
    !name.is_some_and(|n| QUICK_CALLS.contains(&n))
}

/// How a request from the window is handled.
#[derive(Debug, PartialEq, Eq)]
pub enum Route {
    /// At once, where it arrived (plugins, events, the quick calls).
    Direct,
    /// On the store's queue, in arrival order.
    Queue,
    /// A system dialog first (never on the queue: the user takes their time), then its answer on the queue.
    Ask(Question),
    /// Answered with this error at once.
    Refuse(String),
}

/// The calls of the `pick` command: each shows a dialog (dialogs.rs) and answers packed.
/// `documents`: the Documents folder, asked for only when Save As needs it (not on every request).
pub fn route(command: &str, payload: &InvokeBody, headers: &HeaderMap, documents: impl FnOnce() -> PathBuf) -> Route {
    match command {
        "pick" => {
            let InvokeBody::Json(json) = payload else {
                return Route::Refuse("Not allowed.".into());
            };
            let name = json.get("name").and_then(Value::as_str).unwrap_or("");
            match dialogs::pick_question(name, json.get("args").unwrap_or(&Value::Null)) {
                Some(question) => Route::Ask(question),
                None => Route::Refuse("Not allowed.".into()),
            }
        }
        "save_as_bytes" => match upload(headers, payload) {
            Ok((_, [])) => Route::Refuse("There is nothing to save.".into()),
            Ok((args, _)) => Route::Ask(dialogs::save_question(
                &args["suggested"],
                &args["beside"],
                &documents(),
                Path::is_dir,
            )),
            Err(e) => Route::Refuse(e),
        },
        _ if queued(command, payload) => Route::Queue,
        _ => Route::Direct,
    }
}

/// The store's part of a dialog request, once the user chose (`picked` empty: cancelled). Runs on the queue.
pub fn answer_dialog<R: Runtime>(invoke: Invoke<R>, picked: Vec<PathBuf>) {
    let app = invoke.message.webview_ref().app_handle().clone();
    let state = app.state::<AppState>();
    let message = &invoke.message;
    match message.command() {
        // Packed answers (raw bytes).
        "pick" => {
            let name = match message.payload() {
                InvokeBody::Json(json) => json.get("name").and_then(Value::as_str).unwrap_or(""),
                InvokeBody::Raw(_) => "",
            };
            match dialogs::answer_pick(&state, name, &picked) {
                Ok(packed) => invoke.resolver.resolve(Response::new(packed)),
                Err(e) => invoke.resolver.reject(e),
            }
        }
        // The new file's path, or null when cancelled.
        "save_as_bytes" => {
            let saved = upload(message.headers(), message.payload()).and_then(|(args, bytes)| {
                let target = picked.first().map(|p| p.to_string_lossy().into_owned());
                finish_save_as(&state, target, bytes, &args["keep"])
            });
            match saved {
                Ok(value) => invoke.resolver.resolve(value),
                Err(e) => invoke.resolver.reject(e),
            }
        }
        _ => invoke.resolver.reject("Not allowed."),
    }
}

/// What the window is told when handling its request went wrong in a way nobody planned for (a panic).
pub const FAILED: &str = "Something went wrong. Please try again.";

/// One piece of work for the store's queue, and what to do instead if it panics.
pub struct Job {
    run: Box<dyn FnOnce() + Send>,
    failed: Box<dyn FnOnce() + Send>,
}

impl Job {
    pub fn new(run: impl FnOnce() + Send + 'static, failed: impl FnOnce() + Send + 'static) -> Self {
        Job {
            run: Box::new(run),
            failed: Box::new(failed),
        }
    }

    /// Work with nothing waiting for it.
    pub fn task(run: impl FnOnce() + Send + 'static) -> Self {
        Job::new(run, || {})
    }

    /// A request from the window. If handling it panics, the window's promise is rejected with `FAILED` instead of
    /// waiting forever (a request that was answered already is not answered twice).
    pub fn invoke<R: Runtime>(invoke: Invoke<R>, handle: impl FnOnce(Invoke<R>) + Send + 'static) -> Self {
        let resolver = invoke.resolver.clone();
        Job::new(move || handle(invoke), move || resolver.reject(FAILED))
    }
}

/// One worker thread that runs jobs one at a time, in the order they were pushed (Electron's main process handled
/// the window's calls the same way). Requests reach the app's invoke handler in the order the window sent them; the
/// handler pushes them here, so two saves of the same file can never land newer-before-older, and the main thread
/// never waits for the disk.
pub struct Fifo {
    sender: Mutex<std::sync::mpsc::Sender<Job>>,
    /// Jobs pushed and not finished yet.
    waiting: Arc<AtomicUsize>,
}

impl Fifo {
    pub fn start(name: &str) -> Self {
        let (sender, jobs) = std::sync::mpsc::channel::<Job>();
        let waiting = Arc::new(AtomicUsize::new(0));
        let done = waiting.clone();
        std::thread::Builder::new()
            .name(name.to_string())
            .spawn(move || {
                for Job { run, failed } in jobs {
                    // A job that panics must not take the queue (and every later call) with it, and whoever waits
                    // for it gets an answer.
                    let unwind = std::panic::AssertUnwindSafe;
                    if std::panic::catch_unwind(unwind(run)).is_err() {
                        let _ = std::panic::catch_unwind(unwind(failed));
                    }
                    done.fetch_sub(1, Ordering::SeqCst);
                }
            })
            .expect("the store's queue could not start");
        Fifo {
            sender: Mutex::new(sender),
            waiting,
        }
    }

    pub fn push(&self, job: Job) {
        self.waiting.fetch_add(1, Ordering::SeqCst);
        if lock(&self.sender).send(job).is_err() {
            self.waiting.fetch_sub(1, Ordering::SeqCst);
        }
    }

    /// Nothing is running or waiting (the Mac's quit question, mac.rs).
    #[cfg(any(target_os = "macos", test))]
    pub fn idle(&self) -> bool {
        self.waiting.load(Ordering::SeqCst) == 0
    }

    /// Waits until everything pushed so far has run (at most `limit`): true when it has.
    pub fn wait_idle(&self, limit: std::time::Duration) -> bool {
        let (done, finished) = std::sync::mpsc::channel();
        self.push(Job::task(move || {
            let _ = done.send(());
        }));
        finished.recv_timeout(limit).is_ok()
    }
}

/// Lists PDFs as recent files (which lets the window read them) and returns the ones that were accepted.
pub fn open_paths(state: &AppState, paths: &Value) -> Value {
    let mut opened: Vec<String> = Vec::new();
    let mut errors: Vec<String> = Vec::new();
    for source in paths.as_array().into_iter().flatten() {
        let accepted = match source.as_str().filter(|p| Path::new(p).is_absolute()) {
            Some(path) => state.store().remember(path),
            None => Err("That file could not be found.".into()),
        };
        match accepted {
            Ok(file) if !opened.contains(&file) => opened.push(file),
            Ok(_) => {}
            Err(e) => errors.push(e),
        }
    }
    json!({ "opened": opened, "errors": errors })
}

/// The calls that only need the store, as JSON (main.ts's handlers of the same names). None: not a store call.
pub fn store_call(state: &AppState, name: &str, args: &Value) -> Option<Result<Value, String>> {
    let done = |r: Result<(), String>| r.map(|()| Value::Null);
    Some(match name {
        "recent" => Ok(json!(state.store().recent())),
        "forget" => file_arg(args, 0).and_then(|f| done(state.store().forget(f))),
        "pin" => file_arg(args, 0).and_then(|f| done(state.store().pin(f))),
        "unpin" => file_arg(args, 0).and_then(|f| done(state.store().unpin(f))),
        "setPage" => {
            file_arg(args, 0).and_then(|f| done(state.store().set_page(f, arg(args, 1).as_u64().unwrap_or(0))))
        }
        "clearRecent" => done(state.store().clear_recent()),
        "recoveries" => Ok(json!(state.store().recoveries())),
        // This run's kept changes of the file are no longer needed. A record of an earlier run is never removed here.
        "dropRecovery" => {
            if let Some(file) = arg(args, 0).as_str() {
                let mut store = state.store();
                if store.knows(file) {
                    store.drop_recovery(file);
                }
            }
            Ok(Value::Null)
        }
        "discardRecovery" => {
            if let Some(id) = arg(args, 0).as_str() {
                state.store().discard_recovery(id);
            }
            Ok(Value::Null)
        }
        "removeSignature" => arg(args, 0)
            .as_str()
            .ok_or_else(|| "That signature does not exist.".to_string())
            .and_then(|id| done(state.store().remove_signature(id, InkKind::parse(arg(args, 1))))),
        "setNarrowSidebar" => {
            let narrow = arg(args, 0) == &Value::Bool(true);
            state.store().update(|s| s.narrow_sidebar = narrow).map(|s| json!(s))
        }
        "setAutoUpdate" => {
            let on = arg(args, 0) == &Value::Bool(true);
            state.store().update(|s| s.auto_update = on).map(|s| json!(s))
        }
        // Which of Split's part names are taken in the picked folder.
        "partsExisting" => (|| {
            let folder = state.picked_folder(arg(args, 0))?;
            let extension = extension_arg(arg(args, 2))?;
            let taken = state.store().existing(&folder, &strings(arg(args, 1)), extension)?;
            Ok(json!(taken))
        })(),
        _ => return None,
    })
}

pub fn set_document(state: &AppState, file: &Value, edited: &Value, marked: &Value) {
    let file = file.as_str().map(str::to_string);
    let document = OpenDocument {
        edited: file.is_some() && edited == &Value::Bool(true),
        redactions: if file.is_some() {
            marked.as_u64().and_then(|n| u32::try_from(n).ok()).unwrap_or(0)
        } else {
            0
        },
        file,
    };
    // The store's lock first, then the document's (the same order as `keep_recovery`).
    let mut store = state.store();
    store.set_current(document.file.as_deref());
    *lock(&state.document) = document;
}

/// A part's extension as the window sends it: "pdf" when it sends none.
fn extension_arg(value: &Value) -> Result<&str, String> {
    match value {
        Value::Null => Ok("pdf"),
        Value::String(ext) => Ok(ext),
        _ => Err("Files of that kind can’t be saved.".into()),
    }
}

/// Decodes a percent-encoded header value. Anything that is not valid UTF-8 (or not ASCII on the wire) is refused.
fn header_text(headers: &tauri::http::HeaderMap, name: &str) -> Option<String> {
    let raw = headers.get(name)?.to_str().ok()?;
    percent_decode_str(raw).decode_utf8().ok().map(|t| t.into_owned())
}

/// A save as the window sends it: the bytes as the raw body, the file (percent-encoded) and `replace` in headers.
#[derive(Debug, PartialEq, Eq)]
pub struct SaveRequest<'a> {
    pub path: PathBuf,
    pub replace: bool,
    pub bytes: &'a [u8],
}

/// A PDF is never empty: an empty or missing body is refused, never written over a file.
pub fn save_request<'a>(headers: &tauri::http::HeaderMap, body: &'a InvokeBody) -> Result<SaveRequest<'a>, String> {
    let bytes = match body {
        InvokeBody::Raw(bytes) if !bytes.is_empty() => bytes,
        _ => return Err("There is nothing to save.".into()),
    };
    let path = header_text(headers, "x-pdfoundry-path")
        .filter(|p| !p.is_empty())
        .ok_or("That file could not be found.")?;
    let replace = headers.get("x-pdfoundry-replace").is_some_and(|v| v == "1");
    Ok(SaveRequest {
        path: PathBuf::from(path),
        replace,
        bytes,
    })
}

/// The other calls that send bytes: the bytes as the raw body, everything else as percent-encoded JSON in the
/// `x-pdfoundry-args` header.
pub fn upload<'a>(headers: &tauri::http::HeaderMap, body: &'a InvokeBody) -> Result<(Value, &'a [u8]), String> {
    let InvokeBody::Raw(bytes) = body else {
        return Err("There is nothing to save.".into());
    };
    let args = header_text(headers, "x-pdfoundry-args")
        .and_then(|text| serde_json::from_str::<Value>(&text).ok())
        .filter(Value::is_object)
        .ok_or("That request could not be read.")?;
    Ok((args, bytes))
}

/// An answer that carries bytes, in one binary body: a 4-byte little-endian length, that many bytes of JSON
/// `{ value, sizes }`, then the byte fields one after another. In `value` each byte field is `{ "$bytes": index }`;
/// bridge.ts puts the bytes back in their place.
pub fn pack(value: Value, blobs: &[Vec<u8>]) -> Vec<u8> {
    let sizes: Vec<usize> = blobs.iter().map(Vec::len).collect();
    let header = json!({ "value": value, "sizes": sizes }).to_string();
    let mut out = Vec::with_capacity(4 + header.len() + sizes.iter().sum::<usize>());
    out.extend_from_slice(&(header.len() as u32).to_le_bytes());
    out.extend_from_slice(header.as_bytes());
    for blob in blobs {
        out.extend_from_slice(blob);
    }
    out
}

pub fn bytes_field(index: usize) -> Value {
    json!({ "$bytes": index })
}

/// Save As, once the user chose where (`target`; None: cancelled): writes the file and lists it as recent.
/// `keep`: files the new one must not replace (its sources, the document open in the reader).
pub fn finish_save_as(state: &AppState, target: Option<String>, bytes: &[u8], keep: &Value) -> Result<Value, String> {
    let Some(target) = target else {
        return Ok(Value::Null);
    };
    if bytes.is_empty() {
        return Err("There is nothing to save.".into());
    }
    Ok(json!(state.store().save_new(&target, bytes, &strings(keep))?))
}

/// Keeps the open document's unsaved bytes for a crash: only while the window reports that document as edited.
pub fn keep_recovery(state: &AppState, file: &Value, bytes: &[u8]) -> Result<Value, String> {
    let Some(file) = file.as_str() else {
        return Ok(Value::Null);
    };
    // The document is read under the store's lock, so a `setDocument` or a save cannot slip in between.
    let mut store = state.store();
    let document = lock(&state.document).clone();
    if bytes.is_empty() || !document.edited || document.file.as_deref() != Some(file) {
        return Ok(Value::Null);
    }
    store.write_recovery(file, bytes, true)?;
    Ok(Value::Null)
}

/// Split's parts as the window sends them: one body, the names and sizes in `parts`.
pub fn split_parts<'a>(parts: &Value, body: &'a [u8]) -> Result<Vec<Part<'a>>, String> {
    let nothing = || "There is nothing to save.".to_string();
    let list = parts.as_array().ok_or_else(nothing)?;
    let mut at = 0usize;
    let mut out = Vec::with_capacity(list.len());
    for part in list {
        let name = part.get("name").and_then(Value::as_str).ok_or_else(nothing)?;
        // A part is a whole PDF or picture: never empty.
        let size = part
            .get("size")
            .and_then(Value::as_u64)
            .filter(|n| *n > 0)
            .ok_or_else(nothing)? as usize;
        let end = at
            .checked_add(size)
            .filter(|end| *end <= body.len())
            .ok_or_else(nothing)?;
        out.push(Part {
            name: name.to_string(),
            bytes: &body[at..end],
        });
        at = end;
    }
    if at != body.len() {
        return Err(nothing());
    }
    Ok(out)
}

/// Writes Split's parts into the picked folder; `keepBoth` numbers names that are taken. The store itself refuses to
/// write over `keep` (the source), the open document and every recent file. The parts are not listed.
pub fn save_parts(state: &AppState, args: &Value, body: &[u8]) -> Result<Value, String> {
    let folder = state.picked_folder(&args["folder"])?;
    let parts = split_parts(&args["parts"], body)?;
    let extension = extension_arg(&args["extension"])?;
    let keep_both = args["keepBoth"] == Value::Bool(true);
    let written = state
        .store()
        .save_parts(&folder, &parts, keep_both, &strings(&args["keep"]), extension)?;
    Ok(json!(written))
}

/// Recover: the kept bytes and their file, which goes back on the recent list so it can be saved (the file itself is
/// not touched). `missing`: the file is gone, or no longer a PDF that can be read (a write that was cut short), so the
/// bytes can only be saved as a new file.
pub fn recover(state: &AppState, id: &str) -> Result<Vec<u8>, String> {
    let mut store = state.store();
    let (path, bytes) = store.take_recovery(id)?;
    let value = match store.remember(&path) {
        Ok(file) => json!({ "path": file, "bytes": bytes_field(0), "missing": false }),
        Err(_) => json!({ "path": path, "bytes": bytes_field(0), "missing": true }),
    };
    Ok(pack(value, &[bytes]))
}

/// Saved signatures or initials, newest first, as `[{ id, png }]`.
pub fn signatures(state: &AppState, kind: &Value) -> Result<Vec<u8>, String> {
    let found = state.store().list_signatures(InkKind::parse(kind))?;
    let value: Vec<Value> = found
        .iter()
        .enumerate()
        .map(|(i, s)| json!({ "id": s.id, "png": bytes_field(i) }))
        .collect();
    let blobs: Vec<Vec<u8>> = found.into_iter().map(|s| s.png).collect();
    Ok(pack(Value::Array(value), &blobs))
}

// These commands, and every `call` that touches the store, run on the store's queue (`queued`, `Fifo`): one at a
// time in the order the window sent them, off the main thread, so a large PDF never stalls the window.

/// Reads a file the window may read (thumbnails, merge), as raw bytes.
#[tauri::command]
pub fn read_bytes(state: State<'_, AppState>, path: String) -> Result<Response, String> {
    Ok(Response::new(state.store().read(&path)?))
}

/// Reads a file to edit it, keeping its baseline so a later Save can tell whether another app changed it.
#[tauri::command]
pub fn open_document(state: State<'_, AppState>, path: String) -> Result<Response, String> {
    Ok(Response::new(state.store().open(&path)?))
}

/// Saves over the open file unless it changed since it was read (then the answer says why).
#[tauri::command]
pub fn save_bytes(state: State<'_, AppState>, request: Request<'_>) -> Result<Value, String> {
    let save = save_request(request.headers(), request.body())?;
    let file = save.path.to_string_lossy();
    Ok(state.store().save(&file, save.bytes, save.replace)?.to_json())
}

/// Recovery: the open document's unsaved bytes, kept a couple of seconds after each edit so a crash loses nothing.
#[tauri::command]
pub fn write_recovery_bytes(state: State<'_, AppState>, request: Request<'_>) -> Result<Value, String> {
    let (args, bytes) = upload(request.headers(), request.body())?;
    keep_recovery(&state, &args["path"], bytes)
}

/// Saves a signature or initials (a PNG); answers its id.
#[tauri::command]
pub fn add_signature_bytes(state: State<'_, AppState>, request: Request<'_>) -> Result<Value, String> {
    let (args, png) = upload(request.headers(), request.body())?;
    Ok(json!(state
        .store()
        .add_signature(png, InkKind::parse(&args["kind"]))?))
}

/// Writes Split's parts (or Export as Images' pages) into the picked folder.
#[tauri::command]
pub fn save_parts_bytes(state: State<'_, AppState>, request: Request<'_>) -> Result<Value, String> {
    let (args, body) = upload(request.headers(), request.body())?;
    save_parts(&state, &args, body)
}

#[tauri::command]
pub fn recover_bytes(state: State<'_, AppState>, id: String) -> Result<Response, String> {
    Ok(Response::new(recover(&state, &id)?))
}

#[tauri::command]
pub fn signatures_bytes(state: State<'_, AppState>, kind: Option<String>) -> Result<Response, String> {
    let kind = kind.map(Value::String).unwrap_or(Value::Null);
    Ok(Response::new(signatures(&state, &kind)?))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tauri::http::{HeaderMap, HeaderValue};

    #[test]
    fn info_reports_version_and_platform() {
        let context = crate::context::<tauri::Wry>();
        let version = context.package_info().version.to_string();
        let info = app_info(&version, &Settings::default(), true, |_| None);
        assert_eq!(info["version"], env!("CARGO_PKG_VERSION"));
        assert_eq!(info["platform"], platform());
        assert!(["win32", "linux", "darwin"].contains(&platform()));
        assert_eq!(info["packaged"], !cfg!(debug_assertions));
        assert_eq!(info["update"], json!({ "state": "idle" }));
        assert_eq!(info["canUpdate"], false);
        assert_eq!(info["dark"], true);
        assert_eq!(
            info["settings"],
            json!({ "appearance": "system", "welcomed": false, "autoUpdate": true, "narrowSidebar": false })
        );
        assert_eq!(info["selfTest"], Value::Null);
        assert_eq!(info["shots"], Value::Null);
    }

    #[test]
    fn info_passes_the_self_test_switches_only_in_debug_builds() {
        let env = |key: &str| (key == "PDFOUNDRY_SELFTEST").then(|| "/tmp/result.json".to_string());
        let info = app_info("2.0.0", &Settings::default(), false, env);
        let expected = if cfg!(debug_assertions) {
            json!("/tmp/result.json")
        } else {
            Value::Null
        };
        assert_eq!(info["selfTest"], expected);
        assert_eq!(info["shots"], Value::Null);
    }

    #[test]
    fn a_document_opens_only_web_and_mail_addresses() {
        assert_eq!(
            document_link("https://example.com/a?b=c").unwrap(),
            "https://example.com/a?b=c"
        );
        assert_eq!(document_link("HTTP://example.com").unwrap(), "http://example.com/");
        assert_eq!(
            document_link("mailto:ada@example.com").unwrap(),
            "mailto:ada@example.com"
        );
        for bad in [
            "",
            "example.com",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "ftp://example.com/",
            "smb://host/share",
            "ms-settings:",
            "https://",
            "C:\\Windows\\notepad.exe",
        ] {
            assert!(document_link(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn links_are_the_electron_apps() {
        assert_eq!(
            link("website").as_deref(),
            Some("https://fahed-alhammadi.github.io/PDFoundry/")
        );
        assert_eq!(
            link("privacy").as_deref(),
            Some("https://fahed-alhammadi.github.io/PDFoundry/privacy.html")
        );
        assert_eq!(
            link("help").as_deref(),
            Some("https://github.com/Fahed-Alhammadi/PDFoundry#readme")
        );
        assert_eq!(
            link("feedback").as_deref(),
            Some("https://github.com/Fahed-Alhammadi/PDFoundry/issues")
        );
        assert_eq!(
            link("releases").as_deref(),
            Some("https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest")
        );
        assert_eq!(
            link("license").as_deref(),
            Some("https://github.com/Fahed-Alhammadi/PDFoundry/blob/main/LICENSE")
        );
        assert_eq!(
            link("source").as_deref(),
            Some("https://github.com/Fahed-Alhammadi/PDFoundry")
        );
        assert_eq!(link("https://example.com"), None);
    }

    #[test]
    fn appearance_is_one_of_three() {
        assert_eq!(Appearance::parse(&json!("dark")), Ok(Appearance::Dark));
        assert_eq!(Appearance::parse(&json!("system")).map(theme), Ok(None));
        assert_eq!(Appearance::parse(&json!("light")).map(theme), Ok(Some(Theme::Light)));
        assert_eq!(
            Appearance::parse(&json!("blue")),
            Err("Unknown appearance.".to_string())
        );
        assert_eq!(Appearance::parse(&Value::Null), Err("Unknown appearance.".to_string()));
    }

    #[test]
    fn save_reads_the_path_and_flag_from_headers_and_the_bytes_from_the_body() {
        let mut headers = HeaderMap::new();
        headers.insert(
            "x-pdfoundry-path",
            HeaderValue::from_static("C%3A%5CDocs%5CLease%20%C3%A9.pdf"),
        );
        headers.insert("x-pdfoundry-replace", HeaderValue::from_static("1"));
        let body = InvokeBody::Raw(vec![1, 2, 3]);
        let save = save_request(&headers, &body).unwrap();
        assert_eq!(
            save,
            SaveRequest {
                path: PathBuf::from("C:\\Docs\\Lease é.pdf"),
                replace: true,
                bytes: &[1, 2, 3]
            }
        );

        headers.insert("x-pdfoundry-replace", HeaderValue::from_static("0"));
        assert!(!save_request(&headers, &body).unwrap().replace);
        assert_eq!(
            save_request(&headers, &InvokeBody::Json(json!([1, 2, 3]))),
            Err("There is nothing to save.".to_string())
        );
        assert_eq!(
            save_request(&HeaderMap::new(), &body),
            Err("That file could not be found.".to_string())
        );
    }

    #[test]
    fn save_refuses_an_empty_body() {
        let mut headers = HeaderMap::new();
        headers.insert("x-pdfoundry-path", HeaderValue::from_static("%2Fa.pdf"));
        assert_eq!(
            save_request(&headers, &InvokeBody::Raw(Vec::new())),
            Err("There is nothing to save.".to_string())
        );
    }

    #[test]
    fn a_path_that_is_not_valid_utf8_is_refused_not_guessed() {
        let mut headers = HeaderMap::new();
        let body = InvokeBody::Raw(vec![1]);
        headers.insert("x-pdfoundry-path", HeaderValue::from_static("%2Fa%FF.pdf"));
        assert_eq!(
            save_request(&headers, &body),
            Err("That file could not be found.".to_string())
        );
        headers.insert(
            "x-pdfoundry-path",
            HeaderValue::from_bytes(b"/caf\xc3\xa9.pdf").unwrap(),
        );
        assert_eq!(
            save_request(&headers, &body),
            Err("That file could not be found.".to_string()),
            "a path not percent-encoded by the window"
        );
    }

    fn args_header(value: &Value) -> HeaderMap {
        let json = value.to_string();
        let encoded = percent_encoding::utf8_percent_encode(&json, percent_encoding::NON_ALPHANUMERIC);
        let mut headers = HeaderMap::new();
        headers.insert("x-pdfoundry-args", HeaderValue::from_str(&encoded.to_string()).unwrap());
        headers
    }

    #[test]
    fn uploads_carry_their_arguments_as_json_in_a_header() {
        let body = InvokeBody::Raw(vec![9, 8]);
        let (args, bytes) = upload(&args_header(&json!({ "path": "/Docs/é.pdf", "keep": ["/a"] })), &body).unwrap();
        assert_eq!(args, json!({ "path": "/Docs/é.pdf", "keep": ["/a"] }));
        assert_eq!(bytes, &[9, 8]);
        let unreadable = "That request could not be read.".to_string();
        assert_eq!(upload(&HeaderMap::new(), &body).map(|_| ()), Err(unreadable.clone()));
        let mut bad = HeaderMap::new();
        bad.insert("x-pdfoundry-args", HeaderValue::from_static("%7B%FF%7D"));
        assert_eq!(upload(&bad, &body).map(|_| ()), Err(unreadable.clone()));
        assert_eq!(upload(&args_header(&json!([1])), &body).map(|_| ()), Err(unreadable));
        assert_eq!(
            upload(&args_header(&json!({})), &InvokeBody::Json(json!([1]))).map(|_| ()),
            Err("There is nothing to save.".to_string())
        );
    }

    #[test]
    fn answers_with_bytes_are_packed_into_one_binary_body() {
        let packed = pack(
            json!({ "id": "a", "png": bytes_field(1), "x": [bytes_field(0)] }),
            &[vec![1, 2], vec![3]],
        );
        let length = u32::from_le_bytes(packed[..4].try_into().unwrap()) as usize;
        let header: Value = serde_json::from_slice(&packed[4..4 + length]).unwrap();
        assert_eq!(header["sizes"], json!([2, 1]));
        assert_eq!(header["value"]["png"], json!({ "$bytes": 1 }));
        assert_eq!(&packed[4 + length..], &[1, 2, 3]);
    }

    struct Fixture {
        _dir: tempfile::TempDir,
        desk: PathBuf,
        state: AppState,
    }

    fn fixture() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let desk = dir.path().join("Desk");
        std::fs::create_dir(&desk).unwrap();
        let store = Store::new(&dir.path().join("data")).unwrap();
        Fixture {
            desk,
            state: AppState::new(store),
            _dir: dir,
        }
    }

    impl Fixture {
        fn pdf(&self, name: &str) -> String {
            let path = self.desk.join(name);
            std::fs::write(&path, format!("%PDF-1.7\n{name}")).unwrap();
            path.to_string_lossy().into_owned()
        }
        fn call(&self, name: &str, args: Value) -> Result<Value, String> {
            store_call(&self.state, name, &args).expect("a store call")
        }
        /// Lists files as a dialog, a drop or "Open with" does (the window cannot).
        fn open(&self, files: Value) -> Value {
            open_paths(&self.state, &files)
        }
        fn set_document(&self, args: Value) {
            set_document(&self.state, &args[0], &args[1], &args[2]);
        }
    }

    #[test]
    fn open_paths_lists_pdfs_and_reports_what_it_refused() {
        let t = fixture();
        let a = t.pdf("A.pdf");
        let text = t.desk.join("notes.pdf");
        std::fs::write(&text, "plain").unwrap();
        let answer = t.open(json!([
            a,
            a,
            "relative.pdf",
            5,
            text.to_str(),
            t.desk.join("gone.pdf").to_str()
        ]));
        assert_eq!(answer["opened"], json!([a]));
        assert_eq!(
            answer["errors"],
            json!([
                "That file could not be found.",
                "That file could not be found.",
                "notes.pdf is not a PDF.",
                "gone.pdf could not be found."
            ])
        );
        let recent = t.call("recent", json!([])).unwrap();
        assert_eq!(recent[0]["name"], "A.pdf");
        assert_eq!(recent[0]["pin"], -1);
        t.call("pin", json!([a])).unwrap();
        assert_eq!(t.call("recent", json!([])).unwrap()[0]["pin"], 0);
        assert_eq!(recent[0]["page"], 0);
        t.call("setPage", json!([a, 7])).unwrap();
        assert_eq!(t.call("recent", json!([])).unwrap()[0]["page"], 7);
        t.call("forget", json!([a])).unwrap();
        assert_eq!(t.call("recent", json!([])).unwrap(), json!([]));
        assert_eq!(t.open(json!([])), json!({ "opened": [], "errors": [] }));
        assert!(store_call(&t.state, "info", &json!([])).is_none(), "not a store call");
    }

    #[test]
    fn the_window_cannot_list_a_file_by_naming_it() {
        let t = fixture();
        let a = t.pdf("A.pdf");
        for name in ["openPaths", "remember", "openDialog", "pickPdf", "pickFolder"] {
            assert!(store_call(&t.state, name, &json!([[a.clone()]])).is_none(), "{name}");
        }
        assert!(!t.state.store().knows(&a));
        assert!(t.state.store().read(&a).is_err(), "so it cannot read it either");
        // A dialog call is only ever answered with what the user picked.
        let headers = HeaderMap::new();
        let pick = |name: &str| InvokeBody::Json(json!({ "name": name, "args": [a] }));
        let documents = Path::new("/d");
        assert!(
            matches!(route("pick", &pick("openDialog"), &headers, || documents.to_path_buf()), Route::Ask(q) if q.call == "openDialog")
        );
        assert_eq!(
            route("pick", &pick("openPaths"), &headers, || documents.to_path_buf()),
            Route::Refuse("Not allowed.".into())
        );
        assert_eq!(
            route("pick", &InvokeBody::Raw(vec![1]), &headers, || documents.to_path_buf()),
            Route::Refuse("Not allowed.".into())
        );
    }

    #[test]
    fn settings_calls_are_kept_on_disk() {
        let t = fixture();
        assert_eq!(t.call("setAutoUpdate", json!([false])).unwrap()["autoUpdate"], false);
        assert_eq!(t.call("setAutoUpdate", json!(["yes"])).unwrap()["autoUpdate"], false);
        assert_eq!(t.call("setAutoUpdate", json!([true])).unwrap()["autoUpdate"], true);
        assert!(t.state.settings().auto_update);
        assert_eq!(
            t.call("setNarrowSidebar", json!([true])).unwrap()["narrowSidebar"],
            true
        );
        assert!(t.state.settings().narrow_sidebar);
        assert_eq!(
            t.call("setNarrowSidebar", json!(["yes"])).unwrap()["narrowSidebar"],
            false
        );
    }

    #[test]
    fn the_window_looks_into_and_writes_only_folders_the_user_picked() {
        let t = fixture();
        let folder = t.desk.to_string_lossy().into_owned();
        assert_eq!(
            t.call("partsExisting", json!([folder, ["A"]])),
            Err("Choose a folder first.".to_string())
        );
        let body = b"one";
        let args = json!({ "folder": folder, "parts": [{ "name": "A", "size": 3 }] });
        assert_eq!(
            save_parts(&t.state, &args, body),
            Err("Choose a folder first.".to_string())
        );
        assert!(!t.desk.join("A.pdf").exists());

        t.state.picked_folders.lock().unwrap().insert(resolve(&folder));
        assert_eq!(t.call("partsExisting", json!([folder, ["A"]])).unwrap(), json!([]));
        let written = save_parts(&t.state, &args, body).unwrap();
        assert_eq!(written, json!([t.desk.join("A.pdf").to_string_lossy()]));
        assert_eq!(
            t.call("partsExisting", json!([folder, ["A", "B"], "pdf"])).unwrap(),
            json!(["A"])
        );
        assert_eq!(
            t.call("partsExisting", json!([folder, ["A"], 7])),
            Err("Files of that kind can’t be saved.".to_string())
        );
    }

    #[test]
    fn parts_are_cut_from_one_body_by_their_sizes() {
        let parts = split_parts(&json!([{ "name": "a", "size": 2 }, { "name": "b", "size": 1 }]), b"xyz").unwrap();
        assert_eq!((parts[0].name.as_str(), parts[0].bytes), ("a", &b"xy"[..]));
        assert_eq!((parts[1].name.as_str(), parts[1].bytes), ("b", &b"z"[..]));
        let nothing = Err("There is nothing to save.".to_string());
        assert_eq!(
            split_parts(&json!([{ "name": "a", "size": 4 }]), b"xyz").map(|_| ()),
            nothing
        );
        assert_eq!(
            split_parts(&json!([{ "name": "a", "size": 2 }]), b"xyz").map(|_| ()),
            nothing
        );
        assert_eq!(split_parts(&json!([{ "size": 3 }]), b"xyz").map(|_| ()), nothing);
        assert_eq!(split_parts(&json!("a"), b"xyz").map(|_| ()), nothing);
        assert_eq!(
            split_parts(&json!([{ "name": "a", "size": 3 }, { "name": "b", "size": 0 }]), b"xyz").map(|_| ()),
            nothing,
            "a part is never empty"
        );
    }

    #[test]
    fn save_as_writes_where_the_user_chose_or_nothing_when_cancelled() {
        let t = fixture();
        let source = t.pdf("Source.pdf");
        assert_eq!(
            finish_save_as(&t.state, None, b"%PDF-1.7 x", &json!([])),
            Ok(Value::Null)
        );
        let target = t.desk.join("Copy").to_string_lossy().into_owned();
        let saved = finish_save_as(&t.state, Some(target.clone()), b"%PDF-1.7 x", &json!([source])).unwrap();
        assert_eq!(saved, json!(format!("{target}.pdf")));
        assert!(t.state.store().knows(&format!("{target}.pdf")));
        assert!(
            finish_save_as(&t.state, Some(source.clone()), b"%PDF-1.7 x", &json!([source]))
                .unwrap_err()
                .contains("Choose another name")
        );
        assert_eq!(
            finish_save_as(&t.state, Some(target), b"", &json!([])),
            Err("There is nothing to save.".to_string())
        );
    }

    #[test]
    fn recovery_is_kept_only_for_the_edited_document_the_window_reports() {
        let t = fixture();
        let a = t.pdf("A.pdf");
        t.open(json!([a]));
        t.set_document(json!([a, false]));
        keep_recovery(&t.state, &json!(a), b"%PDF-1.7 edits").unwrap();
        assert!(t.state.store().recoveries().is_empty(), "not reported as edited");
        t.set_document(json!([a, true, 2]));
        assert_eq!(
            *t.state.document.lock().unwrap(),
            OpenDocument {
                file: Some(a.clone()),
                edited: true,
                redactions: 2
            }
        );
        keep_recovery(&t.state, &json!(a), b"").unwrap();
        assert!(t.state.store().recoveries().is_empty(), "no bytes");
        keep_recovery(&t.state, &json!(a), b"%PDF-1.7 edits").unwrap();
        let records = t.call("recoveries", json!([])).unwrap();
        assert_eq!(records[0]["name"], "A.pdf");
        let id = records[0]["id"].as_str().unwrap().to_string();

        // Recover: the file goes back on the list; the bytes come packed.
        t.call("forget", json!([a])).unwrap();
        let packed = recover(&t.state, &id).unwrap();
        let length = u32::from_le_bytes(packed[..4].try_into().unwrap()) as usize;
        let header: Value = serde_json::from_slice(&packed[4..4 + length]).unwrap();
        assert_eq!(
            header["value"],
            json!({ "path": a, "bytes": { "$bytes": 0 }, "missing": false })
        );
        assert_eq!(&packed[4 + length..], b"%PDF-1.7 edits");
        assert!(t.state.store().knows(&a));

        t.call("dropRecovery", json!([a])).unwrap();
        assert_eq!(t.call("recoveries", json!([])).unwrap(), json!([]));
        t.set_document(json!([null, true, 3]));
        assert_eq!(*t.state.document.lock().unwrap(), OpenDocument::default());
        assert_eq!(
            recover(&t.state, &id),
            Err("Those changes could not be found.".to_string())
        );
    }

    #[test]
    fn a_recovered_file_that_is_gone_can_only_be_saved_as_a_new_file() {
        let t = fixture();
        let a = t.pdf("A.pdf");
        t.open(json!([a]));
        t.state.store().set_current(Some(&a));
        t.state.store().write_recovery(&a, b"%PDF-1.7 edits", false).unwrap();
        std::fs::remove_file(&a).unwrap();
        let id = t.call("recoveries", json!([])).unwrap()[0]["id"]
            .as_str()
            .unwrap()
            .to_string();
        let packed = recover(&t.state, &id).unwrap();
        let length = u32::from_le_bytes(packed[..4].try_into().unwrap()) as usize;
        let header: Value = serde_json::from_slice(&packed[4..4 + length]).unwrap();
        assert_eq!(header["value"]["missing"], true);
        t.call("discardRecovery", json!([id])).unwrap();
        assert_eq!(t.call("recoveries", json!([])).unwrap(), json!([]));
    }

    #[test]
    fn a_recovered_file_that_is_damaged_can_be_saved_as_a_new_file() {
        let t = fixture();
        let a = t.pdf("A.pdf");
        t.open(json!([a]));
        t.state.store().set_current(Some(&a));
        t.state.store().write_recovery(&a, b"%PDF-1.7 edits", false).unwrap();
        std::fs::write(&a, b"").unwrap(); // cut short by the crash
        let id = t.call("recoveries", json!([])).unwrap()[0]["id"]
            .as_str()
            .unwrap()
            .to_string();
        let packed = recover(&t.state, &id).unwrap();
        let length = u32::from_le_bytes(packed[..4].try_into().unwrap()) as usize;
        let header: Value = serde_json::from_slice(&packed[4..4 + length]).unwrap();
        assert_eq!(header["value"]["missing"], true);
        assert_eq!(&packed[4 + length..], b"%PDF-1.7 edits");
        assert_eq!(std::fs::read(&a).unwrap(), b"", "the damaged file is not touched");
    }

    #[test]
    fn signatures_come_packed_and_kinds_stay_apart() {
        let t = fixture();
        let png = [0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a, 7];
        let id = t.state.store().add_signature(&png, InkKind::Initials).unwrap();
        let packed = signatures(&t.state, &json!("initials")).unwrap();
        let length = u32::from_le_bytes(packed[..4].try_into().unwrap()) as usize;
        let header: Value = serde_json::from_slice(&packed[4..4 + length]).unwrap();
        assert_eq!(header["value"], json!([{ "id": id, "png": { "$bytes": 0 } }]));
        assert_eq!(&packed[4 + length..], &png);
        let none = signatures(&t.state, &Value::Null).unwrap();
        assert_eq!(&none[4..], br#"{"sizes":[],"value":[]}"#);
        t.call("removeSignature", json!([id, "initials"])).unwrap();
        assert_eq!(
            t.call("removeSignature", json!([5])),
            Err("That signature does not exist.".to_string())
        );
    }

    #[test]
    fn calls_that_touch_files_or_the_store_go_through_the_queue_quick_ones_do_not() {
        let call = |name: &str| InvokeBody::Json(json!({ "name": name, "args": [] }));
        let names = [
            "recent",
            "setDocument",
            "info",
            "setAppearance",
            "pin",
            "ready",
            "closeNow",
            "closeWindow",
            "reveal",
            // After a setDocument still waiting, so the close it starts asks about unsaved changes.
            "installUpdate",
            "anythingElse",
        ];
        for name in names {
            assert!(queued("call", &call(name)), "{name}");
        }
        for name in ["open", "openLink", "copyText", "checkForUpdates", "setMenu"] {
            assert!(!queued("call", &call(name)), "{name}");
        }
        // Release builds have no devAnswer: it goes the normal way and answers "Not available yet".
        assert_eq!(!queued("call", &call("devAnswer")), cfg!(debug_assertions));
        for command in [
            "read_bytes",
            "open_document",
            "save_bytes",
            "write_recovery_bytes",
            "add_signature_bytes",
            "save_parts_bytes",
            "recover_bytes",
            "signatures_bytes",
        ] {
            assert!(queued(command, &InvokeBody::Raw(vec![1])), "{command}");
        }
        // The self-test's own file commands and calls (dev.rs) exist only in development builds, in order like the rest.
        for command in ["dev_bytes", "dev_read"] {
            assert_eq!(
                queued(command, &InvokeBody::Raw(vec![1])),
                cfg!(debug_assertions),
                "{command}"
            );
        }
        assert!(queued("call", &call("devCapture")));
        assert!(queued("call", &call("devDone")));
        assert!(!queued("plugin:event|listen", &InvokeBody::Json(json!({}))));
    }

    #[test]
    fn the_documents_folder_is_looked_up_only_for_save_as() {
        let headers = HeaderMap::new();
        let never = || -> PathBuf { panic!("looked up the Documents folder for a request that does not need it") };
        let call = |name: &str| InvokeBody::Json(json!({ "name": name, "args": [] }));
        assert_eq!(route("call", &call("recent"), &headers, never), Route::Queue);
        assert_eq!(route("call", &call("open"), &headers, never), Route::Direct);
        assert_eq!(
            route("save_bytes", &InvokeBody::Raw(vec![1]), &headers, never),
            Route::Queue
        );
        assert!(matches!(
            route("pick", &call("openDialog"), &headers, never),
            Route::Ask(_)
        ));
    }

    #[test]
    fn dialogs_are_shown_before_the_queue_and_only_their_answer_is_queued() {
        let documents = Path::new("/home/me/Documents");
        let headers = HeaderMap::new();
        let call = |name: &str| InvokeBody::Json(json!({ "name": name, "args": [] }));
        for name in [
            "openDialog",
            "pickPdf",
            "pickFolder",
            "pickImages",
            "pickSignatureImage",
        ] {
            assert!(
                matches!(route("pick", &call(name), &headers, || documents.to_path_buf()), Route::Ask(q) if q.call == name),
                "{name}"
            );
        }
        let mut save = HeaderMap::new();
        let args = r#"{"suggested":"Merged document","beside":null,"keep":[]}"#;
        save.insert(
            "x-pdfoundry-args",
            HeaderValue::from_str(
                &percent_encoding::utf8_percent_encode(args, percent_encoding::NON_ALPHANUMERIC).to_string(),
            )
            .unwrap(),
        );
        let Route::Ask(question) = route("save_as_bytes", &InvokeBody::Raw(b"%PDF".to_vec()), &save, || {
            documents.to_path_buf()
        }) else {
            panic!("Save As asks where first");
        };
        assert_eq!(
            question.kind,
            dialogs::Kind::Save {
                directory: documents.to_path_buf(),
                file_name: "Merged document.pdf".into()
            }
        );
        assert_eq!(
            route("save_as_bytes", &InvokeBody::Raw(vec![]), &save, || documents
                .to_path_buf()),
            Route::Refuse("There is nothing to save.".into()),
            "no dialog for nothing"
        );
        assert!(matches!(
            route("save_as_bytes", &InvokeBody::Raw(b"%PDF".to_vec()), &headers, || {
                documents.to_path_buf()
            }),
            Route::Refuse(_)
        ));
        assert_eq!(
            route("call", &call("recent"), &headers, || documents.to_path_buf()),
            Route::Queue
        );
        assert_eq!(
            route("call", &call("copyText"), &headers, || documents.to_path_buf()),
            Route::Direct
        );
        assert_eq!(
            route("save_bytes", &InvokeBody::Raw(vec![1]), &headers, || documents
                .to_path_buf()),
            Route::Queue
        );
        assert_eq!(
            route("plugin:event|listen", &call("x"), &headers, || documents.to_path_buf()),
            Route::Direct
        );
    }

    #[test]
    fn the_queue_runs_jobs_one_at_a_time_in_arrival_order_off_the_callers_thread() {
        let (done, results) = std::sync::mpsc::channel();
        let caller = std::thread::current().id();
        let queue = Fifo::start("test-queue");
        for (n, slow) in [(1, true), (2, false), (3, false)] {
            let done = done.clone();
            queue.push(Job::task(move || {
                if slow {
                    std::thread::sleep(std::time::Duration::from_millis(50));
                }
                done.send((n, std::thread::current().id())).unwrap();
            }));
        }
        let seen: Vec<(u32, std::thread::ThreadId)> = results.iter().take(3).collect();
        assert_eq!(
            seen.iter().map(|s| s.0).collect::<Vec<_>>(),
            vec![1, 2, 3],
            "a slow job is never overtaken"
        );
        assert!(seen.iter().all(|s| s.1 != caller));
    }

    #[test]
    fn a_job_that_panics_is_answered_and_the_queue_goes_on() {
        let (done, results) = std::sync::mpsc::channel();
        let queue = Fifo::start("test-panic");
        let failed = done.clone();
        queue.push(Job::new(
            || panic!("a bug in a handler"),
            move || failed.send("rejected").unwrap(),
        ));
        let next = done.clone();
        queue.push(Job::new(move || next.send("next ran").unwrap(), || {}));
        let wait = || results.recv_timeout(std::time::Duration::from_secs(10)).ok();
        assert_eq!(wait(), Some("rejected"), "whoever waits gets an answer");
        assert_eq!(wait(), Some("next ran"));
    }

    #[test]
    fn a_request_whose_handler_panics_is_rejected_so_the_windows_promise_settles() {
        use tauri::test::{get_ipc_response, mock_builder, mock_context, noop_assets, INVOKE_KEY};
        let queue = std::sync::Arc::new(Fifo::start("test-ipc"));
        let app = mock_builder()
            .invoke_handler(move |invoke| {
                queue.push(Job::invoke(invoke, |_| panic!("a bug in a handler")));
                true
            })
            .build(mock_context(noop_assets()))
            .unwrap();
        let webview = tauri::WebviewWindowBuilder::new(&app, "main", Default::default())
            .build()
            .unwrap();
        let url = if cfg!(windows) {
            "http://tauri.localhost"
        } else {
            "tauri://localhost"
        };
        let request = tauri::webview::InvokeRequest {
            cmd: "read_bytes".into(),
            callback: tauri::ipc::CallbackFn(0),
            error: tauri::ipc::CallbackFn(1),
            url: url.parse().unwrap(),
            body: InvokeBody::Json(json!({ "path": "/x.pdf" })),
            headers: Default::default(),
            invoke_key: INVOKE_KEY.to_string(),
        };
        assert_eq!(get_ipc_response(&webview, request).err(), Some(json!(FAILED)));
    }

    #[test]
    fn waiting_for_the_queue_waits_for_everything_pushed_before() {
        let queue = Fifo::start("test-idle");
        let done = std::sync::Arc::new(AtomicBool::new(false));
        let flag = done.clone();
        queue.push(Job::task(move || {
            std::thread::sleep(std::time::Duration::from_millis(200));
            flag.store(true, Ordering::SeqCst);
        }));
        assert!(queue.wait_idle(std::time::Duration::from_secs(10)));
        assert!(done.load(Ordering::SeqCst));
        queue.push(Job::task(|| std::thread::sleep(std::time::Duration::from_millis(500))));
        assert!(
            !queue.wait_idle(std::time::Duration::from_millis(50)),
            "gives up after the limit"
        );
    }

    #[test]
    fn two_queued_saves_of_the_same_file_land_in_order() {
        let t = std::sync::Arc::new(fixture());
        let a = t.pdf("A.pdf");
        t.open(json!([a]));
        let (done, finished) = std::sync::mpsc::channel();
        let queue = Fifo::start("test-saves");
        let older = format!("%PDF-1.7 older {}", "x".repeat(4_000_000)).into_bytes();
        for body in [older, b"%PDF-1.7 newer".to_vec()] {
            let (state, file, done) = (t.clone(), a.clone(), done.clone());
            queue.push(Job::task(move || {
                let saved = state.state.store().save(&file, &body, false).unwrap();
                done.send(saved).unwrap();
            }));
        }
        assert_eq!(finished.iter().take(2).count(), 2);
        assert_eq!(std::fs::read(&a).unwrap(), b"%PDF-1.7 newer");
    }

    #[test]
    fn the_self_tests_dialog_answers_are_used_once_and_only_in_debug_builds() {
        let t = fixture();
        #[cfg(debug_assertions)]
        t.state
            .set_dev_answers(&json!({ "save": "/tmp/out.pdf", "folder": "/tmp/parts", "other": "x" }));
        let expected = |v: &str| cfg!(debug_assertions).then(|| v.to_string());
        assert_eq!(t.state.take_dev_answer("save"), expected("/tmp/out.pdf"));
        assert_eq!(t.state.take_dev_answer("save"), None, "used once");
        assert_eq!(t.state.take_dev_answer("folder"), expected("/tmp/parts"));
        assert_eq!(t.state.take_dev_answer("other"), None);
    }

    #[test]
    fn unknown_calls_say_they_are_not_available_yet() {
        assert_eq!(not_yet("pickPdf"), "Not available yet: pickPdf");
    }
}
