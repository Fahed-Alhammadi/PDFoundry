# PDFoundry for Mac, Windows and Linux

The desktop app for Mac, Windows and Linux: read, merge, edit and sign PDFs. [Download the latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest). Built with [Tauri 2](https://tauri.app): the window is TypeScript, HTML and CSS without a UI framework, shown in the web view the system already has (WebKit on the Mac, WebView2 on Windows, WebKitGTK on Linux); the app around it is Rust. Until 1.7.1 it was an Electron app; from 2.0.0 to 2.0.1 the Mac had a separate native Swift app, which 3.0.0 replaced with this one.

## Build and run

Requires Node.js 24 or later and Rust (stable). On the Mac, the Xcode command line tools. On Linux, also `libwebkit2gtk-4.1-dev`, `libgtk-3-dev` and `librsvg2-dev`; on Windows, the Microsoft C++ Build Tools (WebView2 is part of Windows 10 and 11).

```bash
npm install
npm run build            # the window into out/ui, which the Rust side embeds; also writes the About texts
npm run typecheck
npm test                 # unit tests: the PDF engine, OCR (offline), the update files, the license list
(cd src-tauri && cargo test)   # the Rust side: the store, files, updates, the window's calls (after npm run build)
npm run selftest         # the app's own checks in a real window
npm run screenshots      # sample documents, then each screen saved to PDFOUNDRY_SHOTS_DIR (default: a temp folder)
npm run tauri:dev        # a debug build of the app
npm run tauri:build      # installers into src-tauri/target/release/bundle/ (NSIS on Windows; AppImage and .deb on Linux; the .app on a Mac)
```

The self-test and the screenshots build the window with `npm run build:selftest`, the only build that has the test code (`src/ui/demo.ts`) in it, and a debug app with its own identifier (`io.pdfoundry.desktop.dev`) and use a temporary data folder, so they never touch an installed copy or its documents. For `npm run tauri:dev`, set `PDFOUNDRY_DATA` to a scratch folder to do the same; debug builds keep their data there, release builds ignore it.

## How it works

- **`src/core/pdf.ts`** is the PDF engine: pure functions from bytes to bytes, used by the window and by the tests. A position is a fraction of the page as displayed, from its top-left corner, and the engine converts it for the page's rotation and crop box (`geometry.ts`).
- **Marks are PDF annotations** (`annotations.ts`): highlights, drawings, signatures, text, shapes and comments each have their own appearance, so they look the same in every other PDF reader and can be selected later to move, resize or delete them. Page numbers and watermarks are drawn into the page itself (`pagestamps.ts`).
- **Redaction** (`redaction.ts`) replaces each redacted page with a picture of it with the areas painted black, removes the page's old content, marks and form fields, and drops every object nothing refers to before the file is written again.
- **Make Searchable** reads scanned pages with [Tesseract.js](https://github.com/naptha/tesseract.js) (Apache 2.0) in a web worker of the window (`src/ui/ocr.ts`), using English and Arabic data from [tessdata](https://github.com/tesseract-ocr/tessdata_best) (Apache 2.0). The worker, the engine and the data ship with the app in the window's `ocr/` folder. It never downloads anything and caches nothing. The text is added invisibly over the words (`ocrtext.ts`).
- **`src-tauri/`** is the app side, in Rust (Tauri). It owns the files (`store.rs`), updates (`updater.rs`) and the window. The window can only ask for the operations in `commands.rs`, and can read or save only files the user opened through a system dialog, a drop, or "Open with".
- **`src/ui/`** is the window: recent files, reader, page organizer, signatures, settings. PDFs are displayed with PDF.js and changed with pdf-lib.
- **Typed text becomes an image** before it is stamped onto the page. The browser draws the text, so Arabic and other scripts are shaped correctly.
- **Files are opened in place.** Nothing is copied into the app. Edits are kept in memory and written back to the same file on Save; Save As writes a new file and leaves the original alone. Closing a document, or the window, with unsaved changes asks first.
- **The start screen lists recent files** with their real locations. Removing one from the list never deletes the file.
- **Undo** keeps the last ten versions of the open document in memory.
- **Protected PDFs** open with their password. With a password that allows changes they can be edited, and every save encrypts them again with it; otherwise they are read-only.

## Privacy and security

- The window has a strict content security policy: it loads only the app's own files and cannot reach the network. A self-test check proves it.
- The window can call only the app's own commands (`src-tauri/capabilities/default.json`). It gets no file system or shell access; it can read or save only files on the recent list and the document it has open.
- The only network use is the update check on the Rust side, which reads `latest.json` from this repository's latest GitHub release and downloads the package named there.
- **About › Third-party licenses** lists the npm packages bundled into the window and every Rust crate linked into the app, with their license texts. `scripts/crates.mjs` reads the crates from `cargo metadata` for every release target (Mac, Windows and Linux; normal dependencies only, no build or dev dependencies and no proc-macros); `test/crates.test.ts` fails if one is missing, or if the release is built for a target that is not on the list. A crate that ships no license file gets the standard text from `scripts/licenses/`.

## Updates

Installed apps read `releases/latest/download/latest.json` once a day (never the GitHub API) and download a newer version in the background. Settings › Automatic updates turns the daily check off; Check for updates always works.

- **Mac** (`.app.tar.gz`), **Windows** (installer) and **Linux** (AppImage) updates are installed only if their signature matches the public key in `src-tauri/tauri.conf.json`; the signature also names the version. The new version is installed when you choose Restart to update, never by itself.
- The native Mac app of 2.0.x updated to this app through Sparkle with desktop 3.0.0, the last release that carried its feed (`appcast.xml` and a zip). Later releases do not, so a Mac still on 2.0.x needs the `.dmg` once.
- The **.deb** package and development runs only link to the release page.

## Testing an update on Windows

`scripts/windows-update-test.mjs` installs an older release on a Windows test machine, lets it update itself to the newest one through its own updater, checks the installed version and that a setting survived, then uninstalls everything. It needs a GUI helper and Playwright on that machine (see the comment at its top).

## Releasing

Set the version in `package.json`, `src-tauri/tauri.conf.json`, `src-tauri/Cargo.toml` (`scripts/check-desktop-version.sh` checks that they agree), update `whatsnew.txt`, commit, and push a tag `desktop-X.Y.Z`. The Desktop workflow tests on Windows, Linux and macOS (unless the pull request already passed with the same files), builds the Windows installers (x64, arm64) and the Linux AppImages and `.deb` packages (x86_64, arm64, on Ubuntu 22.04 so they run on glibc 2.35 and later), builds, signs and notarizes the universal Mac app (`scripts/mac-package.sh`: `.dmg`, `.app.tar.gz`), signs the updates, writes `latest.json`, and publishes one GitHub release.

## Icons

`assets/icon.png` and `assets/icon.icns` are rendered from the app icon by `Tools/make_desktop_icon.swift`, then `sips` and `iconutil` for the `.icns`. The Mac app ships `assets/icon.icns`, which has the Mac's shape, margin and shadow. The Windows and Linux icons in `src-tauri/icons/` are made from `assets/icon.png` with `npx tauri icon assets/icon.png`; delete the `icon.icns` it also writes there, which has no margin.
