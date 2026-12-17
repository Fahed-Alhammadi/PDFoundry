# PDFoundry for Mac (native) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A native macOS PDFoundry app (SwiftUI + AppKit, NSDocument autosave with Versions) built from the
iPhone/iPad code, with feature parity with Electron desktop 1.7.1, ready to ship in desktop 2.0.0.

**Architecture:** A second XcodeGen target `PDFoundryMac` compiles the shared `PDFoundry/Core` files and the
shared reader model, made portable by a thin platform layer (`Core/Platform.swift`). Mac-only UI lives in
`PDFoundryMac/`: an AppKit app delegate, an `NSDocument` subclass that owns a `ReaderModel` and writes its bytes,
SwiftUI views hosted in document windows, Settings and About windows, and Sparkle for updates.

**Tech Stack:** Swift 6, SwiftUI, AppKit, PDFKit, PencilKit (`PKDrawing` only), Vision, Sparkle 2 (SPM, Mac only),
XcodeGen, Xcode 27.

**Spec:** `docs/superpowers/specs/2026-12-17-native-mac-app-design.md`

## Global Constraints

- macOS deployment target **26.0**; iOS target stays 26.0. Swift 6, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
  (inherited from `project.yml` base settings).
- Build with Xcode 27 (global rule §12).
- Mac bundle ID **`io.pdfoundry.desktop`**, product name `PDFoundry`, `MARKETING_VERSION` **2.0.0** on the Mac target
  only (iOS stays 1.1.0).
- **iOS behaviour must not change.** Every commit: the full iOS test suite passes (199 tests today) and the iOS app
  builds. Platform helpers compile on iOS to exactly the calls the code makes today.
- No third-party code in the iOS target. Sparkle 2 is the Mac target's only dependency.
- App Sandbox on, hardened runtime on. Entitlements only: `com.apple.security.app-sandbox`,
  `com.apple.security.files.user-selected.read-write`, `com.apple.security.files.bookmarks.app-scope`,
  `com.apple.security.network.client`.
- No network use except Sparkle's update check; none at all with Automatic updates off and no manual check.
- Logo, icon art and brand colours unchanged (`Brand` values; Mac icon from `desktop/assets/icon.png`).
- English only. Typed text and dates use Helvetica, as on iOS.
- Work on the local branch `feat/native-mac`. **Never push.** Commit after every task.
- Exact copy fixed by the spec:
  - Versions warning: `Older versions of this file will be deleted so the hidden content can't be recovered.`
    with buttons `Continue` / `Cancel`.
  - Footer of About: `© 2026 Fahed Alhammadi`; panel line `Developed by Fahed Alhammadi`; capsule `Version X.Y.Z`.
- Sparkle feed: `https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/appcast.xml`.
- Dev and test runs never touch the owner's installed PDFoundry or its data (global rule §16): tests use temporary
  folders; by-hand runs use the Debug build (bundle ID `io.pdfoundry.desktop.debug`, set in Task 1).

**Commands used throughout**

```bash
xcodegen generate
# iOS (one reusable simulator, created once in Task 1, per global rule §8):
xcodebuild -project PDFoundry.xcodeproj -scheme PDFoundry -destination 'platform=iOS Simulator,name=PDFoundry Test' -derivedDataPath build test
# Mac:
xcodebuild -project PDFoundry.xcodeproj -scheme PDFoundryMac -destination 'platform=macOS' -derivedDataPath build test
```

"iOS green" below means the iOS command ends with `** TEST SUCCEEDED **` and the executed-test count is at least 199.

## Review Focus

1. **A file renamed, moved or deleted in Finder while it is open:** the window title follows the rename; a
   deleted file keeps its edits in the window and saving asks where to put it (NSDocument default). Test in Task 4.
2. **A file changed by another app while open:** NSDocument's "changed by another application" handling must not
   be bypassed by the model (the model never writes the file itself on the Mac). Test in Task 4.
3. **A file in a place that can't be written** (read-only folder, locked file): no data loss, the edits stay, the
   user is offered Duplicate. Test in Task 4.
4. **Wrong password or Cancel on a protected file:** wrong password asks again with "Wrong password", Cancel closes
   the window without an error alert and adds nothing to Recent. Test in Task 4.
5. **Closing a window while a long tool runs** (Make Searchable on a 50-page scan, Compress): the task is cancelled
   or finishes without writing into a closed document, and no crash. Test in Task 10.

---

### Task 1: Mac target skeleton

