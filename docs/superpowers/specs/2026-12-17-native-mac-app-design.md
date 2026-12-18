# PDFoundry for Mac, native (2026-12-17)

## Why

The desktop app is Electron on macOS, Windows and Linux. It has no users yet, so this is the cheapest moment to
change it. The owner wants the Mac version to be a native, professional Mac app (it should feel like Preview or
Pages, not a web page in a window) and to share code with the iPhone/iPad app so new features reach both.
Windows and Linux move to Tauri in a separate project later (not part of this spec).

## Decisions made by the owner

- Native macOS app in Swift and SwiftUI, built from the iPhone/iPad code. Not Electron, not Tauri, not Catalyst.
- **Saving works like Apple's own apps:** automatic saving, File › Revert To › Last Opened / Browse All Versions,
  Duplicate instead of Save As. This replaces the "save only when I press Save" model of the Electron desktop app
  (decided 2026-11-26) on the Mac only. How Windows/Linux save is decided in the Tauri spec.
- Overall design approved as proposed: a window per document with a page sidebar and a toolbar (Markup,
  Fill & Sign, Pages, Undo); a start window with recent and pinned files plus Tools; full menu bar with shortcuts;
  Settings (⌘,); About per global rule §11; Sparkle updates from GitHub Releases; Developer ID signed and
  notarized; macOS 26; one XcodeGen project with the iOS app.

## Goals

- Every feature of the Electron desktop app 1.7.1, on the Mac, natively (list under "Feature parity").
- Mac conventions everywhere: menu bar, keyboard shortcuts, multiple windows and window tabs, title-bar
  document menu (rename, move, lock, versions), Open Recent, drag and drop, Quick Look-style page sidebar,
  system Print and Share, Dark Mode, accessibility.
- The iOS app keeps building and passing its tests at every commit. Shared code is shared, not copied.
- Same Ed25519 update key and same GitHub Releases place as today (global rule §15).

## Non-goals

- Mac App Store (possible later; nothing here should block it, see "Bundle ID").
- Windows and Linux (Tauri project, later).
- iCloud sync, a library folder on the Mac, accounts, any network use other than Sparkle's update check.
- Localization (English only, like the other apps).

## Anti-goals (would make this a failure even if it works)

- It looks or behaves like an iPad app scaled up (iPad controls, sheets for everything, no real menus).
- A change to the shared code breaks or changes the iOS app. iOS 1.1.0 is in App Review: nothing in this work
  may change iOS behaviour. Every shared-file change must be a no-op on iOS.
- The logo, icon or brand colours change (global rule §11). The Mac icon uses the existing desktop icon art.
- The app goes online for anything other than the update check (and not at all with automatic updates off).

## Approaches considered

1. **Mac target in the same XcodeGen project, shared source files with small `#if os(macOS)` parts (chosen).**
   Most reuse, real AppKit/SwiftUI Mac app, one test suite runs on both platforms.
2. Mac Catalyst. Least work, but iPad look and weak Mac behaviour; fails the "professional" goal.
3. Move shared code into a Swift package first, then a separate Mac app. Cleanest split, but churns every iOS
   file while 1.1.0 is in review, with no user-visible gain. Can still be done later.

## Structure

- `project.yml` gains target `PDFoundryMac` (platform macOS, deployment target 26.0) and `PDFoundryMacTests`.
  `PDFoundry.xcodeproj` stays generated and git-ignored.
- Shared sources: `PDFoundry/Core/**` and the parts of `PDFoundry/Features/**` that are platform-neutral
  (models, sheets that work on both). Mac-only UI lives in a new folder `PDFoundryMac/` (app entry, document
  class, windows, toolbar, menus, Mac versions of the reader canvas and signature pad, Settings, About).
- iPhone-only types used in shared code (`UIImage`, `UIColor`, `UIFont`, `UIGraphicsImageRenderer`,
  `UIGraphicsPDFRenderer`, `UIPasteboard`, `UIRectFill`, `UITraitCollection`, `UIFontMetrics`, about 23 files)
  get a thin platform layer: small typealiases and helpers (for example `PlatformImage`, `PlatformColor`,
  an image renderer helper) in one file, `Core/Platform.swift`. Each helper on iOS must compile to exactly what
  the code does today.
