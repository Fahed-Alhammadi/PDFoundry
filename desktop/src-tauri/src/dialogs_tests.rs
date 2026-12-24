use super::*;
use crate::commands::AppState;
use crate::store::Store;
use std::path::PathBuf;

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
    fn file(&self, name: &str, contents: &[u8]) -> PathBuf {
        let path = self.desk.join(name);
        std::fs::write(&path, contents).unwrap();
        path
    }
}

/// Splits a packed answer (commands::pack) into its JSON value and its byte fields.
fn unpack(answer: &[u8]) -> (Value, Vec<Vec<u8>>) {
    let length = u32::from_le_bytes(answer[..4].try_into().unwrap()) as usize;
    let header: Value = serde_json::from_slice(&answer[4..4 + length]).unwrap();
    let mut at = 4 + length;
    let mut blobs = Vec::new();
    for size in header["sizes"].as_array().unwrap() {
        let size = size.as_u64().unwrap() as usize;
        blobs.push(answer[at..at + size].to_vec());
        at += size;
    }
    (header["value"].clone(), blobs)
}

#[test]
fn every_dialog_has_the_electron_apps_title_and_filters() {
    let open = pick_question("openDialog", &json!([])).unwrap();
    assert_eq!((open.title.as_str(), &open.kind), ("Open PDF", &Kind::OpenFiles));
    assert_eq!(open.filters, vec![PDFS]);
    assert_eq!(PDFS.name, "PDF documents");
    assert_eq!(PDFS.extensions, &["pdf"]);

    let extract = pick_question("pickPdf", &json!([])).unwrap();
    assert_eq!((extract.title.as_str(), &extract.kind), ("Open PDF", &Kind::OpenFile));
    assert_eq!(
        pick_question("pickPdf", &json!(["Split PDF"])).unwrap().title,
        "Split PDF"
    );

    let folder = pick_question("pickFolder", &json!([])).unwrap();
    assert_eq!(
        (folder.title.as_str(), &folder.kind),
        ("Choose a Folder", &Kind::Folder)
    );
    let pictures = pick_question("pickFolder", &json!(["Choose a Folder for the Pictures"])).unwrap();
    assert_eq!(pictures.title, "Choose a Folder for the Pictures");
    assert!(folder.filters.is_empty());

    let images = pick_question("pickImages", &json!([])).unwrap();
    assert_eq!(
        (images.title.as_str(), &images.kind),
        ("Create from images", &Kind::OpenFiles)
    );
    assert_eq!(images.filters[0].extensions, &["png", "jpg", "jpeg"]);

    let signature = pick_question("pickSignatureImage", &json!([])).unwrap();
    assert_eq!(signature.title, "Choose an Image of Your Signature");
    assert_eq!(signature.kind, Kind::OpenFile);
    assert_eq!(signature.filters[0].extensions, &["png", "jpg", "jpeg", "webp"]);

    for name in ["openPaths", "read", "devCreate", ""] {
        assert!(pick_question(name, &json!([])).is_none(), "{name}");
    }
}

#[test]
fn save_as_starts_beside_the_source_when_its_folder_is_there_else_in_documents() {
    let documents = Path::new("/home/me/Documents");
    let there = |p: &Path| p == Path::new("/work/contracts");
    let beside = save_question(
        &json!(" Lease.pdf "),
        &json!("/work/contracts/Lease.pdf"),
        documents,
        there,
    );
    assert_eq!(beside.title, "Save As");
    assert_eq!(beside.filters, vec![PDFS]);
    assert_eq!(
        beside.kind,
        Kind::Save {
            directory: PathBuf::from("/work/contracts"),
            file_name: "Lease.pdf".into()
        }
    );
    let gone = save_question(&json!("Merged document"), &json!("/gone/A.pdf"), documents, there);
    assert_eq!(
        gone.kind,
        Kind::Save {
            directory: documents.to_path_buf(),
            file_name: "Merged document.pdf".into()
        }
    );
    let none = save_question(&json!("Images"), &Value::Null, documents, |_| true);
    assert!(matches!(none.kind, Kind::Save { directory, .. } if directory == documents));
}

