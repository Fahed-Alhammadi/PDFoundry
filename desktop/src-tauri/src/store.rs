// What PDFoundry keeps on this computer: the list of recently opened files, saved signatures and settings.
// Documents themselves stay wherever the user keeps them: a PDF is opened in place and saved back to the same file.
// A port of the Electron app's src/main/store.ts, with the same rules, file names and messages.
use std::cell::Cell;
use std::collections::{HashMap, HashSet};
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const MAX_RECENT: usize = 60;
const NOT_OPEN: &str = "That file is not open in PDFoundry.";
const PNG_MAGIC: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];

/// The appearance the user chose: the system's, or always light or dark.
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
}

/// `autoUpdate`: look for a new version once a day and download it (off: only when the user asks). `narrowSidebar`: the
/// sidebar shows only its icons.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Settings {
    pub appearance: Appearance,
    pub welcomed: bool,
    pub auto_update: bool,
    pub narrow_sidebar: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            appearance: Appearance::System,
            welcomed: false,
            auto_update: true,
            narrow_sidebar: false,
        }
    }
}

/// Saved signatures and saved initials are kept apart, the same way.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InkKind {
    Signature,
    Initials,
}

impl InkKind {
    /// "initials", or a signature for anything else (as the Electron app read it).
    pub fn parse(value: &Value) -> Self {
        if value == "initials" {
            InkKind::Initials
        } else {
            InkKind::Signature
        }
    }
}

/// What Save did: written, or not written because the file changed since it was read (or can't be reached now).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SaveResult {
    Saved,
    Changed,
    Missing,
}

impl SaveResult {
    pub fn to_json(self) -> Value {
        match self {
            SaveResult::Saved => json!({ "saved": true }),
            SaveResult::Changed => json!({ "conflict": "changed" }),
            SaveResult::Missing => json!({ "conflict": "missing" }),
        }
    }
}

/// Is a file still what was read (or last written)?
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FileState {
    Unchanged,
    Changed,
    Missing,
}

/// `pin`: its place among the pinned files (0 = pinned first), or -1 when it is not pinned. `page`: the page it was last
/// read at (0 = the first).
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct RecentFile {
    pub path: String,
    pub name: String,
    pub folder: String,
    pub size: u64,
    pub modified: f64,
    pub opened: f64,
    pub pin: i64,
    pub page: u64,
}

/// Unsaved changes kept from an earlier run (the data folder's Recovery).
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct RecoveryRecord {
    pub id: String,
    pub path: String,
    pub name: String,
    pub time: f64,
}

pub struct Signature {
    pub id: String,
    pub png: Vec<u8>,
}

/// One part of Split PDF or one page of Export as Images.
pub struct Part<'a> {
    pub name: String,
    pub bytes: &'a [u8],
}

/// A file as it was when it was read or last written: its stamp (date + size) and a SHA-256 of its bytes.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Baseline {
    modified: f64,
    size: u64,
    hash: String,
}

/// A file's date and size.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Stamp {
    modified: f64,
    size: u64,
}

#[derive(Clone, Debug)]
struct Entry {
    path: String,
    opened: f64,
    page: u64,
}

/// The app's data folder: Tauri's app data folder. Debug builds (development runs, the self-test) take
/// `PDFOUNDRY_DATA` instead when it is set, so they never touch the installed app's data. Release builds ignore it.
pub fn data_folder(app_data: PathBuf, env: Option<OsString>, debug: bool) -> PathBuf {
    match env {
        Some(folder) if debug && !folder.is_empty() => resolve(folder),
        _ => app_data,
    }
}

/// An absolute path with "." and ".." taken out, without following links: Node's `path.resolve`.
pub fn resolve(file: impl AsRef<Path>) -> PathBuf {
    let file = file.as_ref();
    let absolute = if file.is_absolute() {
        file.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(file)
    };
    let mut out = PathBuf::new();
    for part in absolute.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

fn text(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

fn resolved(file: &str) -> String {
    text(&resolve(file))
}

fn base_name(path: &Path) -> String {
    path.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

fn now_ms() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as f64)
        .unwrap_or(0.0)
}

/// A file's date in milliseconds, with the fraction Node's `mtimeMs` has.
fn modified_ms(meta: &fs::Metadata) -> f64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_nanos() as f64 / 1_000_000.0)
        .unwrap_or(0.0)
}

