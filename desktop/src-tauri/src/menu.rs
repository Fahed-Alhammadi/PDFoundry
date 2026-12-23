// The menu bar. Most items send `menu` with their id to the window (src/ui/app.ts `menuActions`); the Help links open
// in the browser; Quit and Close Window close the window, so unsaved changes are asked about first (the system's own
// Quit item would end the app without asking). Items that need a document, or something to save or undo, can be chosen
// only when the window says there is one (`Available`).
use std::path::Path;

use serde::Deserialize;
use tauri::menu::{Menu, MenuBuilder, MenuItemBuilder, MenuItemKind, PredefinedMenuItem, Submenu, SubmenuBuilder};
use tauri::{AppHandle, Manager, Runtime};

/// The system's own items (cut, copy, ...), drawn and handled by the platform.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Native {
    Cut,
    Copy,
    Paste,
    SelectAll,
    Minimize,
    Maximize,
    Services,
    Hide,
    HideOthers,
    ShowAll,
    BringAllToFront,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Entry {
    Item {
        id: &'static str,
        label: &'static str,
        accelerator: Option<&'static str>,
    },
    Native(Native),
    /// File > Open Recent, filled from the store's list (`show_recent`).
    Recent,
    Separator,
}

const OPEN_RECENT: &str = "openRecent";
const RECENT: &str = "recent:";
/// How many files Open Recent lists.
pub const RECENT_COUNT: usize = 10;

/// What the window has open, as far as the menu bar is concerned (`setMenu`). Nothing, at first.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Available {
    pub document: bool,
    pub save: bool,
    pub undo: bool,
    pub redo: bool,
    pub contents: bool,
}

impl Available {
    pub fn allows(&self, id: &str) -> bool {
        match id {
            "save" => self.save,
            "undo" => self.undo,
            "redo" => self.redo,
            "contents" => self.contents,
            "saveAs" | "closeDocument" | "print" | "find" | "zoomIn" | "zoomOut" | "zoomFit" | "zoomPage"
            | "zoomActual" | "nextPage" | "previousPage" | "goToPage" | "thumbnails" | "pages" | "info" => {
                self.document
            }
            _ => true,
        }
    }
}

