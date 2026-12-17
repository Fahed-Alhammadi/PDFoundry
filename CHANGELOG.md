# Changelog

PDFoundry ships three apps with their own version numbers: iPhone and iPad (iOS), Android, and desktop (macOS, Windows and Linux). Newest first.

## Unreleased

**A native Mac app.** Planned for desktop 2.0.0; nothing below is released yet.

- PDFoundry for Mac is now a native app, written in Swift with SwiftUI and AppKit and built from the iPhone and iPad code. It replaces the Electron app on the Mac. It needs macOS 26 or later and runs on Apple silicon and Intel.
- Same tools as before: Markup, Fill & Sign (with signatures from an image), Pages and every tool in the Tools menu.
- Saving works like Apple's own apps: files open where they are and are saved automatically. **File › Revert To** goes back to the file as you opened it or to an older version, and **Duplicate** makes a copy. Apply Redaction and Password-protect first warn that older versions of the file will be deleted, so the hidden content can't be recovered from them.
- Text on scanned pages is found after **Tools › Make Searchable**. PDFoundry does not read scanned pages in the background.
- **File › Import from iPhone** scans a page or takes a photo with a nearby iPhone or iPad and opens it as a new PDF.
- Window tabs, full screen, the menu bar with keyboard shortcuts, the system Share menu and printing.
- Updates come through Sparkle, from the same GitHub releases. The app checks once a day, downloads in the background and installs when you quit or choose to; it never restarts by itself. **Settings › Updates** has the Automatic updates switch. The Mac app goes online for nothing else.
- **Before you update:** an installed Electron PDFoundry on a Mac does not update itself to 2.0.0. Download `PDFoundry-2.0.0.dmg` from the releases page and replace the app in Applications. Recent files and saved signatures from the Electron app are not carried over.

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

Earlier releases are listed in the README's Status table and in the git history.