fn sha256(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// An error as the window shows it: a file that is not there is named.
fn io_message(path: &Path, e: &io::Error) -> String {
    if e.kind() == io::ErrorKind::NotFound {
        format!("{} could not be found.", base_name(path))
    } else {
        e.to_string()
    }
}

/// White space as JavaScript's `\s` and `trim` know it (Rust's `is_whitespace` also takes U+0085, JS does not).
fn is_js_space(c: char) -> bool {
    matches!(
        c,
        '\t' | '\n' | '\u{b}' | '\u{c}' | '\r' | ' ' | '\u{a0}' | '\u{1680}' | '\u{2000}'
            ..='\u{200a}' | '\u{2028}' | '\u{2029}' | '\u{202f}' | '\u{205f}' | '\u{3000}' | '\u{feff}'
    )
}

/// A file name without folders or reserved characters, at most 120 characters, without ".pdf".
pub fn clean_name(name: &str) -> String {
    let mut base = name.trim_matches(is_js_space);
    if let Some(end) = base.len().checked_sub(4) {
        if base.get(end..).is_some_and(|ext| ext.eq_ignore_ascii_case(".pdf")) {
            base = &base[..end];
        }
    }
    let mut cleaned = String::new();
    let mut space = false;
    for c in base.chars() {
        let c = if "\\/:*?\"<>|".contains(c) || c < '\u{20}' {
            ' '
        } else {
            c
        };
        if is_js_space(c) {
            if !space {
                cleaned.push(' ');
            }
            space = true;
        } else {
            cleaned.push(c);
            space = false;
        }
    }
    // At most 120 UTF-16 units, as the Electron app counted.
    let mut length = 0;
    let short: String = cleaned
        .trim_matches(|c| c == '.' || c == ' ')
        .chars()
        .take_while(|c| {
            length += c.len_utf16();
            length <= 120
        })
        .collect();
    let short = short.trim_matches(is_js_space);
    if short.is_empty() {
        return "Document".to_string();
    }
    // Names Windows keeps for devices, whatever follows the first dot: files called that can't be made or opened there.
    let stem = short.split('.').next().unwrap_or(short).trim_end();
    if is_device_name(stem) {
        format!("{stem}_{}", &short[stem.len()..])
    } else {
        short.to_string()
    }
}

fn is_device_name(stem: &str) -> bool {
    let name = stem.to_uppercase();
    let port = name.strip_prefix("COM").or_else(|| name.strip_prefix("LPT"));
    let mut number = port.unwrap_or_default().chars();
    matches!(name.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || (number.next().is_some_and(|c| "0123456789¹²³".contains(c)) && number.next().is_none())
}

fn checked_extension(extension: &str) -> Result<&'static str, String> {
    match extension {
        "pdf" => Ok("pdf"),
        "png" => Ok("png"),
        "jpg" => Ok("jpg"),
        _ => Err("Files of that kind can’t be saved.".to_string()),
    }
}

/// Refuses files that do not start like a PDF.
fn check_pdf(file: &Path) -> Result<(), String> {
    let mut head = Vec::with_capacity(1024);
    File::open(file)
        .and_then(|f| f.take(1024).read_to_end(&mut head))
        .map_err(|e| io_message(file, &e))?;
    if head.windows(5).any(|w| w == b"%PDF-") {
        Ok(())
    } else {
        Err(format!("{} is not a PDF.", base_name(file)))
    }
}

/// Are two paths the same file? Compared without case on macOS and Windows, whose disks usually ignore it.
fn same_file(a: &str, b: &str) -> bool {
    let (x, y) = (resolve(a), resolve(b));
    if x == y {
        return true;
    }
    if !cfg!(target_os = "linux") && text(&x).to_lowercase() == text(&y).to_lowercase() {
        return true;
    }
    same_file::is_same_file(&x, &y).unwrap_or(false) // the same file under another name (a link)
}

/// A file's bytes and its stamp, both from the same open file (so they belong to the same version).
fn read_stamped(file: &Path) -> io::Result<(Vec<u8>, Stamp)> {
    let mut f = File::open(file)?;
    let meta = f.metadata()?;
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    f.read_to_end(&mut bytes)?;
    Ok((
        bytes,
        Stamp {
            modified: modified_ms(&meta),
            size: meta.len(),
        },
    ))
}

/// The steps of a durable write, recorded by the tests, which can also make a step fail (a full disk, a failed
/// rename). Outside the tests nothing is recorded and nothing fails here.
pub mod trace {
    #[cfg(test)]
    thread_local! {
        static LOG: std::cell::RefCell<Option<Vec<&'static str>>> = const { std::cell::RefCell::new(None) };
        static FAIL: std::cell::Cell<Option<&'static str>> = const { std::cell::Cell::new(None) };
    }

    pub(super) fn step(_name: &'static str) {
        #[cfg(test)]
        LOG.with(|log| {
            if let Some(log) = log.borrow_mut().as_mut() {
                log.push(_name);
            }
        });
    }

    /// Before a step that can fail on a real disk: fails when a test asked for it.
    pub(super) fn may_fail(_name: &'static str) -> std::io::Result<()> {
        #[cfg(test)]
        if FAIL.with(|fail| fail.get()) == Some(_name) {
            // The answer of a network drive that can't empty the disk's cache.
            #[cfg(target_os = "macos")]
            if _name == "full flush" {
                return Err(std::io::Error::from_raw_os_error(libc::ENOTSUP));
            }
            return Err(std::io::Error::other(format!("{_name} failed")));
        }
        Ok(())
    }

    /// Runs `f` and returns the steps it took.
    #[cfg(test)]
    pub fn record(f: impl FnOnce()) -> Vec<&'static str> {
        LOG.with(|log| *log.borrow_mut() = Some(Vec::new()));
        f();
        LOG.with(|log| log.borrow_mut().take().unwrap_or_default())
    }

    /// Runs `f` with the step `name` failing.
    #[cfg(test)]
    pub fn failing<T>(name: &'static str, f: impl FnOnce() -> T) -> T {
        FAIL.with(|fail| fail.set(Some(name)));
        let result = f();
        FAIL.with(|fail| fail.set(None));
        result
    }
}

/// Flushes a folder's entries (the rename) to the disk. Windows can't open folders for this: errors are ignored.
fn sync_folder(folder: &Path) {
    trace::step("fsync folder");
    if let Ok(dir) = File::open(folder) {
        let _ = dir.sync_all();
    }
}

