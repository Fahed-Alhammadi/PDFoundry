// The menu bar (main.ts's `menu()`): the same items and shortcuts. Most items send `menu` with their id to the window
// (src/ui/app.ts `menuActions`); the Help links open in the browser; Quit and Close Window close the window, so
// unsaved changes are asked about first (the system's own Quit item would end the app without asking).
use tauri::menu::{Menu, MenuBuilder, MenuItemBuilder, PredefinedMenuItem, SubmenuBuilder};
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
    Separator,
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
        _ => match id.strip_prefix("link:") {
            Some(link) => Action::Link(link),
            None => Action::Window(id),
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
                Entry::Item { id, label, accelerator } => {
                    let mut builder = MenuItemBuilder::with_id(id, label);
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
    const WINDOW_ACTIONS: [&str; 18] = [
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
    }
}