const fn item(id: &'static str, label: &'static str, accelerator: Option<&'static str>) -> Entry {
    Entry::Item { id, label, accelerator }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Section {
    pub title: &'static str,
    pub entries: Vec<Entry>,
}

/// The menu bar, as data. `mac`: the app menu and macOS's places for Settings and About; `dev`: debug builds.
pub fn template(mac: bool, dev: bool) -> Vec<Section> {
    use Entry::{Native as N, Separator as S};
    let mut sections = Vec::new();
    if mac {
        sections.push(Section {
            title: "PDFoundry",
            entries: vec![
                item("about", "About PDFoundry", None),
                item("updates", "Check for Updates…", None),
                S,
                item("settings", "Settings…", Some("Cmd+,")),
                S,
                N(Native::Services),
                S,
                N(Native::Hide),
                N(Native::HideOthers),
                N(Native::ShowAll),
                S,
                item("quit", "Quit PDFoundry", Some("Cmd+Q")),
            ],
        });
    }
    let mut file = vec![
        item("open", "Open…", Some("CmdOrCtrl+O")),
        Entry::Recent,
        item("images", "Create from Images…", Some("CmdOrCtrl+Shift+I")),
        S,
        item("save", "Save", Some("CmdOrCtrl+S")),
        item("saveAs", "Save As…", Some("CmdOrCtrl+Shift+S")),
        S,
        item("closeDocument", "Close Document", Some("CmdOrCtrl+W")),
        item("print", "Print…", Some("CmdOrCtrl+P")),
    ];
    if !mac {
        // Electron's Quit role: Ctrl+Q on Linux, none on Windows (Alt+F4 closes the window there).
        let quit = if cfg!(windows) { None } else { Some("Ctrl+Q") };
        file.extend([
            S,
            item("settings", "Settings", Some("Ctrl+,")),
            S,
            item("quit", if cfg!(windows) { "Exit" } else { "Quit" }, quit),
        ]);
    }
    sections.push(Section {
        title: "File",
        entries: file,
    });
    sections.push(Section {
        title: "Edit",
        entries: vec![
            item("undo", "Undo", Some("CmdOrCtrl+Z")),
            // Ctrl+Shift+Z also redoes on Windows and Linux (handled in the window: a menu item has one shortcut).
            item("redo", "Redo", Some(if mac { "Cmd+Shift+Z" } else { "Ctrl+Y" })),
            S,
            N(Native::Cut),
            N(Native::Copy),
            N(Native::Paste),
            N(Native::SelectAll),
            S,
            item("find", "Find in Document…", Some("CmdOrCtrl+F")),
        ],
    });
    let mut view = vec![
        item("zoomIn", "Zoom In", Some("CmdOrCtrl+=")),
        item("zoomOut", "Zoom Out", Some("CmdOrCtrl+-")),
        item("zoomFit", "Fit Width", Some("CmdOrCtrl+0")),
        item("zoomPage", "Fit Page", None),
        item("zoomActual", "Actual Size", Some("CmdOrCtrl+1")),
        S,
        item("previousPage", "Previous Page", Some("CmdOrCtrl+PageUp")),
        item("nextPage", "Next Page", Some("CmdOrCtrl+PageDown")),
        item("goToPage", "Go to Page…", Some("CmdOrCtrl+G")),
        item("thumbnails", "Page Thumbnails", None),
        S,
        item("pages", "Organize Pages", Some("CmdOrCtrl+Shift+P")),
        item("contents", "Contents", None),
        item("info", "Document Info", Some("CmdOrCtrl+I")),
        S,
        item(
            "fullscreen",
            "Toggle Full Screen",
            Some(if mac { "Ctrl+Cmd+F" } else { "F11" }),
        ),
    ];
    if dev {
        view.push(item(
            "devtools",
            "Toggle Developer Tools",
            Some(if mac { "Alt+Cmd+I" } else { "Ctrl+Shift+I" }),
        ));
    }
    sections.push(Section {
        title: "View",
        entries: view,
    });
    let mut window = vec![N(Native::Minimize), N(Native::Maximize)];
    if mac {
        window.extend([S, N(Native::BringAllToFront)]);
    }
    window.extend([S, item("closeWindow", "Close Window", None)]);
    sections.push(Section {
        title: "Window",
        entries: window,
    });
    let mut help = vec![
        item("link:help", "PDFoundry Help", None),
        item("link:feedback", "Send Feedback", None),
        S,
        item("link:website", "Website", None),
        item("link:privacy", "Privacy Policy", None),
    ];
    if !mac {
        help.extend([
            S,
            item("updates", "Check for Updates…", None),
            item("about", "About PDFoundry", None),
        ]);
    }
    sections.push(Section {
        title: "Help",
        entries: help,
    });
    sections
}

/// What choosing a menu item does.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action<'a> {
    /// `menu` to the window, with this id.
    Window(&'a str),
    /// One of the links (`commands::link`).
    Link(&'a str),
    /// Open this file (Open Recent).
    Open(&'a str),
    /// Close the window (asking about unsaved changes); closing the last window ends the app.
    CloseWindow,
    FullScreen,
    DevTools,
}

pub fn action(id: &str) -> Action<'_> {
    match id {
        "quit" | "closeWindow" => Action::CloseWindow,
        "fullscreen" => Action::FullScreen,
        "devtools" => Action::DevTools,
        _ => match (id.strip_prefix("link:"), id.strip_prefix(RECENT)) {
            (Some(link), _) => Action::Link(link),
            (_, Some(file)) => Action::Open(file),
            _ => Action::Window(id),
        },
    }
}

/// Builds the menu bar from `template`.
pub fn build<R: Runtime, M: Manager<R>>(app: &M, sections: &[Section]) -> tauri::Result<Menu<R>> {
    let mut bar = MenuBuilder::new(app);
    for section in sections {
        let mut sub = SubmenuBuilder::new(app, section.title);
        for entry in &section.entries {
            sub = match *entry {
                Entry::Separator => sub.separator(),
                Entry::Recent => sub.item(
                    &SubmenuBuilder::with_id(app, OPEN_RECENT, "Open Recent")
                        .enabled(false)
                        .build()?,
                ),
                Entry::Item { id, label, accelerator } => {
                    let mut builder = MenuItemBuilder::with_id(id, label).enabled(Available::default().allows(id));
                    if let Some(accelerator) = accelerator {
                        builder = builder.accelerator(accelerator);
                    }
                    sub.item(&builder.build(app)?)
                }
                Entry::Native(native) => {
                    let item = match native {
                        Native::Cut => PredefinedMenuItem::cut(app, None)?,
                        Native::Copy => PredefinedMenuItem::copy(app, None)?,
                        Native::Paste => PredefinedMenuItem::paste(app, None)?,
                        Native::SelectAll => PredefinedMenuItem::select_all(app, None)?,
                        Native::Minimize => PredefinedMenuItem::minimize(app, None)?,
                        Native::Maximize => PredefinedMenuItem::maximize(app, Some("Zoom"))?,
                        Native::Services => PredefinedMenuItem::services(app, None)?,
                        Native::Hide => PredefinedMenuItem::hide(app, None)?,
                        Native::HideOthers => PredefinedMenuItem::hide_others(app, None)?,
                        Native::ShowAll => PredefinedMenuItem::show_all(app, None)?,
                        Native::BringAllToFront => PredefinedMenuItem::bring_all_to_front(app, None)?,
                    };
                    sub.item(&item)
                }
            };
        }
        bar = bar.item(&sub.build()?);
    }
    bar.build()
}

/// The menu for this app on this platform.
pub fn menu<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<Menu<R>> {
    build(app, &template(cfg!(target_os = "macos"), cfg!(debug_assertions)))
}

/// The shortcuts the window passes on (`shortcut`), as [id, keys]. Only on Windows: there the web view keeps the
/// keyboard to itself, and the menu bar hears of no key pressed in it (src/ui/shortcuts.ts).
pub fn shortcuts() -> Vec<(&'static str, &'static str)> {
    if !cfg!(windows) {
        return Vec::new();
    }
    template(false, cfg!(debug_assertions))
        .iter()
        .flat_map(|section| &section.entries)
        .filter_map(|entry| match entry {
            Entry::Item { id, accelerator, .. } => accelerator.map(|keys| (*id, keys)),
            _ => None,
        })
        .collect()
}

/// A shortcut pressed in the web view: what choosing its item does, when it can be chosen now.
pub fn press<R: Runtime>(app: &AppHandle<R>, id: String) {
    let menu = app.clone();
    let _ = app.run_on_main_thread(move || {
        let known = shortcuts().iter().any(|(item, _)| *item == id);
        if known
            && items(&menu)
                .iter()
                .any(|i| i.id().as_ref() == id && i.is_enabled().unwrap_or(false))
        {
            crate::menu_event(&menu, &id);
        }
    });
}

fn submenus<R: Runtime>(app: &AppHandle<R>) -> Vec<Submenu<R>> {
    app.menu()
        .and_then(|menu| menu.items().ok())
        .unwrap_or_default()
        .iter()
        .filter_map(|item| item.as_submenu().cloned())
        .collect()
}

/// The menu bar's own items (not the system's), by id.
fn items<R: Runtime>(app: &AppHandle<R>) -> Vec<tauri::menu::MenuItem<R>> {
    let inside = |sub: Submenu<R>| sub.items().unwrap_or_default();
    submenus(app)
        .into_iter()
        .flat_map(inside)
        .filter_map(|item| match item {
            MenuItemKind::MenuItem(item) => Some(item),
            _ => None,
        })
        .collect()
}

/// Shows which items can be chosen now. The menu belongs to the main thread; the caller never waits for it.
pub fn show_available<R: Runtime>(app: &AppHandle<R>, available: Available) {
    let menu = app.clone();
    let _ = app.run_on_main_thread(move || {
        for item in items(&menu) {
            let on = available.allows(item.id().as_ref());
            if item.is_enabled().is_ok_and(|now| now != on) {
                let _ = item.set_enabled(on);
            }
        }
    });
}

/// The names Open Recent shows: the file's, with its folder's when two files have the same name.
pub fn recent_labels(files: &[String]) -> Vec<String> {
    let name = |path: Option<&Path>| {
        path.and_then(Path::file_name)
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default()
    };
    let names: Vec<String> = files.iter().map(|f| name(Some(Path::new(f)))).collect();
    let labels = files.iter().zip(&names).map(|(file, own)| {
        if names.iter().filter(|n| *n == own).count() > 1 {
            format!("{own} ({})", name(Path::new(file).parent()))
        } else {
            own.clone()
        }
    });
    // A single & would be taken for the letter that chooses the item from the keyboard.
    labels.map(|label| label.replace('&', "&&")).collect()
}

/// Fills File > Open Recent.
pub fn show_recent<R: Runtime>(app: &AppHandle<R>, files: Vec<String>) {
    let menu = app.clone();
    let _ = app.run_on_main_thread(move || {
        let recent = submenus(&menu).into_iter().find_map(|sub| sub.get(OPEN_RECENT));
        let Some(recent) = recent.as_ref().and_then(MenuItemKind::as_submenu) else {
            return;
        };
        while let Ok(Some(_)) = recent.remove_at(0) {}
        for (file, label) in files.iter().zip(recent_labels(&files)) {
            if let Ok(item) = MenuItemBuilder::with_id(format!("{RECENT}{file}"), label).build(&menu) {
                let _ = recent.append(&item);
            }
        }
        let _ = recent.set_enabled(!files.is_empty());
    });
}

/// What the menu bar shows, for the self-test: each item with whether it can be chosen, and Open Recent's files.
#[cfg(debug_assertions)]
pub fn describe<R: Runtime>(app: &AppHandle<R>) -> serde_json::Value {
    let enabled: serde_json::Map<String, serde_json::Value> = items(app)
        .iter()
        .map(|i| (i.id().as_ref().to_string(), i.is_enabled().unwrap_or(false).into()))
        .collect();
    let recent: Vec<String> = submenus(app)
        .iter()
        .find_map(|sub| sub.get(OPEN_RECENT)?.as_submenu()?.items().ok())
        .unwrap_or_default()
        .iter()
        .map(|item| item.id().as_ref().to_string())
        .collect();
    serde_json::json!({ "enabled": enabled, "recent": recent })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(sections: &[Section]) -> Vec<&'static str> {
        sections
            .iter()
            .flat_map(|s| s.entries.iter())
            .filter_map(|e| match e {
                Entry::Item { id, .. } => Some(*id),
                _ => None,
            })
            .collect()
    }

    fn accelerator(sections: &[Section], wanted: &str) -> Option<&'static str> {
        sections.iter().flat_map(|s| s.entries.iter()).find_map(|e| match e {
            Entry::Item { id, accelerator, .. } if *id == wanted => Some(accelerator.unwrap_or("")),
            _ => None,
        })
    }

    /// The window's menu actions (src/ui/app.ts `menuActions`): every id the menu sends must be one of them.
    const WINDOW_ACTIONS: [&str; 24] = [
        "about",
        "settings",
        "updates",
        "open",
        "images",
        "save",
        "saveAs",
        "closeDocument",
        "print",
        "undo",
        "redo",
        "contents",
        "info",
        "find",
        "zoomIn",
        "zoomOut",
        "zoomFit",
        "zoomPage",
        "zoomActual",
        "previousPage",
        "nextPage",
        "goToPage",
        "thumbnails",
        "pages",
    ];

    #[test]
    fn windows_and_linux_have_the_electron_apps_menus_and_shortcuts() {
        let menu = template(false, false);
        let titles: Vec<_> = menu.iter().map(|s| s.title).collect();
        assert_eq!(titles, ["File", "Edit", "View", "Window", "Help"]);
        for (id, keys) in [
            ("open", "CmdOrCtrl+O"),
            ("images", "CmdOrCtrl+Shift+I"),
            ("save", "CmdOrCtrl+S"),
            ("saveAs", "CmdOrCtrl+Shift+S"),
            ("closeDocument", "CmdOrCtrl+W"),
            ("print", "CmdOrCtrl+P"),
            ("settings", "Ctrl+,"),
            ("undo", "CmdOrCtrl+Z"),
            ("redo", "Ctrl+Y"),
            ("find", "CmdOrCtrl+F"),
            ("zoomIn", "CmdOrCtrl+="),
            ("zoomOut", "CmdOrCtrl+-"),
            ("zoomFit", "CmdOrCtrl+0"),
            ("zoomPage", ""),
            ("zoomActual", "CmdOrCtrl+1"),
            ("previousPage", "CmdOrCtrl+PageUp"),
            ("nextPage", "CmdOrCtrl+PageDown"),
            ("goToPage", "CmdOrCtrl+G"),
            ("thumbnails", ""),
            ("pages", "CmdOrCtrl+Shift+P"),
            ("contents", ""),
            ("info", "CmdOrCtrl+I"),
            ("fullscreen", "F11"),
            ("updates", ""),
            ("about", ""),
        ] {
            assert_eq!(accelerator(&menu, id), Some(keys), "{id}");
        }
        let help: Vec<_> = ids(&menu[4..]);
        assert_eq!(
            help,
            [
                "link:help",
                "link:feedback",
                "link:website",
                "link:privacy",
                "updates",
                "about"
            ]
        );
        assert!(!ids(&menu).contains(&"devtools"), "only in debug builds");
        assert!(ids(&template(false, true)).contains(&"devtools"));
        assert!(menu[1].entries.contains(&Entry::Native(Native::Copy)));
    }

    #[test]
    fn the_window_passes_on_the_shortcuts_only_on_windows() {
        let passed = shortcuts();
        assert_eq!(passed.contains(&("save", "CmdOrCtrl+S")), cfg!(windows));
        assert_eq!(passed.is_empty(), !cfg!(windows));
    }

    #[test]
    fn macos_has_the_app_menu_with_settings_about_and_quit() {
        let menu = template(true, false);
        assert_eq!(menu[0].title, "PDFoundry");
        assert_eq!(ids(&menu[..1]), ["about", "updates", "settings", "quit"]);
        assert_eq!(accelerator(&menu, "settings"), Some("Cmd+,"));
        assert_eq!(accelerator(&menu, "redo"), Some("Cmd+Shift+Z"));
        assert_eq!(
            ids(&menu[1..2]),
            ["open", "images", "save", "saveAs", "closeDocument", "print"]
        );
        assert_eq!(
            ids(&menu[5..]),
            ["link:help", "link:feedback", "link:website", "link:privacy"]
        );
    }

    #[test]
    fn every_item_does_something_the_window_or_the_app_knows() {
        for mac in [false, true] {
            for id in ids(&template(mac, true)) {
                match action(id) {
                    Action::Window(name) => assert!(WINDOW_ACTIONS.contains(&name), "{id}"),
                    Action::Link(name) => assert!(crate::commands::link(name).is_some(), "{id}"),
                    Action::Open(_) => panic!("{id} is no file"),
                    Action::CloseWindow | Action::FullScreen | Action::DevTools => {}
                }
            }
        }
        assert_eq!(
            action("quit"),
            Action::CloseWindow,
            "Quit asks about unsaved changes first"
        );
        assert_eq!(action("save"), Action::Window("save"));
        assert_eq!(action("link:privacy"), Action::Link("privacy"));
        assert_eq!(action("recent:/Desk/A.pdf"), Action::Open("/Desk/A.pdf"));
    }

    #[test]
    fn items_that_need_a_document_can_be_chosen_only_with_one() {
        let menu = template(false, false);
        let off =
            |available: Available| -> Vec<_> { ids(&menu).into_iter().filter(|id| !available.allows(id)).collect() };
        assert_eq!(
            off(Available::default()),
            [
                "save",
                "saveAs",
                "closeDocument",
                "print",
                "undo",
                "redo",
                "find",
                "zoomIn",
                "zoomOut",
                "zoomFit",
                "zoomPage",
                "zoomActual",
                "previousPage",
                "nextPage",
                "goToPage",
                "thumbnails",
                "pages",
                "contents",
                "info"
            ]
        );
        let open: Available = serde_json::from_str(r#"{"document":true,"undo":true}"#).unwrap();
        assert_eq!(off(open), ["save", "redo", "contents"], "what is not said is off");
    }

    #[test]
    fn open_recent_names_the_folder_only_when_two_files_have_the_same_name() {
        assert!(template(false, false)[0].entries.contains(&Entry::Recent));
        let files = ["/a/Lease.pdf", "/b/Lease.pdf", "/b/R&D.pdf"].map(String::from);
        assert_eq!(recent_labels(&files), ["Lease.pdf (a)", "Lease.pdf (b)", "R&&D.pdf"]);
    }
}
