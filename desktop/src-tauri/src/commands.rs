// The window's calls (src/ui/bridge.ts). Calls without bytes arrive as JSON through `call(name, args)`; the calls that
// carry PDF bytes have their own commands with a raw binary body or answer (`read_bytes`, `open_document`,
// `save_bytes`), the file and flags in headers. Every other name answers "Not available yet: <name>", so the window
// still starts while the rest of the Electron main process (src/main) is being ported.
use std::path::PathBuf;
use std::sync::Mutex;

use percent_encoding::percent_decode_str;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::ipc::{InvokeBody, Request, Response};
use tauri::{AppHandle, Emitter, Manager, Runtime, Theme, WebviewWindow};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_opener::OpenerExt;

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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Appearance {
    System,
    Light,
    Dark,
}

impl Appearance {
    pub fn parse(value: &Value) -> Result<Self, String> {
        serde_json::from_value(value.clone()).map_err(|_| "Unknown appearance.".to_string())
    }

    /// The window theme it asks for: none follows the system.
    pub fn theme(self) -> Option<Theme> {
        match self {
            Appearance::System => None,
            Appearance::Light => Some(Theme::Light),
            Appearance::Dark => Some(Theme::Dark),
        }
    }
}

/// `autoUpdate`: look for a new version once a day and download it (off: only when the user asks).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Settings {
    pub appearance: Appearance,
    pub welcomed: bool,
    pub auto_update: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            appearance: Appearance::System,
            welcomed: false,
            auto_update: true,
        }
    }
}

/// What the app keeps while it runs. Settings are kept in memory only until the store (recent files, settings on
/// disk) is ported.
#[derive(Default)]
pub struct AppState {
    pub settings: Mutex<Settings>,
}

impl AppState {
    pub fn settings(&self) -> Settings {
        self.settings.lock().unwrap_or_else(|e| e.into_inner()).clone()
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
        tauri::window::Color(0xf6, 0xf4, 0xf1, 0xff)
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
    let _ = window.set_theme(appearance.theme());
    let dark = is_dark(window);
    let _ = window.set_background_color(Some(background(dark)));
    send(window.app_handle(), "theme", Value::Bool(dark));
}

#[tauri::command]
pub fn call<R: Runtime>(app: AppHandle<R>, name: String, args: Value) -> Result<Value, String> {
    let state = app.state::<AppState>();
    let window = app.get_webview_window(MAIN_WINDOW);
    match name.as_str() {
        "info" => {
            let dark = window.as_ref().is_some_and(is_dark);
            let version = app.package_info().version.to_string();
            if cfg!(debug_assertions) {
                eprintln!("pdfoundry: info: version {version}, {}, dark {dark}", platform());
            }
            Ok(app_info(&version, &state.settings(), dark, |key| {
                std::env::var(key).ok()
            }))
        }
        "open" => {
            if let Some(url) = arg(&args, 0).as_str().and_then(link) {
                app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())?;
            }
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
            let settings = {
                let mut settings = state.settings.lock().unwrap_or_else(|e| e.into_inner());
                settings.appearance = appearance;
                settings.clone()
            };
            if let Some(window) = window {
                apply_appearance(&window, appearance);
            }
            Ok(json!(settings))
        }
        // The window can take events now. Files the system asked to open are handed over here once they are ported.
        "ready" => Ok(Value::Null),
        // Until the store is ported: no recent files and no kept changes, so the start screen shows.
        "recent" | "recoveries" => Ok(json!([])),
        _ => Err(not_yet(&name)),
    }
}

/// A save as the window sends it: the bytes as the raw body, the file (percent-encoded) and `replace` in headers.
#[derive(Debug, PartialEq, Eq)]
pub struct SaveRequest<'a> {
    pub path: PathBuf,
    pub replace: bool,
    pub bytes: &'a [u8],
}

pub fn save_request<'a>(headers: &tauri::http::HeaderMap, body: &'a InvokeBody) -> Result<SaveRequest<'a>, String> {
    let InvokeBody::Raw(bytes) = body else {
        return Err("There is nothing to save.".into());
    };
    let path = headers
        .get("x-pdfoundry-path")
        .and_then(|v| v.to_str().ok())
        .map(|v| percent_decode_str(v).decode_utf8_lossy().into_owned())
        .filter(|p| !p.is_empty())
        .ok_or("That file could not be found.")?;
    let replace = headers.get("x-pdfoundry-replace").is_some_and(|v| v == "1");
    Ok(SaveRequest {
        path: PathBuf::from(path),
        replace,
        bytes,
    })
}

/// Reads a file the window may read, as raw bytes.
#[tauri::command]
pub fn read_bytes(path: String) -> Result<Response, String> {
    let _ = path;
    Err(not_yet("read"))
}

/// Reads a file to edit it, keeping its baseline so a later Save can tell whether another app changed it.
#[tauri::command]
pub fn open_document(path: String) -> Result<Response, String> {
    let _ = path;
    Err(not_yet("openDocument"))
}

/// Saves over the open file unless it changed since it was read (then the answer says why).
#[tauri::command]
pub fn save_bytes(request: Request<'_>) -> Result<Value, String> {
    let _save = save_request(request.headers(), request.body())?;
    Err(not_yet("save"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tauri::http::{HeaderMap, HeaderValue};

    #[test]
    fn info_reports_version_and_platform() {
        let context = crate::context();
        let version = context.package_info().version.to_string();
        let info = app_info(&version, &Settings::default(), true, |_| None);
        assert_eq!(info["version"], "2.0.0");
        assert_eq!(info["platform"], platform());
        assert!(["win32", "linux", "darwin"].contains(&platform()));
        assert_eq!(info["packaged"], !cfg!(debug_assertions));
        assert_eq!(info["update"], json!({ "state": "idle" }));
        assert_eq!(info["canUpdate"], false);
        assert_eq!(info["dark"], true);
        assert_eq!(
            info["settings"],
            json!({ "appearance": "system", "welcomed": false, "autoUpdate": true })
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
        assert_eq!(Appearance::parse(&json!("system")).map(Appearance::theme), Ok(None));
        assert_eq!(
            Appearance::parse(&json!("light")).map(Appearance::theme),
            Ok(Some(Theme::Light))
        );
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
    fn unknown_calls_say_they_are_not_available_yet() {
        assert_eq!(not_yet("pickPdf"), "Not available yet: pickPdf");
    }
}
