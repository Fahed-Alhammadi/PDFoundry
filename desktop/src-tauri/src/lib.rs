// PDFoundry for macOS, Windows and Linux: the app side of the Tauri app. It owns the window and, through the commands in
// commands.rs, everything the window may not do itself. The window (src/ui) shows and edits PDFs and reaches this
// side only through src/ui/bridge.ts.
//
// The window never uses the network: it is served from the app, its content security policy (tauri.conf.json) allows
// nothing else, and its capability (capabilities/default.json) grants only the app's own commands and events.
mod commands;
#[cfg(debug_assertions)]
mod dev;
mod dialogs;
mod menu;
// Called only on macOS; its tests run everywhere.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
mod migrate;
mod store;
mod updater;
mod window;

use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};

use serde_json::Value;
use tauri::ipc::Invoke;
use tauri::{
    webview::NewWindowResponse, AppHandle, DragDropEvent, Manager, WebviewUrl, WebviewWindow, WebviewWindowBuilder,
    Window, WindowEvent, Wry,
};
use tauri_plugin_opener::OpenerExt;

use updater::Updates;
use window::Arrivals;

use commands::{background, is_dark, lock, send, theme, AppState, Fifo, Job, Route, MAIN_WINDOW};

/// The app's configuration and assets (tauri.conf.json, out/ui), built in at compile time. One place, because a
/// second `generate_context!` in the crate (the tests) would embed the macOS Info.plist twice.
pub fn context() -> tauri::Context<tauri::Wry> {
    tauri::generate_context!()
}

/// The store's queue, shared by the window's requests and the app's own events (drops, "Open with", closing).
type Queue = Arc<Fifo>;

/// PDFs the system handed over ("Open with", a second launch): listed and sent to the window once it is ready.
/// The waiting list and the queue are managed from the start, so a second launch that comes very early (even before
/// setup has finished) waits like any other; nothing here can panic for want of state.
fn arrive(app: &AppHandle, files: Vec<String>) {
    if files.is_empty() {
        return;
    }
    let now = match app.try_state::<Mutex<Arrivals>>() {
        Some(arrivals) => lock(&arrivals).arrive(files),
        None => return,
    };
    if let (false, Some(queue)) = (now.is_empty(), app.try_state::<Queue>()) {
        let app = app.clone();
        queue.push(Job::task(move || {
            if let Some(state) = app.try_state::<AppState>() {
                send(&app, "opened", window::opened(&state, &now));
            }
        }));
    }
    if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
        let _ = window.unminimize();
        let _ = window.set_focus();
    }
}

/// Closing the window with unsaved changes asks first, like any document app: about waiting redactions first, then
/// about saving. Cancel keeps everything.
///
/// The answer is decided on the store's queue, after everything the window sent before (window::close_requested):
/// a `setDocument` saying editing began may still wait there behind a long save, and the close must not miss it.
/// The question itself is shown with the dialog plugin's callback, so the queue never waits for the user.
fn close_requested(window: &Window, api: &tauri::CloseRequestApi) {
    let app = window.app_handle().clone();
    let state = app.state::<AppState>();
    let decider = app.clone();
    let failed = app.clone();
    let decide = Job::new(
        move || decide_close(&decider),
        // A bug while deciding must not leave the window impossible to close: the next close asks again.
        move || failed.state::<AppState>().asking.store(false, Ordering::SeqCst),
    );
    if window::close_requested(&state, &app.state::<Queue>(), decide) {
        install_update(&app, api);
        return;
    }
    api.prevent_close();
}

/// On the queue: nothing to ask closes the window again (that close goes through); otherwise the question.
fn decide_close(app: &AppHandle) {
    let Some(question) = window::decide_close(&app.state::<AppState>()) else {
        if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
            let _ = window.close();
        }
        return;
    };
    let answered = app.clone();
    dialogs::ask_message(app, question.message(), question.labels(), move |choice| {
        let app = answered;
        let state = app.state::<AppState>();
        state.asking.store(false, Ordering::SeqCst);
        match window::close_action(question, choice) {
            window::CloseAction::Send(event, data) => send(&app, event, data),
            window::CloseAction::CloseNow => {
                app.state::<Queue>().push(Job::task({
                    let app = app.clone();
                    move || {
                        window::close_now(&app.state::<AppState>());
                        if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
                            let _ = window.close();
                        }
                    }
                }));
            }
            window::CloseAction::Stay => {
                if let Some(updates) = app.try_state::<Updates>() {
                    updates.cancel_install();
                }
            }
        }
    });
}

/// The window may close now. If the user chose "Restart to update", the update is installed instead and the new
/// version started: on Windows the installer takes over (this process ends, the installer starts the app again); the
/// AppImage is replaced and the app restarted. If that fails the window stays and Settings says why.
fn install_update(app: &AppHandle, api: &tauri::CloseRequestApi) {
    let Some(updates) = app.try_state::<Updates>() else {
        return;
    };
    if !updates.install_requested() {
        return;
    }
    api.prevent_close();
    // The process ends next (the installer or the restart): let the store finish what the window asked first.
    if !app.state::<Queue>().wait_idle(std::time::Duration::from_secs(10)) {
        eprintln!("pdfoundry: the store was still busy when the update was installed");
    }
    match updates.install(|state| send(app, "update", serde_json::json!(state))) {
        Ok(()) => app.restart(),
        Err(e) => {
            eprintln!("pdfoundry: the update could not be installed: {e}");
            app.state::<AppState>().clear_closing();
        }
    }
}

