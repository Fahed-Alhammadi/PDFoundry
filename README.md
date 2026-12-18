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

<p align="center"><img src="screenshots/desktop/mac-04-sign.png" alt="PDFoundry on a Mac: a lease agreement with a signature and a date placed on its signature lines, next to the page sidebar and the Fill &amp; Sign tools." width="860"></p>

PDFoundry is a small PDF app that does a few jobs well: reading, merging and splitting, marking up and redacting, filling in forms, signing, password protection, and making scanned pages searchable. It works entirely on the device. The iPhone, iPad and Mac apps are native, written in Swift from the same code; the Android app is native Kotlin; the Windows and Linux app is built with Tauri, a small Rust app around the system's own web view.

> **Status:** the desktop app and the [Android app](https://play.google.com/store/apps/details?id=io.pdfoundry.app) are released. The iPhone and iPad app is in App Store review; until it is public you can try it through the [TestFlight beta](https://testflight.apple.com/join/grpTscFZ). Most testing so far has been on simulators and emulators; see [Known limitations](#known-limitations).

## Why PDFoundry

- **Nothing leaves your device.** No account, no server, no analytics and no ads. The phone apps make no network requests at all; the computer apps go online only to check for their own updates.
- **Your files stay where they are.** A PDF opens in place, with no copy made. The Mac app saves like Apple's own apps, automatically and with older versions you can go back to. The Windows and Linux app writes only when you choose Save. The phone apps save each change and can revert to the file as you opened it.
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
| Mac (macOS 26 or later) | A native Swift app with the same tools; files open in place, save automatically and keep older versions | [Releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) |
| Windows and Linux | The same tools on a computer, in a [Tauri](https://tauri.app) app; files open in place and are written when you choose Save | [Releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) |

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

### Mac

<p align="center">
  <img src="screenshots/desktop/mac-01-start.png" width="49%" alt="The start window on a Mac: recent files and the Tools">
  <img src="screenshots/desktop/mac-03-markup.png" width="49%" alt="A document with highlights, a comment and a selected rectangle on a Mac">
  <img src="screenshots/desktop/mac-05-organizer.png" width="49%" alt="Organize Pages on a Mac">
  <img src="screenshots/desktop/mac-07-settings.png" width="49%" alt="Settings on a Mac">
</p>

A native Mac app, written in Swift with SwiftUI and AppKit and built from the iPhone and iPad code. It has the same tools, and it works like other Mac apps: a window per document, window tabs, the menu bar with keyboard shortcuts, automatic saving with Versions, Print and Share. Each screenshot also has a dark version in `screenshots/desktop/`.

Download `PDFoundry-X.Y.Z.dmg` from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) (version 2.0.1), open it and drag PDFoundry to Applications. It runs on macOS 26 or later, on Apple silicon and Intel. It is signed and notarized by Apple, so it opens without warnings. If you have the Electron PDFoundry 1.x, choose **Replace** when you drag the new app to Applications; 1.x does not update itself to 2.0.0.

The app checks for updates once a day and downloads them in the background (see [Updating](#updating)).

### Windows and Linux

<p align="center">
  <img src="screenshots/desktop/windows/01-library.png" width="49%" alt="Recent files on Windows: four PDFs shown as page previews, with a search field and the Open button">
  <img src="screenshots/desktop/windows/02-signed.png" width="49%" alt="A rental agreement on Windows with a highlighted sentence and a signature on the tenant's line, above the Markup, Fill &amp; Sign and Pages bar">
  <img src="screenshots/desktop/linux/11-tools.png" width="49%" alt="The Tools page on Linux: Create, Combine &amp; split, Protect &amp; optimize and Enhance">
  <img src="screenshots/desktop/linux/06-settings.png" width="49%" alt="Settings on Linux: appearance, signatures, recent files and the Automatic updates switch">
</p>

The Windows and Linux app is built with [Tauri](https://tauri.app): a small Rust app that shows the interface in the web view the system already has (WebView2 on Windows, WebKitGTK on Linux). More screenshots, including dark mode, are in `screenshots/desktop/windows/` and `screenshots/desktop/linux/`.

Download the file for your system from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) (version 2.0.1):

- **Windows 10 or 11:** `PDFoundry-X.Y.Z-windows-x64.exe`, or `-windows-arm64.exe` for an ARM computer. The installer is not code-signed, so Windows SmartScreen may say it protected your PC the first time: choose **More info**, then **Run anyway**. It installs for your user account only and needs no administrator rights.
- **Linux:** `PDFoundry-X.Y.Z-linux-x64.AppImage` or `.deb`, also for arm64. They need glibc 2.35 or later and WebKitGTK 4.1 (built on Ubuntu 22.04 and self-tested on Ubuntu 24.04; other distributions are not tested). Make the AppImage executable (`chmod +x`) and run it; install the `.deb` with `sudo apt install ./PDFoundry-X.Y.Z-linux-x64.deb`.

The Windows app and the AppImage check for updates once a day, download them in the background and offer **Restart to update** (see [Updating](#updating)). The `.deb` does not update itself; it links to the releases page when a new version is out.

**Coming from 1.x?** The Electron 1.x app does not update itself to 2.0.0 and keeps saying it is up to date. Download 2.0.0 once. On Windows, uninstall PDFoundry 1.x first; on Linux, remove the old package or AppImage. Settings, saved signatures and the recent files list start empty. See the [changelog](CHANGELOG.md) for details.

## Features

| | iPhone and iPad | Android | Windows and Linux | Mac |
|---|---|---|---|---|
| **Read** | Open a PDF where it is in Files, or receive one from Mail, Safari or the share sheet. Search the text. Scroll vertically or sideways | Open a PDF where it is with the file picker, or receive one from any app's share menu. Search the text. Pinch to zoom | Open a PDF where it is, or drop it onto the window. Search the text. Zoom | Open a PDF where it is, from the start window or Open Recent, or drop it on the app. Search the text. Zoom. The sidebar shows the pages and the Contents |
| **Scan and create** | Scan paper with the camera. Build a PDF from photos | Scan paper with Google's document scanner. Build a PDF from photos | Build a PDF from images. No scanning | Build a PDF from images. Scan a page with a nearby iPhone or iPad (**File › Import from iPhone**) |
| **Merge** | Select documents, drag them into order, merge | Select documents, order them with arrows, merge | Select documents, order them with arrows, merge | Choose files, put them in order, merge. The result opens in a new window, ready to save |
| **Split** | Split a PDF into every page, every few pages, or the page ranges you type. The original is not changed | Same | Same, into a folder you choose | Same as iPhone and iPad, into a folder you choose. Existing files are never replaced |
| **Tools** | A Tools tab in four sections. Create: Scan Document, Create from Photos, Export as Images. Combine & split: Merge PDFs, Extract Pages, Split PDF. Protect & optimize: Password-protect, Compress, Redact. Enhance: Make Searchable, Page Numbers, Watermark | Same | A Tools page in the sidebar with the same sections and tools, except scanning: Create from Images instead of Scan Document and Create from Photos | The start window and the Tools menu have the same sections and tools. Create from Images and Import from iPhone take the place of the phone's Scan Document and Create from Photos |
| **Reader** | A bar with three labelled groups: Markup, Fill & Sign and Pages, plus Undo and Redo. Contents jumps through the PDF's table of contents. Document Info shows file details and edits title, author, subject and keywords. Page Numbers, Watermark and Make Searchable are also in the More menu | Same | Same | A toolbar with Markup, Fill & Sign and Pages, plus Undo, Redo, Find, Share and Document Info. A sidebar with the pages, the Contents and search results. Every tool is also in the Tools menu |
| **Markup** | Select text, then highlight (four colours), underline or strike through. Shapes: rectangle, ellipse, line and arrow. Comments as sticky notes | Same | Same | Same as iPhone and iPad |
| **Marks** | Every mark is a real PDF annotation, so other PDF apps show it. Tap a mark later, even after reopening the file, to move, resize or delete it. Highlights, underlines and strikethroughs can be deleted but not moved | Same | Same, with a click | Same as iPhone and iPad, with a click. The Delete key removes the selected mark and the arrow keys move it |
| **Redact** | Draw boxes or select text, then tap **Apply**. Each redacted page becomes an image, so the hidden text is really gone from the file | Same | Same | Same as iPhone and iPad. Older versions of the file are deleted when you apply it, so the hidden text can't be recovered from them |
| **Export and compress** | Export pages as PNG or JPEG images, at screen or print quality. Compress makes a smaller copy; the text stays selectable | Same | Same | Same as iPhone and iPad. Images go to a folder you choose; the smaller copy opens in a new window |
| **Enhance** | Make Searchable recognises the text of scanned pages (English and Arabic, fully offline) so it can be searched and selected. Add page numbers or a text watermark | Same | Same | Same as iPhone and iPad |
| **Text and drawing** | Type anywhere. Draw with a finger or Apple Pencil | Type anywhere (Arabic shapes correctly). Draw with a finger or stylus, or with a highlighter pen | Type anywhere (Arabic shapes correctly). Draw with the mouse or a pen, or with a highlighter pen | Type anywhere. Draw with the mouse or trackpad |
| **Fill & Sign** | Signature, Initials, Text, Date, ✓ and ✗. Draw a signature or initials, or choose a picture of them (the paper is removed automatically), reuse them, drag and resize before placing | Same (✓ and ✗ share one Mark button on narrow phones) | Same | Same as iPhone and iPad. Draw a signature with the mouse or trackpad, or choose a picture of it |
| **Forms** | Fill in a PDF's own form fields: text, check boxes, radio buttons, lists, and signature fields. Values stay real form fields, so other apps can still read and change them | Same | Same | Same as iPhone and iPad. Tab moves to the next field |
| **Pages** | Reorder by dragging. Rotate, duplicate, extract, delete, add blank pages, crop | Reorder with arrows. Rotate, duplicate, extract, delete, add blank pages, crop | Reorder by dragging or with arrows. Rotate, duplicate, extract, delete, add blank pages, crop | Reorder by dragging, in the sidebar or in Organize Pages. Rotate, duplicate, extract, delete, add blank pages, crop |
| **Undo** | Undo and redo recent edits. Revert to Original puts the file back as it was when you opened it | Undo and redo the last ten changes while the document is open. Revert to original puts the file back as it was when you opened it | Undo and redo the last ten changes; nothing is written until you save | Undo and redo while the window is open. **File › Revert To** brings back the file as you opened it, or any older version |
| **Safe saving** | Before every save PDFoundry checks whether another app or device changed the file. If so, nothing is written and you choose: Save a Copy, Reload or Replace. A save that was interrupted can be undone at the next launch | Same check. A save that was cut short is finished only when the file is certainly the half-written one, never over a newer version | Same check. Saves are flushed to disk before the file is swapped in, and unsaved changes are kept for recovery if the app closes unexpectedly (not for password-protected files) | macOS saves for you and notices when another app changes the file. Older versions are kept, so you can go back to one later (**File › Revert To › Browse All Versions**) |
| **Manage** | Rename, duplicate, share, print, delete, pin to the top. A file opened where it is can be removed from the list or copied into the app; the file itself is not touched. A file opened twice is listed once | Same | Save, Save As, print. A list of recent files, with pins at the top | Rename, move, duplicate or lock a file from its title or the File menu. Print and share. Recent files with pins at the top, and Open Recent |
| **Storage** | Files you open stay where you keep them, and changes are saved to the same file. Scans, new PDFs and received files go in the app's folder in Files | Files you open stay where you keep them, and changes are saved to the same file. Scans, new PDFs and received files are kept inside the app | Files stay where you keep them. Changes are written when you choose Save | Files stay where you keep them, and changes are saved to the same file automatically. A new PDF opens in a new window until you save it |
| **Passwords** | Protect a PDF with a password (Tools or the reader's More menu), or remove it. A protected PDF can be edited once you enter its password, and every save keeps it | Same | Same | Same as iPhone and iPad. Protecting a file also deletes its older versions, so an unprotected copy can't be recovered from them |
| **Accessibility** | Works with VoiceOver, larger text sizes, Dark Mode, Increase Contrast and Reduce Motion (checked on iPhone and iPad) | Not checked yet | Not checked yet | Not checked by hand yet |
| **Permissions** | Camera, asked only when you tap Scan Document. Adding to your photo library, asked only when you tap Save Image in the share sheet after Export as Images. If camera access is off, Scan Document says so and offers Open Settings | None | None. Goes online only to check for its own updates, which you can switch off in Settings | None. Goes online only to check for its own updates, which you can switch off in Settings |

On every platform, marks and signatures are saved in the PDF itself as standard annotations, so they look the same in every other PDF reader. Passwords are used only while a document is open: they are never stored, and a protected file keeps its password after every edit. A file whose owner restricts changes, with a separate owner password you don't have, opens read-only.

## Everyday use

| To | iPhone and iPad | Android | Windows and Linux | Mac |
|---|---|---|---|---|
| Add a document | **+** in the library: Open from Files, Scan Document, or Create from Photos | **+** in the library: Open PDF, Scan document, or Create from photos | **Open**, or drop a PDF on the window. Create from images is in the **…** menu | **Open** (⌘O), Open Recent, or drop a PDF on the app. **File > New from Images** builds one from pictures, and **File > Import from iPhone** scans with a nearby iPhone or iPad |
| Merge | **Tools > Merge PDFs**, or **Select** in the library, choose documents, tap the merge button | **Tools > Merge PDFs**, or press and hold to select, choose documents, tap the merge button | **Tools > Merge PDFs**, or **Select**, choose files, **Merge**, then say where to save | **Tools > Merge PDFs**, choose files, put them in order, **Merge**. The result opens in a new window; save it with ⌘S |
| Extract pages | **Tools > Extract Pages**, pick a document, tick pages, **Extract**. The original is not changed | Same | Same, then say where to save | **Tools > Extract Pages**. The pages open in a new window; the original is not changed |
| Split | **Tools > Split PDF**, pick a document, choose every page, every N pages or custom ranges, **Split**. The parts are named "(part 1)", "(part 2)" and so on | Same | Same, then choose a folder | **Tools > Split PDF**, then choose a folder |
| Protect with a password | **Tools > Password-protect**, or **…** then **Protect with Password** in the reader. Type the password twice. It can't be recovered if you forget it | **Tools > Password-protect**, or **⋮** then **Protect with Password** | **Tools > Password-protect**, or **…** then **Protect with Password** | **Tools > Password-protect** |
| Remove a password | Open the document with its password, then **…** then **Remove Password** | **⋮** then **Remove Password** | **…** then **Remove Password** | **Tools > Remove Password** |
| Highlight, underline, strike through | **Markup**, then the tool, then select the words | **Markup**, then the tool, then drag across the words | **Markup**, then the tool, then select the words | **Markup** in the toolbar, then the tool, then select the words |
| Add text | **Markup** or **Fill & Sign**, then **Text**, type, drag the text into place, tap **Place** | Same | Same | Same as iPhone and iPad, with a click |
| Draw | **Markup**, then **Draw**, draw, tap **Done** | Same | Same | Same as iPhone and iPad, with the mouse or trackpad |
| Add a shape or comment | **Markup**, then the shape (rectangle, ellipse, line or arrow) or **Comment**, then drag or tap on the page | Same | Same | Same as iPhone and iPad, with a click or a drag |
| Move, resize or delete a mark | Tap the mark, then drag it, drag its handles, or **Delete**. Highlights, underlines and strikethroughs can only be deleted | Same | Click the mark, then the same | Click the mark, then drag it or its handles, or press Delete |
| Redact | **Markup**, then **Redact**, draw boxes or select text, then **Apply**. Also **Tools > Redact** | Same | Same | Same as iPhone and iPad. Also **Tools > Redact** |
| Export as images | **Tools > Export as Images**, pick a document, choose PNG or JPEG and screen or print quality | Same | Same, then say where to save | **Tools > Export as Images**, then choose a folder |
| Compress | **Tools > Compress**, pick a document. A smaller copy is made; the original is not changed | Same | Same, then say where to save | **Tools > Compress**. The smaller copy opens in a new window; the original is not changed |
| Make searchable, page numbers, watermark | **Tools**, or **…** in the reader, then **Make Searchable**, **Page Numbers** or **Watermark** | **Tools**, or **⋮** in the reader | **Tools**, or **…** in the reader | The **Tools** menu, or Tools in the start window |
| Fill in a form | Tap a field and type, or tap a box to tick it | Same | Click a field and type, then **Save** | Click a field and type, or click a box to tick it. Tab moves to the next field |
| Sign | **Fill & Sign**, then **Signature** (or **Initials**), draw one, choose an image, or pick a saved one, position it, tap **Place**. Tapping a signature field signs it directly. The bar stays in Fill & Sign for the next one | Same | Same | Same as iPhone and iPad, with a click |
| Date, tick or cross | **Fill & Sign**, then **Date**, **✓** or **✗**, position it, tap **Place** | Same | Same | Same as iPhone and iPad |
| Edit pages | **Pages** in the reader's bar | **Pages** in the reader's bar | **Pages** in the bar, the grid button in the toolbar, or **View > Organize Pages** | **Pages** in the toolbar, or **View > Organize Pages** (⇧⌘P) |
| Remove an edit | Tap a mark, then **Delete**, or tap **Undo** | Same | Click a mark, then **Delete**, or **Undo** | Click a mark, then press Delete, or **Undo** (⌘Z) |
| Undo everything since opening | **…** then **Revert to Original** | **⋮** then **Revert to original** | Close without saving | **File > Revert To > Last Opened** |
| Save | Saved automatically, to the same file | Saved automatically, to the same file | **Save** (Ctrl+S or ⌘S), or **Save As** for a new file | Saved automatically, to the same file. ⌘S saves a version now; **Duplicate** (⇧⌘S) makes a copy |

## Updating

- **Mac:** the app checks for a new version once a day and downloads it in the background. It is installed when you quit PDFoundry, or at once if you choose to; the app never restarts by itself. Switch **Automatic updates** off in **Settings › Updates** to check only when you choose **Check Now** there or **PDFoundry › Check for Updates…**. Updates are signed and checked before they are installed.
- **Windows and Linux:** the app checks for a new version once a day, downloads it in the background and offers **Restart to update**. It never restarts by itself. Switch **Automatic updates** off in Settings to check only when you choose **Check for updates**. Updates are signed and checked before they are installed. The `.deb` package does not install updates itself: it shows that a new version is out and links to the releases page.
- **From desktop 1.x:** the Electron app does not update itself to 2.0.0. Download 2.0.0 once from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest); see [Coming from 1.x](#windows-and-linux).
- **iPhone, iPad and Android:** updates come through the App Store and Google Play.

Each app shows the notes for the installed version under **Settings › About PDFoundry › What's new** (on the Mac, **PDFoundry › About PDFoundry › What's new**). All releases are listed in [CHANGELOG.md](CHANGELOG.md).

## Backup and restore

PDFoundry has no account and no cloud copy, so your documents are only as safe as the place you keep them.

- **Files you open** stay where they are (Files, Google Drive, a folder on your computer). Back them up as you back up that place.
- **Mac:** the older versions under **File › Revert To** are kept by macOS on the same disk as the file. They are not a backup: use Time Machine or another backup for that.
- **iPhone and iPad:** scans, new PDFs and received files are in the PDFoundry folder of the Files app, which is part of the device backup.
- **Android:** scans, new PDFs and received files are kept inside the app. Use **Share** to copy a document elsewhere. Android's own device backup may include them if it is turned on.
- **Saved signatures and initials** are kept inside each app and are not synced between devices. On a new device that was not restored from a backup, draw them again or choose a picture of them.

## Configuration

The apps need no API keys, servers or environment variables. Their settings (appearance, the computer apps' automatic updates, saved signatures) are in each app's Settings tab.

## Tech stack

| | iPhone and iPad | Android | Windows and Linux | Mac |
|---|---|---|---|---|
| Language | Swift 6, strict concurrency, main-actor default isolation | Kotlin | TypeScript for the window, Rust for the app | Swift 6, strict concurrency, main-actor default isolation |
| UI | SwiftUI with Liquid Glass | Jetpack Compose, Material 3 | [Tauri 2](https://tauri.app) with the system web view (WebView2, WebKitGTK); plain HTML and CSS, no framework | SwiftUI and AppKit, built from the iPhone and iPad code |
| PDF engine | PDFKit | [PdfBox-Android](https://github.com/TomRoush/PdfBox-Android) for editing, the platform `PdfRenderer` for display | [pdf-lib](https://github.com/cantoo-scribe/pdf-lib) for editing, [PDF.js](https://mozilla.github.io/pdf.js/) for display | PDFKit |
| Drawing | PencilKit | Compose canvas | Canvas | An AppKit drawing view for the mouse and trackpad |
| Scanning | VisionKit document camera | ML Kit document scanner | None | Continuity Camera (a nearby iPhone or iPad) |
| Text recognition (OCR) | Apple Vision | [Tesseract](https://github.com/tesseract-ocr/tesseract) | [Tesseract](https://github.com/tesseract-ocr/tesseract) (tesseract.js) | Apple Vision |
| Minimum OS | iOS 26.0 | Android 8.0 (API 26) | Windows 10 or later (x64, arm64); Linux with glibc 2.35 or later (x86_64, arm64) | macOS 26.0 |
| Project | [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`project.yml`) | Gradle (Kotlin DSL) | npm and esbuild for the window, Cargo and the Tauri CLI for the app and its installers | XcodeGen (`project.yml`, the same project as the iOS app) |
| Tests | Swift Testing | Instrumented JUnit tests | Node test runner and `cargo test`, plus a self-test in a real window | Swift Testing (the shared iOS tests plus Mac tests) |

The iOS app has no third-party dependencies. The Mac app's only one is [Sparkle](https://sparkle-project.org), for its updates. The Windows and Linux app bundles everything its window needs, so the window never uses the network; its Rust side uses Tauri and its plugins (dialogs, clipboard, opener, single instance, updater).

## Project structure

```
PDFoundry/
├── project.yml                 # XcodeGen project definition (iOS and Mac)
├── PDFoundry/                  # iOS app; Core/ and the reader model are shared with the Mac
│   ├── App/                    # Entry point and tab layout
│   ├── Core/                   # Library store, PDF operations, signature store, brand
│   ├── Features/
│   │   ├── Library/            # Document grid, import, scan, merge
│   │   ├── Reader/             # PDF view, markup, drawing, placement
│   │   ├── Pages/              # Page organizer
│   │   ├── Sign/               # Signature pad and saved signatures
│   │   └── Settings/           # Settings and About
│   └── Resources/              # Asset catalog, privacy manifest, What's new notes
├── PDFoundryTests/             # iOS unit tests (most also run on the Mac)
├── PDFoundryMac/               # Mac app (Swift, SwiftUI and AppKit)
│   ├── App/                    # Entry point, menu bar, updates (Sparkle)
│   ├── Document/               # The document class: opening, saving, passwords, versions
│   ├── Reader/                 # Document window, toolbar, sidebar, PDF view
│   ├── Pages/                  # Page organizer and crop
│   ├── Sign/                   # Signature pad and saved signatures
│   ├── Start/                  # Start window: recent and pinned files, Tools
│   ├── Tools/                  # Tool sheets
│   ├── Settings/               # Settings and About
│   └── Resources/              # Icon, privacy manifest, What's new notes
├── PDFoundryMacTests/          # Mac unit tests
├── android/                    # Android app
│   ├── app/src/main/           # Kotlin sources: data/ (PDF engine, library), ui/ (screens)
│   ├── app/src/androidTest/    # PDF engine tests
│   ├── play/                   # Google Play listing text and store images
│   └── whatsnew/               # Release notes (Google Play and About › What's new)
├── desktop/                    # Windows and Linux app (Tauri)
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

### Mac

Requires Xcode 27 or later and XcodeGen (`brew install xcodegen`).

```bash
xcodegen generate
open PDFoundry.xcodeproj
```

Select the **PDFoundryMac** scheme and run. The debug build has its own ID, `io.pdfoundry.desktop.debug`, so it runs next to an installed copy without touching its settings. `scripts/mac-package.sh` makes the `.dmg` and `.zip` of a release in `dist-mac/`.

### Windows and Linux

Requires Node.js 24 or later and Rust (stable, with `rustup`). On Linux, also the WebKitGTK and GTK development packages (`sudo apt install libwebkit2gtk-4.1-dev libgtk-3-dev librsvg2-dev`). On Windows, the Microsoft C++ Build Tools.

```bash
cd desktop
npm install
npm run tauri:dev       # a debug build of the app
npm run tauri:build     # the installers, in desktop/src-tauri/target/release/bundle/
```

To run a debug build next to an installed copy without touching its settings, set `PDFOUNDRY_DATA` to a scratch folder first: debug builds keep their data there. See [desktop/README.md](desktop/README.md).

### Tests

```bash
# iOS: unit tests on a simulator
xcodebuild test -project PDFoundry.xcodeproj -scheme PDFoundry \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro'

# Mac: unit tests
xcodebuild test -project PDFoundry.xcodeproj -scheme PDFoundryMac -destination 'platform=macOS'

# Android: PDF engine and document list tests on a running emulator or device
cd android && ./gradlew :app:connectedDebugAndroidTest

# Windows and Linux: unit tests of the window, the Rust tests, then the self-test in a real window
cd desktop && npm run build && npm test && (cd src-tauri && cargo test) && npm run selftest
```

All four suites run in GitHub Actions. The desktop self-test runs on Windows and Linux; the Mac tests run on macOS with Xcode 27.

### Releases

| Platform | Trigger | Result |
|---|---|---|
| iOS | Push a tag `ios-X.Y.Z`, or run the **iOS** workflow with "upload" ticked | Signed archive uploaded to TestFlight for internal testers (external testers are added by hand in App Store Connect) |
| Android | Push a tag `android-X.Y.Z`, or run the **Android** workflow with "upload" ticked | Signed bundle uploaded to Google Play production, released to everyone once Google's review passes |
| Desktop | Push a tag `desktop-X.Y.Z` | The Mac app signed and notarized by Apple, as a `.dmg` and a `.zip` with its update feed (`appcast.xml`), plus the Windows installers, the Linux AppImages and `.deb` packages and their signed update feed (`latest.json`), on one GitHub release. Installed apps update themselves from it |

Release notes come from `AppStore/whatsnew/en-US.txt` and `android/whatsnew/whatsnew-en-US`; every release also gets an entry in [CHANGELOG.md](CHANGELOG.md). Each app shows its own notes under About › What's new (`PDFoundry/Resources/WhatsNew.txt`, `PDFoundryMac/Resources/WhatsNew.txt`, `android/whatsnew/whatsnew-en-US`, `desktop/whatsnew.txt`): edit them before a release. Promotion to the App Store is done by hand. Desktop release notes are the commits that touched `desktop/` or `PDFoundryMac/`.

## Known limitations

- **Little real-device testing.** The apps are tested by automated suites on simulators, emulators and CI machines. The iPhone and iPad app has been checked on a real device for accessibility. The Android, Mac, Windows and Linux apps have not been checked by hand with a screen reader.
- **Windows and Linux 2.0 is new and not yet used by hand.** The Tauri app passes its unit tests and a self-test that drives a real window on Windows and Linux machines in CI, and its screenshots come from those runs (they still show the side bar's old **Files** label, now **Recent**). Nobody has yet installed it on a Windows or Linux computer and used it by hand. 2.0.1 is the first update that installed 2.0.0 apps can take, and that update has not been seen working yet. The Mac app has been run by hand on a Mac.
- **Cloud files are not tested.** Opening, editing and saving files that live in iCloud Drive or Google Drive has not been tested by hand.
- **Undo and Revert work only while a document is open.** After it is closed, remove a mark by selecting it and choosing **Delete**.
- **iPhone, iPad and Mac:** password protection uses AES-128 (the other apps use AES-256). Removing a password keeps the pages but loses internal links and page labels. Saving drops custom document metadata (XMP and unknown Info keys).
- **Mac:** scanning needs a nearby iPhone or iPad (Continuity Camera).
- **Windows and Linux:** no document scanning. The Windows installer is not code-signed, so SmartScreen warns the first time. The `.deb` package does not update itself. Linux packages need glibc 2.35 or later.
- **Redaction** turns each redacted page into an image at 300 dpi, so text elsewhere on that page can no longer be selected until you run Make Searchable.

## Privacy

PDFoundry collects nothing. Documents and signatures stay on the device, text recognition runs offline, and the apps contain no analytics or advertising. The Android build removes the network permission altogether, so it cannot reach the internet. The computer apps go online only to check GitHub for their own updates and download them, and with **Automatic updates** off only when you ask them to: the Mac app reads `appcast.xml` and the Windows and Linux app reads `latest.json`, both from the latest GitHub release. The Windows and Linux app's window is blocked from the network altogether. Read the [privacy policy](https://fahed-alhammadi.github.io/PDFoundry/privacy.html).

## Security

Found a vulnerability? Please report it privately, as described in the [security policy](SECURITY.md), not in a public issue.

## Support

- **Help:** this README and the [website](https://fahed-alhammadi.github.io/PDFoundry/).
- **Problems and ideas:** [open an issue](https://github.com/Fahed-Alhammadi/PDFoundry/issues). Say which app and version you use (**Settings › About PDFoundry**, or **PDFoundry › About PDFoundry** on the Mac; tap or click the version to copy it).

## Contributing

Issues and pull requests are welcome.

1. Open an issue first for anything larger than a small fix, so the approach can be agreed.
2. Keep each pull request focused on one change.
3. Run the tests for the platform you touched before opening it.

## License

PDFoundry is released under the [MIT License](LICENSE).

The iOS app has no third-party code. The Android app includes AndroidX and Jetpack Compose, Kotlin, PdfBox-Android and Tesseract4Android (Apache License 2.0), the Noto Naskh Arabic font (SIL Open Font License 1.1) and Google's ML Kit document scanner (ML Kit terms). The Mac app includes Sparkle (MIT). The Windows and Linux app includes Tauri and its plugins (MIT or Apache License 2.0), PDF.js and tesseract.js (Apache License 2.0), pdf-lib (MIT), and the Rust crates and npm packages they depend on. Each app lists them with their full license texts under **Settings › About PDFoundry › Third-party licenses** (on the Mac, **PDFoundry › About PDFoundry**).

© 2026 Fahed Alhammadi. All rights reserved.
