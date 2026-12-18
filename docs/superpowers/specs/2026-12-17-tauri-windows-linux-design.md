# PDFoundry for Windows and Linux on Tauri (desktop 2.0.0)

Date: 2026-12-17. Status: owner asked to finish it and release ("finish everything and release"); the calls below
are mine where the owner did not decide them, marked **(my call)**.

## Why

The owner wants the desktop app off Electron: macOS becomes the native Swift app (branch `feat/native-mac`, done),
Windows and Linux move to Tauri (Rust). Both ship together as **desktop 2.0.0**. There are no desktop users yet, so
nothing has to be migrated.

## Goals

- Windows and Linux apps with every feature of the Electron 1.7.1 app, looking and working the same.
- Smaller downloads and less memory than Electron (system web view instead of a bundled Chromium).
- One release `desktop-2.0.0` carrying the Mac app (Swift, Sparkle) and the Windows/Linux apps (Tauri updater).
- Updates the global way (§15): checked once a day, downloaded in the background, "Restart to update", a Settings
  switch (on by default), signed with the project's one update key, read from a fixed file of the latest release.

## Non-goals

- No macOS build from Tauri (the Mac app is Swift).
- No migration of Electron settings, recent files or signatures (no users).
- No new features. No Windows code signing (§15, cost). No stores, no winget/apt.

## Approaches considered

1. **Keep the web interface and PDF engine, rewrite only the Electron main process in Rust (chosen, my call).**
   `desktop/src/ui` (window) and `desktop/src/core` (PDF engine on pdf-lib + pdf.js) are about 11,000 lines that work
   and are tested (139 node tests, 127 self-test checks). The window already talks to the main process through one
   narrow door (`src/ui/api.ts` over `window.pdfoundry.call`). Tauri runs the same TypeScript in the system web view
   (WebView2 on Windows, WebKitGTK on Linux); the door becomes Tauri commands. Fast, low risk, same look.
2. Rewrite the whole app in Rust with a native toolkit (egui/iced/gtk). Months of work, a different look on each
   system, and the PDF engine would have to be rebuilt (no mature Rust PDF editor). Dropped.
3. A Rust UI in the web view (Leptos/Yew) on the same TypeScript engine. Rewrites a working UI for no user gain. Dropped.

## Design

**Layout.** `desktop/` stays the Windows/Linux app. `desktop/src-tauri/` holds the Rust side (Tauri 2).
`src/main/` and `src/preload/` (Electron) are deleted; their behaviour moves to Rust. `src/core/` and `src/ui/` stay.
`src/ui/bridge.ts` replaces the preload: it implements the existing `Bridge` (`call`, `on`, `ready`, `pathOf`,
`platform`) with Tauri `invoke` and events, so `api.ts` and every screen keep their calls. App identifier
`io.pdfoundry.desktop`, product name PDFoundry, version 2.0.0 (one version: `desktop/package.json`,
`desktop/src-tauri/tauri.conf.json` and `Cargo.toml`, and the Mac target's MARKETING_VERSION all equal the tag).

**Bytes over the door.** PDFs travel as raw binary (Tauri 2 raw IPC bodies and `tauri::ipc::Response`), never as
JSON number arrays (a 50 MB PDF would be ~200 MB of JSON). (my call)

**Rust side, ported 1:1 from Electron with the same rules and the same tests:**
- `store`: recent files (60 max), pins, settings (`appearance`, `welcomed`, `autoUpdate` default on), open with a
  baseline (stamp + SHA-256) and Save that refuses when the file changed or is missing unless replaced; writes
  through an fsync'd exclusive temporary file then rename, following symlinks; Save As / parts never write over the
  sources or the open document and refuse an existing file when ".pdf" was added; `cleanName`; recovery copies in
  the app data folder (never for password documents); saved signatures and initials as PNGs. Same JSON file names
  in the app data folder. `store.test.ts` becomes Rust unit tests with the same cases.
- Window: one window; the close question (Save / Don't Save / Cancel, and the redaction question first) as native
  dialogs, the same event names to the window (`saveAndClose`, `redactionsOnClose`); a second launch or "Open with"
  hands its PDFs to the running window (single instance); files dropped on the window come from Tauri's drag-drop
  event (the web view has no file paths); the menu bar with the same items and accelerators sending `menu` events;
  appearance (system/light/dark) and `theme` events; links, clipboard, "Show in folder" through Tauri plugins;
  printing with the web view's print.
- Dialogs: open, save, folder, images, signature image through `tauri-plugin-dialog`, with the same filters and the
  same allow-list rule (the window may read or write only files the user picked, opened or saved, or listed as
  recent).

**Window security.** No remote content: a strict CSP, assets only from the app, no `fs`/`shell` permissions exposed to
the web view; only the app's own commands and the dialog/updater it needs in the capability file. The only network
use is the update check and download, done in Rust. (my call)

**Make Searchable (OCR).** tesseract.js runs in a web worker in the window with its core and the English + Arabic
data bundled with the app, so it stays offline. `ocrPage`/`ocrStop` keep their signatures. (my call: the Electron app
ran it in the main process; Rust has no maintained offline equivalent of the same quality.)

**Updates.** `tauri-plugin-updater`, feed `https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/latest.json`
(no GitHub API). Windows NSIS installer and Linux AppImage update themselves; the `.deb` and development runs only
link to the release page. `UpdateState` keeps its shape so Settings works unchanged.
The **same update key** signs them (§15, one key per project): the release script turns the Ed25519 key into
minisign signatures (the format Tauri checks) and the public key in `tauri.conf.json` is derived from the project's
public key; the script refuses a key that does not match it. (my call: reusing the key instead of a new secret)

**Packages.** Windows: NSIS setup `.exe` for x64 and arm64 (unsigned). Linux: AppImage and `.deb` for x64 and arm64.
File association for PDF ("Open with"). Names `PDFoundry-2.0.0-<os>-<arch>.<ext>`.

**Checks.** `npm test` (core tests), `tsc`, `cargo test`, `cargo clippy -D warnings`, `npm audit` and `cargo audit`.
The self-test (`src/ui/demo.ts`, 127 checks driving the real window) runs in a debug Tauri build on Windows and on
Linux (under Xvfb) in CI, with the `dev*` commands compiled only into debug builds. Screenshots for the website are
taken by the same run on Windows and Linux.

**Release workflow** (`desktop.yml`): tests; self-test Windows + Linux; packages Windows/Linux (x64, arm64); the Swift
Mac job (unchanged); on a `desktop-X.Y.Z` tag: check the tag against every version source, sign and notarize the Mac
app, write `appcast.xml` (Sparkle) and `latest.json` + `.sig` files (Tauri), publish one GitHub release marked Latest.

**Docs.** README, website, privacy page, `desktop/README.md`, CHANGELOG `2.0.0`, What's new: Windows/Linux are Tauri,
smaller, same features. Windows/Linux screenshots from the CI run.

## iOS (same push, owner's request)

PDFKit drops a PDF's title and author when it saves a file that was read without an Info dictionary. The Mac fixed it
with `keepingInfo`; iOS gets the same fix and a test. A new TestFlight build of 1.1.0 goes to internal testers
(the App Store version in review keeps its build; nothing there is touched).

## Left to the builder

Exact Rust crate versions (newest stable), how commands are split across Rust modules, the minisign key id bytes
(any fixed 8 bytes, the same in the key and the signatures), and how the self-test result file reaches CI.
