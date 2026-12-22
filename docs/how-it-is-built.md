# How it is built

PDFoundry is three apps in one repository. They share the design, the names of the tools and the way marks are stored, but no code:
each uses what its system does best.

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

## Decisions that explain most of the code

- **Marks are PDF annotations.** Each one carries its own appearance, so other PDF readers can show it, and it can be selected
  again after the file was closed. Page numbers and watermarks are the exception: on Android and on the computer they are drawn into
  the page, and on iPhone and iPad they are locked annotations that cannot be selected.
- **Redaction makes a picture.** A redacted page is replaced by an image at 300 dpi (less for very large pages) with the areas painted
  black. Its old content, marks and form fields are removed from the file. The rest of that page can be selected again after **Make
  Searchable**.
- **Files are opened in place.** The computer app writes on Save, as people expect there. The phone apps write after each change and
  keep the first version for Revert while the document is open.
- **The window of the computer app cannot reach the network or the disk.** It asks the Rust side for one of a fixed list of
  operations, and that side only touches files the user picked.
- **Typed text becomes a picture on Android and on the computer** before it goes onto the page, so that Arabic and other scripts are
  shaped correctly.

## What it contacts

| App | Network |
| --- | --- |
| iPhone and iPad | Nothing. The app has no networking code |
| Android | Nothing. The network permission is removed from the build |
| Mac, Windows and Linux | GitHub, for its own updates: it reads `latest.json` of the latest release and downloads the package named there. With **Automatic updates** off, only when you ask |

More detail: [desktop/README.md](../desktop/README.md) and [android/README.md](../android/README.md). How to build and test is in
[CONTRIBUTING.md](../CONTRIBUTING.md).
