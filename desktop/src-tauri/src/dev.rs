// Development builds only (lib.rs compiles this module with debug_assertions): what the self-test and the screenshots
// (src/ui/demo.ts, driven by scripts/selftest.mjs) need from the app side. A release build has none of it: no
// commands, no capability, no switches.
//
//   PDFOUNDRY_DATA=<folder>      the app's data, and the web view's own data, go into this folder (store.rs).
//   PDFOUNDRY_SELFTEST=<file>    the window runs the self-test and the result is written to this JSON file.
//   PDFOUNDRY_SHOTS=<folder>     the window fills a throwaway library and saves a PNG of each screen into the folder.
//   PDFOUNDRY_REOPEN=<file>      the window is closed and opened again, twice; the result goes to this JSON file.
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Sender};
use std::time::Duration;

use serde_json::{json, Value};
use tauri::ipc::{CapabilityBuilder, Request, Response};
use tauri::webview::PlatformWebview;
use tauri::{AppHandle, Manager, Runtime, WebviewWindow, WebviewWindowBuilder};

use crate::commands::{upload, AppState, MAIN_WINDOW};
use crate::store::{clean_name, resolve};
use crate::window;

/// The size of the window in test runs, so checks and screenshots come out the same on every computer
/// (the size the Electron app's screenshots had).
pub const TEST_WINDOW: (f64, f64) = (1180.0, 800.0);

const REOPEN_ROUNDS: usize = 3;
const REOPEN_CHECK: &str = "the window can be closed and opened again";

pub struct Dev {
    /// The data folder: test files are written into its "Test files" folder.
    folder: PathBuf,
    reopen: Option<Reopen>,
}

struct Reopen {
    result: PathBuf,
    /// Windows that have started (called `ready`) so far.
    rounds: AtomicUsize,
    finished: AtomicBool,
}

fn env_path(name: &str) -> Option<PathBuf> {
    std::env::var_os(name).filter(|v| !v.is_empty()).map(resolve)
}

pub fn test_run() -> bool {
    let tests = ["PDFOUNDRY_SELFTEST", "PDFOUNDRY_SHOTS", "PDFOUNDRY_REOPEN"];
    tests.iter().any(|name| env_path(name).is_some())
}

/// Registers the development commands for the window and remembers the data folder.
pub fn setup<R: Runtime>(app: &tauri::App<R>, folder: PathBuf) -> tauri::Result<()> {
    app.add_capability(
        CapabilityBuilder::new("development")
            .window(MAIN_WINDOW)
            .permission("allow-dev-bytes")
            .permission("allow-dev-read"),
    )?;
    let reopen = env_path("PDFOUNDRY_REOPEN").map(|result| Reopen {
        result,
        rounds: AtomicUsize::new(0),
        finished: AtomicBool::new(false),
    });
    app.manage(Dev { folder, reopen });
    Ok(())
}

/// The window in a test run: a fixed size, and the web view keeps its data (caches, storage) in the run's data folder
/// instead of the user's. On macOS WebKit has no such folder (it always uses ~/Library/WebKit/<app> and
/// ~/Library/Caches/<app>), so there the web view keeps nothing on disk at all.
pub fn window<'a, R: Runtime, M: Manager<R>>(
    builder: WebviewWindowBuilder<'a, R, M>,
) -> WebviewWindowBuilder<'a, R, M> {
    let Some(data) = env_path("PDFOUNDRY_DATA") else {
        return builder;
    };
    let builder = builder
        .data_directory(data.join("WebView"))
        .incognito(cfg!(target_os = "macos"));
    if test_run() {
        builder.inner_size(TEST_WINDOW.0, TEST_WINDOW.1).resizable(false)
    } else {
        builder
    }
}