/// Files dropped on the window: the web view never sees their paths, so they are listed here and sent as `opened`.
/// `dragging` shows the window's drop veil.
fn drag_drop(app: &AppHandle, event: &DragDropEvent) {
    match event {
        DragDropEvent::Enter { .. } => send(app, "dragging", Value::Bool(true)),
        DragDropEvent::Leave => send(app, "dragging", Value::Bool(false)),
        DragDropEvent::Drop { paths, .. } => {
            send(app, "dragging", Value::Bool(false));
            let files: Vec<String> = paths.iter().map(|p| p.to_string_lossy().into_owned()).collect();
            if files.is_empty() {
                return;
            }
            let app = app.clone();
            app.state::<Queue>().push(Job::task({
                let app = app.clone();
                move || send(&app, "opened", window::opened(&app.state::<AppState>(), &files))
            }));
        }
        _ => {}
    }
}

fn menu_event(app: &AppHandle, id: &str) {
    let window = app.get_webview_window(MAIN_WINDOW);
    match menu::action(id) {
        menu::Action::Window(name) => send(app, "menu", Value::String(name.to_string())),
        menu::Action::Link(name) => {
            if let Some(url) = commands::link(name) {
                let _ = app.opener().open_url(url, None::<&str>);
            }
        }
        menu::Action::CloseWindow => {
            if let Some(window) = window {
                let _ = window.close();
            }
        }
        menu::Action::FullScreen => {
            if let Some(window) = window {
                let full = window.is_fullscreen().unwrap_or(false);
                let _ = window.set_fullscreen(!full);
            }
        }
        menu::Action::DevTools =>
        {
            #[cfg(debug_assertions)]
            if let Some(window) = window {
                if window.is_devtools_open() {
                    window.close_devtools();
                } else {
                    window.open_devtools();
                }
            }
        }
    }
}