fn write_error(e: io::Error) -> String {
    let busy = e.kind() == io::ErrorKind::ResourceBusy || (cfg!(windows) && matches!(e.raw_os_error(), Some(32 | 33)));
    match e.kind() {
        io::ErrorKind::PermissionDenied | io::ErrorKind::ReadOnlyFilesystem => {
            "This file cannot be changed here. Use Save As to save it somewhere else.".to_string()
        }
        _ if busy => "This file is open in another app. Close it there, or use Save As.".to_string(),
        _ => e.to_string(),
    }
}

/// Writes one of the user's files. A new one gets the permissions any app's new file gets there.
fn write_file(file: &Path, bytes: &[u8]) -> Result<Stamp, String> {
    write_durably(file, bytes, 0o666).map_err(write_error)
}

/// Writes a file in the app's own data folder: a new one is readable only by the user.
fn write_private(file: &Path, bytes: &[u8]) -> Result<(), String> {
    write_durably(file, bytes, 0o600).map(|_| ()).map_err(|e| e.to_string())
}

/// Writes a file durably: a new temporary file beside it (created exclusively), flushed to the disk, renamed over the
/// target, then the folder flushed (where the system allows it). A file that is replaced passes on its mode and what
/// the system keeps with it (`keep_attributes`); a new one gets `new_mode`, less the umask. A link is followed: the
/// file it points to is replaced and the link stays. Returns the written file's stamp (the rename keeps it).
fn write_durably(file: &Path, bytes: &[u8], new_mode: u32) -> io::Result<Stamp> {
    let target = fs::canonicalize(file).unwrap_or_else(|_| file.to_path_buf()); // a new file: as it is
    let folder = target.parent().map(Path::to_path_buf).unwrap_or_default();
    // Not with the file's own name in it: a long one would no longer fit (Linux: 255 bytes).
    let partial = folder.join(format!(".pdfoundry-{}.part", uuid::Uuid::new_v4()));
    write_file_at(&target, &partial, bytes, new_mode)
}

/// The file about to be replaced, opened. None: there is none yet. On macOS and Linux a rename needs only the folder's
/// permission, so a file the user may not write (marked read-only) is refused here; Windows refuses the rename itself.
fn replaced_file(target: &Path) -> io::Result<Option<File>> {
    if cfg!(unix) {
        if let Err(e) = OpenOptions::new().write(true).open(target) {
            return if e.kind() == io::ErrorKind::NotFound {
                Ok(None)
            } else {
                Err(e)
            };
        }
    }
    Ok(File::open(target).ok())
}

/// Gives the file that takes `old`'s place what the system keeps with it: the date it was created, and on macOS and
/// Linux its extended attributes (Finder tags and comments) and access list. As far as the disk can: a disk without
/// them must not stop a save.
fn keep_attributes(old: &File, new: &File) {
    #[cfg(any(target_os = "macos", windows))]
    {
        #[cfg(target_os = "macos")]
        use std::os::macos::fs::FileTimesExt;
        #[cfg(windows)]
        use std::os::windows::fs::FileTimesExt;
        if let Ok(created) = old.metadata().and_then(|m| m.created()) {
            let _ = new.set_times(fs::FileTimes::new().set_created(created));
        }
    }
    #[cfg(target_os = "macos")]
    {
        use std::os::fd::AsRawFd;
        // SAFETY: both files are open for the call; without a state copyfile uses its defaults.
        unsafe {
            libc::fcopyfile(
                old.as_raw_fd(),
                new.as_raw_fd(),
                std::ptr::null_mut(),
                libc::COPYFILE_XATTR | libc::COPYFILE_ACL,
            );
        }
    }
    #[cfg(target_os = "linux")]
    copy_attributes(old, new);
}

/// The attributes a Linux user or file manager sets (`user.*`, tags among them) and the access list.
#[cfg(target_os = "linux")]
fn copy_attributes(old: &File, new: &File) {
    use std::ffi::CStr;
    use std::os::fd::AsRawFd;
    let (from, to) = (old.as_raw_fd(), new.as_raw_fd());
    /// Asks for the size first, then for the bytes.
    fn read(call: impl Fn(*mut u8, usize) -> isize) -> Option<Vec<u8>> {
        let size = usize::try_from(call(std::ptr::null_mut(), 0)).ok()?;
        let mut bytes = vec![0u8; size];
        let read = usize::try_from(call(bytes.as_mut_ptr(), size)).ok()?;
        bytes.truncate(read);
        Some(bytes)
    }
    // SAFETY: both files are open, and every buffer is as long as it is said to be.
    let names = read(|buffer, size| unsafe { libc::flistxattr(from, buffer.cast(), size) }).unwrap_or_default();
    for name in names.split_inclusive(|b| *b == 0) {
        let Ok(name) = CStr::from_bytes_with_nul(name) else {
            continue;
        };
        if !name.to_bytes().starts_with(b"user.") && name != c"system.posix_acl_access" {
            continue;
        }
        // SAFETY: as above; the name ends with a zero byte.
        if let Some(value) = read(|buffer, size| unsafe { libc::fgetxattr(from, name.as_ptr(), buffer.cast(), size) }) {
            unsafe { libc::fsetxattr(to, name.as_ptr(), value.as_ptr().cast(), value.len(), 0) };
        }
    }
}

