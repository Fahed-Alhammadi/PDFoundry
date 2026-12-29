// The store's tests: every case of the Electron app's test/store.test.ts, with the same expectations, plus the rules
// that file covered only through the self-test (keep lists, ".pdf" added, the 60-file cap, parts, signature kinds).
use super::*;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

fn pdf(body: &str) -> String {
    format!("%PDF-1.7\n{body}")
}

fn text(path: &Path) -> String {
    fs::read_to_string(path).unwrap()
}

fn names(dir: &Path) -> Vec<String> {
    let mut list: Vec<String> = fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    list.sort();
    list
}

fn s(path: &Path) -> String {
    path.to_str().unwrap().to_string()
}

struct Setup {
    _root: tempfile::TempDir,
    root: PathBuf,
    desk: PathBuf,
    store: Store,
}

impl Setup {
    fn new() -> Setup {
        let dir = tempfile::Builder::new().prefix("pdfoundry-store-").tempdir().unwrap();
        let root = dir.path().to_path_buf();
        let desk = root.join("Desk");
        fs::create_dir(&desk).unwrap();
        let store = Store::new(&root.join("data")).unwrap();
        Setup {
            _root: dir,
            root,
            desk,
            store,
        }
    }

    fn file(&self, name: &str, body: &str) -> String {
        let path = self.desk.join(name);
        fs::write(&path, pdf(body)).unwrap();
        s(&path)
    }

    /// The same data folder, as the next run of the app sees it.
    fn restart(&self) -> Store {
        Store::new(&self.root.join("data")).unwrap()
    }
}

fn set_modified(path: &str, when: SystemTime) {
    fs::File::options()
        .write(true)
        .open(path)
        .unwrap()
        .set_modified(when)
        .unwrap();
}

#[test]
fn opening_a_file_lists_it_where_it_is_and_copies_nothing() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "one");
    assert_eq!(t.store.remember(&report).unwrap(), report);
    t.store.remember(&report).unwrap(); // opening it again
    let recent = t.store.recent();
    let listed: Vec<(String, String, String)> = recent
        .iter()
        .map(|f| (f.path.clone(), f.name.clone(), f.folder.clone()))
        .collect();
    assert_eq!(listed, vec![(report.clone(), "Report.pdf".to_string(), s(&t.desk))]);
    assert!(
        names(t.store.own_folder()).is_empty(),
        "nothing is copied into the app folder"
    );
    assert_eq!(names(&t.desk), vec!["Report.pdf"]);
}

#[test]
fn save_writes_back_to_the_same_file_and_leaves_no_stray_files_beside_it() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.save(&report, pdf("signed").as_bytes(), false).unwrap();
    assert_eq!(text(Path::new(&report)), pdf("signed"));
    assert_eq!(t.store.read(&report).unwrap(), pdf("signed").as_bytes());
    assert_eq!(names(&t.desk), vec!["Report.pdf"]);
}

#[test]
fn save_as_writes_a_new_file_keeps_the_original_and_lists_the_new_one_first() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    let copy = t
        .store
        .save_new(&s(&t.desk.join("Report signed")), pdf("signed").as_bytes(), &[])
        .unwrap();
    assert_eq!(
        copy,
        s(&t.desk.join("Report signed.pdf")),
        ".pdf is added when it is missing"
    );
    assert_eq!(text(Path::new(&report)), pdf("original"));
    assert_eq!(text(Path::new(&copy)), pdf("signed"));
    let listed: Vec<String> = t.store.recent().into_iter().map(|f| f.name).collect();
    assert_eq!(listed, vec!["Report signed.pdf", "Report.pdf"]);
}

#[test]
fn the_window_can_read_and_save_only_files_the_user_opened() {
    let mut t = Setup::new();
    let secret = t.file("Secret.pdf", "not opened");
    assert!(t.store.read(&secret).unwrap_err().contains("not open in PDFoundry"));
    assert!(t
        .store
        .save(&secret, pdf("overwritten").as_bytes(), false)
        .unwrap_err()
        .contains("not open in PDFoundry"));
    let settings = s(&t.root.join("data").join("settings.json"));
    assert!(t.store.read(&settings).unwrap_err().contains("not open in PDFoundry"));
    assert!(t.store.open(&secret).unwrap_err().contains("not open in PDFoundry"));
    assert_eq!(text(Path::new(&secret)), pdf("not opened"));
    assert!(!t.store.knows(&secret));
}

#[test]
fn files_that_are_not_pdfs_are_refused() {
    let mut t = Setup::new();
    let notes = t.desk.join("notes.pdf");
    fs::write(&notes, "plain text").unwrap();
    assert!(t.store.remember(&s(&notes)).unwrap_err().contains("not a PDF"));
    assert_eq!(
        t.store.remember(&s(&t.desk.join("missing.pdf"))).unwrap_err(),
        "missing.pdf could not be found."
    );
    assert!(t.store.recent().is_empty());
}

#[test]
fn removing_a_file_from_the_list_or_clearing_the_list_never_deletes_the_file() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    let b = t.file("B.pdf", "b");
    t.store.remember(&a).unwrap();
    t.store.remember(&b).unwrap();
    t.store.forget(&a).unwrap();
    let listed: Vec<String> = t.store.recent().into_iter().map(|f| f.name).collect();
    assert_eq!(listed, vec!["B.pdf"]);
    assert!(
        t.store.read(&a).unwrap_err().contains("not open"),
        "a forgotten file can no longer be read by the window"
    );
    t.store.clear_recent().unwrap();
    assert!(t.store.recent().is_empty());
    assert!(Path::new(&a).exists() && Path::new(&b).exists());
}

#[test]
fn a_file_that_was_moved_or_deleted_simply_drops_off_the_list() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    t.store.remember(&a).unwrap();
    fs::remove_file(&a).unwrap();
    assert!(t.store.recent().is_empty());
}

