use super::*;
use crate::commands::{set_document, AppState, Fifo, Job};
use crate::store::Store;

fn document(edited: bool, redactions: u32) -> OpenDocument {
    OpenDocument {
        file: Some("/Desk/A.pdf".into()),
        edited,
        redactions,
    }
}

#[test]
fn the_title_names_the_document_and_marks_unsaved_changes() {
    assert_eq!(window_title(None, false, false), "PDFoundry");
    assert_eq!(
        window_title(Some("/Desk/Lease.pdf"), false, false),
        "Lease.pdf - PDFoundry"
    );
    assert_eq!(
        window_title(Some("/Desk/Lease.pdf"), true, false),
        "Lease.pdf (edited) - PDFoundry"
    );
    assert_eq!(
        window_title(Some("/Desk/Lease.pdf"), true, true),
        "Lease.pdf - PDFoundry",
        "macOS marks it itself"
    );
}

#[test]
fn waiting_redactions_are_asked_about_first_then_unsaved_changes() {
    assert_eq!(close_question(&document(false, 0), false), None);
    assert_eq!(close_question(&OpenDocument::default(), false), None);
    assert_eq!(close_question(&document(true, 0), false), Some(CloseQuestion::Save));
    assert_eq!(
        close_question(&document(false, 2), false),
        Some(CloseQuestion::Redactions)
    );
    assert_eq!(
        close_question(&document(true, 2), false),
        Some(CloseQuestion::Redactions),
        "redactions first"
    );
    assert_eq!(
        close_question(&document(true, 2), true),
        None,
        "after closeNow it just closes"
    );
}

#[test]
fn each_answer_does_what_it_did_in_the_electron_app() {
    use CloseAction::*;
    let r = CloseQuestion::Redactions;
    let lease = document(true, 0);
    assert_eq!(r.message(&lease), "Apply the redactions in “A.pdf”?");
    assert_eq!(r.labels(), ["Apply", "Discard", "Cancel"]);
    assert_eq!(close_action(r, 0), Send("redactionsOnClose", json!("apply")));
    assert_eq!(close_action(r, 1), Send("redactionsOnClose", json!("discard")));
    assert_eq!(close_action(r, 2), Stay);
    let s = CloseQuestion::Save;
    assert_eq!(
        s.message(&lease),
        "Save the changes to “A.pdf”?\n\nYour changes will be lost if you don’t save them."
    );
    assert_eq!(s.labels(), ["Save", "Don’t Save", "Cancel"]);
    assert_eq!(close_action(s, 0), Send("saveAndClose", Value::Null));
    assert_eq!(close_action(s, 1), CloseNow);
    assert_eq!(close_action(s, 2), Stay, "Cancel keeps everything");
}

#[test]
fn close_now_drops_only_this_runs_kept_changes_and_lets_the_window_go() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("A.pdf");
    std::fs::write(&file, b"%PDF-1.7 a").unwrap();
    let file = file.to_string_lossy().into_owned();
    let state = AppState::new(Store::new(&dir.path().join("data")).unwrap());
    state.store().remember(&file).unwrap();
    set_document(&state, &json!(file), &json!(true), &json!(1));
    state.store().write_recovery(&file, b"%PDF-1.7 unsaved", true).unwrap();
    assert_eq!(state.store().recoveries().len(), 1);
    assert_eq!(
        close_question(&state.document(), state.closing()),
        Some(CloseQuestion::Redactions)
    );

    close_now(&state);
    assert!(state.store().recoveries().is_empty());
    assert!(state.closing());
    assert_eq!(close_question(&state.document(), state.closing()), None);
    assert_eq!(
        std::fs::read(&file).unwrap(),
        b"%PDF-1.7 a",
        "the file itself is untouched"
    );
}