**Files:**
- Modify: `project.yml`
- Create: `PDFoundryMac/App/AppDelegate.swift`, `PDFoundryMac/App/main.swift`,
  `PDFoundryMac/Resources/Info.plist`, `PDFoundryMac/Resources/PDFoundryMac.entitlements`,
  `PDFoundryMac/Resources/Assets.xcassets` (AppIcon from `desktop/assets/icon.png` at 16…1024, AccentColor ember
  `#E2511B`), `PDFoundryMacTests/MacSmokeTests.swift`

**Interfaces:**
- Produces: targets `PDFoundryMac` (application, macOS) and `PDFoundryMacTests` (bundle.unit-test, macOS, host
  `PDFoundryMac`); scheme `PDFoundryMac`. `AppDelegate: NSObject, NSApplicationDelegate`.

- [ ] **Step 1:** Create the reusable simulator once: `xcrun simctl create "PDFoundry Test" "iPhone 17 Pro Max"` (skip if
  it exists). Run the iOS command on the untouched branch and record the test count (expected 199).
- [ ] **Step 2: Write the failing test** `MacSmokeTests.bundleIdentifierAndVersion`:
  `#expect(Bundle.main.bundleIdentifier?.hasPrefix("io.pdfoundry.desktop") == true)` and
  `#expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "2.0.0")`.
- [ ] **Step 3: Add the targets to `project.yml`.** Mac target: `platform: macOS`, `deploymentTarget: "26.0"`,
  sources `PDFoundryMac` (Core files are added in Task 2), `MARKETING_VERSION: "2.0.0"`,
  `PRODUCT_BUNDLE_IDENTIFIER: io.pdfoundry.desktop` (Debug: `io.pdfoundry.desktop.debug`), `PRODUCT_NAME: PDFoundry`,
  `CODE_SIGN_ENTITLEMENTS`, `ENABLE_HARDENED_RUNTIME: YES`, `LSApplicationCategoryType: public.app-category.productivity`,
  `CFBundleDocumentTypes` for `com.adobe.pdf` with role `Editor`, `LSHandlerRank: Alternate`,
  `NSDocumentClass: $(PRODUCT_MODULE_NAME).PDFoundryDocument`. Entitlements exactly as in Global Constraints.
  `main.swift` starts `NSApplication` with `AppDelegate`; the delegate does nothing yet.
- [ ] **Step 4:** `xcodegen generate`, run the Mac command: smoke test passes. Run iOS: green, same count.
- [ ] **Step 5: Commit** `Mac: app target skeleton`.

### Task 2: Platform layer and shared Core on macOS

**Files:**
- Create: `PDFoundry/Core/Platform.swift`, `PDFoundryTests/PlatformTests.swift`
- Modify: the Core files that import UIKit: `Annotations.swift`, `DocumentStore.swift`, `Marks.swift`, `OCR.swift`,
  `PDFOperations.swift`, `PageStamps.swift`, `Redaction.swift`, `SaveSafety.swift`, `SignatureImage.swift`,
  `SignatureStore.swift`, `Brand.swift`; `project.yml`

