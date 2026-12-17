use super::*;
use crate::commands::{set_document, AppState};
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
    assert_eq!(r.message(), "Apply the redactions?");
    assert_eq!(r.labels(), ["Apply", "Discard", "Cancel"]);
    assert_eq!(close_action(r, 0), Send("redactionsOnClose", json!("apply")));
    assert_eq!(close_action(r, 1), Send("redactionsOnClose", json!("discard")));
    assert_eq!(close_action(r, 2), Stay);
    let s = CloseQuestion::Save;
    assert!(s.message().starts_with("Do you want to save the changes you made?"));
    assert!(s
        .message()
        .contains("Your changes will be lost if you don’t save them."));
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
fn only_existing_pdfs_on_the_command_line_are_opened() {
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
    let found = pdfs_from_argv(&argv, dir.path());
    let expected = resolve(&pdf).to_string_lossy().into_owned();
    assert_eq!(
        found,
        vec![expected.clone(), expected],
        "the program itself is skipped; relative to cwd"
    );
    assert!(pdfs_from_argv(&argv[..1], dir.path()).is_empty());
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
    let context = crate::context();
    let guide = context.assets().get(&"welcome.pdf".into()).expect("out/ui/welcome.pdf");
    assert!(guide.starts_with(b"%PDF-"));
}
