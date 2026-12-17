// PDFoundry for Windows and Linux: the app side of the Tauri app. It owns the window and, through the commands in
// commands.rs, everything the window may not do itself. The window (src/ui) shows and edits PDFs and reaches this
// side only through src/ui/bridge.ts.
//
// The window never uses the network: it is served from the app, its content security policy (tauri.conf.json) allows
// nothing else, and its capability (capabilities/default.json) grants only the app's own commands and events.
mod commands;

use tauri::{Manager, WebviewUrl, WebviewWindowBuilder, WindowEvent};

use commands::{background, is_dark, send, AppState, MAIN_WINDOW};

/// The app's configuration and assets (tauri.conf.json, out/ui), built in at compile time. One place, because a
/// second `generate_context!` in the crate (the tests) would embed the macOS Info.plist twice.
pub fn context() -> tauri::Context<tauri::Wry> {
    tauri::generate_context!()
}

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .manage(AppState::default())
        .invoke_handler(tauri::generate_handler![
            commands::call,
            commands::read_bytes,
            commands::open_document,
            commands::save_bytes
        ])
        .setup(|app| {
            let appearance = app.state::<AppState>().settings().appearance;
            // Hidden until its background matches the theme, so it never flashes white in dark mode.
            let window = WebviewWindowBuilder::new(app, MAIN_WINDOW, WebviewUrl::App("index.html".into()))
                .title("PDFoundry")
                .inner_size(1100.0, 760.0)
                .min_inner_size(760.0, 520.0)
                .theme(appearance.theme())
                .visible(false)
                .build()?;
            window.set_background_color(Some(background(is_dark(&window))))?;
            window.show()?;
            Ok(())
        })
        .on_window_event(|window, event| {
            if let WindowEvent::ThemeChanged(theme) = event {
                let dark = *theme == tauri::Theme::Dark;
                let _ = window.set_background_color(Some(background(dark)));
                send(window.app_handle(), "theme", serde_json::Value::Bool(dark));
            }
        })
        .run(context())
        .expect("PDFoundry could not start");
}