- Files that are iPhone-only by nature (PencilKit canvas, VisionKit document camera, `UIActivityViewController`,
  `UIPrintInteractionController`, UIKit gesture recognizers, `ReaderCanvas`) stay iOS-only; the Mac gets its own
  versions in `PDFoundryMac/`.
- `ReaderModel` (1,385 lines, all editing logic) should be shared. Its file writing (the `SaveChannel` path,
  recovery copies, conflict check) is iOS-only; on the Mac the document class does the writing (see Saving).
  Split it so the model produces document bytes and the platform decides how they reach disk. Exactly how to split
  it is the builder's call, as long as iOS behaviour and tests are unchanged.

## Saving and documents

- Built on `NSDocument` (AppKit) hosting SwiftUI views, with `autosavesInPlace = true`. This gives for free:
  automatic saving, Versions (Revert To › Browse All Versions), Duplicate / Rename / Move To / Lock in the title bar
  menu, Open Recent, window restoration after restart, window tabs, and handling of files changed by another app
  (`NSFilePresenter`). Reason for NSDocument over SwiftUI `DocumentGroup`: control over the start window, toolbar,
  and reading/writing PDFs through PDFKit with passwords.
- Writing: `data(ofType:)` returns the bytes the shared model produces (the same bytes the iOS app writes,
  including the iOS fixes such as `FormFields.repair` and solid highlight colours).
- **Password-protected PDFs:** after a full-access unlock, every save re-encrypts with the entered password (same
  rule and notice as iOS). Restriction-only files open read-only (`isLocked`-style: editing controls off, with a
  one-line notice). Password only in memory.