/// macOS: WebKit slows a web view down to almost nothing (timers wait seconds) while other windows cover its window, and
/// a test window opens behind the windows the developer is working in, so the run would stall. Test runs keep it
/// running at full speed. A private WebKit switch, so debug builds only (this module) and only when it is there.
pub fn keep_awake<R: Runtime>(window: &WebviewWindow<R>) {
    if !test_run() {
        return;
    }
    #[cfg(target_os = "macos")]
    let _ = window.with_webview(|webview| {
        use objc2::runtime::AnyObject;
        use objc2::{msg_send, sel};
        // SAFETY: Tauri hands over its live WKWebView on the main thread; the selector is checked before it is sent.
        unsafe {
            let view = &*webview.inner().cast::<AnyObject>();
            let known: bool = msg_send![view, respondsToSelector: sel!(_setWindowOcclusionDetectionEnabled:)];
            if known {
                let _: () = msg_send![view, _setWindowOcclusionDetectionEnabled: false];
            }
        }
    });
    #[cfg(not(target_os = "macos"))]
    let _ = window;
}

/// A file in the data folder's "Test files" folder.
fn test_file(folder: &Path, name: &str, extension: &str) -> Result<PathBuf, String> {
    let folder = folder.join("Test files");
    fs::create_dir_all(&folder).map_err(|e| e.to_string())?;
    Ok(folder.join(format!("{}.{extension}", clean_name(name))))
}

fn text(args: &Value, key: &str) -> Result<String, String> {
    args[key]
        .as_str()
        .map(str::to_string)
        .ok_or_else(|| format!("{key} is missing"))
}

/// The self-test's file calls that carry bytes (raw body, arguments in the header, as the app's own uploads):
/// - `create` name: writes a PDF into the test folder and lists it, as if the user had picked it; answers its path.
/// - `write` name, extension (pdf or png): writes a file into the test folder without listing it; answers its path.
/// - `writeOver` path: changes a file as another app would.
/// - `recovery` path: leaves a recovery record for a listed file, as a run that crashed would.
#[tauri::command]
pub fn dev_bytes<R: Runtime>(app: AppHandle<R>, request: Request<'_>) -> Result<Value, String> {
    let (args, bytes) = upload(request.headers(), request.body())?;
    let dev = app.state::<Dev>();
    let state = app.state::<AppState>();
    match args["op"].as_str() {
        Some("create") => {
            let file = test_file(&dev.folder, &text(&args, "name")?, "pdf")?;
            fs::write(&file, bytes).map_err(|e| e.to_string())?;
            Ok(json!(state.store().remember(&file.to_string_lossy())?))
        }
        Some("write") => {
            let extension = if args["extension"] == "png" { "png" } else { "pdf" };
            let file = test_file(&dev.folder, &text(&args, "name")?, extension)?;
            fs::write(&file, bytes).map_err(|e| e.to_string())?;
            Ok(json!(file.to_string_lossy()))
        }
        Some("writeOver") => {
            fs::write(text(&args, "path")?, bytes).map_err(|e| e.to_string())?;
            Ok(Value::Null)
        }
        Some("recovery") => {
            let file = text(&args, "path")?;
            // The store first, then the document (the order used everywhere).
            let mut store = state.store();
            let open = state.document().file.clone();
            store.set_current(Some(&file));
            let written = store.write_recovery(&file, bytes, false);
            store.set_current(open.as_deref());
            written.map(|_| Value::Null)
        }
        _ => Err("Not allowed.".into()),
    }
}

/// Reads any file, as raw bytes (the self-test checks what was written to disk).
#[tauri::command]
pub fn dev_read(path: String) -> Result<Response, String> {
    fs::read(path).map(Response::new).map_err(|e| e.to_string())
}