#[test]
fn every_existing_file_on_the_command_line_is_opened_or_refused_by_name() {
    let dir = tempfile::tempdir().unwrap();
    let pdf = dir.path().join("Lease.PDF");
    std::fs::write(&pdf, b"%PDF-1.7").unwrap();
    std::fs::write(dir.path().join("notes.txt"), b"x").unwrap();
    std::fs::create_dir(dir.path().join("folder.pdf")).unwrap();
    let argv: Vec<String> = [
        "/opt/PDFoundry/pdfoundry.pdf",
        pdf.to_str().unwrap(),
        "Lease.PDF",
        "notes.txt",
        "gone.pdf",
        "folder.pdf",
        "--flag",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    let found = files_from_argv(&argv, dir.path());
    let expected = resolve(&pdf).to_string_lossy().into_owned();
    let notes = resolve(dir.path().join("notes.txt")).to_string_lossy().into_owned();
    assert_eq!(
        found,
        vec![expected.clone(), expected.clone(), notes],
        "the program itself is skipped; relative to cwd"
    );
    assert!(files_from_argv(&argv[..1], dir.path()).is_empty());
    let state = AppState::new(Store::new(&dir.path().join("data")).unwrap());
    assert_eq!(
        opened(&state, &found),
        json!({ "opened": [expected], "errors": ["notes.txt is not a PDF."] })
    );
}

#[test]
fn the_window_goes_back_to_its_place_only_where_it_can_be_reached() {
    let screens = [(0.0, 0.0, 1920.0, 1080.0, 1.0), (-1280.0, 100.0, 1280.0, 1024.0, 1.0)];
    let at = |x: f64, y: f64| Place {
        x,
        y,
        width: 1100.0,
        height: 760.0,
        maximized: false,
    };
    assert!(reachable(&at(100.0, 50.0), &screens));
    assert!(reachable(&at(-1200.0, 120.0), &screens), "the screen on the left");
    assert!(reachable(&at(-8.0, -8.0), &screens), "maximized on Windows");
    assert!(reachable(&at(1700.0, 900.0), &screens), "partly outside");
    assert!(!reachable(&at(-1200.0, 120.0), &screens[..1]), "that screen is gone");
    assert!(!reachable(&at(1850.0, 50.0), &screens), "too little of it");
    assert!(!reachable(&at(100.0, 1060.0), &screens), "its title is below the edge");
    assert!(!reachable(&at(100.0, -200.0), &screens), "or above it");
}

#[test]
fn on_a_scaled_screen_the_windows_size_counts_in_pixels_too() {
    // Windows and Linux: the place is in pixels, the size is not. At 200 % a 1100 wide window covers 2200 pixels.
    let screens = [(0.0, 0.0, 3840.0, 2160.0, 2.0)];
    let at = |x: f64, y: f64| Place {
        x,
        y,
        width: 1100.0,
        height: 760.0,
        maximized: false,
    };
    assert!(
        reachable(&at(-1500.0, 50.0), &screens),
        "700 pixels of it are on the screen"
    );
    assert!(!reachable(&at(-2000.0, 50.0), &screens), "200 pixels are only 100 wide");
    assert!(!reachable(&at(3640.0, 50.0), &screens), "at the right edge too");
    assert!(reachable(&at(3590.0, 50.0), &screens));
    assert!(
        !reachable(&at(100.0, 2060.0), &screens),
        "its title is hardly above the edge"
    );
    assert!(reachable(&at(100.0, -18.0), &screens));
}

#[test]
fn a_window_that_fills_the_screen_keeps_the_size_it_had_before() {
    let place = |x: f64, width: f64, maximized: bool| Place {
        x,
        y: 40.0,
        width,
        height: 700.0,
        maximized,
    };
    let normal = place(50.0, 900.0, false);
    assert_eq!(next_place(None, normal, false), Some(normal));
    assert_eq!(
        next_place(Some(normal), place(1920.0, 2560.0, true), false),
        Some(Place {
            y: 80.0,
            ..place(1960.0, 900.0, true)
        }),
        "maximized: on that screen, with the old size"
    );
    let first = next_place(None, place(0.0, 2560.0, true), false).unwrap();
    assert_eq!((first.width, first.height), SIZE);
    assert_eq!(
        next_place(Some(normal), place(-32000.0, 160.0, false), true),
        Some(normal),
        "minimized or in full screen: as it was"
    );
}

#[test]
fn files_wait_until_the_window_is_ready_then_arrive_at_once() {
    let mut arrivals = Arrivals::default();
    assert!(arrivals.arrive(vec!["/a.pdf".into()]).is_empty());
    assert!(arrivals.arrive(vec!["/b.pdf".into()]).is_empty());
    assert_eq!(arrivals.ready(), vec!["/a.pdf".to_string(), "/b.pdf".to_string()]);
    assert_eq!(arrivals.arrive(vec!["/c.pdf".into()]), vec!["/c.pdf".to_string()]);
    assert!(arrivals.ready().is_empty());
}

#[test]
fn the_welcome_guide_is_written_and_listed_on_the_first_start_only() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = Store::new(&dir.path().join("data")).unwrap();
    welcome(&mut store, || Some(b"%PDF-1.7 welcome".to_vec())).unwrap();
    let guide = store.own_folder().join(WELCOME_NAME);
    assert_eq!(std::fs::read(&guide).unwrap(), b"%PDF-1.7 welcome");
    assert_eq!(store.recent().len(), 1);
    assert!(store.settings().welcomed);
    std::fs::remove_file(&guide).unwrap();
    welcome(&mut store, || panic!("never made again")).unwrap();
    assert!(!guide.exists());
}

