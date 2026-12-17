// The system dialogs: open, Save As, a folder for Split's parts, images, a signature image (main.ts's dialogs, with the
// same titles and filters), and the question asked before the window closes.
//
// Dialogs are shown from Rust, never from the window (it has no dialog permission). A dialog is user-paced, so it
// never runs on the store's queue: it is shown with the plugin's callback API (the main thread draws it, a helper
// thread waits for it), and only its answer is queued (`Job`), to do the store's part in order with everything else.
// While a dialog is open the queue keeps serving the window's other requests, and no lock is held.
//
// The window may read or write only what the user picked here: an opened PDF joins the recent list, Extract's PDF and
// the images are read once, and a picked folder is remembered for Split's parts.
use std::path::{Path, PathBuf};

use serde_json::{json, Value};
use tauri::{AppHandle, Manager, Runtime};
use tauri_plugin_dialog::{DialogExt, FilePath, MessageDialogButtons, MessageDialogKind, MessageDialogResult};

use crate::commands::{bytes_field, open_paths, pack, AppState, MAIN_WINDOW};
use crate::store::{clean_name, resolve};

/// The largest picture Choose Image reads (a phone photo is a few MB).
pub const MAX_SIGNATURE_IMAGE: u64 = 50 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Filter {
    pub name: &'static str,
    pub extensions: &'static [&'static str],
}

const PDFS: Filter = Filter {
    name: "PDF documents",
    extensions: &["pdf"],
};
const IMAGES: Filter = Filter {
    name: "Images",
    extensions: &["png", "jpg", "jpeg"],
};
const SIGNATURE_IMAGES: Filter = Filter {
    name: "Images",
    extensions: &["png", "jpg", "jpeg", "webp"],
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Kind {
    OpenFile,
    OpenFiles,
    Folder,
    Save { directory: PathBuf, file_name: String },
}

/// A file dialog to show: which call it answers, its title, what it picks and its filters.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Question {
    pub call: &'static str,
    pub title: String,
    pub kind: Kind,
    pub filters: Vec<Filter>,
}

impl Question {
    /// The self-test's stand-in answer for this dialog (`devAnswer`), if it has one.
    pub fn dev_key(&self) -> Option<&'static str> {
        match self.call {
            "saveAs" => Some("save"),
            "pickPdf" => Some("pick"),
            "pickFolder" => Some("folder"),
            "pickSignatureImage" => Some("image"),
            _ => None,
        }
    }
}

/// The dialog a `pick` call shows. None: not a call that shows a dialog.
pub fn pick_question(name: &str, args: &Value) -> Option<Question> {
    let (call, title, kind, filters) = match name {
        "openDialog" => ("openDialog", "Open PDF".to_string(), Kind::OpenFiles, vec![PDFS]),
        "pickPdf" => (
            "pickPdf",
            args.get(0)
                .and_then(Value::as_str)
                .unwrap_or("Extract Pages")
                .to_string(),
            Kind::OpenFile,
            vec![PDFS],
        ),
        "pickFolder" => (
            "pickFolder",
            "Choose a Folder for the Parts".to_string(),
            Kind::Folder,
            vec![],
        ),
        "pickImages" => (
            "pickImages",
            "Create from images".to_string(),
            Kind::OpenFiles,
            vec![IMAGES],
        ),
        "pickSignatureImage" => (
            "pickSignatureImage",
            "Choose an Image of Your Signature".to_string(),
            Kind::OpenFile,
            vec![SIGNATURE_IMAGES],
        ),
        _ => return None,
    };
    Some(Question {
        call,
        title,
        kind,
        filters,
    })
}

/// Save As: starts in the folder of the file it came from (`beside`) when that folder is there, else in Documents,
/// with the suggested name cleaned.
pub fn save_question(suggested: &Value, beside: &Value, documents: &Path, exists: impl Fn(&Path) -> bool) -> Question {
    let directory = beside
        .as_str()
        .and_then(|file| Path::new(file).parent().map(Path::to_path_buf))
        .filter(|folder| !folder.as_os_str().is_empty() && exists(folder))
        .unwrap_or_else(|| documents.to_path_buf());
    let file_name = format!("{}.pdf", clean_name(suggested.as_str().unwrap_or("")));
    Question {
        call: "saveAs",
        title: "Save As".into(),
        kind: Kind::Save { directory, file_name },
        filters: vec![PDFS],
    }
}