/// Flushes a file to the disk. On a Mac this asks the disk itself to empty its cache, which some network drives refuse;
/// then the plain flush has to do, as in other apps.
fn flush(file: &File) -> io::Result<()> {
    let flushed = trace::may_fail("full flush").and_then(|()| file.sync_all());
    #[cfg(target_os = "macos")]
    if let Err(e) = &flushed {
        use std::os::fd::AsRawFd;
        if matches!(
            e.raw_os_error(),
            Some(libc::ENOTSUP | libc::EOPNOTSUPP | libc::ENOTTY | libc::EINVAL)
        ) {
            loop {
                // SAFETY: the file is open for the call.
                if unsafe { libc::fsync(file.as_raw_fd()) } == 0 {
                    return Ok(());
                }
                let e = io::Error::last_os_error();
                if e.kind() != io::ErrorKind::Interrupted {
                    return Err(e);
                }
            }
        }
    }
    flushed
}

/// `write_durably` with the temporary file's name given. A file already there under that name is never written into.
pub(crate) fn write_file_at(target: &Path, partial: &Path, bytes: &[u8], new_mode: u32) -> io::Result<Stamp> {
    let old = replaced_file(target)?;
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    let old_mode = {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        let mode = fs::metadata(target).ok().map(|m| m.permissions().mode() & 0o777);
        options.mode(mode.unwrap_or(new_mode));
        mode
    };
    #[cfg(not(unix))]
    let _ = new_mode;
    let mut out = options.open(partial)?;
    trace::step("create exclusive");
    let written = (|| -> io::Result<Stamp> {
        #[cfg(unix)]
        if let Some(mode) = old_mode {
            use std::os::unix::fs::PermissionsExt;
            let _ = out.set_permissions(fs::Permissions::from_mode(mode)); // the old file's mode, whatever the umask
        }
        if let Some(old) = &old {
            keep_attributes(old, &out);
        }
        drop(old); // Windows replaces only a file nobody holds open
        let half = bytes.len() / 2;
        out.write_all(&bytes[..half])?;
        trace::may_fail("write")?; // the disk fills up half way through
        out.write_all(&bytes[half..])?;
        flush(&out)?;
        trace::step("fsync");
        let meta = out.metadata()?;
        drop(out);
        trace::may_fail("rename")?;
        fs::rename(partial, target)?;
        trace::step("rename");
        Ok(Stamp {
            modified: modified_ms(&meta),
            size: meta.len(),
        })
    })();
    match written {
        Ok(stamp) => {
            sync_folder(target.parent().unwrap_or(Path::new(".")));
            Ok(stamp)
        }
        Err(e) => {
            let _ = fs::remove_file(partial);
            Err(e)
        }
    }
}

pub struct Store {
    /// Where the welcome guide is written on the first start.
    own_folder: PathBuf,
    signatures: PathBuf,
    initials: PathBuf,
    settings_file: PathBuf,
    recent_file: PathBuf,
    pins_file: PathBuf,
    place_file: PathBuf,
    recovery_folder: PathBuf,
    /// Per file the window has open for editing: what it was when read or last written (check before every write).
    baselines: HashMap<String, Baseline>,
    /// Recover: the baseline kept with the record (the file before the crash), used by the next `open` of that file.
    recovered_baselines: HashMap<String, Baseline>,
    /// Recovery records this run wrote or recovered. Only these are replaced or removed by the document's own saves
    /// and edits; a record left by an earlier run stays until the user answers (Recover or Discard).
    own_recoveries: HashSet<String>,
    /// The document open in the window. It can be read and saved for as long as it is open, on the list or not.
    current: Option<String>,
    /// The list was written since `take_listed` was last asked.
    listed: Cell<bool>,
}

/// Where the window was when it was closed: its top left corner in the system's own coordinates (see window.rs), its
/// size without the frame, and whether it filled the screen.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Place {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub maximized: bool,
}

impl Store {
    pub fn new(root: &Path) -> Result<Store, String> {
        let store = Store {
            own_folder: root.join("Documents"),
            signatures: root.join("Signatures"),
            initials: root.join("Initials"),
            settings_file: root.join("settings.json"),
            recent_file: root.join("recent.json"),
            pins_file: root.join("pins.json"),
            place_file: root.join("window.json"),
            recovery_folder: root.join("Recovery"),
            baselines: HashMap::new(),
            recovered_baselines: HashMap::new(),
            own_recoveries: HashSet::new(),
            current: None,
            listed: Cell::new(true),
        };
        for folder in [&store.own_folder, &store.signatures, &store.initials] {
            fs::create_dir_all(folder).map_err(|e| e.to_string())?;
        }
        Ok(store)
    }

    pub fn own_folder(&self) -> &Path {
        &self.own_folder
    }

    // Recent files. This list is also what the window is allowed to touch: it can read and save only files the
    // user opened (or created) through a system dialog, a drop, or "Open with", and the document open in it.

    fn saved(&self) -> Vec<Entry> {
        let Ok(raw) = fs::read_to_string(&self.recent_file) else {
            return Vec::new();
        };
        let Ok(Value::Array(list)) = serde_json::from_str::<Value>(&raw) else {
            return Vec::new();
        };
        list.iter()
            .filter_map(|e| {
                Some(Entry {
                    path: e.get("path")?.as_str()?.to_string(),
                    opened: e.get("opened")?.as_f64()?,
                    page: e.get("page").and_then(Value::as_u64).unwrap_or(0), // lists of 3.0 and before have none
                })
            })
            .collect()
    }

    /// Tells the store which document the window has open (None: none). Only a file on the list can become the current
    /// one; it stays that when it is taken off the list.
    pub fn set_current(&mut self, file: Option<&str>) {
        self.current = file.filter(|f| self.knows(f)).map(resolved);
    }