#[test]
fn the_self_test_can_answer_the_save_pick_folder_and_image_dialogs_only() {
    let key = |name: &str| pick_question(name, &json!([])).unwrap().dev_key();
    assert_eq!(key("pickPdf"), Some("pick"));
    assert_eq!(key("pickFolder"), Some("folder"));
    assert_eq!(key("pickSignatureImage"), Some("image"));
    assert_eq!(key("openDialog"), None);
    assert_eq!(key("pickImages"), None);
    let save = save_question(&json!("x"), &Value::Null, Path::new("/d"), |_| true);
    assert_eq!(save.dev_key(), Some("save"));
}

#[test]
fn opened_files_join_the_list_and_a_cancelled_open_opens_nothing() {
    let t = fixture();
    let a = t.file("A.pdf", b"%PDF-1.7 a");
    let (value, blobs) = unpack(&answer_pick(&t.state, "openDialog", &[a.clone(), a.clone()]).unwrap());
    assert_eq!(
        value,
        json!({ "opened": [resolve(&a).to_string_lossy()], "errors": [] })
    );
    assert!(blobs.is_empty());
    assert!(t.state.store().knows(&a.to_string_lossy()));
    let (cancelled, _) = unpack(&answer_pick(&t.state, "openDialog", &[]).unwrap());
    assert_eq!(cancelled, json!({ "opened": [], "errors": [] }));
}

#[test]
fn extract_reads_the_picked_pdf_once_without_listing_it() {
    let t = fixture();
    let a = t.file("Source.pdf", b"%PDF-1.7 source");
    let (value, blobs) = unpack(&answer_pick(&t.state, "pickPdf", std::slice::from_ref(&a)).unwrap());
    assert_eq!(value["path"], json!(a.to_string_lossy()));
    assert_eq!(value["name"], "Source.pdf");
    assert_eq!(value["bytes"], json!({ "$bytes": 0 }));
    assert_eq!(blobs, vec![b"%PDF-1.7 source".to_vec()]);
    assert!(
        !t.state.store().knows(&a.to_string_lossy()),
        "not added to the recent list"
    );
    let text = t.file("notes.pdf", b"plain");
    assert!(answer_pick(&t.state, "pickPdf", &[text]).is_err());
    assert_eq!(unpack(&answer_pick(&t.state, "pickPdf", &[]).unwrap()).0, Value::Null);
}

#[test]
fn a_picked_folder_is_remembered_so_splits_parts_may_go_there() {
    let t = fixture();
    let folder = t.desk.join("Parts");
    std::fs::create_dir(&folder).unwrap();
    let folder_text = folder.to_string_lossy().into_owned();
    assert!(
        t.state.picked_folder(&json!(folder_text)).is_err(),
        "not before it is picked"
    );
    let (value, _) = unpack(&answer_pick(&t.state, "pickFolder", std::slice::from_ref(&folder)).unwrap());
    assert_eq!(value, json!(resolve(&folder).to_string_lossy()));
    assert_eq!(t.state.picked_folder(&json!(folder_text)).unwrap(), resolve(&folder));
    assert_eq!(
        unpack(&answer_pick(&t.state, "pickFolder", &[]).unwrap()).0,
        Value::Null
    );
}