/// Settings › Clear list, or Remove from this list, while a document is open: it was on screen with unsaved changes
/// that could not be saved any more, and nothing of it was kept for a crash.
#[test]
fn the_open_document_can_still_be_saved_and_recovered_when_it_is_taken_off_the_list() {
    let clear: fn(&mut Store, &str) = |store, _| store.clear_recent().unwrap();
    let forget: fn(&mut Store, &str) = |store, file| store.forget(file).unwrap();
    for take_off in [clear, forget] {
        let mut t = Setup::new();
        let lease = t.file("Lease.pdf", "original");
        t.store.remember(&lease).unwrap();
        t.store.open(&lease).unwrap();
        t.store.set_current(Some(&lease));
        take_off(&mut t.store, &lease);
        assert!(t.store.recent().is_empty());
        t.store.set_current(Some(&lease)); // reported again with every edit
        t.store.write_recovery(&lease, pdf("signed").as_bytes(), true).unwrap();
        assert_eq!(t.store.recoveries().len(), 1);
        fs::write(&lease, pdf("changed elsewhere")).unwrap();
        assert_eq!(
            t.store.save(&lease, pdf("signed").as_bytes(), false).unwrap(),
            SaveResult::Changed,
            "Save still knows what was opened"
        );
        assert_eq!(
            t.store.save(&lease, pdf("signed").as_bytes(), true).unwrap(),
            SaveResult::Saved
        );
        assert_eq!(text(Path::new(&lease)), pdf("signed"));
        t.store.set_current(None);
        assert!(!t.store.knows(&lease), "closed: it is like any other file again");
    }
}

#[test]
fn a_full_disk_never_empties_the_list_the_pins_or_the_settings() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    let b = t.file("B.pdf", "b");
    t.store.remember(&a).unwrap();
    t.store.pin(&a).unwrap();
    t.store.update(|s| s.auto_update = false).unwrap();
    trace::failing("write", || {
        assert!(t.store.remember(&b).is_err());
        assert!(t.store.unpin(&a).is_err());
        assert!(t.store.update(|s| s.appearance = Appearance::Dark).is_err());
    });
    let mut after = t.restart();
    let recent = after.recent();
    assert_eq!(
        (recent.len(), recent[0].path.as_str(), recent[0].pin),
        (1, a.as_str(), 0)
    );
    assert!(!after.settings().auto_update);
}

#[cfg(unix)]
#[test]
fn a_file_marked_read_only_is_never_replaced() {
    use std::os::unix::fs::PermissionsExt;
    let mut t = Setup::new();
    let signed = t.file("Signed.pdf", "signed contract");
    t.store.remember(&signed).unwrap();
    t.store.open(&signed).unwrap();
    fs::set_permissions(&signed, fs::Permissions::from_mode(0o444)).unwrap();
    if fs::File::options().write(true).open(&signed).is_ok() {
        return; // run as root, who may write every file
    }
    let refused = Err("This file cannot be changed here. Use Save As to save it somewhere else.".to_string());
    assert_eq!(t.store.save(&signed, pdf("mine").as_bytes(), false), refused);
    assert_eq!(t.store.save(&signed, pdf("mine").as_bytes(), true), refused);
    assert_eq!(text(Path::new(&signed)), pdf("signed contract"));
    assert_eq!(names(&t.desk), vec!["Signed.pdf"]);
}