    fn write(&self, list: &[Entry]) -> Result<(), String> {
        let pins = self.pins();
        let mut kept: Vec<&Entry> = list.iter().take(MAX_RECENT).collect();
        // The open document and pinned files stay on the list however long it gets.
        for entry in list.iter().skip(MAX_RECENT) {
            if self.current.as_deref() == Some(entry.path.as_str()) || pins.contains(&entry.path) {
                kept.push(entry);
            }
        }
        let json: Vec<Value> = kept
            .iter()
            .map(|e| json!({ "path": e.path, "opened": e.opened, "page": e.page }))
            .collect();
        let text = serde_json::to_string_pretty(&json).map_err(|e| e.to_string())?;
        write_private(&self.recent_file, text.as_bytes())?;
        self.listed.set(true);
        // A pin goes with its file.
        let listed: Vec<String> = pins
            .iter()
            .filter(|p| kept.iter().any(|e| &e.path == *p))
            .cloned()
            .collect();
        if listed.len() != pins.len() {
            self.write_pins(&listed)?;
        }
        Ok(())
    }

    // Pinned files: shown first in the recent list, in the order they were pinned (pins.json, paths).

    fn pins(&self) -> Vec<String> {
        fs::read_to_string(&self.pins_file)
            .ok()
            .and_then(|raw| serde_json::from_str::<Value>(&raw).ok())
            .and_then(|v| v.as_array().cloned())
            .map(|list| list.iter().filter_map(|p| p.as_str().map(str::to_string)).collect())
            .unwrap_or_default()
    }

    fn write_pins(&self, pins: &[String]) -> Result<(), String> {
        let text = serde_json::to_string_pretty(pins).map_err(|e| e.to_string())?;
        write_private(&self.pins_file, text.as_bytes())
    }

    /// Pins a file on the recent list (it goes last among the pinned). Never copies or moves the file.
    pub fn pin(&mut self, file: &str) -> Result<(), String> {
        if !self.knows(file) {
            return Err(NOT_OPEN.into());
        }
        let file = resolved(file);
        let mut pins = self.pins();
        if !pins.contains(&file) {
            pins.push(file);
            self.write_pins(&pins)?;
        }
        Ok(())
    }

    pub fn unpin(&mut self, file: &str) -> Result<(), String> {
        let file = resolved(file);
        let pins: Vec<String> = self.pins().into_iter().filter(|p| *p != file).collect();
        self.write_pins(&pins)
    }

    /// The newest files on the list, when it was written since this was last asked (File > Open Recent).
    pub fn take_listed(&self, count: usize) -> Option<Vec<String>> {
        self.listed
            .replace(false)
            .then(|| self.saved().into_iter().take(count).map(|e| e.path).collect())
    }

    /// Recently opened files that still exist, newest first.
    pub fn recent(&mut self) -> Vec<RecentFile> {
        let pins = self.pins();
        let mut files = Vec::new();
        let mut gone = Vec::new();
        for entry in self.saved() {
            let path = Path::new(&entry.path);
            match fs::metadata(path) {
                Ok(meta) if meta.is_file() => files.push(RecentFile {
                    path: entry.path.clone(),
                    name: base_name(path),
                    folder: path.parent().map(text).unwrap_or_default(),
                    size: meta.len(),
                    modified: modified_ms(&meta),
                    opened: entry.opened,
                    pin: -1,
                    page: entry.page,
                }),
                // moved or deleted since: simply not shown, and its pin is dropped
                _ => gone.push(entry.path),
            }
        }
        let kept: Vec<String> = pins
            .iter()
            .filter(|p| !gone.contains(p) && files.iter().any(|f| &f.path == *p))
            .cloned()
            .collect();
        if kept.len() != pins.len() {
            let _ = self.write_pins(&kept);
        }
        for file in &mut files {
            file.pin = kept.iter().position(|p| *p == file.path).map_or(-1, |i| i as i64);
        }
        files
    }

    /// May the window read and save this file? Only files on the recent list, and the document it has open.
    pub fn knows(&self, file: &str) -> bool {
        let wanted = resolved(file);
        self.current.as_deref() == Some(wanted.as_str()) || self.saved().iter().any(|e| e.path == wanted)
    }

    /// Puts a PDF at the top of the recent list. Refuses files that are not PDFs.
    pub fn remember(&mut self, file: &str) -> Result<String, String> {
        let file = resolved(file);
        check_pdf(Path::new(&file))?;
        let saved = self.saved();
        let mut list = vec![Entry {
            path: file.clone(),
            opened: now_ms(),
            page: saved.iter().find(|e| e.path == file).map_or(0, |e| e.page),
        }];
        list.extend(saved.into_iter().filter(|e| e.path != file));
        self.write(&list)?;
        Ok(file)
    }

    /// Keeps the page a file on the list was last read at. Any other file is ignored.
    pub fn set_page(&mut self, file: &str, page: u64) -> Result<(), String> {
        let file = resolved(file);
        let mut list = self.saved();
        match list.iter_mut().find(|e| e.path == file) {
            Some(entry) if entry.page != page => entry.page = page,
            _ => return Ok(()),
        }
        self.write(&list)
    }

