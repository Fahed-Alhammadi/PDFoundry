<p align="center"><img src="Website/assets/icon.png" alt="" width="88"></p>

<h1 align="center">PDFoundry</h1>

<p align="center">Read, merge, edit, fill in and sign PDFs.<br>Private, on your device, with no account. For iPhone, iPad, Android, macOS, Windows and Linux.</p>

<p align="center">
  <a href="CHANGELOG.md"><img src="https://img.shields.io/github/v/release/Fahed-Alhammadi/PDFoundry?display_name=release&label=desktop&color=E2511B" alt="Latest desktop release"></a>
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/ios.yml"><img src="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/ios.yml/badge.svg?branch=main" alt="iOS build and tests"></a>
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/android.yml"><img src="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/android.yml/badge.svg?branch=main" alt="Android build and tests"></a>
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/desktop.yml"><img src="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/desktop.yml/badge.svg?branch=main" alt="Desktop build and tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2B3042" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://play.google.com/store/apps/details?id=io.pdfoundry.app"><img src="Website/assets/google-play-badge.png" alt="Get it on Google Play" height="80"></a>
</p>

<p align="center">
  <a href="https://fahed-alhammadi.github.io/PDFoundry/">Website</a> ·
  <a href="#apps">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="CHANGELOG.md">What's new</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/issues">Support</a>
</p>

<p align="center"><img src="screenshots/desktop/macos/02-signed.png" alt="PDFoundry on a Mac: a rental agreement with a highlighted sentence and a signature on the tenant's line, above the Markup, Fill &amp; Sign and Pages bar." width="860"></p>

PDFoundry is a small PDF app that does a few jobs well: reading, merging and splitting, marking up and redacting, filling in forms, signing, password protection, and making scanned pages searchable. It works entirely on the device. The iPhone and iPad app is native Swift and the Android app is native Kotlin. The computer app is one app for Mac, Windows and Linux, built with Tauri: a small Rust app around the system's own web view.