#[test]
fn no_welcome_guide_when_files_are_listed_already() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("A.pdf");
    std::fs::write(&file, b"%PDF-1.7 a").unwrap();
    let mut store = Store::new(&dir.path().join("data")).unwrap();
    store.remember(&file.to_string_lossy()).unwrap();
    welcome(&mut store, || panic!("not needed")).unwrap();
    assert!(!store.own_folder().join(WELCOME_NAME).exists());
    assert!(store.settings().welcomed);
}

#[test]
fn the_welcome_guide_is_built_into_the_app() {
    let context = crate::context::<tauri::Wry>();
    let guide = context.assets().get(&"welcome.pdf".into()).expect("out/ui/welcome.pdf");
    assert!(guide.starts_with(b"%PDF-"));
}

/// On the Mac `window.print()` is Tauri's own command (`plugin:webview|print`), refused unless the capability allows
/// it: printing did nothing there. The other window commands stay refused.
#[test]
fn the_window_may_print_and_nothing_else_of_the_web_view() {
    use tauri::test::{get_ipc_response, mock_builder, INVOKE_KEY};
    let app = mock_builder().build(crate::context()).unwrap();
    let window = tauri::WebviewWindowBuilder::new(&app, "main", Default::default())
        .build()
        .unwrap();
    let ask = |command: &str| {
        let url = if cfg!(windows) {
            "http://tauri.localhost"
        } else {
            "tauri://localhost"
        };
        let request = tauri::webview::InvokeRequest {
            cmd: command.into(),
            callback: tauri::ipc::CallbackFn(0),
            error: tauri::ipc::CallbackFn(1),
            url: url.parse().unwrap(),
            body: tauri::ipc::InvokeBody::default(),
            headers: Default::default(),
            invoke_key: INVOKE_KEY.to_string(),
        };
        get_ipc_response(&window, request).map(|_| ())
    };
    assert_eq!(ask("plugin:webview|print"), Ok(()));
    let refused = ask("plugin:webview|webview_close").unwrap_err().to_string();
    assert!(refused.contains("not allowed"), "{refused}");
}

/// A state with one listed PDF, shared with the queue's thread as the app shares its managed state.
fn shared_state(dir: &Path) -> (std::sync::Arc<AppState>, String) {
    let file = dir.join("A.pdf");
    std::fs::write(&file, b"%PDF-1.7 a").unwrap();
    let file = file.to_string_lossy().into_owned();
    let state = std::sync::Arc::new(AppState::new(Store::new(&dir.join("data")).unwrap()));
    state.store().remember(&file).unwrap();
    (state, file)
}