pub fn run() {
    // The app's commands: the ones that touch files or the store run on one queue, in the order the window sent them;
    // the ones that show a dialog run it first and queue only its answer (commands::route).
    #[cfg(not(debug_assertions))]
    let handler: Arc<dyn Fn(Invoke<Wry>) -> bool + Send + Sync> = Arc::new(tauri::generate_handler![
        commands::call,
        commands::read_bytes,
        commands::open_document,
        commands::save_bytes,
        commands::write_recovery_bytes,
        commands::add_signature_bytes,
        commands::save_parts_bytes,
        commands::recover_bytes,
        commands::signatures_bytes
    ]);
    // Development builds also answer the self-test's file calls (dev.rs).
    #[cfg(debug_assertions)]
    let handler: Arc<dyn Fn(Invoke<Wry>) -> bool + Send + Sync> = Arc::new(tauri::generate_handler![
        commands::call,
        commands::read_bytes,
        commands::open_document,
        commands::save_bytes,
        commands::write_recovery_bytes,
        commands::add_signature_bytes,
        commands::save_parts_bytes,
        commands::recover_bytes,
        commands::signatures_bytes,
        dev::dev_bytes,
        dev::dev_read
    ]);
    let queue: Queue = Arc::new(Fifo::start("pdfoundry-store"));
    let invoke_queue = queue.clone();
    tauri::Builder::default()
        // First, so a second launch hands its PDFs over before anything else starts.
        .plugin(tauri_plugin_single_instance::init(|app, argv, cwd| {
            arrive(app, window::pdfs_from_argv(&argv, &PathBuf::from(cwd)));
        }))
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(queue)
        .manage(Mutex::new(Arrivals::default()))
        .invoke_handler(move |invoke| {
            let message = &invoke.message;
            let app = message.webview_ref().app_handle().clone();
            // Only Save As needs the Documents folder (where its dialog starts when the source's folder is gone).
            let documents = || {
                app.path()
                    .document_dir()
                    .or_else(|_| app.path().home_dir())
                    .unwrap_or_default()
            };
            match commands::route(message.command(), message.payload(), message.headers(), documents) {
                Route::Direct => handler(invoke),
                Route::Queue => {
                    let handler = handler.clone();
                    invoke_queue.push(Job::invoke(invoke, move |invoke| {
                        handler(invoke);
                    }));
                    true
                }
                Route::Ask(question) => {
                    let queue = invoke_queue.clone();
                    dialogs::ask(&app, question, move |picked| match picked {
                        Ok(picked) => queue.push(Job::invoke(invoke, move |invoke| {
                            commands::answer_dialog(invoke, picked)
                        })),
                        // Not shown at all: the window still gets an answer.
                        Err(e) => invoke.resolver.reject(e),
                    });
                    true
                }
                Route::Refuse(e) => {
                    invoke.resolver.reject(e);
                    true
                }
            }
        })
        .menu(menu::menu)
        .on_menu_event(|app, event| menu_event(app, event.id().as_ref()))
        .setup(|app| {
            let folder = store::data_folder(
                app.path().app_data_dir()?,
                std::env::var_os("PDFOUNDRY_DATA"),
                cfg!(debug_assertions),
            );
            // The first start on a Mac that had the native app (2.0.x): its signatures and settings come over.
            #[cfg(target_os = "macos")]
            migrate_native(app.handle(), &folder);
            let mut store = store::Store::new(&folder).map_err(|e| format!("{}: {e}", folder.display()))?;
            // The first start: the welcome guide (built with the window, out/ui/welcome.pdf).
            let assets = app.asset_resolver();
            if let Err(e) = window::welcome(&mut store, || assets.get("welcome.pdf".into()).map(|a| a.bytes)) {
                eprintln!("pdfoundry: the welcome guide could not be written: {e}");
            }
            #[cfg(debug_assertions)]
            dev::setup(app, folder.clone())?;
            app.manage(AppState::new(store));
            let cache = store::data_folder(
                app.path().app_cache_dir()?,
                std::env::var_os("PDFOUNDRY_DATA"),
                cfg!(debug_assertions),
            );
            app.manage(Updates::new(updater::this_build_installable(), cache.join("Updates")));
            // "Open with": the PDFs this start was asked to open wait for the window (`ready`).
            let argv: Vec<String> = std::env::args().collect();
            let cwd = std::env::current_dir().unwrap_or_default();
            arrive(app.handle(), window::pdfs_from_argv(&argv, &cwd));
            open_window(app.handle())?;
            // The daily check (release builds; a development run checks only when asked).
            if !cfg!(debug_assertions) {
                updater::start(app.handle());
            }
            Ok(())
        })
        .on_window_event(|window, event| match event {
            WindowEvent::ThemeChanged(theme) => {
                let dark = *theme == tauri::Theme::Dark;
                let _ = window.set_background_color(Some(background(dark)));
                send(window.app_handle(), "theme", Value::Bool(dark));
            }
            WindowEvent::CloseRequested { api, .. } => close_requested(window, api),
            WindowEvent::DragDrop(drop) => drag_drop(window.app_handle(), drop),
            #[cfg(debug_assertions)]
            WindowEvent::Destroyed => dev::window_destroyed(window.app_handle(), open_window),
            _ => {}
        })
        .build(context())
        .expect("PDFoundry could not start")
        .run(|app, event| {
            // The self-test's reopen check closes the only window and opens a new one: the app waits for it.
            #[cfg(debug_assertions)]
            if let tauri::RunEvent::ExitRequested { code: None, api, .. } = &event {
                if dev::keep_running(app) {
                    api.prevent_exit();
                }
            }
            // macOS hands over PDFs opened from the Finder or dropped on the Dock icon as an event, not in argv.
            #[cfg(target_os = "macos")]
            if let tauri::RunEvent::Opened { urls } = &event {
                let paths = urls.iter().filter_map(|url| url.to_file_path().ok());
                arrive(app, window::pdfs(paths));
            }
            let _ = (app, event);
        });
}

/// Copies the native Mac app's signatures and settings on the first start (migrate.rs). Never stops the start.
#[cfg(target_os = "macos")]
fn migrate_native(app: &AppHandle, data: &std::path::Path) {
    let Ok(home) = app.path().home_dir() else {
        return;
    };
    let bundle_id = &app.config().identifier;
    let library = migrate::container_library(&home, bundle_id);
    match migrate::from_native(data, &library, bundle_id, migrate::plutil) {
        Ok(Some(moved)) => eprintln!("pdfoundry: moved over from the native Mac app: {moved:?}"),
        Ok(None) => {}
        Err(e) => eprintln!("pdfoundry: the native Mac app's signatures and settings could not be moved over: {e}"),
    }
}

/// The app's one window. Hidden until its background matches the theme, so it never flashes white in dark mode.
fn open_window(app: &AppHandle) -> tauri::Result<WebviewWindow> {
    let appearance = app.state::<AppState>().settings().appearance;
    let builder = WebviewWindowBuilder::new(app, MAIN_WINDOW, WebviewUrl::App("index.html".into()))
        .title("PDFoundry")
        .inner_size(1100.0, 760.0)
        .min_inner_size(760.0, 520.0)
        .theme(theme(appearance))
        .visible(false)
        // Only the app's own pages, and never a second window (Electron's will-navigate and window-open guards).
        .on_navigation(|url| window::may_navigate(url, cfg!(windows)))
        .on_new_window(|_, _| NewWindowResponse::Deny);
    // Test runs: a fixed size, and the web view's own data in the run's data folder.
    #[cfg(debug_assertions)]
    let builder = dev::window(builder);
    let window = builder.build()?;
    #[cfg(debug_assertions)]
    dev::keep_awake(&window);
    window.set_background_color(Some(background(is_dark(&window))))?;
    window.show()?;
    Ok(window)
}
