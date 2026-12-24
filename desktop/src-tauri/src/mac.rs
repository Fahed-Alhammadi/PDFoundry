//! What only a Mac app needs from the system itself.
use std::ffi::c_void;
use std::sync::OnceLock;

use objc2::ffi;
use objc2::runtime::{AnyClass, AnyObject, Bool, Imp, Sel};
use objc2::{class, msg_send, sel};
use tauri::{AppHandle, Manager};

use crate::commands::AppState;
use crate::{window, Queue, MAIN_WINDOW};

static APP: OnceLock<AppHandle> = OnceLock::new();

/// The answers to "may the app quit?" (NSApplicationTerminateReply).
const CANCEL: usize = 0;
const NOW: usize = 1;

/// Quit in the Dock's menu, logging out and shutting down end the app without closing its window, so nothing asked about
/// unsaved changes (the app menu's Quit closes the window and is not affected). The system asks the app's delegate
/// first, but Tauri's has no answer; this gives it one. Called once, on the main thread.
pub fn ask_before_quitting(app: &AppHandle) {
    if APP.set(app.clone()).is_err() {
        return;
    }
    // SAFETY: on the main thread, with the application and its delegate alive for as long as the app runs. The method has
    // the signature its type string says: an NSUInteger from self, _cmd and one object.
    unsafe {
        let application: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
        let delegate: *mut AnyObject = msg_send![application, delegate];
        if delegate.is_null() {
            return;
        }
        let class = ffi::object_getClass(delegate) as *mut AnyClass;
        let method: unsafe extern "C-unwind" fn(*mut c_void, Sel, *mut c_void) -> usize = should_terminate;
        let added = ffi::class_addMethod(
            class,
            sel!(applicationShouldTerminate:),
            std::mem::transmute::<unsafe extern "C-unwind" fn(*mut c_void, Sel, *mut c_void) -> usize, Imp>(method),
            c"Q@:@".as_ptr(),
        );
        if added == Bool::YES {
            // Set again: AppKit notes which questions a delegate answers when it is set.
            let _: () = msg_send![application, setDelegate: delegate];
        }
    }
}

unsafe extern "C-unwind" fn should_terminate(_this: *mut c_void, _command: Sel, _sender: *mut c_void) -> usize {
    // A panic must not reach the system's code; then the app quits as it did before.
    std::panic::catch_unwind(quit_answer).unwrap_or(NOW)
}

fn quit_answer() -> usize {
    let Some(app) = APP.get() else {
        return NOW;
    };
    let (Some(state), Some(queue)) = (app.try_state::<AppState>(), app.try_state::<Queue>()) else {
        return NOW;
    };
    if window::may_quit(&state, queue.idle()) {
        return NOW;
    }
    // The question about unsaved changes; closing the window then ends the app.
    crate::bring_forward(app);
    if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
        let _ = window.close();
        return CANCEL;
    }
    NOW
}