/// The close request as lib.rs makes it: `decide_close` on the queue, its answer sent back here.
fn request_close(
    state: &std::sync::Arc<AppState>,
    queue: &Fifo,
) -> (bool, std::sync::mpsc::Receiver<Option<CloseQuestion>>) {
    let (sender, answer) = std::sync::mpsc::channel();
    let on_queue = state.clone();
    let close = close_requested(
        state,
        queue,
        Job::task(move || {
            let _ = sender.send(decide_close(&on_queue));
        }),
    );
    (close, answer)
}

#[test]
fn a_close_while_the_queue_is_busy_still_sees_the_edit_the_window_reported_before_it() {
    // The window began editing (setDocument edited=true) while a long save was running; the report waits behind
    // the save. A close request now must not read the document before that report has been handled.
    let dir = tempfile::tempdir().unwrap();
    let (state, file) = shared_state(dir.path());
    set_document(&state, &json!(file), &json!(false), &json!(0));
    let queue = Fifo::start("test-close");
    let (go, release) = std::sync::mpsc::channel::<()>();
    queue.push(Job::task(move || {
        let _ = release.recv_timeout(std::time::Duration::from_secs(10)); // a slow save
    }));
    let reported = state.clone();
    let edited = file.clone();
    queue.push(Job::task(move || {
        set_document(&reported, &json!(edited), &json!(true), &json!(0));
    }));
    assert!(!state.document().edited, "the report is still waiting on the queue");

    let (close, answer) = request_close(&state, &queue);
    assert!(!close, "held: the question is decided on the queue");
    let (again, second) = request_close(&state, &queue);
    assert!(!again, "a second close while deciding is held too");
    go.send(()).unwrap();
    assert_eq!(
        answer.recv_timeout(std::time::Duration::from_secs(10)).unwrap(),
        Some(CloseQuestion::Save),
        "asked about the unsaved changes"
    );
    assert!(
        second.recv_timeout(std::time::Duration::from_millis(200)).is_err(),
        "and asked once"
    );
    assert!(state.asking.load(Ordering::SeqCst), "the question is on screen");
    assert!(!state.take_close_pass(), "nothing lets a close through");
}

#[test]
fn with_nothing_to_ask_the_queue_lets_exactly_the_next_close_through() {
    let dir = tempfile::tempdir().unwrap();
    let (state, file) = shared_state(dir.path());
    set_document(&state, &json!(file), &json!(false), &json!(0));
    let queue = Fifo::start("test-close");
    let (close, answer) = request_close(&state, &queue);
    assert!(!close);
    assert_eq!(answer.recv_timeout(std::time::Duration::from_secs(10)).unwrap(), None);
    assert!(!state.asking.load(Ordering::SeqCst));
    assert!(
        request_close(&state, &queue).0,
        "the close the queue makes goes through"
    );
    let (close, answer) = request_close(&state, &queue);
    assert!(!close, "the pass is used once: a later close is decided again");
    assert_eq!(answer.recv_timeout(std::time::Duration::from_secs(10)).unwrap(), None);
}

#[test]
fn after_close_now_the_window_closes_without_waiting_for_the_queue() {
    let dir = tempfile::tempdir().unwrap();
    let (state, file) = shared_state(dir.path());
    set_document(&state, &json!(file), &json!(true), &json!(0));
    close_now(&state);
    let queue = Fifo::start("test-close");
    let (close, answer) = request_close(&state, &queue);
    assert!(close);
    assert!(
        answer.recv_timeout(std::time::Duration::from_millis(200)).is_err(),
        "nothing queued"
    );
}