**Interfaces:**
- Produces, in `Core/Platform.swift`:
  - `typealias PlatformImage = UIImage / NSImage`, `typealias PlatformColor = UIColor / NSColor`,
    `typealias PlatformFont = UIFont / NSFont`
  - `extension PlatformImage { var pngBytes: Data? ; var cgImageValue: CGImage? ; convenience init(cgImage: CGImage, scale: CGFloat) }`
  - `enum ImageRenderer { static func image(size: CGSize, scale: CGFloat, opaque: Bool, _ draw: (CGContext) -> Void) -> PlatformImage }`
    (iOS: `UIGraphicsImageRenderer` with the same format the call sites use today; macOS: a bitmap `CGContext`
    flipped to match UIKit's top-left origin)
  - `enum PlatformPasteboard { static func copy(_ text: String) }`
  - `func withGraphicsContext(_ ctx: CGContext, _ draw: () -> Void)` (UIGraphicsPush/PopContext ↔ `NSGraphicsContext`)
- Consumes: nothing.

- [ ] **Step 1: Write failing tests** in `PlatformTests` (shared by both test targets):
  `pngRoundTripKeepsSizeAndAlpha` (a 10×6 image with a transparent half: decoded PNG has width 10·scale, height 6·scale,
  and pixel (0,0) alpha 0, pixel (9,5) alpha 255); `rendererOriginIsTopLeft` (fill rect (0,0,10,1) red in a 10×10
  image: the top row is red, the bottom row is not); `colorComponentsMatch` (`PlatformColor(red:0.886,green:0.318,blue:0.106,alpha:1)`
  converted to sRGB gives those components within 0.002).
- [ ] **Step 2:** Run iOS: the new tests fail to compile (types missing).
- [ ] **Step 3:** Implement `Platform.swift`, then replace UIKit types in the Core files with the aliases and helpers.
  `#if os(iOS)` only where an API has no Mac counterpart (`UIApplication` background tasks in `SaveSafety.swift`,
  `UIFontMetrics`); the Mac side of those is a no-op stand-in. `DocumentStore.swift` (library, bookmarks) stays
  iOS-only and is **not** added to the Mac target; anything in it the Mac needs (pin keys, split naming) moves to a
  small shared file with an unchanged iOS call site.
- [ ] **Step 4:** Add `PDFoundry/Core` (minus `DocumentStore.swift`) to the Mac target and the shared test files that
  only use Core to `PDFoundryMacTests` (at minimum: `PlatformTests`, `PDFOperationsTests`, `CompressFixTests`,
  `ExtractPagesTests`, `FormFieldTests`, `OCRTests`, `PasswordTests`, `RedactionTests`, `SignatureImageTests`,
  `SplitTests`, `PageToolsTests`, plus fixtures `RawPDF`, `FormFixture`, `MarkupFixture`). Swap `UIImage`/`UIColor`
  in those tests for the aliases; a test that genuinely needs UIKit stays iOS-only with `#if os(iOS)`.
- [ ] **Step 5:** Run iOS: green, count = previous + 3. Run Mac: all included tests pass. Any test that fails only
  on Mac is a real portability bug: fix the helper, not the test.
- [ ] **Step 6: Commit** `Shared: platform layer, Core builds for macOS`.

### Task 3: Shared reader model with a host-saving mode

**Files:**
- Create: `PDFoundry/Features/Tools/PDFTool.swift` (move `enum PDFTool` and `ToolSection` out of `ToolsView.swift`
  unchanged), `PDFoundryTests/HostSaveTests.swift`
- Modify: `PDFoundry/Features/Reader/ReaderModel.swift`, `PDFoundry/Features/Tools/ToolsView.swift`, `project.yml`

**Interfaces:**
- Produces on `ReaderModel`:
  - `enum SaveTarget { case file; case host(onEdit: () -> Void) }` and `init(url: URL, savesInBackground: Bool = true, target: SaveTarget = .file)`
  - `func documentData() -> Data?`: the bytes a save writes (today's private `currentData`, with password).
  - `init(document: PDFDocument, url: URL, password: String?, target: SaveTarget)`: for a document the Mac
    already read and unlocked (no `load()` needed; `isLoading` false).
  - With `.host`: `save()`, `saveNow()` and Undo/Redo call `onEdit()` and return `true`; nothing touches the disk;
    `revertToOriginal`, `reloadFromSource`, `replaceSource`, `continueOn`, recovery copies are unused.
  - `.file` behaviour is byte-for-byte today's.
- `ReaderModel.swift` compiles on macOS: `UIImage`/`UIColor` via aliases, `PKDrawing` kept (available on macOS),
  `UIApplication`/printing/`temporaryCopy` sharing parts under `#if os(iOS)`.
- `PDFTool.shown(on:)`-style filtering: on macOS `PDFTool.allCases` minus `.scan` and `.photos` is listed under
  their Mac names in Task 10; the enum itself is unchanged.

- [ ] **Step 1: Write failing tests** `HostSaveTests` (shared):
  `hostEditCallsOnEditAndLeavesFileAlone` (open fixture with `.host`, add a highlight: `onEdit` called once, the file's
  SHA-256 unchanged, `documentData()` contains a `/Highlight` annotation when re-read);
  `hostDocumentDataKeepsPassword` (unlock an encrypted fixture with its owner password, edit: `PDFDocument(data:)` of
  `documentData()` `isEncrypted == true` and unlocks with the same password);
  `undoCallsOnEditToo` (undo after an edit calls `onEdit` again, `canUndo` false).
- [ ] **Step 2:** Run Mac and iOS: fail (no `SaveTarget`).
- [ ] **Step 3:** Implement as in Interfaces. Add `ReaderModel.swift`, `PDFTool.swift` and any shared types they need
  (`Marks`, `Placement`, annotation selection types) to the Mac target.
- [ ] **Step 4:** Run iOS: green, count +3. Run Mac: green.
- [ ] **Step 5: Commit** `Shared: reader model can hand saving to its host`.

### Task 4: The document (NSDocument) with autosave and Versions

**Files:**
- Create: `PDFoundryMac/Document/PDFoundryDocument.swift`, `PDFoundryMac/Document/PasswordPrompt.swift`,
  `PDFoundryMacTests/DocumentTests.swift`

**Interfaces:**
- Consumes: `ReaderModel.init(document:url:password:target:)`, `.host(onEdit:)`, `documentData()`.
- Produces: `final class PDFoundryDocument: NSDocument` with `let model: ReaderModel` (set after reading),
  `override class var autosavesInPlace: Bool { true }`, `override func read(from data: Data, ofType: String)`,
  `override func data(ofType: String) -> Data`, `override func makeWindowControllers()` (window built in Task 5),
  `var isReadOnlyPDF: Bool` (restriction-only or limited access → `isEditable`-style lock, controls disabled).
  Edits call `updateChangeCount(.changeDone)`. `hasUndoManager = false` (the model's own undo stack is used; menus in
  Task 9). Protected files: `PasswordPrompt.ask(for name: String, wrong: Bool) async -> String?` shown as a sheet
  before the window appears; Cancel throws `CocoaError(.userCancelled)`.

- [ ] **Step 1: Write failing tests** `DocumentTests`:
  - `readWriteRoundTrip`: read a fixture, add a highlight through `model`, `data(ofType:)` re-reads with the highlight.
  - `editMarksDocumentEdited`: after an edit `isDocumentEdited == true`.
  - `protectedDocumentReencrypts`: read an encrypted fixture with the owner password, edit, `data(ofType:)` is
    encrypted and opens with that password.
  - `restrictedDocumentIsReadOnly`: a restriction-only fixture opens with `isReadOnlyPDF == true` and the model's
    `canEdit == false`.
  - Review Focus 1: `renamedFileIsFollowed`: save to a temp folder, move the file with `FileManager`,
    `presentedItemDidMove(to:)` → `fileURL` is the new path.
  - Review Focus 2: `outsideChangeIsNotOverwritten`: save, overwrite the file with other bytes and bump its
    modification date, then `save(to:ofType:for:.autosaveInPlaceOperation)` → completes with an error or keeps both
    (NSDocument's check), and the outside bytes are still on disk.
  - Review Focus 3: `unwritableLocationKeepsEdits`: file in a folder made read-only (`0o555`), edit, autosave fails,
    `isDocumentEdited` still true, model still has the edit.
  - Review Focus 4: `wrongPasswordAsksAgain` / `cancelledPasswordOpensNothing` with a stub `PasswordPrompt`
    (protocol `PasswordAsking`, injected): wrong → asked again with `wrong: true`; Cancel → `read` throws
    `userCancelled` and `NSDocumentController.shared.recentDocumentURLs` gains nothing.
- [ ] **Step 2:** Run Mac: fail.
- [ ] **Step 3:** Implement. Reading: `PDFOperations.fullAccess`-style unlock; write via `model.documentData()`.
- [ ] **Step 4:** Run Mac: green. iOS untouched (no shared file changed): skip.
- [ ] **Step 5: Commit** `Mac: PDF document with autosave and Versions`.

### Task 5: Document window and reader

**Files:**
- Create: `PDFoundryMac/Reader/DocumentWindowController.swift`, `PDFoundryMac/Reader/ReaderWindowView.swift`,
  `PDFoundryMac/Reader/MacPDFView.swift` (`NSViewRepresentable` over `PDFView`), `PDFoundryMac/Reader/Sidebar.swift`
  (thumbnails with drag reorder, Contents, search results), `PDFoundryMac/Reader/ReaderToolbar.swift`,
  `PDFoundryMacTests/ReaderWindowTests.swift`

**Interfaces:**
- Consumes: `PDFoundryDocument.model`, `ReaderModel` actions (`markup`, `select(at:)`, `moveSelected`,
  `deleteSelectedAnnotation`, `go(to:)`, `readOutline` results, search).
- Produces: `DocumentWindowController(document:)`; toolbar item identifiers `sidebar`, `markup`, `fillSign`, `pages`,
  `undo`, `redo`, `find`, `info` (customizable `NSToolbar`); `ReaderWindowView` shows the Markup row
  (Highlight▾ 4 colours, Underline, Strikethrough, Text, Draw, Shapes▾, Comment, Redact) when `toolMode == .markup`.
  Mouse: click selects a mark, drag moves, handles resize, Delete/Backspace deletes, arrow keys nudge 1 pt (⇧ 10 pt).
  Text selection + Highlight/Underline/Strike marks the selection. Draw uses a Mac ink view producing `PKDrawing`
  strokes (shared with Task 6's pad). Window frame autosaved per document; tabs allowed
  (`tabbingMode = .preferred`).

- [ ] **Step 1: Write failing tests** `ReaderWindowTests` (no UI driving; logic only):
  `toolbarHasAllItems` (identifiers above, in that order); `arrowNudgeMovesSelection` (select a square annotation,
  `nudge(dx: 1, dy: 0)` moves its bounds by 1 pt, `⇧` variant by 10 pt, both one Undo step);
  `deleteKeyRemovesSelectedMark`; `windowTitleIsFileName`.
- [ ] **Step 2:** Run Mac: fail.
- [ ] **Step 3:** Implement the window, sidebar (toggle ⌥⌘S), toolbar and Markup row. Readonly documents
  (`isReadOnlyPDF`) show a one-line notice bar and disable editing items.
- [ ] **Step 4:** Run Mac: green. Run the Debug app by hand: open a PDF, highlight, comment, draw, move/resize/delete a
  mark, reorder in the sidebar, Contents, Find, window tabs, Dark Mode. Note anything not seen working.
- [ ] **Step 5: Commit** `Mac: document window, sidebar, toolbar and Markup`.

### Task 6: Fill & Sign, signature pad, forms

**Files:**
- Create: `PDFoundryMac/Sign/InkView.swift` (NSView: mouse/trackpad strokes → `PKDrawing`, smoothing, optional
  pressure), `PDFoundryMac/Sign/SignatureSheet.swift` (saved list, New Signature/Initials pad, Choose Image via
  `NSOpenPanel` and drag and drop, preview with Remove background / Save for next time),
  `PDFoundryMacTests/SignTests.swift`
- Modify: `ReaderWindowView.swift` (Fill & Sign row: Signature, Initials, Text, Date, ✓, ✗)

**Interfaces:**
- Consumes: `SignatureStore(kind:)`, `SignatureImage.decode/process/image(from:)`, `ReaderModel.beginPlacing(...)`,
  `commitPlacement()`, `sign(_:with:)`, form-field editing as on iOS.
- Produces: `InkView.drawing: PKDrawing`, `InkView.clear()`, `InkView.signatureImage() -> PlatformImage?` (same
  rendering as the iOS pad: tight bounds, transparent background).

- [ ] **Step 1: Write failing tests** `SignTests`: `inkStrokesBecomeDrawing` (feed three mouse points →
  `drawing.strokes.count == 1`); `signatureImageIsTransparentAndTrimmed` (corners alpha 0, size ≤ stroke bounds +
  margin); `chosenImageGoesToStore` (process the shared signature-image fixture, add to a temp `SignatureStore`:
  one PNG on disk); `dateTextUsesMediumStyle` (`ReaderModel.todayText` matches `Date.FormatStyle(date: .abbreviated)`
  for `en_US`).
- [ ] **Step 2:** Run Mac: fail.
- [ ] **Step 3:** Implement. Form fields fill by click and typing, Tab moves to the next field.
- [ ] **Step 4:** Run Mac: green. By hand: sign with the trackpad, place initials, date, ✓/✗, fill a form, choose an
  image signature.
- [ ] **Step 5: Commit** `Mac: Fill & Sign and signature pad`.

### Task 7: Page organizer and crop

**Files:**
- Create: `PDFoundryMac/Pages/OrganizerView.swift`, `PDFoundryMac/Pages/CropView.swift`,
  `PDFoundryMacTests/OrganizerTests.swift`

**Interfaces:**
- Consumes: the shared page operations used by iOS `PageOrganizerView` / `CropSheet` (rotate, duplicate, extract,
  blank page, delete, reorder, `crop(pages:toDisplay:)`, `resetCrop(pages:)`), `pagesDidChange()`.
- Produces: `OrganizerView(model:)` shown as a sheet (⇧⌘P); multi-selection with ⌘-click / ⇧-click / ⌘A; drag to
  reorder; Extract opens the result as a new untitled document (Task 10's `MacDocuments.openUntitled(_:name:)`).

- [ ] **Step 1: Write failing tests**: `rotateSelectionRotatesOnlySelected`, `deleteAllPagesIsRefused` (the last page
  can't be deleted), `reorderIsOneUndoStep`, `cropAppliesToSelectedPages`.
- [ ] **Step 2:** Run Mac: fail. **Step 3:** Implement (pending-redaction question before opening, as on iOS).
- [ ] **Step 4:** Run Mac: green; by hand: drag reorder, multi-select rotate, crop.
- [ ] **Step 5: Commit** `Mac: page organizer and crop`.

### Task 8: Redact and Password-protect remove older versions

**Files:**
- Create: `PDFoundryMac/Document/VersionCleaner.swift`, `PDFoundryMacTests/VersionCleanerTests.swift`
- Modify: `PDFoundryDocument.swift`, `ReaderWindowView.swift` (Apply Redaction, Protect, Remove Password UI)

**Interfaces:**
- Produces: `enum VersionCleaner { static func removeOlderVersions(of url: URL) throws }` (wraps
  `NSFileVersion.removeOtherVersionsOfItem(at:)`); `PDFoundryDocument.applyRedactionsRemovingVersions()` and
  `protectRemovingVersions(password:)`: show the warning (exact text and buttons from Global Constraints); on
  Continue run the model action, `save(to: fileURL, ofType:, for: .saveOperation)` and, once it succeeded, call
  `VersionCleaner`. Cancel changes nothing. Remove Password never removes versions.

- [ ] **Step 1: Write failing tests**: `redactionLeavesNoOlderVersions` (temp file, two saves so Versions exist,
  apply a redaction through the document with the warning auto-confirmed: `NSFileVersion.otherVersionsOfItem(at:)`
  is empty and the file's text no longer contains the redacted word); `protectLeavesNoOlderVersions` (same, file is
  encrypted); `cancelKeepsVersions`; `removePasswordKeepsVersions`.
- [ ] **Step 2:** Run Mac: fail. **Step 3:** Implement. **Step 4:** Run Mac: green.
- [ ] **Step 5: Commit** `Mac: Redact and Protect delete older versions after a warning`.

### Task 9: Menu bar and commands

**Files:**
- Create: `PDFoundryMac/App/MainMenu.swift`, `PDFoundryMacTests/MenuTests.swift`
- Modify: `AppDelegate.swift`

**Interfaces:**
- Produces: `enum MainMenu { static func build() -> NSMenu }` with the menus and shortcuts listed in the spec's
  "Menus" section (PDFoundry, File, Edit, View, Tools, Window, Help). Undo/Redo route to the front document's model
  (`validateMenuItem` uses `canUndo`/`canRedo`). File › Import from iPhone uses the system Continuity Camera item
  (`NSMenuItem.importFromDeviceIdentifier`); its images go to `PDFOperations.document(from:)` and open untitled.
  Help items open `AppInfo.help`, `.feedback`, `.website`, `.privacy`.

- [ ] **Step 1: Write failing test** `MenuTests.shortcuts`: a table of (title, key, modifiers) for every item with a
  shortcut in the spec, e.g. `("Organize Pages", "p", [.command, .shift])`, `("Fit Width", "0", [.command])`,
  `("Duplicate", "s", [.command, .shift])`, `("Settings…", ",", [.command])`; each found exactly once.
- [ ] **Step 2:** Run Mac: fail. **Step 3:** Implement. **Step 4:** Run Mac: green; by hand: every menu item works or
  is correctly disabled with no document open.
- [ ] **Step 5: Commit** `Mac: menu bar and keyboard shortcuts`.

### Task 10: Start window and Tools

**Files:**
- Create: `PDFoundryMac/Start/StartWindow.swift`, `PDFoundryMac/Start/PinStore.swift`,
  `PDFoundryMac/Tools/MacTools.swift`, `PDFoundryMac/Tools/MacDocuments.swift`, `PDFoundryMac/Tools/*Sheet.swift`
  (one per tool where iOS has a sheet: Merge, Extract, Split, Compress, Export as Images, Page Numbers, Watermark,
  Make Searchable, Protect), `PDFoundryMacTests/ToolsTests.swift`, `PDFoundryMacTests/PinStoreTests.swift`

**Interfaces:**
- Consumes: shared Core operations (`PDFOperations.merge/extract/document(from:)`, `Compress.compress`,
  `PageRanges`, `ExportImages.run`, `OCR.run`, `PageStamps`, split naming from Task 2).
- Produces:
  - `MacDocuments.openUntitled(_ document: PDFDocument, name: String)`: opens a new unsaved `PDFoundryDocument`
    window titled `name` (Merge, Extract, Create from Images, Scan, Compress).
  - `MacTools.writeParts(_ parts: [Data], baseName: String, into folder: URL) throws -> [URL]`: names
    `"<base> (part k).pdf"`, never overwrites (adds `" 2"`, `" 3"` before `.pdf`).
  - Export as Images writes into a chosen folder with `ExportImages.fileName`, same no-overwrite rule.
  - In-place tools (Redact, Make Searchable, Page Numbers, Watermark, Protect, Remove Password) run on the open
    document; from the start window they open the chosen file first.
  - `PinStore` (app-scoped bookmarks in Application Support `PinnedFiles.json`): `pin(_ url:)`, `unpin`, `pinned: [URL]`,
    survives a move/rename.
  - Start window: Recent (`NSDocumentController.shared.recentDocumentURLs`), Pinned, Tools grid (Mac list: Create from
    Images, Export as Images, Merge PDFs, Extract Pages, Split PDF, Password-protect, Compress, Redact, Make Searchable,
    Page Numbers, Watermark; titles/details/symbols from `PDFTool`, "Create from Photos" titled "Create from Images");
    drop a PDF to open; shown at launch with no documents and from Window › PDFoundry.

- [ ] **Step 1: Write failing tests**: `splitPartsNeverOverwrite` (folder already has "A (part 1).pdf" → new file is
  "A (part 1) 2.pdf"); `exportImagesNeverOverwrite`; `pinSurvivesRename`; `compressOpensUntitledAndLeavesSourceAlone`
  (source SHA-256 unchanged); Review Focus 5: `closingWindowDuringOCRDoesNotWrite` (start Make Searchable on a
  10-page scan fixture, close the document after the first page: task ends, file bytes unchanged, no crash).
- [ ] **Step 2:** Run Mac: fail. **Step 3:** Implement. **Step 4:** Run Mac: green; by hand: each tool once from the
  start window and once from a document window.
- [ ] **Step 5: Commit** `Mac: start window, pinned files and Tools`.

### Task 11: Print, Share, Document Info

**Files:**
- Modify: `ReaderWindowView.swift`, `MainMenu.swift`
- Create: `PDFoundryMac/Reader/InfoSheet.swift`

**Interfaces:**
- Print: `PDFView.print(with: NSPrintInfo.shared, autoRotate: true)` for the current document data (annotations
  included). Share: toolbar/menu `NSSharingServicePicker` with the document's `fileURL` (an untitled document is
  saved to a temp file first). Document Info (⌘I) edits title/author/subject/keywords via
  `ReaderModel.setInfo(_:)` and shows the read-only facts as on iOS.

- [ ] **Step 1: Write failing test** `infoEditIsOneUndoStepAndMarksEdited`.
- [ ] **Step 2–4:** Fail, implement, pass; by hand: print preview shows highlights and signatures; Share opens Mail.
- [ ] **Step 5: Commit** `Mac: print, share and document info`.

### Task 12: Settings and About

**Files:**
- Create: `PDFoundryMac/Settings/SettingsView.swift` (tabs General, Signatures, Updates),
  `PDFoundryMac/Settings/AboutWindow.swift`, `PDFoundryMac/Resources/ThirdPartyNotices.txt` (Sparkle's MIT notice),
  `PDFoundryMac/Resources/WhatsNew.txt`, `PDFoundryMacTests/AboutTests.swift`
- Modify: `project.yml` (LICENSE as a Mac resource)

**Interfaces:**
- About follows global rule §11: brand panel (existing icon, "PDFoundry", `Version <CFBundleShortVersionString>`
  capsule that copies on click and announces "Version copied", "Developed by Fahed Alhammadi"); Support: Help and
  documentation ↗, Send feedback ↗; Project: Official website ↗ (no address shown), Source code ↗, What's new ›;
  Legal: Privacy policy ↗, Software license › "MIT", Third-party licenses ›; footer `© 2026 Fahed Alhammadi`. No Rate row.
  Width 560–640, scrolls, Dark Mode.
- Settings › Updates holds the Automatic updates switch wired in Task 13 (`UserDefaults` key `autoUpdate`, default true).

- [ ] **Step 1: Write failing tests**: `aboutVersionHasNoBuildNumber` (`"Version 2.0.0"`), `licenseAndNoticesAreBundled`
  (both resources load, notices contain "Sparkle"), `autoUpdateDefaultsToOn`.
- [ ] **Step 2–4:** Fail, implement, pass; by hand in light and dark: About and each Settings tab.
- [ ] **Step 5: Commit** `Mac: Settings and About`.

### Task 13: Sparkle updates

**Files:**
- Modify: `project.yml` (SPM package `https://github.com/sparkle-project/Sparkle`, exact latest 2.x version, Mac
  target only), `Info.plist` (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks` false: the app starts the
  updater itself so the switch decides), `PDFoundryMac/Resources/PDFoundryMac.entitlements` (Sparkle's sandbox
  mach-lookup exceptions as its docs require)
- Create: `PDFoundryMac/App/Updater.swift`, `PDFoundryMacTests/UpdaterTests.swift`

**Interfaces:**
- `final class Updater` wraps `SPUStandardUpdaterController`: `automaticallyChecksForUpdates` and
  `automaticallyDownloadsUpdates` follow `autoUpdate`; check interval 86 400 s; `checkForUpdates()` for the menu and
  Settings › Check Now; never restarts by itself (Sparkle's "install on quit / Restart to update" prompt).
- `SUPublicEDKey` = base64 of the raw 32-byte Ed25519 public key inside `Keys/UPDATE_SIGNING_PUBLIC_KEY.pem` (the
  last 32 bytes of its DER). No new key.

- [ ] **Step 1: Write failing tests**: `feedURLIsLatestAppcast` (exact URL from Global Constraints);
  `publicKeyMatchesProjectKey` (decode `SUPublicEDKey`: 32 bytes, equal to the raw key from
  `Keys/UPDATE_SIGNING_PUBLIC_KEY.pem` written into the test as a constant; the sandboxed test host cannot read repo files); `switchOffStopsAutomaticChecks`.
- [ ] **Step 2–4:** Fail, implement, pass. By hand (Debug build, temporary local feed from a folder, never the real
  installed app): a local appcast signed with the project key offers an update; one with a wrong signature is refused.
  Remove the temporary feed afterwards.
- [ ] **Step 5: Commit** `Mac: Sparkle updates with the project key`.

### Task 14: Privacy manifest, accessibility, screenshots

**Files:**
- Create: `PDFoundryMac/Resources/PrivacyInfo.xcprivacy` (same reasons as iOS: C617.1, 3B52.1, CA92.1, E174.1 if
  `availableSpace` is used, plus Sparkle's own manifest is shipped inside its framework)
- Modify: views where the pass finds problems; `screenshots/desktop/` (Mac shots replace the Electron Mac ones)

- [ ] **Step 1:** VoiceOver pass: every toolbar item, mode button, sidebar item and sheet control has a label; marks
  announce their kind. Full Keyboard Access: every action reachable. Increase Contrast and Reduce Motion respected.
- [ ] **Step 2:** Screenshots of the Debug build, window only (`screencapture -l <windowid>`), light and dark:
  `screenshots/desktop/mac-01-start.png`, `mac-02-reader.png`, `mac-03-markup.png`, `mac-04-sign.png`,
  `mac-05-organizer.png`, `mac-06-tools.png`, `mac-07-settings.png`, `mac-08-about.png`. Delete the Electron Mac
  screenshots they replace.
- [ ] **Step 3:** Run Mac and iOS: green. **Step 4: Commit** `Mac: privacy manifest, accessibility pass, screenshots`.

### Task 15: Release packaging (local) and docs

**Files:**
- Create: `scripts/mac-package.sh` (archive Release, export Developer ID, `ditto` zip, `hdiutil` dmg named
  `PDFoundry-<version>.dmg`, `generate_appcast` with the project key into `dist-mac/`), the Mac job in
  `.github/workflows/desktop.yml` (`runs-on: xcode-27`, `maxim-lobanov/setup-xcode` `xcode-version: '^27.0'` pinned to a
  SHA, `persist-credentials: false`, `timeout-minutes: 60`, same signing/notarizing secrets as today's mac job), the
  removal of the Electron mac job
- Modify: `README.md`, `Website/index.html`, `Website/privacy.html`, `CHANGELOG.md` (`## Unreleased`), `desktop/README.md`,
  project `CLAUDE.md`

- [ ] **Step 1:** Run `scripts/mac-package.sh` locally with the Developer ID certificate from `Keys/` (no notarization
  yet; that happens at the 2.0.0 release): `codesign --verify --deep --strict` passes, `spctl -a -t exec` reports
  it as Developer ID (unnotarized), the dmg mounts and the app launches.
- [ ] **Step 2:** `actionlint` (or `gh workflow view` syntax check is not possible offline: use `actionlint`) on the
  workflow. Do not push.
- [ ] **Step 3:** Docs: README desktop part says "macOS: native app (Swift)", tech stack and project structure gain
  `PDFoundryMac/`; website desktop card and privacy page say the Mac app goes online only for updates; CHANGELOG
  Unreleased entry; no secret names in public docs.
- [ ] **Step 4:** Clean up: `build/`, `dist-mac/`, the test simulator stays (reused for later iOS work; note it in
  `CLAUDE.md`). Run Mac and iOS: green.
- [ ] **Step 5: Commit** `Mac: packaging script, release job and docs`.

---

## Not in this plan

- Windows and Linux on Tauri (own spec and plan). The 2.0.0 release, notarization and push happen only when both
  are finished, on the owner's word.
- Merging `feat/native-mac` into `main` (after Apple approves iOS 1.1.0 and the owner says yes).