/// Finder tags are an extended attribute; Linux file managers keep theirs as `user.*`.
#[cfg(any(target_os = "macos", target_os = "linux"))]
#[test]
fn a_save_keeps_the_files_tags() {
    let mut t = Setup::new();
    let invoice = t.file("Invoice.pdf", "original");
    let (name, value) = if cfg!(target_os = "macos") {
        ("com.apple.metadata:_kMDItemUserTags", "Red\n6")
    } else {
        ("user.xdg.tags", "Red")
    };
    if !set_attribute(&invoice, name, value) {
        return; // the disk the tests run on keeps none
    }
    t.store.remember(&invoice).unwrap();
    t.store.open(&invoice).unwrap();
    t.store.save(&invoice, pdf("paid").as_bytes(), false).unwrap();
    assert_eq!(text(Path::new(&invoice)), pdf("paid"));
    assert_eq!(attribute(&invoice, name).as_deref(), Some(value));
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
fn set_attribute(file: &str, name: &str, value: &str) -> bool {
    let (file, name) = (
        std::ffi::CString::new(file).unwrap(),
        std::ffi::CString::new(name).unwrap(),
    );
    // SAFETY: the strings end with a zero byte and the value is as long as said.
    unsafe {
        #[cfg(target_os = "macos")]
        let result = libc::setxattr(file.as_ptr(), name.as_ptr(), value.as_ptr().cast(), value.len(), 0, 0);
        #[cfg(target_os = "linux")]
        let result = libc::setxattr(file.as_ptr(), name.as_ptr(), value.as_ptr().cast(), value.len(), 0);
        result == 0
    }
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
fn attribute(file: &str, name: &str) -> Option<String> {
    let (file, name) = (
        std::ffi::CString::new(file).unwrap(),
        std::ffi::CString::new(name).unwrap(),
    );
    let mut value = vec![0u8; 256];
    // SAFETY: as above; the buffer is as long as said.
    let read = unsafe {
        #[cfg(target_os = "macos")]
        let read = libc::getxattr(file.as_ptr(), name.as_ptr(), value.as_mut_ptr().cast(), 256, 0, 0);
        #[cfg(target_os = "linux")]
        let read = libc::getxattr(file.as_ptr(), name.as_ptr(), value.as_mut_ptr().cast(), 256);
        read
    };
    value.truncate(usize::try_from(read).ok()?);
    String::from_utf8(value).ok()
}

#[cfg(any(target_os = "macos", windows))]
#[test]
fn a_save_keeps_the_date_the_file_was_created() {
    #[cfg(target_os = "macos")]
    use std::os::macos::fs::FileTimesExt;
    #[cfg(windows)]
    use std::os::windows::fs::FileTimesExt;
    let mut t = Setup::new();
    let old = t.file("Old.pdf", "original");
    let created = SystemTime::UNIX_EPOCH + Duration::from_secs(1_500_000_000);
    let file = fs::File::options().write(true).open(&old).unwrap();
    file.set_times(fs::FileTimes::new().set_created(created)).unwrap();
    drop(file);
    t.store.remember(&old).unwrap();
    t.store.open(&old).unwrap();
    t.store.save(&old, pdf("new").as_bytes(), false).unwrap();
    let meta = fs::metadata(&old).unwrap();
    assert_eq!(meta.created().unwrap(), created);
    assert!(meta.modified().unwrap() > created);
}

#[test]
fn open_recent_hears_of_every_change_to_the_list_once() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    let b = t.file("B.pdf", "b");
    assert_eq!(t.store.take_listed(10), Some(vec![]), "the first time it is asked");
    t.store.remember(&a).unwrap();
    t.store.remember(&b).unwrap();
    assert_eq!(t.store.take_listed(1), Some(vec![b]));
    assert_eq!(t.store.take_listed(1), None);
    t.store.clear_recent().unwrap();
    assert_eq!(t.store.take_listed(10), Some(vec![]));
}

#[test]
fn the_windows_place_is_kept_and_a_broken_one_is_ignored() {
    let t = Setup::new();
    assert_eq!(t.store.place(), None);
    let place = Place {
        x: -1200.0,
        y: 40.5,
        width: 900.0,
        height: 700.0,
        maximized: true,
    };
    t.store.set_place(place).unwrap();
    assert_eq!(t.restart().place(), Some(place));
    fs::write(t.root.join("data").join("window.json"), "{").unwrap();
    assert_eq!(t.store.place(), None);
}

#[test]
fn suggested_names_are_cleaned() {
    assert_eq!(clean_name("../../etc/passwd"), "etc passwd");
    assert_eq!(clean_name("  Invoice.pdf "), "Invoice");
    assert_eq!(clean_name("a/b:c"), "a b c");
    assert_eq!(clean_name("..."), "Document");
    // Beyond the Electron cases: control characters, reserved characters, the length cap.
    assert_eq!(clean_name("x\u{0}y\tz*?\"<>|"), "x y z");
    assert_eq!(clean_name("Report.PDF"), "Report");
    assert_eq!(clean_name(""), "Document");
    assert_eq!(clean_name(&"a".repeat(300)).len(), 120);
    assert_eq!(clean_name(&format!("{}  b", "a".repeat(119))), "a".repeat(119));
}

#[test]
fn a_name_windows_keeps_for_itself_gets_an_underscore() {
    for (name, expected) in [
        ("CON", "CON_"),
        ("con.pdf", "con_"),
        ("NUL", "NUL_"),
        ("Com1", "Com1_"),
        ("LPT9.pdf", "LPT9_"),
        ("COM\u{b2}", "COM\u{b2}_"),
        ("aux.2026", "aux_.2026"),
        ("prn .x", "prn_ .x"),
        // Not one of them.
        ("Contract", "Contract"),
        ("COM10", "COM10"),
        ("COM", "COM"),
        ("My CON", "My CON"),
        ("CON_", "CON_"),
    ] {
        assert_eq!(clean_name(name), expected, "{name}");
    }
}

// Save safety (spec 2026-12-12 §1, §2): every write to the source first checks that the file is still the one that
// was opened; writes are durable; unsaved changes are kept in Recovery; pins survive restarts.

#[test]
fn save_checks_for_outside_changes_a_changed_file_is_never_written_over() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    fs::write(&report, pdf("changed elsewhere, and longer")).unwrap();
    assert_eq!(
        t.store.save(&report, pdf("mine").as_bytes(), false).unwrap(),
        SaveResult::Changed
    );
    assert_eq!(
        text(Path::new(&report)),
        pdf("changed elsewhere, and longer"),
        "nothing is written"
    );
}

#[test]
fn the_same_contents_with_a_new_date_is_no_conflict_new_contents_of_the_same_size_is_one() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    set_modified(&report, SystemTime::now() + Duration::from_secs(60)); // touched, not changed
    assert_eq!(t.store.check(&report), FileState::Unchanged);
    assert_eq!(
        t.store.save(&report, pdf("first save").as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
    // Changed elsewhere to contents of the same length: only the date and the contents tell.
    fs::write(&report, pdf("other save")).unwrap();
    set_modified(&report, SystemTime::now() + Duration::from_secs(120));
    assert_eq!(t.store.check(&report), FileState::Changed);
    assert_eq!(
        t.store.save(&report, pdf("second").as_bytes(), false).unwrap(),
        SaveResult::Changed
    );
    assert_eq!(text(Path::new(&report)), pdf("other save"));
}

#[test]
fn an_edit_elsewhere_that_keeps_the_size_and_the_date_is_still_a_conflict() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    let date = fs::metadata(&report).unwrap().modified().unwrap();
    // Another program writes contents of the same length and puts the old date back.
    fs::write(&report, pdf("ORIGINAL")).unwrap();
    set_modified(&report, date);
    assert_eq!(t.store.check(&report), FileState::Changed);
    assert_eq!(
        t.store.save(&report, pdf("mine").as_bytes(), false).unwrap(),
        SaveResult::Changed
    );
    assert_eq!(text(Path::new(&report)), pdf("ORIGINAL"), "the other version is kept");
}