#[test]
fn the_window_may_load_only_the_apps_own_pages() {
    let url = |u: &str| tauri::Url::parse(u).unwrap();
    for windows in [false, true] {
        let own = if windows {
            "http://tauri.localhost/index.html"
        } else {
            "tauri://localhost/index.html"
        };
        assert!(may_navigate(&url(own), windows), "{own}");
        assert!(
            may_navigate(&url(&format!("{own}#reader")), windows),
            "{own}: a fragment"
        );
        for other in [
            "https://example.com/",
            "http://localhost/index.html",
            "http://tauri.localhost.example.com/",
            "http://tauri.localhost:8080/",
            "http://evil@tauri.localhost/",
            "tauri://localhost.example.com/",
            "tauri://localhost:1/",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,hi",
            "blob:tauri://localhost/1",
            "about:blank",
            "ipc://localhost/call",
        ] {
            assert!(!may_navigate(&url(other), windows), "{other} (windows {windows})");
        }
    }
    assert!(
        may_navigate(&url("https://tauri.localhost/"), true),
        "Windows with https"
    );
    assert!(!may_navigate(&url("tauri://localhost/"), true), "not Windows' address");
    assert!(
        !may_navigate(&url("http://tauri.localhost/"), false),
        "not Linux's address"
    );
}

#[test]
fn the_app_may_quit_at_once_only_when_nothing_would_be_lost() {
    // Quit in the Dock's menu and logging out don't close the window (mac.rs).
    let dir = tempfile::tempdir().unwrap();
    let (state, file) = shared_state(dir.path());
    set_document(&state, &json!(file), &json!(false), &json!(0));
    assert!(may_quit(&state, true));
    assert!(!may_quit(&state, false), "an edit may still be on its way");
    set_document(&state, &json!(file), &json!(true), &json!(0));
    assert!(!may_quit(&state, true), "unsaved changes");
    set_document(&state, &json!(file), &json!(false), &json!(2));
    assert!(!may_quit(&state, true), "redactions not applied");
    close_now(&state);
    assert!(may_quit(&state, false), "the user has answered");
}

#[test]
fn the_queue_knows_when_it_has_nothing_left() {
    let queue = Fifo::start("test-idle");
    assert!(queue.idle());
    let (go, wait) = std::sync::mpsc::channel::<()>();
    queue.push(Job::task(move || {
        let _ = wait.recv();
        panic!("a job that fails counts as done too");
    }));
    assert!(!queue.idle());
    go.send(()).unwrap();
    let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while !queue.idle() && std::time::Instant::now() < end {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert!(queue.idle());
}

#[test]
fn an_appimage_looks_for_its_files_in_the_folder_it_was_started_in() {
    let dir = tempfile::tempdir().unwrap();
    let start = |appimage: bool, folder: &Path| {
        folder_of_start(|name| match name {
            "APPDIR" => appimage.then(|| "/tmp/.mount_PDFounAbC".into()),
            "OWD" => Some(folder.into()),
            _ => None,
        })
    };
    assert_eq!(start(true, dir.path()).as_deref(), Some(dir.path()));
    assert_eq!(start(false, dir.path()), None, "no AppImage");
    assert_eq!(start(true, &dir.path().join("gone")), None);
}

#[cfg(target_os = "linux")]
#[test]
fn only_the_theme_an_appimage_sets_by_itself_gives_way_to_the_apps_appearance() {
    let fixed = |set: &[&str]| theme_is_fixed(|name| set.contains(&name).then(|| "Adwaita:light".into()));
    assert!(fixed(&["APPDIR", "GTK_THEME"]));
    assert!(!fixed(&["GTK_THEME"]), "the user's own, with the .deb");
    assert!(
        !fixed(&["APPDIR", "GTK_THEME", "APPIMAGE_GTK_THEME"]),
        "the user's own, with the AppImage"
    );
    assert!(!fixed(&["APPDIR"]));
}

#[test]
fn the_page_starts_in_the_appearance_the_window_has() {
    use crate::store::Appearance;
    assert!(first_look(Appearance::Dark).contains("root.dataset.theme = 'dark';"));
    assert!(first_look(Appearance::Light).contains("root.dataset.theme = 'light';"));
    assert!(first_look(Appearance::System)
        .contains("matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'"));
}