/// The `call` names of this module: `devCapture` name, `devMenu` (what the menu bar shows), `devStay` (the window is let
/// go without saving and then stays, as when an update can't be installed), `devEdited` (does the app side know of
/// unsaved changes), `devStep` name (how far the self-test is, beside its result), `devDone` result.
pub fn call<R: Runtime>(app: &AppHandle<R>, name: &str, args: &Value) -> Option<Result<Value, String>> {
    let arg = |i: usize| args.get(i).unwrap_or(&Value::Null);
    match name {
        "devCapture" => Some(capture_to_file(app, arg(0).as_str().unwrap_or("")).map(|_| Value::Null)),
        "devMenu" => Some(Ok(crate::menu::describe(app))),
        "devStay" => {
            window::close_now(&app.state::<AppState>());
            window::stay(app);
            Some(Ok(Value::Null))
        }
        "devEdited" => Some(Ok(json!(app.state::<AppState>().document().edited))),
        "devStep" => {
            if let Some(result) = env_path("PDFOUNDRY_SELFTEST") {
                let _ = fs::write(result.with_extension("step"), arg(0).as_str().unwrap_or(""));
            }
            Some(Ok(Value::Null))
        }
        "devDone" => {
            done(app, arg(0));
            Some(Ok(Value::Null))
        }
        _ => None,
    }
}

/// Saves a PNG of the window's page as `<PDFOUNDRY_SHOTS>/<name>.png`.
fn capture_to_file<R: Runtime>(app: &AppHandle<R>, name: &str) -> Result<(), String> {
    let Some(folder) = env_path("PDFOUNDRY_SHOTS") else {
        return Ok(());
    };
    if name.is_empty()
        || !name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    {
        return Err("A screenshot needs a plain name.".into());
    }
    let window = app.get_webview_window(MAIN_WINDOW).ok_or("There is no window.")?;
    let png = capture(&window)?;
    fs::create_dir_all(&folder).map_err(|e| e.to_string())?;
    fs::write(folder.join(format!("{name}.png")), png).map_err(|e| e.to_string())
}

/// A PNG of what the web view shows, taken by the web view itself (WKWebView, WebView2, WebKitGTK). Waits for it, so
/// it must not be called on the main thread (the picture is taken there).
pub fn capture<R: Runtime>(window: &WebviewWindow<R>) -> Result<Vec<u8>, String> {
    let (done, picture) = mpsc::channel();
    // If the web view never runs this, `done` is dropped with it and the wait below ends at once.
    window
        .with_webview(move |webview| snapshot(webview, done))
        .map_err(|e| e.to_string())?;
    picture
        .recv_timeout(Duration::from_secs(30))
        .map_err(|_| "The window could not be captured.".to_string())?
}

#[cfg(target_os = "macos")]
fn snapshot(webview: PlatformWebview, done: Sender<Result<Vec<u8>, String>>) {
    use block2::RcBlock;
    use objc2::MainThreadMarker;
    use objc2_app_kit::{NSBitmapImageFileType, NSBitmapImageRep, NSImage};
    use objc2_foundation::{NSDictionary, NSError};
    use objc2_web_kit::{WKSnapshotConfiguration, WKWebView};

    let Some(mtm) = MainThreadMarker::new() else {
        let _ = done.send(Err("The window could not be captured.".into()));
        return;
    };
    fn png(image: &NSImage) -> Option<Vec<u8>> {
        let tiff = image.TIFFRepresentation()?;
        let rep = NSBitmapImageRep::imageRepWithData(&tiff)?;
        // SAFETY: an empty dictionary is a valid properties dictionary.
        let data = unsafe { rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &NSDictionary::new()) };
        Some(data?.to_vec())
    }
    // SAFETY: Tauri hands over its live WKWebView, on the main thread (with_webview).
    let view = unsafe { &*webview.inner().cast::<WKWebView>() };
    let handler = RcBlock::new(move |image: *mut NSImage, error: *mut NSError| {
        // SAFETY: WebKit passes either an image or an error, valid for the call.
        let result = match unsafe { image.as_ref() } {
            Some(image) => png(image).ok_or_else(|| "The picture could not be made into a PNG.".to_string()),
            None => Err(unsafe { error.as_ref() }
                .map(|e| e.localizedDescription().to_string())
                .unwrap_or_else(|| "The window could not be captured.".into())),
        };
        let _ = done.send(result);
    });
    // SAFETY: called on the main thread with a configuration WebKit made; the block lives as long as WebKit keeps it.
    unsafe {
        let configuration = WKSnapshotConfiguration::new(mtm);
        // The web view reaches under the window's title bar, but the page is laid out below the top safe-area inset:
        // capture the page's own height, or the picture ends in an empty strip.
        let bounds = view.bounds();
        let inset = view.safeAreaInsets().top;
        configuration.setRect(objc2_foundation::NSRect::new(
            objc2_foundation::NSPoint::new(0.0, 0.0),
            objc2_foundation::NSSize::new(bounds.size.width, bounds.size.height - inset),
        ));
        view.takeSnapshotWithConfiguration_completionHandler(Some(&configuration), &handler);
    }
}