fn file_name(path: &Path) -> String {
    path.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// The answer to a `pick` call once the user chose (`picked` empty: cancelled), packed like every answer with bytes.
pub fn answer_pick(state: &AppState, call: &str, picked: &[PathBuf]) -> Result<Vec<u8>, String> {
    let first = picked.first();
    let (value, blobs): (Value, Vec<Vec<u8>>) = match call {
        // Opened files join the recent list (which lets the window read and save them).
        "openDialog" => {
            let paths: Vec<Value> = picked.iter().map(|p| json!(p.to_string_lossy())).collect();
            (open_paths(state, &Value::Array(paths)), vec![])
        }
        // Extract Pages: read once, not listed, so this grants no access beyond this read.
        "pickPdf" => match first {
            None => (Value::Null, vec![]),
            Some(file) => {
                let bytes = state.store().read_once(&file.to_string_lossy())?;
                let value = json!({ "path": file.to_string_lossy(), "name": file_name(file), "bytes": bytes_field(0) });
                (value, vec![bytes])
            }
        },
        // Split's parts: the only folders the window may look into or write new files in.
        "pickFolder" => match first {
            None => (Value::Null, vec![]),
            Some(folder) => {
                let folder = resolve(folder);
                state.pick_folder(folder.clone());
                (json!(folder.to_string_lossy()), vec![])
            }
        },
        "pickImages" => {
            let mut value = Vec::new();
            let mut blobs = Vec::new();
            for (i, file) in picked.iter().enumerate() {
                let bytes = std::fs::read(file).map_err(|_| "This image could not be opened.".to_string())?;
                let name = file_name(file);
                let stem = match name.rfind('.') {
                    Some(dot) if dot > 0 => name[..dot].to_string(),
                    _ => name.clone(),
                };
                let png = name.to_ascii_lowercase().ends_with(".png");
                value.push(json!({ "name": stem, "type": if png { "png" } else { "jpeg" }, "bytes": bytes_field(i) }));
                blobs.push(bytes);
            }
            (Value::Array(value), blobs)
        }
        // A signature from a picture: read once, nothing remembered.
        "pickSignatureImage" => match first {
            None => (Value::Null, vec![]),
            Some(file) => {
                let bytes = read_image(file)?;
                (json!({ "name": file_name(file), "bytes": bytes_field(0) }), vec![bytes])
            }
        },
        _ => return Err("Not allowed.".into()),
    };
    Ok(pack(value, &blobs))
}

fn read_image(file: &Path) -> Result<Vec<u8>, String> {
    let refused = || "This image could not be opened.".to_string();
    let size = std::fs::metadata(file).map_err(|_| refused())?.len();
    if size > MAX_SIGNATURE_IMAGE {
        return Err(refused());
    }
    std::fs::read(file).map_err(|_| refused())
}

fn into_paths(picked: Option<Vec<FilePath>>) -> Vec<PathBuf> {
    picked
        .unwrap_or_default()
        .into_iter()
        .filter_map(|p| p.into_path().ok())
        .collect()
}

/// Shows a file dialog over the window and hands the chosen paths to `done` (empty: cancelled) on a helper thread.
/// Debug builds take the self-test's stand-in answer instead, when it gave one.
pub fn ask<R: Runtime>(app: &AppHandle<R>, question: Question, done: impl FnOnce(Vec<PathBuf>) + Send + 'static) {
    if let Some(answer) = question
        .dev_key()
        .and_then(|key| app.state::<AppState>().take_dev_answer(key))
    {
        return done(vec![PathBuf::from(answer)]);
    }
    let mut dialog = app.dialog().file().set_title(&question.title);
    for filter in &question.filters {
        dialog = dialog.add_filter(filter.name, filter.extensions);
    }
    if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
        dialog = dialog.set_parent(&window);
    }
    match question.kind {
        Kind::OpenFile => dialog.pick_file(move |p| done(into_paths(p.map(|p| vec![p])))),
        Kind::OpenFiles => dialog.pick_files(move |p| done(into_paths(p))),
        Kind::Folder => dialog
            .set_can_create_directories(true)
            .pick_folder(move |p| done(into_paths(p.map(|p| vec![p])))),
        Kind::Save { directory, file_name } => dialog
            .set_directory(directory)
            .set_file_name(file_name)
            .save_file(move |p| done(into_paths(p.map(|p| vec![p])))),
    }
}

/// Which of three buttons was chosen: 0, 1, or 2 (the last one, also when the dialog was dismissed).
pub fn choice(result: &MessageDialogResult, labels: &[&str; 3]) -> usize {
    match result {
        MessageDialogResult::Yes => 0,
        MessageDialogResult::No => 1,
        MessageDialogResult::Custom(label) if label == labels[0] => 0,
        MessageDialogResult::Custom(label) if label == labels[1] => 1,
        _ => 2,
    }
}

/// A question with three buttons over the window; `done` gets the chosen button (see `choice`) on a helper thread.
pub fn ask_message<R: Runtime>(
    app: &AppHandle<R>,
    message: &str,
    labels: [&'static str; 3],
    done: impl FnOnce(usize) + Send + 'static,
) {
    let mut dialog =
        app.dialog()
            .message(message)
            .kind(MessageDialogKind::Info)
            .buttons(MessageDialogButtons::YesNoCancelCustom(
                labels[0].into(),
                labels[1].into(),
                labels[2].into(),
            ));
    if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
        dialog = dialog.parent(&window);
    }
    dialog.show_with_result(move |result| done(choice(&result, &labels)));
}

#[cfg(test)]
#[path = "dialogs_tests.rs"]
mod tests;
