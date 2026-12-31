// Links that open in the browser or the mail program. The callers decide which addresses may be opened
// (commands.rs, `link` and `document_link`).
use tauri::{AppHandle, Runtime};

#[cfg(not(target_os = "linux"))]
pub fn open<R: Runtime>(app: &AppHandle<R>, url: &str) -> Result<(), String> {
    use tauri_plugin_opener::OpenerExt;
    app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())
}

/// Like the opener plugin, but without the AppImage's own paths in the environment. An error only when it is known
/// soon: some openers end only when the browser does, and one that still runs has opened the link.
#[cfg(target_os = "linux")]
pub fn open<R: Runtime>(_app: &AppHandle<R>, url: &str) -> Result<(), String> {
    let (done, result) = std::sync::mpsc::channel();
    let url = url.to_string();
    std::thread::spawn(move || {
        let _ = done.send(launch(&url));
    });
    result
        .recv_timeout(std::time::Duration::from_millis(500))
        .unwrap_or(Ok(()))
}

#[cfg(target_os = "linux")]
fn launch(url: &str) -> Result<(), String> {
    use std::os::unix::process::CommandExt;
    use std::process::Stdio;
    use std::time::{Duration, Instant};

    let changes = outside(std::env::vars_os());
    for mut command in ::open::commands(url) {
        for (name, value) in &changes {
            match value {
                Some(value) => command.env(name, value),
                None => command.env_remove(name),
            };
        }
        command
            .current_dir("/") // not a folder inside the AppImage
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0);
        let started = Instant::now();
        match command.status() {
            Ok(status) if status.success() => return Ok(()),
            // It did open: the browser ran for a while and then ended with an error of its own.
            Ok(_) if started.elapsed() > Duration::from_secs(5) => return Ok(()),
            _ => {} // the next one
        }
    }
    Err("Nothing could open this link.".into())
}

#[cfg(target_os = "linux")]
type Var = std::ffi::OsString;

/// An AppImage starts with paths into itself (its libraries, GTK's modules). A browser that gets them loads the wrong
/// libraries and often doesn't start. What to change for it: each variable with such a path, and its value without them
/// (`None`: not set at all). Nothing outside an AppImage.
#[cfg(target_os = "linux")]
fn outside(vars: impl Iterator<Item = (Var, Var)>) -> Vec<(Var, Option<Var>)> {
    use std::path::Path;

    // Set by the AppImage without a path in them.
    const OWN: [&str; 6] = [
        "APPDIR",
        "APPIMAGE",
        "ARGV0",
        "OWD",
        "GTK_THEME",
        "PYTHONDONTWRITEBYTECODE",
    ];
    let vars: Vec<_> = vars.collect();
    let Some(appdir) = vars.iter().find(|(k, _)| k == "APPDIR").map(|(_, v)| v) else {
        return vec![];
    };
    // After an update the variables also name the folder of the AppImage that started this one.
    let inside = |path: &Path| {
        path.starts_with(appdir)
            || path.components().any(|c| {
                let name = c.as_os_str().to_string_lossy();
                name.starts_with(".mount_") || name.starts_with("appimage_extracted_")
            })
    };
    vars.iter()
        .filter_map(|(name, value)| {
            if OWN.iter().any(|own| name == own) {
                return Some((name.clone(), None));
            }
            let paths: Vec<_> = std::env::split_paths(value).collect();
            if !paths.iter().any(|p| inside(p)) {
                return None;
            }
            let rest = paths.into_iter().filter(|p| !inside(p) && !p.as_os_str().is_empty());
            let rest = std::env::join_paths(rest).ok().filter(|r| !r.is_empty());
            Some((name.clone(), rest))
        })
        .collect()
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    fn changes(vars: &[(&str, &str)]) -> Vec<(String, Option<String>)> {
        outside(vars.iter().map(|(k, v)| (k.into(), v.into())))
            .into_iter()
            .map(|(k, v)| (k.into_string().unwrap(), v.map(|v| v.into_string().unwrap())))
            .collect()
    }

    #[test]
    fn a_browser_gets_no_path_into_the_appimage() {
        let vars = [
            ("APPDIR", "/tmp/.mount_PDFounAbC"),
            ("APPIMAGE", "/home/u/PDFoundry.AppImage"),
            ("GTK_THEME", "Adwaita:light"),
            ("HOME", "/home/u"),
            ("DBUS_SESSION_BUS_ADDRESS", "unix:path=/run/user/1000/bus"),
            ("GTK_PATH", "/tmp/.mount_PDFounAbC//usr/lib/gtk-3.0"),
            (
                "LD_LIBRARY_PATH",
                "/tmp/.mount_PDFounAbC/usr/lib/:/tmp/.mount_PDFounOld/usr/lib:/opt/x/lib:",
            ),
            ("PATH", "/tmp/appimage_extracted_1f/usr/bin:/usr/local/bin:/usr/bin"),
            ("XDG_DATA_DIRS", "/tmp/.mount_PDFounAbC/usr/share::"),
        ];
        let expected = [
            ("APPDIR", None),
            ("APPIMAGE", None),
            ("GTK_THEME", None),
            ("GTK_PATH", None),
            ("LD_LIBRARY_PATH", Some("/opt/x/lib")),
            ("PATH", Some("/usr/local/bin:/usr/bin")),
            ("XDG_DATA_DIRS", None),
        ];
        let expected: Vec<_> = expected
            .iter()
            .map(|(k, v)| (k.to_string(), v.map(str::to_string)))
            .collect();
        assert_eq!(changes(&vars), expected);
    }

    #[test]
    fn an_installed_package_changes_nothing() {
        assert!(changes(&[("GTK_THEME", "Mine"), ("PATH", "/usr/bin")]).is_empty());
    }
}