#[cfg(windows)]
fn snapshot(webview: PlatformWebview, done: Sender<Result<Vec<u8>, String>>) {
    use webview2_com::CapturePreviewCompletedHandler;
    use webview2_com::Microsoft::Web::WebView2::Win32::COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG;
    use windows::Win32::System::Com::{IStream, STATFLAG_NONAME, STATSTG, STREAM_SEEK_SET};
    use windows::Win32::UI::Shell::SHCreateMemStream;

    fn read_all(stream: &IStream) -> windows::core::Result<Vec<u8>> {
        // SAFETY: plain calls on a memory stream this function's caller made.
        unsafe {
            let mut stat = STATSTG::default();
            stream.Stat(&mut stat, STATFLAG_NONAME)?;
            stream.Seek(0, STREAM_SEEK_SET, None)?;
            let mut bytes = vec![0u8; stat.cbSize as usize];
            let mut read = 0u32;
            stream
                .Read(bytes.as_mut_ptr().cast(), bytes.len() as u32, Some(&mut read))
                .ok()?;
            bytes.truncate(read as usize);
            Ok(bytes)
        }
    }
    let answer = done.clone();
    let start = move || -> windows::core::Result<()> {
        // SAFETY: WebView2 calls on its own thread (with_webview runs this on the main thread).
        unsafe {
            let core = webview.controller().CoreWebView2()?;
            let stream = SHCreateMemStream(None).ok_or_else(windows::core::Error::from_thread)?;
            let written = stream.clone();
            let handler = CapturePreviewCompletedHandler::create(Box::new(move |result| {
                let png = result.and_then(|_| read_all(&written));
                let _ = answer.send(png.map_err(|e| e.message().to_string()));
                Ok(())
            }));
            core.CapturePreview(COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG, &stream, &handler)
        }
    };
    if let Err(e) = start() {
        let _ = done.send(Err(e.message().to_string()));
    }
}

#[cfg(target_os = "linux")]
fn snapshot(webview: PlatformWebview, done: Sender<Result<Vec<u8>, String>>) {
    use webkit2gtk::{SnapshotOptions, SnapshotRegion, WebViewExt};

    webview.inner().snapshot(
        SnapshotRegion::Visible,
        SnapshotOptions::NONE,
        None::<&webkit2gtk::gio::Cancellable>,
        move |result| {
            let png = result.map_err(|e| e.to_string()).and_then(|surface| {
                let image =
                    cairo::ImageSurface::try_from(surface).map_err(|_| "The picture is not an image.".to_string())?;
                let mut out = Vec::new();
                image.write_to_png(&mut out).map_err(|e| e.to_string())?;
                Ok(out)
            });
            let _ = done.send(png);
        },
    );
}

/// The self-test is over: its result is written for scripts/selftest.mjs and the app quits (nothing asked).
fn done<R: Runtime>(app: &AppHandle<R>, result: &Value) {
    if let Some(file) = env_path("PDFOUNDRY_SELFTEST") {
        let text = serde_json::to_string_pretty(result).unwrap_or_default();
        if let Err(e) = fs::write(&file, text) {
            eprintln!(
                "pdfoundry: the self-test result could not be written to {}: {e}",
                file.display()
            );
        }
    }
    quit(app);
}

fn quit<R: Runtime>(app: &AppHandle<R>) {
    window::close_now(&app.state::<AppState>());
    let app = app.clone();
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(100));
        app.exit(0);
    });
}