#[test]
fn images_come_with_their_name_type_and_bytes_and_one_that_cannot_be_read_is_named() {
    let t = fixture();
    let png = t.file("Scan 1.PNG", b"png bytes");
    let jpg = t.file("photo.jpeg", b"jpeg bytes");
    let gone = t.desk.join("gone.png");
    let (value, blobs) = unpack(&answer_pick(&t.state, "pickImages", &[png, gone, jpg]).unwrap());
    assert_eq!(
        value,
        json!({
            "images": [
                { "name": "Scan 1", "file": "Scan 1.PNG", "type": "png", "bytes": { "$bytes": 0 } },
                { "name": "photo", "file": "photo.jpeg", "type": "jpeg", "bytes": { "$bytes": 1 } },
            ],
            "failed": ["gone.png"],
        })
    );
    assert_eq!(blobs, vec![b"png bytes".to_vec(), b"jpeg bytes".to_vec()]);
    let none = json!({ "images": [], "failed": [] });
    assert_eq!(unpack(&answer_pick(&t.state, "pickImages", &[]).unwrap()).0, none);
}

#[test]
fn a_signature_image_is_read_once_and_one_over_50_mb_is_refused() {
    let t = fixture();
    let image = t.file("Signature.webp", b"webp bytes");
    let (value, blobs) = unpack(&answer_pick(&t.state, "pickSignatureImage", &[image]).unwrap());
    assert_eq!(value, json!({ "name": "Signature.webp", "bytes": { "$bytes": 0 } }));
    assert_eq!(blobs, vec![b"webp bytes".to_vec()]);
    let big = t.desk.join("big.png");
    std::fs::File::create(&big)
        .unwrap()
        .set_len(MAX_SIGNATURE_IMAGE + 1)
        .unwrap();
    assert_eq!(
        answer_pick(&t.state, "pickSignatureImage", &[big]),
        Err("This image could not be opened.".to_string())
    );
    assert_eq!(
        answer_pick(&t.state, "pickSignatureImage", &[t.desk.join("gone.png")]),
        Err("This image could not be opened.".to_string())
    );
    assert_eq!(
        unpack(&answer_pick(&t.state, "pickSignatureImage", &[]).unwrap()).0,
        Value::Null
    );
}

#[test]
fn only_dialog_calls_can_be_answered() {
    let t = fixture();
    let a = t.file("A.pdf", b"%PDF-1.7 a");
    assert_eq!(
        answer_pick(&t.state, "openPaths", std::slice::from_ref(&a)),
        Err("Not allowed.".to_string())
    );
    assert!(!t.state.store().knows(&a.to_string_lossy()));
}

#[test]
fn the_chosen_button_is_read_from_custom_labels_or_the_platforms_own_answers() {
    let labels = ["Save", "Don’t Save", "Cancel"];
    let custom = |s: &str| MessageDialogResult::Custom(s.into());
    assert_eq!(choice(&custom("Save"), &labels), 0);
    assert_eq!(choice(&custom("Don’t Save"), &labels), 1);
    assert_eq!(choice(&custom("Cancel"), &labels), 2);
    assert_eq!(choice(&MessageDialogResult::Yes, &labels), 0);
    assert_eq!(choice(&MessageDialogResult::No, &labels), 1);
    assert_eq!(choice(&MessageDialogResult::Cancel, &labels), 2, "dismissed is Cancel");
    assert_eq!(choice(&MessageDialogResult::Ok, &labels), 2);
    assert_eq!(choice(&custom("Something else"), &labels), 2);
}

#[test]
fn a_dialog_that_is_never_shown_still_answers_once_with_its_fallback() {
    let (tx, rx) = std::sync::mpsc::channel();
    let sent = tx.clone();
    Reply::new(move |v: usize| sent.send(v).unwrap(), 2).send(0);
    let dropped = tx.clone();
    drop(Reply::new(move |v: usize| dropped.send(v).unwrap(), 2));
    let failed = tx.clone();
    let paths: Reply<Result<Vec<PathBuf>, String>> = Reply::new(
        move |v| failed.send(if v.is_err() { 9 } else { 8 }).unwrap(),
        Err(NOT_SHOWN.into()),
    );
    drop(paths);
    drop(tx);
    assert_eq!(
        rx.iter().collect::<Vec<_>>(),
        vec![0, 2, 9],
        "answered once each; dropped = fallback"
    );
}