#[test]
fn after_a_save_the_new_contents_are_the_baseline_so_the_next_save_goes_through() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    assert_eq!(
        t.store.save(&report, pdf("one").as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
    assert_eq!(
        t.store.save(&report, pdf("two").as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
    assert_eq!(text(Path::new(&report)), pdf("two"));
}

#[test]
fn replace_writes_over_the_other_version_and_takes_a_new_baseline_reload_takes_a_new_baseline() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    fs::write(&report, pdf("changed elsewhere")).unwrap();
    assert_eq!(
        t.store.save(&report, pdf("mine").as_bytes(), true).unwrap(),
        SaveResult::Saved
    );
    assert_eq!(text(Path::new(&report)), pdf("mine"));
    assert_eq!(t.store.check(&report), FileState::Unchanged);
    fs::write(&report, pdf("changed again")).unwrap();
    assert_eq!(t.store.open(&report).unwrap(), pdf("changed again").as_bytes());
    assert_eq!(
        t.store.save(&report, pdf("after reload").as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
}

#[test]
fn a_file_that_is_missing_at_save_time_is_not_written() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    fs::remove_file(&report).unwrap();
    assert_eq!(
        t.store.save(&report, pdf("mine").as_bytes(), false).unwrap(),
        SaveResult::Missing
    );
    assert!(!Path::new(&report).exists());
}

#[test]
fn reading_a_file_for_a_thumbnail_does_not_move_the_baseline() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    fs::write(&report, pdf("changed elsewhere")).unwrap();
    t.store.read(&report).unwrap(); // the recent list's picture
    assert_eq!(
        t.store.save(&report, pdf("mine").as_bytes(), false).unwrap(),
        SaveResult::Changed
    );
}

#[test]
fn writes_are_durable_exclusive_temp_file_fsync_before_rename_then_the_folder_the_mode_is_kept() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&report, fs::Permissions::from_mode(0o640)).unwrap();
    }
    t.store.remember(&report).unwrap();
    t.store.open(&report).unwrap();
    let log = trace::record(|| {
        t.store.save(&report, pdf("signed").as_bytes(), false).unwrap();
    });
    assert_eq!(text(Path::new(&report)), pdf("signed"));
    assert_eq!(
        log[0], "create exclusive",
        "the temporary file is new, never an existing one"
    );
    assert_eq!(log[1], "fsync", "the file is flushed before it replaces the old one");
    assert_eq!(log[2], "rename");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(log[3], "fsync folder", "then the folder");
        assert_eq!(
            fs::metadata(&report).unwrap().permissions().mode() & 0o777,
            0o640,
            "the file keeps its mode"
        );
        let fresh = t
            .store
            .save_new(&s(&t.desk.join("New.pdf")), pdf("new").as_bytes(), &[])
            .unwrap();
        let mode = |file: &Path| fs::metadata(file).unwrap().permissions().mode() & 0o777;
        let other = t.root.join("made by any other app");
        fs::write(&other, "x").unwrap();
        assert_eq!(
            mode(Path::new(&fresh)),
            mode(&other),
            "a new file is like any other new file"
        );
        assert_eq!(
            mode(&t.root.join("data").join("recent.json")),
            0o600,
            "the app's own files are private"
        );
    }
    assert!(names(&t.desk).iter().all(|f| !f.ends_with(".part")));
}

#[test]
fn a_file_with_a_long_name_can_be_saved() {
    // 244 bytes in 124 characters: valid everywhere, but with more added to it no longer on Linux.
    let t = Setup::new();
    let file = t.desk.join(format!("{}.pdf", "م".repeat(120)));
    fs::write(&file, pdf("before")).unwrap();
    write_file(&file, pdf("after").as_bytes()).unwrap();
    assert_eq!(text(&file), pdf("after"));
}

#[cfg(target_os = "macos")]
#[test]
fn a_disk_that_cannot_empty_its_cache_still_takes_a_save() {
    let t = Setup::new();
    let file = t.desk.join("On a network drive.pdf");
    trace::failing("full flush", || write_file(&file, pdf("kept").as_bytes())).unwrap();
    assert_eq!(text(&file), pdf("kept"));
    // Any other failure still stops the save.
    assert!(trace::failing("write", || write_file(&file, pdf("lost").as_bytes())).is_err());
    assert_eq!(text(&file), pdf("kept"));
}

#[test]
fn a_temporary_file_in_the_way_is_never_written_into() {
    // create_new: a file (or a planted link) with the temporary name makes the write fail, it is never followed.
    let t = Setup::new();
    let target = t.desk.join("Report.pdf");
    let partial = t.desk.join(".Report.pdf.fixed.part");
    fs::write(&partial, "someone else's").unwrap();
    assert!(write_file_at(&target, &partial, pdf("x").as_bytes(), 0o600).is_err());
    assert_eq!(text(&partial), "someone else's");
    assert!(!target.exists());
}

#[test]
fn recovery_keeps_unsaved_changes_of_the_open_document_until_they_are_saved_or_dropped() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.set_current(Some(&report));
    t.store
        .write_recovery(&report, pdf("unsaved edits").as_bytes(), true)
        .unwrap();
    let records = t.restart().recoveries(); // after a restart
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].path, report);
    assert_eq!(records[0].name, "Report.pdf");
    let (path, bytes) = t.store.take_recovery(&records[0].id).unwrap();
    assert_eq!(path, report);
    assert_eq!(bytes, pdf("unsaved edits").as_bytes());
    assert_eq!(text(Path::new(&report)), pdf("original"), "the source is not touched");
    t.store.drop_recovery(&report);
    assert!(t.store.recoveries().is_empty());
}