    /// Takes a file off the list. The file itself is not touched, and the open document can still be saved.
    pub fn forget(&mut self, file: &str) -> Result<(), String> {
        let file = resolved(file);
        let list: Vec<Entry> = self.saved().into_iter().filter(|e| e.path != file).collect();
        self.write(&list)?;
        self.unpin(&file)?;
        if self.current.as_deref() != Some(file.as_str()) {
            self.baselines.remove(&file);
        }
        Ok(())
    }

    pub fn clear_recent(&mut self) -> Result<(), String> {
        self.write(&[])?;
        self.write_pins(&[])
    }

    /// Reads a PDF the user has just picked in an open dialog, for a tool that only reads it (Extract Pages). It is
    /// not listed as recent, so this gives the window no lasting access to the file: it can never read or save it again.
    pub fn read_once(&self, file: &str) -> Result<Vec<u8>, String> {
        let path = Path::new(file);
        if !path.is_absolute() {
            return Err("That file could not be found.".into());
        }
        check_pdf(path)?;
        fs::read(path).map_err(|e| io_message(path, &e))
    }

    /// Reads a file on the list (thumbnails, merge). Does not change what Save compares against: see `open`.
    pub fn read(&self, file: &str) -> Result<Vec<u8>, String> {
        if !self.knows(file) {
            return Err(NOT_OPEN.into());
        }
        let path = resolve(file);
        fs::read(&path).map_err(|e| io_message(&path, &e))
    }

    /// Reads a file to edit it, and keeps its baseline: Save writes only while the file is still what was read here.
    /// Right after Recover the baseline is the one kept with the record (the file as it was before the crash), so a
    /// file changed since then is a conflict at the first Save.
    pub fn open(&mut self, file: &str) -> Result<Vec<u8>, String> {
        if !self.knows(file) {
            return Err(NOT_OPEN.into());
        }
        let path = resolve(file);
        let key = text(&path);
        let (bytes, stamp) = read_stamped(&path).map_err(|e| io_message(&path, &e))?;
        let baseline = self.recovered_baselines.remove(&key).unwrap_or_else(|| Baseline {
            modified: stamp.modified,
            size: stamp.size,
            hash: sha256(&bytes),
        });
        self.baselines.insert(key, baseline);
        Ok(bytes)
    }

    /// Is the file still what was read (or last written)? Its contents always decide: the same date and size prove
    /// nothing (a tool can keep both, and network shares and FAT drives keep dates to the second or two). A file
    /// touched but not changed is unchanged, and its new date is kept. Missing: it can't be reached. A file without a
    /// baseline (never opened for editing) counts as unchanged: there is nothing to compare.
    pub fn check(&mut self, file: &str) -> FileState {
        let path = resolve(file);
        let key = text(&path);
        match fs::metadata(&path) {
            Ok(meta) if meta.is_file() => {
                let Some(base) = self.baselines.get(&key) else {
                    return FileState::Unchanged;
                };
                let Ok((bytes, stamp)) = read_stamped(&path) else {
                    return FileState::Missing;
                };
                if sha256(&bytes) != base.hash {
                    return FileState::Changed;
                }
                let hash = base.hash.clone();
                self.baselines.insert(
                    key,
                    Baseline {
                        modified: stamp.modified,
                        size: stamp.size,
                        hash,
                    },
                );
                FileState::Unchanged
            }
            _ => FileState::Missing,
        }
    }

    /// Saves over a file the user opened, unless it was changed since it was read: then nothing is written and the
    /// result says so. `replace`: the user chose to write over the other version. Written durably beside it first, so
    /// a crash never leaves half a PDF. Afterwards what was written is the new baseline.
    pub fn save(&mut self, file: &str, bytes: &[u8], replace: bool) -> Result<SaveResult, String> {
        if !self.knows(file) {
            return Err(NOT_OPEN.into());
        }
        let path = resolve(file);
        let key = text(&path);
        match self.check(&key) {
            FileState::Missing => return Ok(SaveResult::Missing),
            FileState::Changed if !replace => return Ok(SaveResult::Changed),
            _ => {}
        }
        let stamp = write_file(&path, bytes)?;
        self.baselines.insert(
            key.clone(),
            Baseline {
                modified: stamp.modified,
                size: stamp.size,
                hash: sha256(bytes),
            },
        );
        self.drop_recovery(&key); // saved: the kept changes of this run are no longer needed
        Ok(SaveResult::Saved)
    }

    /// Writes a new file at a place the user just chose in a save dialog, and lists it as recent.
    /// `keep`: files that must not be replaced: the ones the new file is made from (extract, merge) and the document
    /// open in the reader. When ".pdf" had to be added to the name, the system dialog never asked about replacing a
    /// file of that name (the Linux dialog does not add it), so an existing file is refused rather than overwritten.
    pub fn save_new(&mut self, file: &str, bytes: &[u8], keep: &[String]) -> Result<String, String> {
        let typed = file.to_lowercase().ends_with(".pdf");
        let target = if typed {
            resolved(file)
        } else {
            format!("{}.pdf", resolved(file))
        };
        if keep.iter().any(|k| !k.is_empty() && same_file(&target, k)) {
            return Err("Choose another name: that would replace a file it is made from, or the open document.".into());
        }
        let path = PathBuf::from(&target);
        if !typed && path.exists() {
            return Err(format!("“{}” already exists. Choose another name.", base_name(&path)));
        }
        let stamp = write_file(&path, bytes)?;
        let saved = self.remember(&target)?;
        // Save As continues in the new file: it is what was last written.
        self.baselines.insert(
            saved.clone(),
            Baseline {
                modified: stamp.modified,
                size: stamp.size,
                hash: sha256(bytes),
            },
        );
        Ok(saved)
    }