> **Status:** the desktop app and the [Android app](https://play.google.com/store/apps/details?id=io.pdfoundry.app) are released. The iPhone and iPad app is in App Store review; until it is public you can try it through the [TestFlight beta](https://testflight.apple.com/join/grpTscFZ). Most testing so far has been on simulators and emulators; see [Known limitations](#known-limitations).

## Why PDFoundry

- **Nothing leaves your device.** No account, no server, no analytics and no ads. The phone apps make no network requests at all; the computer apps go online only to check for their own updates.
- **Your files stay where they are.** A PDF opens in place, with no copy made. The computer app writes only when you choose Save. The phone apps save each change and can revert to the file as you opened it.
- **Real PDF marks.** Highlights, shapes, comments, signatures and form values are standard PDF annotations and fields, so other PDF apps show and keep them.
- **The whole toolbox in one app.** Merge, split, extract, compress, redact, password-protect, page numbers, watermarks and offline text recognition in English and Arabic.
- **Free and open source** under the MIT License.

## Contents

- [Apps](#apps)
- [Features](#features)
- [Everyday use](#everyday-use)
- [Updating](#updating)
- [Backup and restore](#backup-and-restore)
- [Configuration](#configuration)
- [Tech stack](#tech-stack)
- [Project structure](#project-structure)
- [Build from source](#build-from-source)
- [Known limitations](#known-limitations)
- [Privacy](#privacy)
- [Security](#security)
- [Support](#support)
- [Contributing](#contributing)
- [License](#license)

## Apps

| App | What it does | Get it |
|---|---|---|
| Android (8 or later) | Read, mark up, fill in, sign and organize PDFs; scan paper with Google's document scanner; every tool in the Tools tab | <a href="https://play.google.com/store/apps/details?id=io.pdfoundry.app"><img src="Website/assets/google-play-badge.png" alt="Get it on Google Play" height="54"></a> |
| iPhone and iPad (iOS 26 or later) | The same, with Apple Pencil, the document camera and Files integration | In App Store review. Try it now: [join the TestFlight beta](https://testflight.apple.com/join/grpTscFZ) |
| Mac, Windows and Linux | The same tools on a computer, in one [Tauri](https://tauri.app) app; files open in place and are written when you choose Save | [Releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) |

### Android

<p align="center">
  <img src="screenshots/android/phone/01-library.png" width="23%" alt="Document library on Android">
  <img src="screenshots/android/phone/02-fill-sign.png" width="23%" alt="A form filled in and signed on Android">
  <img src="screenshots/android/phone/07-tools.png" width="23%" alt="The Tools tab on Android">
  <img src="screenshots/android/phone/09-split.png" width="23%" alt="Split PDF on Android">
</p>

<p align="center"><a href="https://play.google.com/store/apps/details?id=io.pdfoundry.app"><img src="Website/assets/google-play-badge.png" alt="Get it on Google Play" height="70"></a></p>

Install PDFoundry from [Google Play](https://play.google.com/store/apps/details?id=io.pdfoundry.app). It runs on Android 8 or later and asks for no permissions. Version 1.3.1.

### iPhone and iPad

<p align="center">
  <img src="screenshots/ios/iphone-6.9/01-library.png" width="23%" alt="Document library on iPhone">
  <img src="screenshots/ios/iphone-6.9/08-fill-sign.png" width="23%" alt="A form filled in and signed on iPhone">
  <img src="screenshots/ios/iphone-6.9/05-pages.png" width="23%" alt="Page organizer on iPhone">
  <img src="screenshots/ios/iphone-6.9/07-about.png" width="23%" alt="About PDFoundry on iPhone">
</p>

<p align="center">
  <img src="screenshots/ios/ipad-13/01-library.png" width="32%" alt="Document library on iPad">
  <img src="screenshots/ios/ipad-13/07-tools.png" width="32%" alt="The Tools tab on iPad">
  <img src="screenshots/ios/ipad-13/02-fill-sign.png" width="32%" alt="A form filled in and signed on iPad">
</p>

Version 1.1.0 is in App Store review. It needs iOS 26 or later; the App Store link will be added here once the app is approved.

To test it before then, install Apple's TestFlight app and [join the PDFoundry beta](https://testflight.apple.com/join/grpTscFZ). Beta builds may be newer than the App Store version; send feedback with a screenshot from the TestFlight app.

### Mac, Windows and Linux

<p align="center">
  <img src="screenshots/desktop/macos/01-library.png" width="49%" alt="Recent files on a Mac: PDFs shown as page previews, with a search field and the Open button">
  <img src="screenshots/desktop/macos/11-tools.png" width="49%" alt="The Tools page on a Mac: Create, Combine &amp; split, Protect &amp; optimize and Enhance">
  <img src="screenshots/desktop/windows/01-library.png" width="49%" alt="Recent files on Windows: four PDFs shown as page previews, with a search field and the Open button">
  <img src="screenshots/desktop/windows/02-signed.png" width="49%" alt="A rental agreement on Windows with a highlighted sentence and a signature on the tenant's line, above the Markup, Fill &amp; Sign and Pages bar">
  <img src="screenshots/desktop/linux/11-tools.png" width="49%" alt="The Tools page on Linux: Create, Combine &amp; split, Protect &amp; optimize and Enhance">
  <img src="screenshots/desktop/linux/06-settings.png" width="49%" alt="Settings on Linux: appearance, signatures, recent files and the Automatic updates switch">
</p>

The computer app is built with [Tauri](https://tauri.app): a small Rust app that shows the interface in the web view the system already has (WebKit on the Mac, WebView2 on Windows, WebKitGTK on Linux). It is the same app on all three, with the same tools and the same Save button. More screenshots, including dark mode, are in `screenshots/desktop/macos/`, `windows/` and `linux/`.

Download the file for your system from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) (version 3.0.0):

- **Mac (macOS 13 or later, Apple silicon and Intel):** `PDFoundry-X.Y.Z.dmg`. Open it and drag PDFoundry to Applications. It is signed and notarized by Apple, so it opens without warnings.
- **Windows 10 or 11:** `PDFoundry-X.Y.Z-windows-x64.exe`, or `-windows-arm64.exe` for an ARM computer. The installer is not code-signed, so Windows SmartScreen may say it protected your PC the first time: choose **More info**, then **Run anyway**. It installs for your user account only and needs no administrator rights.
- **Linux:** `PDFoundry-X.Y.Z-linux-x64.AppImage` or `.deb`, also for arm64. They need glibc 2.35 or later and WebKitGTK 4.1 (built on Ubuntu 22.04 and self-tested on Ubuntu 24.04; other distributions are not tested). Make the AppImage executable (`chmod +x`) and run it; install the `.deb` with `sudo apt install ./PDFoundry-X.Y.Z-linux-x64.deb`.

The Mac app, the Windows app and the AppImage check for updates once a day, download them in the background and offer **Restart to update** (see [Updating](#updating)). The `.deb` does not update itself; it links to the releases page when a new version is out.

**Coming from the Mac app 2.0.x?** It updates itself to 3.0.0 like any other update. Your saved signatures and initials, the appearance and the Automatic updates switch come over. The recent files and pins start empty, and documents are now written when you choose **Save** (⌘S), as on Windows and Linux, instead of automatically. See the [changelog](CHANGELOG.md).

**Coming from 1.x?** The Electron 1.x app does not update itself and keeps saying it is up to date. Download the new version once. On the Mac, choose **Replace** when you drag it to Applications; on Windows, uninstall PDFoundry 1.x first; on Linux, remove the old package or AppImage. Settings, saved signatures and the recent files list start empty. See the [changelog](CHANGELOG.md) for details.

## Features

| | iPhone and iPad | Android | Mac, Windows and Linux |
|---|---|---|---|
| **Read** | Open a PDF where it is in Files, or receive one from Mail, Safari or the share sheet. Search the text. Scroll vertically or sideways | Open a PDF where it is with the file picker, or receive one from any app's share menu. Search the text. Pinch to zoom | Open a PDF where it is, or drop it onto the window. Search the text. Zoom |
| **Scan and create** | Scan paper with the camera. Build a PDF from photos | Scan paper with Google's document scanner. Build a PDF from photos | Build a PDF from images. No scanning |
| **Merge** | Select documents, drag them into order, merge | Select documents, order them with arrows, merge | Select documents, order them with arrows, merge |
| **Split** | Split a PDF into every page, every few pages, or the page ranges you type. The original is not changed | Same | Same, into a folder you choose |
| **Tools** | A Tools tab in four sections. Create: Scan Document, Create from Photos, Export as Images. Combine & split: Merge PDFs, Extract Pages, Split PDF. Protect & optimize: Password-protect, Compress, Redact. Enhance: Make Searchable, Page Numbers, Watermark | Same | A Tools page in the sidebar with the same sections and tools, except scanning: Create from Images instead of Scan Document and Create from Photos |
| **Reader** | A bar with three labelled groups: Markup, Fill & Sign and Pages, plus Undo and Redo. Contents jumps through the PDF's table of contents. Document Info shows file details and edits title, author, subject and keywords. Page Numbers, Watermark and Make Searchable are also in the More menu | Same | Same |
| **Markup** | Select text, then highlight (four colours), underline or strike through. Shapes: rectangle, ellipse, line and arrow. Comments as sticky notes | Same | Same |
| **Marks** | Every mark is a real PDF annotation, so other PDF apps show it. Tap a mark later, even after reopening the file, to move, resize or delete it. Highlights, underlines and strikethroughs can be deleted but not moved | Same | Same, with a click |
| **Redact** | Draw boxes or select text, then tap **Apply**. Each redacted page becomes an image, so the hidden text is really gone from the file | Same | Same |
| **Export and compress** | Export pages as PNG or JPEG images, at screen or print quality. Compress makes a smaller copy; the text stays selectable | Same | Same |
| **Enhance** | Make Searchable recognises the text of scanned pages (English and Arabic, fully offline) so it can be searched and selected. Add page numbers or a text watermark | Same | Same |
| **Text and drawing** | Type anywhere. Draw with a finger or Apple Pencil | Type anywhere (Arabic shapes correctly). Draw with a finger or stylus, or with a highlighter pen | Type anywhere (Arabic shapes correctly). Draw with the mouse or a pen, or with a highlighter pen |
| **Fill & Sign** | Signature, Initials, Text, Date, ✓ and ✗. Draw a signature or initials, or choose a picture of them (the paper is removed automatically), reuse them, drag and resize before placing | Same (✓ and ✗ share one Mark button on narrow phones) | Same |
| **Forms** | Fill in a PDF's own form fields: text, check boxes, radio buttons, lists, and signature fields. Values stay real form fields, so other apps can still read and change them | Same | Same |
| **Pages** | Reorder by dragging. Rotate, duplicate, extract, delete, add blank pages, crop | Reorder with arrows. Rotate, duplicate, extract, delete, add blank pages, crop | Reorder by dragging or with arrows. Rotate, duplicate, extract, delete, add blank pages, crop |
| **Undo** | Undo and redo recent edits. Revert to Original puts the file back as it was when you opened it | Undo and redo the last ten changes while the document is open. Revert to original puts the file back as it was when you opened it | Undo and redo the last ten changes; nothing is written until you save |
| **Safe saving** | Before every save PDFoundry checks whether another app or device changed the file. If so, nothing is written and you choose: Save a Copy, Reload or Replace. A save that was interrupted can be undone at the next launch | Same check. A save that was cut short is finished only when the file is certainly the half-written one, never over a newer version | Same check. Saves are flushed to disk before the file is swapped in, and unsaved changes are kept for recovery if the app closes unexpectedly (not for password-protected files) |
| **Manage** | Rename, duplicate, share, print, delete, pin to the top. A file opened where it is can be removed from the list or copied into the app; the file itself is not touched. A file opened twice is listed once | Same | Save, Save As, print. A list of recent files, with pins at the top |
| **Storage** | Files you open stay where you keep them, and changes are saved to the same file. Scans, new PDFs and received files go in the app's folder in Files | Files you open stay where you keep them, and changes are saved to the same file. Scans, new PDFs and received files are kept inside the app | Files stay where you keep them. Changes are written when you choose Save |
| **Passwords** | Protect a PDF with a password (Tools or the reader's More menu), or remove it. A protected PDF can be edited once you enter its password, and every save keeps it | Same | Same |
| **Accessibility** | Works with VoiceOver, larger text sizes, Dark Mode, Increase Contrast and Reduce Motion (checked on iPhone and iPad) | Not checked yet | Not checked yet |
| **Permissions** | Camera, asked only when you tap Scan Document. Adding to your photo library, asked only when you tap Save Image in the share sheet after Export as Images. If camera access is off, Scan Document says so and offers Open Settings | None | None. Goes online only to check for its own updates, which you can switch off in Settings |

On every platform, marks and signatures are saved in the PDF itself as standard annotations, so they look the same in every other PDF reader. Passwords are used only while a document is open: they are never stored, and a protected file keeps its password after every edit. A file whose owner restricts changes, with a separate owner password you don't have, opens read-only.

## Everyday use

| To | iPhone and iPad | Android | Mac, Windows and Linux |
|---|---|---|---|
| Add a document | **+** in the library: Open from Files, Scan Document, or Create from Photos | **+** in the library: Open PDF, Scan document, or Create from photos | **Open**, or drop a PDF on the window. Create from images is in the **…** menu |
| Merge | **Tools > Merge PDFs**, or **Select** in the library, choose documents, tap the merge button | **Tools > Merge PDFs**, or press and hold to select, choose documents, tap the merge button | **Tools > Merge PDFs**, or **Select**, choose files, **Merge**, then say where to save |
| Extract pages | **Tools > Extract Pages**, pick a document, tick pages, **Extract**. The original is not changed | Same | Same, then say where to save |
| Split | **Tools > Split PDF**, pick a document, choose every page, every N pages or custom ranges, **Split**. The parts are named "(part 1)", "(part 2)" and so on | Same | Same, then choose a folder |
| Protect with a password | **Tools > Password-protect**, or **…** then **Protect with Password** in the reader. Type the password twice. It can't be recovered if you forget it | **Tools > Password-protect**, or **⋮** then **Protect with Password** | **Tools > Password-protect**, or **…** then **Protect with Password** |
| Remove a password | Open the document with its password, then **…** then **Remove Password** | **⋮** then **Remove Password** | **…** then **Remove Password** |
| Highlight, underline, strike through | **Markup**, then the tool, then select the words | **Markup**, then the tool, then drag across the words | **Markup**, then the tool, then select the words |
| Add text | **Markup** or **Fill & Sign**, then **Text**, type, drag the text into place, tap **Place** | Same | Same |
| Draw | **Markup**, then **Draw**, draw, tap **Done** | Same | Same |
| Add a shape or comment | **Markup**, then the shape (rectangle, ellipse, line or arrow) or **Comment**, then drag or tap on the page | Same | Same |
| Move, resize or delete a mark | Tap the mark, then drag it, drag its handles, or **Delete**. Highlights, underlines and strikethroughs can only be deleted | Same | Click the mark, then the same |
| Redact | **Markup**, then **Redact**, draw boxes or select text, then **Apply**. Also **Tools > Redact** | Same | Same |
| Export as images | **Tools > Export as Images**, pick a document, choose PNG or JPEG and screen or print quality | Same | Same, then say where to save |
| Compress | **Tools > Compress**, pick a document. A smaller copy is made; the original is not changed | Same | Same, then say where to save |
| Make searchable, page numbers, watermark | **Tools**, or **…** in the reader, then **Make Searchable**, **Page Numbers** or **Watermark** | **Tools**, or **⋮** in the reader | **Tools**, or **…** in the reader |
| Fill in a form | Tap a field and type, or tap a box to tick it | Same | Click a field and type, then **Save** |
| Sign | **Fill & Sign**, then **Signature** (or **Initials**), draw one, choose an image, or pick a saved one, position it, tap **Place**. Tapping a signature field signs it directly. The bar stays in Fill & Sign for the next one | Same | Same |
| Date, tick or cross | **Fill & Sign**, then **Date**, **✓** or **✗**, position it, tap **Place** | Same | Same |
| Edit pages | **Pages** in the reader's bar | **Pages** in the reader's bar | **Pages** in the bar, the grid button in the toolbar, or **View > Organize Pages** |
| Remove an edit | Tap a mark, then **Delete**, or tap **Undo** | Same | Click a mark, then **Delete**, or **Undo** |
| Undo everything since opening | **…** then **Revert to Original** | **⋮** then **Revert to original** | Close without saving |
| Save | Saved automatically, to the same file | Saved automatically, to the same file | **Save** (Ctrl+S or ⌘S), or **Save As** for a new file |

## Updating

- **Mac, Windows and Linux:** the app checks for a new version once a day, downloads it in the background and offers **Restart to update**. It never restarts by itself. Switch **Automatic updates** off in Settings to check only when you choose **Check for updates**. Updates are signed and checked before they are installed. The `.deb` package does not install updates itself: it shows that a new version is out and links to the releases page.
- **From desktop 1.x:** the Electron app does not update itself. Download the new version once from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest); see [Coming from 1.x](#mac-windows-and-linux).
- **iPhone, iPad and Android:** updates come through the App Store and Google Play.

Each app shows the notes for the installed version under **Settings › About PDFoundry › What's new**. All releases are listed in [CHANGELOG.md](CHANGELOG.md).

## Backup and restore

PDFoundry has no account and no cloud copy, so your documents are only as safe as the place you keep them.

- **Files you open** stay where they are (Files, Google Drive, a folder on your computer). Back them up as you back up that place.
- **iPhone and iPad:** scans, new PDFs and received files are in the PDFoundry folder of the Files app, which is part of the device backup.
- **Android:** scans, new PDFs and received files are kept inside the app. Use **Share** to copy a document elsewhere. Android's own device backup may include them if it is turned on.
- **Saved signatures and initials** are kept inside each app and are not synced between devices. On a new device that was not restored from a backup, draw them again or choose a picture of them.

## Configuration

The apps need no API keys, servers or environment variables. Their settings (appearance, the computer apps' automatic updates, saved signatures) are in each app's Settings tab.

## Tech stack

| | iPhone and iPad | Android | Mac, Windows and Linux |
|---|---|---|---|
| Language | Swift 6, strict concurrency, main-actor default isolation | Kotlin | TypeScript for the window, Rust for the app |
| UI | SwiftUI with Liquid Glass | Jetpack Compose, Material 3 | [Tauri 2](https://tauri.app) with the system web view (WebKit, WebView2, WebKitGTK); plain HTML and CSS, no framework |
| PDF engine | PDFKit | [PdfBox-Android](https://github.com/TomRoush/PdfBox-Android) for editing, the platform `PdfRenderer` for display | [pdf-lib](https://github.com/cantoo-scribe/pdf-lib) for editing, [PDF.js](https://mozilla.github.io/pdf.js/) for display |
| Drawing | PencilKit | Compose canvas | Canvas |
| Scanning | VisionKit document camera | ML Kit document scanner | None |
| Text recognition (OCR) | Apple Vision | [Tesseract](https://github.com/tesseract-ocr/tesseract) | [Tesseract](https://github.com/tesseract-ocr/tesseract) (tesseract.js) |
| Minimum OS | iOS 26.0 | Android 8.0 (API 26) | macOS 13 or later (Apple silicon, Intel); Windows 10 or later (x64, arm64); Linux with glibc 2.35 or later (x86_64, arm64) |
| Project | [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`project.yml`) | Gradle (Kotlin DSL) | npm and esbuild for the window, Cargo and the Tauri CLI for the app and its installers |
| Tests | Swift Testing | Instrumented JUnit tests | Node test runner and `cargo test`, plus a self-test in a real window |

The iOS app has no third-party dependencies. The computer app bundles everything its window needs, so the window never uses the network; its Rust side uses Tauri and its plugins (dialogs, clipboard, opener, single instance, updater).

## Project structure

```
PDFoundry/
├── project.yml                 # XcodeGen project definition (iOS)
├── PDFoundry/                  # iOS app
│   ├── App/                    # Entry point and tab layout
│   ├── Core/                   # Library store, PDF operations, signature store, brand
│   ├── Features/
│   │   ├── Library/            # Document grid, import, scan, merge
│   │   ├── Reader/             # PDF view, markup, drawing, placement
│   │   ├── Pages/              # Page organizer
│   │   ├── Sign/               # Signature pad and saved signatures
│   │   └── Settings/           # Settings and About
│   └── Resources/              # Asset catalog, privacy manifest, What's new notes
├── PDFoundryTests/             # iOS unit tests
├── android/                    # Android app
│   ├── app/src/main/           # Kotlin sources: data/ (PDF engine, library), ui/ (screens)
│   ├── app/src/androidTest/    # PDF engine tests
│   ├── play/                   # Google Play listing text and store images
│   └── whatsnew/               # Release notes (Google Play and About › What's new)
├── desktop/                    # Mac, Windows and Linux app (Tauri)
│   ├── src/core/               # PDF engine, shared by the window and the tests
│   ├── src/ui/                 # The window: recent files, reader, organizer, settings
│   ├── src-tauri/              # The app in Rust: file access, updates, menus, window
│   ├── scripts/                # Build, self-test, update feed and license list
│   └── test/                   # Unit tests of the window and the PDF engine
├── AppStore/                   # App Store listing text, store images, release notes
├── Tools/                      # Scripts that render the icons and store images
├── scripts/                    # CI helpers: TestFlight, Mac packaging, desktop release and update signing
├── Website/                    # Project website (GitHub Pages)
├── CHANGELOG.md                # Every release, newest first
├── SECURITY.md                 # How to report a vulnerability
├── screenshots/                # Screenshots by platform
└── .github/workflows/          # iOS, Android, desktop and website workflows
```

## Build from source

```bash
git clone https://github.com/Fahed-Alhammadi/PDFoundry.git
cd PDFoundry
```

### iPhone and iPad

Requires Xcode 27 or later and XcodeGen (`brew install xcodegen`).

```bash
xcodegen generate
open PDFoundry.xcodeproj
```

Select the **PDFoundry** scheme and run. To run on a device, set your own team under *Signing & Capabilities*, or `DEVELOPMENT_TEAM` in `project.yml`.

### Android

Requires JDK 21 and the Android SDK. Open the `android/` folder in Android Studio, or build from the command line:

```bash
cd android
./gradlew :app:assembleDebug
```

The debug build installs next to a Play Store copy, under the ID `io.pdfoundry.app.debug`. See [android/README.md](android/README.md) for release signing.

### Mac, Windows and Linux

Requires Node.js 24 or later and Rust (stable, with `rustup`). On the Mac, the Xcode command line tools. On Linux, also the WebKitGTK and GTK development packages (`sudo apt install libwebkit2gtk-4.1-dev libgtk-3-dev librsvg2-dev`). On Windows, the Microsoft C++ Build Tools.

```bash
cd desktop
npm install
npm run tauri:dev       # a debug build of the app
npm run tauri:build     # the installers, in desktop/src-tauri/target/release/bundle/
```

To run a debug build next to an installed copy without touching its settings, set `PDFOUNDRY_DATA` to a scratch folder first: debug builds keep their data there. `scripts/mac-package.sh` makes the universal Mac `.dmg`, `.zip` and `.app.tar.gz` of a release. See [desktop/README.md](desktop/README.md).

### Tests

```bash
# iOS: unit tests on a simulator
xcodebuild test -project PDFoundry.xcodeproj -scheme PDFoundry \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro'

# Android: PDF engine and document list tests on a running emulator or device
cd android && ./gradlew :app:connectedDebugAndroidTest

# Mac, Windows and Linux: unit tests of the window, the Rust tests, then the self-test in a real window
cd desktop && npm run build && npm test && (cd src-tauri && cargo test) && npm run selftest
```

All three suites run in GitHub Actions. The desktop tests and the self-test run on macOS, Windows and Linux.

### Releases

| Platform | Trigger | Result |
|---|---|---|
| iOS | Push a tag `ios-X.Y.Z`, or run the **iOS** workflow with "upload" ticked | Signed archive uploaded to TestFlight for internal testers (external testers are added by hand in App Store Connect) |
| Android | Push a tag `android-X.Y.Z`, or run the **Android** workflow with "upload" ticked | Signed bundle uploaded to Google Play production, released to everyone once Google's review passes |
| Desktop | Push a tag `desktop-X.Y.Z` | The Mac app signed and notarized by Apple (`.dmg`, plus the `.app.tar.gz` for updates), the Windows installers, the Linux AppImages and `.deb` packages, and their signed update feed (`latest.json`), on one GitHub release. Installed apps update themselves from it. Until every Mac has left 2.0.x, the release also carries the `.zip` and `appcast.xml` that the old Mac app updates from |

Release notes come from `AppStore/whatsnew/en-US.txt` and `android/whatsnew/whatsnew-en-US`; every release also gets an entry in [CHANGELOG.md](CHANGELOG.md). Each app shows its own notes under About › What's new (`PDFoundry/Resources/WhatsNew.txt`, `android/whatsnew/whatsnew-en-US`, `desktop/whatsnew.txt`): edit them before a release. Promotion to the App Store is done by hand. Desktop release notes are the commits that touched `desktop/`.

## Known limitations

- **Little real-device testing.** The apps are tested by automated suites on simulators, emulators and CI machines. The iPhone and iPad app has been checked on a real device for accessibility. The Android and computer apps have not been checked by hand with a screen reader.
- **The computer app is little used by hand.** It passes its unit tests and a self-test that drives a real window on macOS, Windows and Linux in CI, and its screenshots come from those runs. The move of the Mac app to it was tested on a Mac with a test copy: the 2.0.x app updated itself to the new app, the signatures and settings came over, and the new app then updated itself again. An installed copy taking the real 3.0.0 release has not been seen yet.
- **Cloud files are not tested.** Opening, editing and saving files that live in iCloud Drive or Google Drive has not been tested by hand.
- **Undo and Revert work only while a document is open.** After it is closed, remove a mark by selecting it and choosing **Delete**.
- **iPhone and iPad:** password protection uses AES-128 (the other apps use AES-256). Removing a password keeps the pages but loses internal links and page labels. Saving drops custom document metadata (XMP and unknown Info keys).
- **Mac, Windows and Linux:** no document scanning. The Windows installer is not code-signed, so SmartScreen warns the first time. The `.deb` package does not update itself. Linux packages need glibc 2.35 or later.
- **Redaction** turns each redacted page into an image at 300 dpi, so text elsewhere on that page can no longer be selected until you run Make Searchable.

## Privacy

PDFoundry collects nothing. Documents and signatures stay on the device, text recognition runs offline, and the apps contain no analytics or advertising. The Android build removes the network permission altogether, so it cannot reach the internet. The computer apps go online only to check GitHub for their own updates and download them, and with **Automatic updates** off only when you ask them to: they read `latest.json` from the latest GitHub release. The app's window is blocked from the network altogether. Read the [privacy policy](https://fahed-alhammadi.github.io/PDFoundry/privacy.html).

## Security

Found a vulnerability? Please report it privately, as described in the [security policy](SECURITY.md), not in a public issue.

## Support

- **Help:** this README and the [website](https://fahed-alhammadi.github.io/PDFoundry/).
- **Problems and ideas:** [open an issue](https://github.com/Fahed-Alhammadi/PDFoundry/issues). Say which app and version you use (**Settings › About PDFoundry**; tap or click the version to copy it).

## Contributing

Issues and pull requests are welcome.

1. Open an issue first for anything larger than a small fix, so the approach can be agreed.
2. Keep each pull request focused on one change.
3. Run the tests for the platform you touched before opening it.

## License

PDFoundry is released under the [MIT License](LICENSE).

The iOS app has no third-party code. The Android app includes AndroidX and Jetpack Compose, Kotlin, PdfBox-Android and Tesseract4Android (Apache License 2.0), the Noto Naskh Arabic font (SIL Open Font License 1.1) and Google's ML Kit document scanner (ML Kit terms). The computer app includes Tauri and its plugins (MIT or Apache License 2.0), PDF.js and tesseract.js (Apache License 2.0), pdf-lib (MIT), and the Rust crates and npm packages they depend on. Each app lists them with their full license texts under **Settings › About PDFoundry › Third-party licenses**.

© 2026 Fahed Alhammadi. All rights reserved.