#[test]
fn recovery_is_written_only_for_the_document_open_in_the_window() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    let b = t.file("B.pdf", "b");
    t.store.remember(&a).unwrap();
    t.store.remember(&b).unwrap();
    t.store.set_current(Some(&a));
    assert!(t
        .store
        .write_recovery(&b, pdf("x").as_bytes(), true)
        .unwrap_err()
        .contains("not open"));
    assert!(t
        .store
        .take_recovery("../../settings")
        .unwrap_err()
        .contains("could not be found"));
    assert!(t.store.recoveries().is_empty());
}

#[test]
fn only_a_file_on_the_list_can_be_the_current_one() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    t.store.set_current(Some(&a)); // never opened
    assert!(t.store.write_recovery(&a, pdf("x").as_bytes(), true).is_err());
}

#[test]
fn the_page_last_read_is_kept_with_the_file_and_goes_with_it() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "one");
    t.store.set_page(&report, 4).unwrap();
    assert!(t.store.recent().is_empty(), "only for a file on the list");
    t.store.remember(&report).unwrap();
    assert_eq!(t.store.recent()[0].page, 0);
    t.store.set_page(&report, 4).unwrap();
    t.store.remember(&report).unwrap(); // opening it again
    assert_eq!(t.restart().recent()[0].page, 4);
    t.store.forget(&report).unwrap();
    t.store.remember(&report).unwrap();
    assert_eq!(t.store.recent()[0].page, 0);
    // A list written by an earlier version has no pages.
    let old = json!([{ "path": report, "opened": 1.0 }]).to_string();
    fs::write(t.root.join("data").join("recent.json"), old).unwrap();
    assert_eq!(t.restart().recent()[0].page, 0);
}

#[test]
fn pinned_files_come_first_in_the_order_pinned_survive_a_restart_and_drop_off_with_the_file() {
    let mut t = Setup::new();
    let a = t.file("A.pdf", "a");
    let b = t.file("B.pdf", "b");
    let c = t.file("C.pdf", "c");
    for f in [&a, &b, &c] {
        t.store.remember(f).unwrap();
    }
    t.store.pin(&b).unwrap();
    t.store.pin(&a).unwrap();
    let mut again = t.restart();
    let mut pinned: Vec<RecentFile> = again.recent().into_iter().filter(|f| f.pin >= 0).collect();
    pinned.sort_by_key(|f| f.pin);
    assert_eq!(
        pinned.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(),
        vec!["B.pdf", "A.pdf"]
    );
    let pin_of = |store: &mut Store, name: &str| store.recent().into_iter().find(|f| f.name == name).unwrap().pin;
    assert_eq!(pin_of(&mut again, "C.pdf"), -1);
    again.unpin(&b).unwrap();
    let pinned: Vec<String> = again
        .recent()
        .into_iter()
        .filter(|f| f.pin >= 0)
        .map(|f| f.name)
        .collect();
    assert_eq!(pinned, vec!["A.pdf"]);
    fs::remove_file(&a).unwrap();
    again.recent();
    fs::write(&a, pdf("a again")).unwrap();
    again.remember(&a).unwrap();
    assert_eq!(
        pin_of(&mut again, "A.pdf"),
        -1,
        "a pin of a file that disappeared is dropped"
    );
    again.pin(&c).unwrap();
    again.forget(&c).unwrap();
    again.remember(&c).unwrap();
    assert_eq!(
        pin_of(&mut again, "C.pdf"),
        -1,
        "removing a file from the list drops its pin"
    );
    assert!(again
        .pin(&s(&t.desk.join("Never opened.pdf")))
        .unwrap_err()
        .contains("not open"));
    assert!(
        Path::new(&b).exists() && Path::new(&c).exists(),
        "pinning never touches files"
    );
}

// Review fixes: a recovery record is never lost before the user answers, and recovered edits never overwrite a file
// changed since the crash.

#[test]
fn a_recovery_record_survives_opening_its_file_and_editing_it_again_does_not_overwrite_it_before_the_user_answers() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.set_current(Some(&report));
    t.store.open(&report).unwrap();
    t.store
        .write_recovery(&report, pdf("edits before the crash").as_bytes(), true)
        .unwrap();
    let mut after = t.restart(); // the next run
    after.open(&report).unwrap(); // opened (double-click) before the question is answered
    after.set_current(Some(&report));
    after.drop_recovery(&report); // e.g. the reader reports the freshly opened, unedited document
    after
        .write_recovery(&report, pdf("new edits").as_bytes(), true)
        .unwrap();
    let records = after.recoveries();
    assert_eq!(records.len(), 1, "the record is still there");
    assert_eq!(
        after.take_recovery(&records[0].id).unwrap().1,
        pdf("edits before the crash").as_bytes()
    );
    after.discard_recovery(&records[0].id);
    assert!(after.recoveries().is_empty());
}

#[test]
fn records_written_in_this_run_go_when_that_document_is_saved_or_dropped() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.set_current(Some(&report));
    t.store.open(&report).unwrap();
    t.store.write_recovery(&report, pdf("edits").as_bytes(), true).unwrap();
    t.store.save(&report, pdf("saved").as_bytes(), false).unwrap();
    assert!(t.store.recoveries().is_empty(), "Save removes it");
    t.store
        .write_recovery(&report, pdf("more edits").as_bytes(), true)
        .unwrap();
    t.store.drop_recovery(&report); // Don't Save
    assert!(t.store.recoveries().is_empty());
}