- **Older versions after Redact and Password-protect (owner's decision 2026-12-17):** versions saved before
  Apply Redaction or Password-protect still hold the unredacted or unprotected content. So both actions first warn:
  "Older versions of this file will be deleted so the hidden content can't be recovered." (buttons: Continue /
  Cancel). On Continue the action runs, the document is saved at once, and then
  `NSFileVersion.removeOtherVersionsOfItem(at:)` removes the older versions. Undo inside the open window still works
  until it is closed (as today); the warning says nothing about that. Remove Password does not delete versions.
  Tests: after Apply Redaction or Protect, `NSFileVersion.otherVersionsOfItem` is empty and the current file has
  the redaction or encryption.
- **Pending redaction boxes** are not part of the document until Apply. Before closing a window, Revert, or opening
  the organizer, ask Apply / Discard / Cancel exactly like iOS.
- Electron's own save-safety features (outside-change check, crash-recovery folder) are replaced by NSDocument's
  built-in handling; do not port them.
- Files open in place, never copied. No library folder on the Mac.

## Windows

**Start window** (shown when no document is open, and from Window › PDFoundry):
- Left: Recent (from `NSDocumentController.recentDocumentURLs`) and Pinned (kept by bookmark, survives moves and
  renames). Thumbnails, name, location, date. Double-click opens. Context menu: Open, Show in Finder, Pin/Unpin,
  Remove from Recent.
- Right or second section: Tools (same catalog and order as iOS `ToolsView`, minus Scan which becomes the Continuity
  Camera item below). Drop a PDF anywhere on the window to open it.

**Document window:**
```
┌───────────────────────────────────────────────────────────────────┐
│ ●●●  [sidebar] Contract.pdf ▾ — Edited   [Markup][Fill & Sign][Pages]  ↶ ↷  🔍  ⓘ │
├──────────┬────────────────────────────────────────────────────────┤
│ ▢ 1      │  (mode tool row, only when Markup or Fill & Sign is on) │
│ ▢ 2      │                                                        │
│ ▢ 3      │                PDF page (PDFView)                       │
│          │                                                        │
│ Pages |  │                                                        │
│ Contents │                                                        │
└──────────┴────────────────────────────────────────────────────────┘
```
- Sidebar (toggle ⌥⌘S): page thumbnails, Contents (outline), search results. Reorder by drag in the sidebar.
- Toolbar: sidebar toggle, mode buttons (Markup, Fill & Sign, Pages opens the organizer), Undo/Redo, Find,
  Document Info. Customizable like any Mac toolbar.
- Markup row: Highlight (4 colours), Underline, Strikethrough, Text, Draw, Shapes, Comment, Redact. Fill & Sign row:
  Signature, Initials, Text, Date, ✓, ✗. Same tools, same behaviour, same stored annotations as iOS.
- Select, move, resize, delete marks with the mouse; Delete key removes the selected mark; arrow keys nudge.
- Page organizer: a sheet or window with a grid (rotate, duplicate, extract, blank page, delete, crop, reorder by
  drag), with Mac multi-selection (⌘-click, ⇧-click).

## Menus (with today's Electron shortcuts kept)

- PDFoundry: About PDFoundry, Check for Updates…, Settings… ⌘,
- File: New from Images… ⇧⌘I, Import from iPhone › Scan Documents (Continuity Camera, replaces Scan), Open… ⌘O,
  Open Recent, Close ⌘W, Save ⌘S (Apple standard: creates a version), Duplicate ⇧⌘S, Rename…, Move To…,
  Revert To, Export as Images…, Print… ⌘P, Share
- Edit: Undo ⌘Z, Redo ⇧⌘Z, Cut/Copy/Paste/Delete/Select All, Find › Find… ⌘F / Find Next ⌘G / Find Previous ⇧⌘G
- View: Zoom In ⌘=, Zoom Out ⌘-, Actual Size, Fit Width ⌘0, Show/Hide Sidebar, Pages / Contents in sidebar,
  Organize Pages ⇧⌘P, Document Info ⌘I, Enter Full Screen
- Tools: every tool from the Tools catalog
- Window and Help: standard; Help has PDFoundry Help, Send Feedback, Website, Privacy Policy (as Electron today)

## Mac replacements for iPhone-only parts

- **Signature and initials pad:** an AppKit view drawing smooth strokes from mouse or trackpad (Force Touch
  pressure optional, not required), Clear and Done; output is the same PNG the iOS pad saves, into the same
  `SignatureStore`. Choose Image (signature from an image) works as on iOS, with `NSOpenPanel` / drag and drop
  instead of PhotosPicker.
- **Scan:** Continuity Camera through SwiftUI `ImportFromDevicesCommands` / services; the scanned images go
  through the existing Create from Photos path into a new PDF that the user saves.
- **Share:** `ShareLink` / `NSSharingServicePicker`. **Print:** `PDFView.print` / `NSPrintOperation`.
- **Export as images:** to a folder chosen in a save panel (no Photos library on the Mac).
- **Text tools:** typed text and date stamps use the same fonts as iOS (Helvetica) so files look identical.

## Where tool results go (builder's call, recorded here)

The Mac has no library, so the iOS `DocumentStore` output path ("<name> (compressed)" in the library) is not used.
- **Tools that change the open document** work on it in place, undoable and autosaved like any edit: Redact,
  Make Searchable, Page Numbers, Watermark, Password-protect / Remove Password. From the start window they first
  open the chosen file in a document window, then run there.
- **Tools that make one new PDF** open the result as a new untitled document window (the Apple way; the user
  names and saves it with ⌘S, and closing asks to save): Merge, Extract Pages, Create from Images, Scan
  (Continuity Camera), Compress. The source file is never written.
- **Tools that make several files** ask for a folder with an open panel and write there, never over existing files
  (add " 2" etc.): Split (parts "<name> (part k).pdf"), Export as Images.

## Settings (⌘,) and About

- Settings window with tabs: General (default highlight colour and other existing iOS settings that apply),
  Signatures (saved signatures and initials, Choose Image), Updates (Automatic updates switch, on by default,
  Check Now, last checked).
- About: a window following global rule §11 (brand panel with the existing icon, name, `Version X.Y.Z` from
  `CFBundleShortVersionString`, copy on click, "Developed by Fahed Alhammadi"; Support, Project, Legal sections;
  footer `© 2026 Fahed Alhammadi`). Rate row left out (not in a store). Third-party licenses row shown, because
  Sparkle (MIT) is bundled; its notice is a bundled text file.

## Updates (global rule §15)

- Sparkle 2 via Swift Package Manager, Mac target only (the iOS app stays dependency-free).
- Feed: `https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/appcast.xml`, written by the release
  workflow with Sparkle's `generate_appcast`. Daily background check and download, "Restart to update" offer,
  never restarts by itself. Automatic updates switch off = only manual checks.
- Signing key: reuse the existing Ed25519 `UPDATE_SIGNING_KEY` (the public key in `Keys/UPDATE_SIGNING_PUBLIC_KEY.pem`
  is Ed25519), converted to Sparkle's format, as RemoteSSH does. No new secret.
- Release: the desktop release (tag `desktop-X.Y.Z`) builds the Mac app with Xcode 27 (`runs-on: xcode-27`,
  global rule §12), signs with the existing Developer ID certificate, notarizes with the existing App Store Connect
  API key, staples, and uploads `PDFoundry-X.Y.Z.dmg`, `PDFoundry-X.Y.Z.zip` (for Sparkle) and `appcast.xml`
  next to the Tauri Windows/Linux files and their `latest.json`.
- **Owner's decision (2026-12-17):** everything is finished locally first, then pushed and released together as
  **desktop 2.0.0**: macOS native (this spec) and Windows/Linux on Tauri (Rust; its own spec, written after this
  one). Electron is not released again; 2.0.0 has no Electron build. No migration of installed Electron apps
  (no users); the owner reinstalls his own.
- **One version for all desktop platforms** (builder's call): one tag `desktop-X.Y.Z` builds Mac (Swift) and
  Windows/Linux (Tauri) together, and every Latest release carries `appcast.xml` (Sparkle) and the Tauri updater's
  `latest.json`. The Mac build gets the version as `MARKETING_VERSION` from the same source the Tauri app uses (set
  in the Tauri spec) and the build number from the run number. A Mac-only fix still makes a full desktop release.

## Bundle ID, sandbox, privacy

- Bundle ID **`io.pdfoundry.desktop`** (same as the Electron app it replaces). Builder's call recorded here; it keeps
  the Mac App Store open later as a separate Mac app.
- App Sandbox on, hardened runtime on. Entitlements: user-selected files read/write, network client (Sparkle only).
  No camera entitlement (Continuity Camera needs none).
- `PrivacyInfo.xcprivacy` for the Mac target with the same declared reasons as iOS plus any Sparkle needs.
- Privacy page and README: the Mac app goes online only to check for updates.

## Testing

- The shared Swift tests (about 199) run on both iOS Simulator and macOS. Tests that touch iOS-only code stay
  iOS-only.
- New Mac tests: document read/write round-trip through the NSDocument class (incl. password re-encryption and
  read-only restriction files), autosave writes the same bytes the model produces, signature pad output PNG,
  Settings automatic-updates switch, About version string.
- By hand (driven dev build, never the installed app, global rule §16): open, highlight, sign, form fill, organize,
  each tool, Versions browser, Duplicate, window tabs, Dark Mode, VoiceOver basics, Continuity Camera if an iPhone
  is available. Screenshots into `screenshots/desktop/` (replace the Electron ones for Mac).
- CI: the iOS workflow (or a new `macos.yml`) builds and tests the Mac target on every push; the desktop workflow
  packages it on tags.

## Feature parity checklist (from Electron 1.7.1)

Open in place, recent and pinned files, read and search, Contents, Document Info (title, author, subject, keywords),
highlight (4 colours) / underline / strikethrough / text / draw / shapes / comment / redact, select-move-resize-delete
marks, signatures and initials (pad and image), date, ✓ ✗, form filling, undo/redo, organize pages (reorder, rotate,
duplicate, extract, blank, delete, crop), merge, extract pages, split, create from images, export as images,
password-protect / remove password, compress, make searchable (OCR via Vision), page numbers, watermark, print,
share, settings, about, updates.

## Left to the builder

- How `ReaderModel` is split between shared logic and platform saving.
- Whether the start window and document windows are pure SwiftUI or AppKit with SwiftUI content.
- The exact helper names in `Core/Platform.swift`.
- Order of work, as long as each step keeps iOS green.

**Branch (builder's call, recorded here):** all work happens on one local branch, `feat/native-mac`, not pushed until the 2.0.0 release (owner's decision: finish everything locally). It is merged into
`main` only after Apple has approved iOS 1.1.0 and the owner says yes, so any iOS fix build cut from `main` during
review never contains the refactor. The iOS tests run on the branch at every step.

## Changes elsewhere when it ships

README (desktop part, tech stack, structure), website desktop card and privacy page, `CHANGELOG.md`, `desktop/README.md`,
project `CLAUDE.md`, Mac screenshots.