    /// Split PDF and Export as Images: which of these names (without their extension) are already taken in `folder`.
    pub fn existing(&self, folder: &Path, names: &[String], extension: &str) -> Result<Vec<String>, String> {
        let ext = checked_extension(extension)?;
        let dir = resolve(folder);
        Ok(names
            .iter()
            .filter(|name| dir.join(format!("{}.{ext}", clean_name(name))).exists())
            .cloned()
            .collect())
    }

    /// Split PDF: writes each part into `folder` as "<name>.pdf". The parts are not listed as recent (a split of a
    /// long document would push everything else off the list). `keep_both`: a name that is taken gets " 2", " 3"…
    /// instead of being replaced. Nothing is written when any part would replace a file in `keep` (the source), the
    /// open document or any file on the recent list. Returns the paths written, in order.
    pub fn save_parts(
        &mut self,
        folder: &Path,
        parts: &[Part<'_>],
        keep_both: bool,
        keep: &[String],
        extension: &str,
    ) -> Result<Vec<String>, String> {
        let ext = checked_extension(extension)?;
        let dir = resolve(folder);
        if !dir.is_dir() {
            return Err("That folder could not be found.".into());
        }
        let mut used = HashSet::new();
        let targets: Vec<PathBuf> = parts
            .iter()
            .map(|part| {
                let base = clean_name(&part.name);
                let mut target = dir.join(format!("{base}.{ext}"));
                let mut n = 2;
                while keep_both && (target.exists() || used.contains(&text(&target).to_lowercase())) {
                    target = dir.join(format!("{base} {n}.{ext}"));
                    n += 1;
                }
                used.insert(text(&target).to_lowercase());
                target
            })
            .collect();
        let mut protected: Vec<String> = keep.to_vec();
        protected.extend(self.current.clone());
        protected.extend(self.saved().into_iter().map(|e| e.path));
        if targets
            .iter()
            .any(|t| protected.iter().any(|k| !k.is_empty() && same_file(&text(t), k)))
        {
            let what = if ext == "pdf" { "A part" } else { "A picture" };
            return Err(format!("{what} would replace the file it is made from, the open document or one of your recent files. Choose Keep Both or another folder."));
        }
        for (target, part) in targets.iter().zip(parts) {
            write_file(target, part.bytes)?;
        }
        Ok(targets.iter().map(|t| text(t)).collect())
    }

    // Recovery: while the open document has unsaved changes, the window hands its bytes here (a couple of seconds
    // after each edit), so a crash loses nothing. <data>/Recovery/<id>.pdf + <id>.json (the source's path and the
    // time). Never for documents opened with a password: the window does not send them (their bytes are decrypted).

    fn recovery_id(file: &str) -> String {
        sha256(resolved(file).as_bytes())[..32].to_string()
    }

    /// Keeps the open document's unsaved bytes, with the file's baseline (so Recover can tell whether the file changed
    /// since). Only the document open in the window. A record left by an earlier run and not yet answered is never
    /// replaced. `own` false: the record is left as an earlier run would leave it (the self-test).
    pub fn write_recovery(&mut self, file: &str, bytes: &[u8], own: bool) -> Result<(), String> {
        let file = resolved(file);
        if self.current.as_deref() != Some(file.as_str()) {
            return Err(NOT_OPEN.into());
        }
        let id = Self::recovery_id(&file);
        let json_file = self.recovery_folder.join(format!("{id}.json"));
        if !self.own_recoveries.contains(&id) && json_file.exists() {
            return Ok(());
        }
        fs::create_dir_all(&self.recovery_folder).map_err(|e| e.to_string())?;
        write_private(&self.recovery_folder.join(format!("{id}.pdf")), bytes)?;
        let record = json!({ "path": file, "time": now_ms(), "baseline": self.baselines.get(&file) });
        write_private(&json_file, record.to_string().as_bytes())?;
        if own {
            self.own_recoveries.insert(id);
        }
        Ok(())
    }

    /// Removes the kept bytes of `file` written (or recovered) in this run: it was saved, or its changes were given
    /// up. A record from an earlier run that the user hasn't answered yet is left alone (only Discard removes it).
    pub fn drop_recovery(&mut self, file: &str) {
        if file.is_empty() {
            return;
        }
        let id = Self::recovery_id(file);
        if self.own_recoveries.contains(&id) {
            self.remove_record(&id);
        }
    }

    fn remove_record(&mut self, id: &str) {
        self.own_recoveries.remove(id);
        let _ = fs::remove_file(self.recovery_folder.join(format!("{id}.json")));
        let _ = fs::remove_file(self.recovery_folder.join(format!("{id}.pdf")));
    }

    fn record_id(name: &str) -> Option<&str> {
        let id = name.strip_suffix(".json")?;
        (id.len() == 32 && id.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))).then_some(id)
    }

    /// Unsaved changes left by a run that ended before they were saved, oldest first.
    pub fn recoveries(&self) -> Vec<RecoveryRecord> {
        let Ok(entries) = fs::read_dir(&self.recovery_folder) else {
            return Vec::new();
        };
        let mut found: Vec<RecoveryRecord> = entries
            .flatten()
            .filter_map(|entry| {
                let name = entry.file_name().to_string_lossy().into_owned();
                let id = Self::record_id(&name)?;
                // half written: ignored
                let record: Value = serde_json::from_slice(&fs::read(entry.path()).ok()?).ok()?;
                let path = record.get("path")?.as_str()?;
                let time = record.get("time")?.as_f64()?;
                if !self.recovery_folder.join(format!("{id}.pdf")).exists() {
                    return None;
                }
                Some(RecoveryRecord {
                    id: id.to_string(),
                    path: path.to_string(),
                    name: base_name(Path::new(path)),
                    time,
                })
            })
            .collect();
        found.sort_by(|a, b| a.time.total_cmp(&b.time));
        found
    }

    /// Recover: the kept bytes of a record and the file they belong to. From now on the record belongs to this run
    /// (it goes when the document is saved or its changes are given up), and the next `open` of the file uses the
    /// baseline kept with it.
    pub fn take_recovery(&mut self, id: &str) -> Result<(String, Vec<u8>), String> {
        let record = self
            .recoveries()
            .into_iter()
            .find(|r| r.id == id)
            .ok_or("Those changes could not be found.")?;
        let bytes = fs::read(self.recovery_folder.join(format!("{}.pdf", record.id)))
            .map_err(|_| "Those changes could not be found.")?;
        let kept = fs::read(self.recovery_folder.join(format!("{}.json", record.id)))
            .ok()
            .and_then(|raw| serde_json::from_slice::<Value>(&raw).ok())
            .and_then(|v| serde_json::from_value::<Baseline>(v.get("baseline")?.clone()).ok());
        if let Some(baseline) = kept {
            self.recovered_baselines.insert(resolved(&record.path), baseline);
        }
        self.own_recoveries.insert(record.id);
        Ok((record.path, bytes))
    }

    /// Discard: the record and its bytes are deleted.
    pub fn discard_recovery(&mut self, id: &str) {
        if let Some(record) = self.recoveries().into_iter().find(|r| r.id == id) {
            self.remove_record(&record.id);
        }
    }

    // Signatures and initials: PNG files named by a random id, each kind in its own folder.

    fn ink_folder(&self, kind: InkKind) -> &Path {
        match kind {
            InkKind::Initials => &self.initials,
            InkKind::Signature => &self.signatures,
        }
    }

    fn is_ink_id(id: &str) -> bool {
        id.len() == 36
            && id
                .bytes()
                .all(|b| b == b'-' || b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    }

    pub fn list_signatures(&self, kind: InkKind) -> Result<Vec<Signature>, String> {
        let mut found: Vec<(String, PathBuf, f64)> = fs::read_dir(self.ink_folder(kind))
            .map_err(|e| e.to_string())?
            .flatten()
            .filter_map(|entry| {
                let name = entry.file_name().to_string_lossy().into_owned();
                let id = name.strip_suffix(".png").filter(|id| Self::is_ink_id(id))?.to_string();
                let modified = entry.metadata().map(|m| modified_ms(&m)).unwrap_or(0.0);
                Some((id, entry.path(), modified))
            })
            .collect();
        found.sort_by(|a, b| b.2.total_cmp(&a.2));
        found
            .into_iter()
            .map(|(id, file, _)| {
                Ok(Signature {
                    id,
                    png: fs::read(&file).map_err(|e| e.to_string())?,
                })
            })
            .collect()
    }

    pub fn add_signature(&self, png: &[u8], kind: InkKind) -> Result<String, String> {
        if png.len() > 4_000_000 || !png.starts_with(&PNG_MAGIC) {
            return Err("That signature could not be saved.".into());
        }
        let id = uuid::Uuid::new_v4().to_string();
        write_private(&self.ink_folder(kind).join(format!("{id}.png")), png)?;
        Ok(id)
    }

    pub fn remove_signature(&self, id: &str, kind: InkKind) -> Result<(), String> {
        if !Self::is_ink_id(id) {
            return Err("That signature does not exist.".into());
        }
        match fs::remove_file(self.ink_folder(kind).join(format!("{id}.png"))) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e.to_string()),
            _ => Ok(()),
        }
    }

    // Settings

    pub fn settings(&self) -> Settings {
        let saved = fs::read_to_string(&self.settings_file)
            .ok()
            .and_then(|raw| serde_json::from_str::<Value>(&raw).ok())
            .filter(Value::is_object);
        let Some(saved) = saved else {
            return Settings::default();
        };
        Settings {
            appearance: match saved.get("appearance").and_then(Value::as_str) {
                Some("light") => Appearance::Light,
                Some("dark") => Appearance::Dark,
                _ => Appearance::System,
            },
            welcomed: saved.get("welcomed") == Some(&Value::Bool(true)),
            auto_update: saved.get("autoUpdate") != Some(&Value::Bool(false)),
            narrow_sidebar: saved.get("narrowSidebar") == Some(&Value::Bool(true)),
        }
    }

    pub fn update(&self, change: impl FnOnce(&mut Settings)) -> Result<Settings, String> {
        let mut next = self.settings();
        change(&mut next);
        let text = serde_json::to_string_pretty(&next).map_err(|e| e.to_string())?;
        write_private(&self.settings_file, text.as_bytes())?;
        Ok(next)
    }

    // The window's place

    /// None on the first start, or when what was kept can't be read.
    pub fn place(&self) -> Option<Place> {
        serde_json::from_slice(&fs::read(&self.place_file).ok()?).ok()
    }

    pub fn set_place(&self, place: Place) -> Result<(), String> {
        write_private(&self.place_file, json!(place).to_string().as_bytes())
    }
}

#[cfg(test)]
#[path = "store_tests.rs"]
mod tests;