#[test]
fn recovered_edits_keep_the_baseline_from_before_the_crash_a_file_changed_since_then_is_a_conflict() {
    let mut t = Setup::new();
    let report = t.file("Report.pdf", "original");
    t.store.remember(&report).unwrap();
    t.store.set_current(Some(&report));
    t.store.open(&report).unwrap();
    t.store.write_recovery(&report, pdf("edits").as_bytes(), true).unwrap();
    fs::write(&report, pdf("changed by another app after the crash")).unwrap();
    let mut after = t.restart();
    let records = after.recoveries();
    after.take_recovery(&records[0].id).unwrap(); // Recover
    after.open(&report).unwrap(); // the reader reads the file to show the edits over it
    assert_eq!(
        after.save(&report, pdf("edits").as_bytes(), false).unwrap(),
        SaveResult::Changed
    );
    // Opening it again later (not as a recovery) takes the file as it is now.
    after.open(&report).unwrap();
    assert_eq!(
        after.save(&report, pdf("edits").as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
}

#[cfg(unix)]
#[test]
fn saving_over_a_link_to_a_pdf_writes_the_file_it_points_to_and_keeps_the_link() {
    let mut t = Setup::new();
    let real = t.file("Real.pdf", "original");
    let link = t.desk.join("Link.pdf");
    std::os::unix::fs::symlink(&real, &link).unwrap();
    let link = s(&link);
    t.store.remember(&link).unwrap();
    t.store.open(&link).unwrap();
    assert_eq!(
        t.store.save(&link, pdf("saved").as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
    assert!(
        fs::symlink_metadata(&link).unwrap().file_type().is_symlink(),
        "the link is still a link"
    );
    assert_eq!(text(Path::new(&real)), pdf("saved"));
    assert_eq!(
        t.store.save(&link, pdf("again").as_bytes(), false).unwrap(),
        SaveResult::Saved,
        "and the next save is no conflict"
    );
}

// Rules of the Electron store that its unit tests did not cover (the self-test did).

#[test]
fn save_as_never_replaces_a_file_it_is_made_from_or_the_open_document() {
    let mut t = Setup::new();
    let source = t.file("Source.pdf", "source");
    let err = t
        .store
        .save_new(&source, pdf("copy").as_bytes(), std::slice::from_ref(&source))
        .unwrap_err();
    assert!(err.contains("Choose another name"));
    assert_eq!(text(Path::new(&source)), pdf("source"));
    // Without ".pdf" the same file is still found (".pdf" is added first), and the case of the name does not matter
    // where the disk ignores it.
    let bare = s(&t.desk.join("Source"));
    assert!(t
        .store
        .save_new(&bare, pdf("copy").as_bytes(), std::slice::from_ref(&source))
        .is_err());
    if !cfg!(target_os = "linux") {
        let upper = s(&t.desk.join("SOURCE.pdf"));
        assert!(t
            .store
            .save_new(&upper, pdf("copy").as_bytes(), std::slice::from_ref(&source))
            .is_err());
    }
    assert_eq!(text(Path::new(&source)), pdf("source"));
}

#[test]
fn save_as_refuses_an_existing_file_when_pdf_had_to_be_added() {
    let mut t = Setup::new();
    let taken = t.file("Taken.pdf", "taken");
    let err = t
        .store
        .save_new(&s(&t.desk.join("Taken")), pdf("new").as_bytes(), &[])
        .unwrap_err();
    assert_eq!(err, "“Taken.pdf” already exists. Choose another name.");
    assert_eq!(text(Path::new(&taken)), pdf("taken"));
    // Typed with ".pdf": the save dialog already asked about replacing it.
    assert_eq!(t.store.save_new(&taken, pdf("new").as_bytes(), &[]).unwrap(), taken);
    assert_eq!(text(Path::new(&taken)), pdf("new"));
}

#[test]
fn the_list_keeps_60_files_plus_the_open_document_and_pinned_ones() {
    let mut t = Setup::new();
    let first = t.file("First.pdf", "first");
    let second = t.file("Second.pdf", "second");
    t.store.remember(&first).unwrap();
    t.store.remember(&second).unwrap();
    t.store.pin(&first).unwrap();
    t.store.set_current(Some(&second));
    for i in 0..70 {
        let f = t.file(&format!("F{i}.pdf"), "x");
        t.store.remember(&f).unwrap();
    }
    let recent = t.store.recent();
    assert_eq!(recent.len(), 62);
    assert!(t.store.knows(&first) && t.store.knows(&second));
    assert!(
        !t.store.knows(&s(&t.desk.join("F0.pdf"))),
        "the oldest unpinned files drop off"
    );
    assert!(t.store.knows(&s(&t.desk.join("F69.pdf"))));
    assert_eq!(recent.iter().find(|f| f.path == first).unwrap().pin, 0);
}

#[test]
fn parts_are_written_into_the_folder_numbered_when_asked_and_never_over_protected_files() {
    let mut t = Setup::new();
    let source = t.file("Book.pdf", "book");
    t.store.remember(&source).unwrap();
    let out = t.root.join("Parts");
    fs::create_dir(&out).unwrap();
    fs::write(out.join("Book (part 1).pdf"), "old").unwrap();
    let part = |name: &str, body: &'static str| Part {
        name: name.to_string(),
        bytes: body.as_bytes(),
    };

    assert_eq!(
        t.store
            .existing(&out, &["Book (part 1)".into(), "Book (part 2)".into()], "pdf")
            .unwrap(),
        vec!["Book (part 1)"]
    );
    assert_eq!(
        t.store.existing(&out, &[], "exe").unwrap_err(),
        "Files of that kind can’t be saved."
    );

    let written = t
        .store
        .save_parts(
            &out,
            &[part("Book (part 1)", "one"), part("Book (part 1)", "two")],
            true,
            &[],
            "pdf",
        )
        .unwrap();
    assert_eq!(
        written,
        vec![s(&out.join("Book (part 1) 2.pdf")), s(&out.join("Book (part 1) 3.pdf"))]
    );
    assert_eq!(text(&out.join("Book (part 1).pdf")), "old", "Keep Both never replaces");

    let replaced = t
        .store
        .save_parts(&out, &[part("Book (part 1)", "new")], false, &[], "pdf")
        .unwrap();
    assert_eq!(replaced, vec![s(&out.join("Book (part 1).pdf"))]);
    assert_eq!(text(&out.join("Book (part 1).pdf")), "new");
    assert!(!t.store.knows(&replaced[0]), "parts are not listed as recent");

    // A part that would replace the source, the open document or a recent file: nothing at all is written.
    let err = t
        .store
        .save_parts(&t.desk, &[part("Other", "o"), part("Book", "x")], false, &[], "pdf")
        .unwrap_err();
    assert!(err.contains("Choose Keep Both or another folder"));
    assert!(!t.desk.join("Other.pdf").exists());
    assert_eq!(text(Path::new(&source)), pdf("book"));

    let picture = s(&out.join("Page 1.png"));
    let err = t
        .store
        .save_parts(&out, &[part("Page 1", "png")], false, &[picture], "png")
        .unwrap_err();
    assert!(err.starts_with("A picture would replace"), "{err}");
    let images = t
        .store
        .save_parts(&out, &[part("Page 1", "png")], false, &[], "png")
        .unwrap();
    assert_eq!(images, vec![s(&out.join("Page 1.png"))]);
    assert!(t
        .store
        .save_parts(&t.desk.join("nowhere"), &[part("a", "a")], false, &[], "pdf")
        .unwrap_err()
        .contains("folder could not be found"));
}

#[test]
fn a_signature_is_written_whole_or_not_at_all() {
    let t = Setup::new();
    let png = [&PNG_MAGIC[..], b"a picture"].concat();
    for kind in [InkKind::Signature, InkKind::Initials] {
        let failed = trace::failing("write", || t.store.add_signature(&png, kind));
        assert!(failed.is_err(), "the disk is full");
        assert!(t.store.list_signatures(kind).unwrap().is_empty());
        assert_eq!(
            std::fs::read_dir(t.store.ink_folder(kind)).unwrap().count(),
            0,
            "nothing left behind"
        );
        let steps = trace::record(|| {
            t.store.add_signature(&png, kind).unwrap();
        });
        assert_eq!(steps, ["create exclusive", "fsync", "rename", "fsync folder"]);
    }
}

#[test]
fn signatures_and_initials_are_kept_apart() {
    let t = Setup::new();
    let png = |n: u8| {
        let mut bytes = vec![0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];
        bytes.push(n);
        bytes
    };
    let signature = t.store.add_signature(&png(1), InkKind::Signature).unwrap();
    let initials = t.store.add_signature(&png(2), InkKind::Initials).unwrap();
    assert_eq!(signature.len(), 36);
    let listed = t.store.list_signatures(InkKind::Signature).unwrap();
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].id, signature);
    assert_eq!(listed[0].png, png(1));
    assert_eq!(t.store.list_signatures(InkKind::Initials).unwrap()[0].id, initials);
    t.store.remove_signature(&signature, InkKind::Initials).unwrap(); // the wrong kind: nothing happens
    assert_eq!(t.store.list_signatures(InkKind::Signature).unwrap().len(), 1);
    t.store.remove_signature(&signature, InkKind::Signature).unwrap();
    assert!(t.store.list_signatures(InkKind::Signature).unwrap().is_empty());
    assert_eq!(
        t.store.add_signature(b"not a png", InkKind::Signature).unwrap_err(),
        "That signature could not be saved."
    );
    assert_eq!(
        t.store.remove_signature("../settings", InkKind::Signature).unwrap_err(),
        "That signature does not exist."
    );
    assert_eq!(InkKind::parse(&serde_json::json!("initials")), InkKind::Initials);
    assert_eq!(InkKind::parse(&serde_json::json!("other")), InkKind::Signature);
}

#[test]
fn settings_are_kept_with_defaults_for_anything_missing_or_wrong() {
    let t = Setup::new();
    assert_eq!(t.store.settings(), Settings::default());
    let next = t.store.update(|s| s.appearance = Appearance::Dark).unwrap();
    assert_eq!(next.appearance, Appearance::Dark);
    assert!(next.auto_update);
    assert!(!next.narrow_sidebar);
    t.store.update(|s| s.auto_update = false).unwrap();
    t.store.update(|s| s.narrow_sidebar = true).unwrap();
    let again = t.restart().settings();
    assert_eq!(again.appearance, Appearance::Dark);
    assert!(!again.auto_update);
    assert!(again.narrow_sidebar);
    fs::write(
        t.root.join("data").join("settings.json"),
        r#"{"appearance":"blue","welcomed":"yes","narrowSidebar":"yes"}"#,
    )
    .unwrap();
    assert_eq!(t.store.settings(), Settings::default());
    fs::write(t.root.join("data").join("settings.json"), "not json").unwrap();
    assert_eq!(t.store.settings(), Settings::default());
}

#[test]
fn the_data_folder_is_the_app_data_folder_unless_a_debug_build_is_told_otherwise() {
    let app = PathBuf::from("/app/data");
    // An absolute path on every system ("/tmp/..." has no drive on Windows, so it would be resolved against one).
    let test_data = std::env::temp_dir().join("test-data");
    assert_eq!(
        data_folder(app.clone(), Some(test_data.clone().into()), true),
        test_data
    );
    assert_eq!(
        data_folder(app.clone(), Some(test_data.into()), false),
        app,
        "release builds ignore it"
    );
    assert_eq!(data_folder(app.clone(), None, true), app);
    assert_eq!(data_folder(app.clone(), Some("".into()), true), app);
}

#[test]
fn paths_are_resolved_like_node_without_following_links() {
    let base = std::env::current_dir().unwrap();
    assert_eq!(resolve("a/../b/./c.pdf"), base.join("b").join("c.pdf"));
    #[cfg(unix)]
    assert_eq!(resolve("/x/y/../z.pdf"), PathBuf::from("/x/z.pdf"));
}

#[test]
fn a_file_picked_for_a_read_only_tool_is_read_once_and_not_listed() {
    let t = Setup::new();
    let book = t.file("Book.pdf", "book");
    assert_eq!(t.store.read_once(&book).unwrap(), pdf("book").as_bytes());
    assert!(!t.store.knows(&book), "it gives the window no lasting access");
    assert!(t.store.read(&book).is_err());
    assert_eq!(
        t.store.read_once("Book.pdf").unwrap_err(),
        "That file could not be found."
    );
    let notes = t.desk.join("notes.pdf");
    fs::write(&notes, "plain").unwrap();
    assert!(t.store.read_once(&s(&notes)).unwrap_err().contains("not a PDF"));
}

#[test]
fn a_failed_save_leaves_the_old_file_and_nothing_half_written() {
    let mut t = Setup::new();
    let lease = t.file("Lease.pdf", "the signed lease");
    t.store.remember(&lease).unwrap();
    t.store.open(&lease).unwrap();
    let edited = pdf("edited, and a good deal longer than before");
    let full = trace::failing("write", || t.store.save(&lease, edited.as_bytes(), false));
    assert_eq!(
        full,
        Err("write failed".to_string()),
        "the disk fills up half way through"
    );
    let rename = trace::failing("rename", || t.store.save(&lease, edited.as_bytes(), false));
    assert_eq!(rename, Err("rename failed".to_string()));
    assert_eq!(
        text(Path::new(&lease)),
        pdf("the signed lease"),
        "the old file is untouched"
    );
    assert_eq!(names(&t.desk), vec!["Lease.pdf"], "no half-written file is left behind");
    assert_eq!(
        t.store.save(&lease, edited.as_bytes(), false).unwrap(),
        SaveResult::Saved
    );
    assert_eq!(text(Path::new(&lease)), edited);
}

#[test]
fn exported_pictures_are_written_with_their_own_extension_and_keep_both_numbers_them() {
    let mut t = Setup::new();
    let pictures = [
        Part {
            name: "Report page 1".into(),
            bytes: &[1],
        },
        Part {
            name: "Report page 2".into(),
            bytes: &[2],
        },
    ];
    let names_of = |written: Vec<String>| -> Vec<String> {
        written
            .iter()
            .map(|f| Path::new(f).file_name().unwrap().to_string_lossy().into_owned())
            .collect()
    };
    let list: Vec<String> = pictures.iter().map(|p| p.name.clone()).collect();
    assert!(t.store.existing(&t.desk, &list, "png").unwrap().is_empty());
    let written = t.store.save_parts(&t.desk, &pictures, false, &[], "png").unwrap();
    assert_eq!(names_of(written), vec!["Report page 1.png", "Report page 2.png"]);
    assert_eq!(t.store.existing(&t.desk, &list, "png").unwrap(), list);
    assert!(
        t.store.existing(&t.desk, &list, "pdf").unwrap().is_empty(),
        "a PDF of the same name is another file"
    );
    let jpg = t.store.save_parts(&t.desk, &pictures, true, &[], "jpg").unwrap();
    assert_eq!(names_of(jpg), vec!["Report page 1.jpg", "Report page 2.jpg"]);
    let png = t.store.save_parts(&t.desk, &pictures, true, &[], "png").unwrap();
    assert_eq!(names_of(png), vec!["Report page 1 2.png", "Report page 2 2.png"]);
    assert!(t
        .store
        .save_parts(&t.desk, &pictures, true, &[], "exe")
        .unwrap_err()
        .contains("can’t be saved"));
}

#[test]
fn names_treat_white_space_exactly_as_javascript_does() {
    // U+0085 (next line) is white space to Rust but not to JS `\s` or `trim`: it stays, as it did in Electron.
    assert_eq!(clean_name("a\u{85}b"), "a\u{85}b");
    assert_eq!(clean_name("\u{85}a"), "\u{85}a");
    assert_eq!(clean_name("\u{a0}a\u{3000}"), "a");
    assert_eq!(clean_name("a\u{2028}\u{feff}b"), "a b");
    assert_eq!(
        clean_name("a\u{200b}b"),
        "a\u{200b}b",
        "zero-width space is not \\s either"
    );
}

/// Ported from the Electron node tests (split.test.ts) when store.ts was removed: a source that was only read once
/// (never listed) and the open document are protected from parts like the recent files are.
#[test]
fn parts_never_replace_a_source_read_once_or_the_open_document() {
    let mut t = Setup::new();
    let source = t.file("Report.pdf", "report");
    assert_eq!(t.store.read_once(&source).unwrap(), pdf("report").as_bytes());
    let part = |name: &str| Part {
        name: name.to_string(),
        bytes: b"%PDF-1.7 part",
    };
    let keep = std::slice::from_ref(&source);
    let err = t
        .store
        .save_parts(&t.desk, &[part("Other"), part("Report")], false, keep, "pdf")
        .unwrap_err();
    assert!(err.contains("the file it is made from"));
    assert!(!t.desk.join("Other.pdf").exists(), "nothing at all is written");
    assert_eq!(text(Path::new(&source)), pdf("report"));

    let written = t
        .store
        .save_parts(&t.desk, &[part("Report (part 1)")], false, keep, "pdf")
        .unwrap();
    assert_eq!(written, vec![s(&t.desk.join("Report (part 1).pdf"))]);
    assert!(
        t.store.recent().is_empty(),
        "neither the source nor the parts are listed"
    );

    let open = t.file("Open.pdf", "open");
    t.store.remember(&open).unwrap();
    t.store.set_current(Some(&open));
    assert!(t
        .store
        .save_parts(&t.desk, &[part("Open")], false, &[], "pdf")
        .unwrap_err()
        .contains("the open document"));
    assert_eq!(text(Path::new(&open)), pdf("open"));
}
