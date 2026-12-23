# Changelog

PDFoundry ships three apps with their own version numbers: iPhone and iPad (iOS), Android, and desktop (macOS, Windows and Linux). Newest first.

## Unreleased

iPhone and iPad

- Every Markup, Fill & Sign and Pages tool is on screen with its name. Before, Underline, Strikethrough, Comment and Redact could be inside a **More** menu, and many phones showed icons without names.
- **Scan Document** is always listed. On a device that can't scan it says so, instead of missing.
- **Contents** is always in the reader's menu, and says so when a PDF has no table of contents.
- The sample document "Welcome to PDFoundry" is new: it says where everything is and has text to mark up, a form, a scanned page and a table of contents. Installs that had the old one get it once, next to it.
- Fixed: **Contents** led to the wrong page after Redact or Make Searchable had replaced a page, also in the saved file.
- Fixed: **Make Searchable** said "Every page already has text" for a scanned page that had been on screen, so it could not be started.
- When adding to Photos is turned off, Export as Images says the pictures weren't saved and offers **Open Settings**.
- Fixed: choosing Black or Blue after drawing a signature or initials did not change what was already drawn.
- Fixed: a signature, text or mark being placed followed the finger only about half the way, when moved and when resized.
- PDFs made from photos and scans have pages the size of paper. Before, a phone photo became a page over a metre wide, so page numbers were tiny on it, Compress saved little, and Make Searchable and Export as Images needed hundreds of megabytes. The pictures keep all their pixels.
- Export as Images and Make Searchable use a lower resolution for very large pages instead of running out of memory.
- Fixed: Compress could crash on a damaged PDF.
- Redact says so, and changes nothing, when a page can't be redacted. Before, that page would have been skipped without a word.
- Create from Photos says when photos couldn't be read and were left out. A failed scan and a failed Save a Copy say so too.
- The temporary copy made for sharing is removed afterwards.
- Fixed: **Pages › Extract** on a password-protected PDF saved the new PDF without a password. It now has the same password, as with **Extract Pages** in the Tools tab.
- Settings has **Initials** next to Signatures.
- About no longer has a **Rate PDFoundry** row: its link leads nowhere until the app is on the App Store.
- A PDF sent from another app that can't be opened now says so, with its name and the reason, and offers **Open from Files**. Before, nothing happened.

## Desktop 3.0.2, Android 1.3.2 (2026-12-23)

**Selected text on Linux lines up with the words, and Android shows the whole page count.**

**Check your documents (Linux):** if you redacted text by selecting it in an earlier desktop version on Linux, check that the black areas cover the right words.

Linux

- Fixed: selected text, and the highlight, underline, strikethrough or redaction made from it, could sit up to several letters beside the words. The further along a line, the more it was off.

Mac and Windows

- Nothing changes for you in this release, except the version number.

Android

- Fixed: the bottom left corner of a document's card cut into the page count.
- Newer versions of Google's building blocks for the app's screens (AndroidX Activity, Lifecycle and Core).

## Desktop 3.0.1 (2026-12-21)

**Updates come only through the app's own updater.**

- Releases no longer carry the update feed of the old Swift Mac app (`appcast.xml` and a `.zip`). Every Mac, Windows and Linux app now updates only through `latest.json`. A Mac still on 2.0.x does not find updates by itself any more: download the newest `.dmg` once.
- Removed the code that copied signatures and settings from the old Mac app on the first start of 3.0.0.

## Desktop 3.0.0 (2026-12-21)

**One desktop app: the Mac now runs the same Tauri app as Windows and Linux.**

**Before you update (Mac):** the Mac app 2.0.x updates itself to 3.0.0 like any other update, and nothing needs to be done by hand. Read what changes first:

- Documents are written when you choose **Save** (⌘S) or **Save As**, as on Windows and Linux, instead of automatically. Closing a document with unsaved changes asks first, and unsaved changes are kept for recovery if the app closes unexpectedly.
- Saved signatures and initials, the appearance and the **Automatic updates** switch come over from 2.0. The list of recent and pinned files starts empty; your PDFs are not touched.
- **File › Revert To** (older versions kept by macOS) and **File › Import from iPhone** (Continuity Camera) are gone. Older versions macOS already kept stay with the files.
- One window with the recent files, the reader and the Tools, as on Windows and Linux, instead of a window per document.

Mac

- Runs on macOS 13 or later (2.0 needed macOS 26), as one universal app for Apple silicon and Intel. Signed and notarized by Apple.
- Opens PDFs from Finder (**Open With**, double-click) and from a drop on the app or its window, also when PDFoundry was not running.
- Updates through the same signed update feed (`latest.json`) as Windows and Linux, and offers **Restart to update** when one is ready.

Windows and Linux

- Nothing changes for you in this release, except that the version number moves to 3.0.0 with the Mac.

Behind the scenes

- The native Swift Mac app (`PDFoundryMac`) and its tests are removed. The iPhone and iPad app is unchanged.
- The release keeps a `.zip` and `appcast.xml` signed with the same key, so Macs on 2.0.x can still find this version through their old updater.

## Desktop 2.0.1, Android 1.3.1 (2026-12-19)

**Fixes from a project review.**

Windows and Linux

- Save now always compares the file's contents before writing over it. A change made in another app that kept the file's size and date (or one on a network share or USB drive, where dates are rough) was written over without asking. Now it brings up the same choice as any other outside change.
- Undo and Redo use at most 256 MB together, besides the limit of ten steps, so long editing of a large scan no longer fills the computer's memory. The last step can always be undone.
- The side bar's **Files** is now **Recent**, the same as the page it opens. With no files opened yet, the start page shows only its own **Open** button; search, sort and Select appear once there is something to search.
- **Organize pages** keeps its actions on one line: Rotate and Move together, Delete at the end, and Crop, Duplicate, Extract and Blank page under **More** when the window is narrow. In a very narrow window the buttons show icons, with their names as tooltips. The **Pages** button shows the same "Organize pages" tooltip as the header button.

Mac

- Tab and Shift-Tab follow form fields row by row in a steady order. Fields set slightly lower and lower across a row could make Tab jump back and forth.

Android

- **Fill & Sign** on the smallest phones (under 400 dp wide) keeps Signature and Text with their whole labels and puts Initials, Date, ✓ and ✗ under **More**. The Signature label was cut off at 320 dp.
- **Export as Images › Save to Folder** reports each picture the folder refused ("Saved 2 of 3 pictures. Page 2 couldn't be saved.") and offers **Retry** for just those. A picture cut off while writing is removed instead of being left half written.

## Desktop 2.0.0, iOS 1.1.0 TestFlight build (2026-12-18)

**A native Mac app, and Windows and Linux apps without Electron.**

**Before you update:** PDFoundry 1.x on a computer does not update itself to 2.0.0. It keeps saying it is up to date. Download 2.0.0 once from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest); after that, updates arrive by themselves again.

- **Mac:** open `PDFoundry-2.0.0.dmg` and drag PDFoundry to Applications. Choose **Replace** to remove the old app.
- **Windows:** uninstall PDFoundry 1.x first (**Settings › Apps › Installed apps**). The 2.0.0 installer puts the app in a different folder and does not remove the old one, so you would otherwise have two copies.
- **Linux:** delete the old `.AppImage`, or remove the old package (`sudo apt remove pdfoundry-desktop`) before you install the new `.deb`.
- Settings, saved signatures and initials, and the list of recent and pinned files are not carried over from 1.x. Your PDFs are not touched. Add your signature again after updating. The old app's data folder stays on disk until you delete it.

Mac