fn write_reopen(reopen: &Reopen, detail: Option<String>) {
    let check = match detail {
        None => json!({ "name": REOPEN_CHECK, "pass": true }),
        Some(detail) => json!({ "name": REOPEN_CHECK, "pass": false, "detail": detail }),
    };
    if let Err(e) = fs::write(&reopen.result, json!({ "checks": [check] }).to_string()) {
        eprintln!(
            "pdfoundry: the result could not be written to {}: {e}",
            reopen.result.display()
        );
    }
}

/// The window started (its `ready` call). In a PDFOUNDRY_REOPEN run it is closed (the app keeps running, as when the
/// last window of a document app is closed) and `window_destroyed` opens a new one; the third window that starts
/// passes the check.
pub fn window_ready<R: Runtime>(app: &AppHandle<R>) {
    let Some(dev) = app.try_state::<Dev>() else {
        return;
    };
    let Some(reopen) = dev.reopen.as_ref() else {
        return;
    };
    if reopen.finished.load(Ordering::SeqCst) {
        return;
    }
    if reopen.rounds.fetch_add(1, Ordering::SeqCst) + 1 >= REOPEN_ROUNDS {
        reopen.finished.store(true, Ordering::SeqCst);
        write_reopen(reopen, None);
        quit(app);
        return;
    }
    window::close_now(&app.state::<AppState>());
    if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
        let _ = window.close();
    }
}

/// The window is gone: in a PDFOUNDRY_REOPEN run that has not finished, a new one is opened.
pub fn window_destroyed<R: Runtime>(app: &AppHandle<R>, open: fn(&AppHandle<R>) -> tauri::Result<WebviewWindow<R>>) {
    if !keep_running(app) {
        return;
    }
    let app = app.clone();
    // Not from inside the window event (the new window is built through the event loop that is sending it).
    std::thread::spawn(move || {
        app.state::<AppState>().clear_closing();
        if let Err(e) = open(&app) {
            if let Some(reopen) = app.state::<Dev>().reopen.as_ref() {
                reopen.finished.store(true, Ordering::SeqCst);
                write_reopen(reopen, Some(e.to_string()));
            }
            app.exit(1);
        }
    });
}

/// The last window closed: the app stays only during a PDFOUNDRY_REOPEN run that has not finished.
pub fn keep_running<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.try_state::<Dev>()
        .and_then(|dev| dev.reopen.as_ref().map(|r| !r.finished.load(Ordering::SeqCst)))
        .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_files_are_named_like_the_apps_own_files_and_kept_in_the_test_folder() {
        let dir = tempfile::tempdir().unwrap();
        let file = test_file(dir.path(), "Interface test", "pdf").unwrap();
        assert_eq!(file, dir.path().join("Test files").join("Interface test.pdf"));
        assert!(dir.path().join("Test files").is_dir());
        let png = test_file(dir.path(), "a/b:c", "png").unwrap();
        assert_eq!(png.parent(), Some(dir.path().join("Test files").as_path()));
        assert_eq!(png.extension().and_then(|e| e.to_str()), Some("png"));
    }

    #[test]
    fn a_failed_reopen_says_why() {
        let dir = tempfile::tempdir().unwrap();
        let reopen = Reopen {
            result: dir.path().join("result.json"),
            rounds: AtomicUsize::new(0),
            finished: AtomicBool::new(false),
        };
        write_reopen(&reopen, Some("no window".into()));
        let written: Value = serde_json::from_str(&fs::read_to_string(&reopen.result).unwrap()).unwrap();
        assert_eq!(
            written["checks"][0],
            json!({ "name": REOPEN_CHECK, "pass": false, "detail": "no window" })
        );
        write_reopen(&reopen, None);
        let written: Value = serde_json::from_str(&fs::read_to_string(&reopen.result).unwrap()).unwrap();
        assert_eq!(written["checks"][0], json!({ "name": REOPEN_CHECK, "pass": true }));
    }
}