- PDFoundry for Mac is now a native app, written in Swift with SwiftUI and AppKit and built from the iPhone and iPad code. It needs macOS 26 or later and runs on Apple silicon and Intel.
- Same tools as before: Markup, Fill & Sign (with signatures from an image), Pages and every tool in the Tools menu.
- Saving works like Apple's own apps: files open where they are and are saved automatically. **File › Revert To** goes back to the file as you opened it or to an older version, and **Duplicate** makes a copy. Apply Redaction and Password-protect first warn that older versions of the file will be deleted, so the hidden content can't be recovered from them.
- Text on scanned pages is found after **Tools › Make Searchable**. PDFoundry does not read scanned pages in the background.
- **File › Import from iPhone** scans a page or takes a photo with a nearby iPhone or iPad and opens it as a new PDF.
- Window tabs, full screen, the menu bar with keyboard shortcuts, the system Share menu and printing.
- Updates come through Sparkle, from the same GitHub releases. The app checks once a day, downloads in the background and installs when you quit or choose to; it never restarts by itself. **Settings › Updates** has the Automatic updates switch. The Mac app goes online for nothing else.

Windows and Linux

- The app is now built with Tauri: a small Rust app around the system's own web view (WebView2 on Windows, WebKitGTK on Linux) instead of a bundled copy of Chromium. The Windows download is about 13 MB instead of 119 MB. The window, the tools and the PDF engine are the same as in 1.7.1.
- Windows: an installer for x64 and, new, for arm64. It is still not code-signed.
- Linux: `.AppImage` and `.deb` for x86_64 and arm64. They need glibc 2.35 or later (Ubuntu 22.04, Debian 12 and later).
- Updates are checked once a day, downloaded in the background and installed when you choose **Restart to update**. Each update is signed and checked before it is installed. The `.deb` does not update itself: the app links to the releases page instead.

iPhone and iPad (TestFlight build of 1.1.0)

- Saving a PDF that had no document information before no longer drops the title and author you set in Document Info.

## Desktop 1.7.1 (2026-12-16)

**Security fix in the update check.**

- The desktop app's updater now uses semver 7.8.6, which fixes a slowdown bug in version range parsing (Dependabot alert 9, moderate). No other changes.

## Android 1.3.0, desktop 1.7.0 (2026-12-16)

**Sign with a picture of your signature.** On Android and desktop now; the iPhone and iPad app gets it in its next version.

- Signature and Initials now offer Choose Image next to drawing a new one, also in Settings › Signatures. iPhone and iPad pick from Photos or Files, Android uses the system photo picker, desktop an Open dialog. No new permissions.
- A preview removes the paper automatically (the ink keeps its colour, faint shading is dropped, the image is cropped to the ink). Turn off Remove background to use the image as it is.
- The picture is saved and placed like a drawn signature.

## Desktop 1.6.2 (2026-12-14)

**Electron 45.7.0.**

- The desktop app now runs on Electron 45.7.0, with the latest security fixes. No other changes.
- Android 1.2.2 is live on [Google Play](https://play.google.com/store/apps/details?id=io.pdfoundry.app).

## Android 1.2.2 (2026-12-14)

**First Android release for Google Play production.**

- Same app as 1.2.1; the release notes now introduce PDFoundry for new users.
- Releases now go to Google Play production instead of closed testing.

## Android 1.2.1, desktop 1.6.1, iOS 1.1.0 TestFlight build (2026-12-14)

**A new About screen on every app.**

- About now has the same layout everywhere: a shorter brand panel with the version number (tap or click it to copy), then Support, Project and Legal, and the copyright line at the end.
- New rows: Source code, What's new (the notes for the installed version), Software license (the MIT text, bundled) and, on Android and desktop, Third-party licenses with the full license texts. All of them open offline.
- The website address and the build number are no longer shown on About.

## Android 1.2.0, desktop 1.6.0, iOS 1.1.0 TestFlight build (2026-12-12)

**Safer saving.**

- Every app checks for changes made by another app before it writes, and asks: Save a Copy, Reload or Replace.
- Interrupted saves are finished or undone safely (recovery copies on iOS and desktop).
- Redo, Contents, Document Info, pinned files and Crop in the page organizer.

Earlier releases are in the [list of releases](https://github.com/Fahed-Alhammadi/PDFoundry/releases) (desktop) and in the git history.
