# Changelog

PDFoundry ships three apps with their own version numbers: iPhone and iPad (iOS), Android, and desktop (macOS, Windows and Linux). Newest first.

## Unreleased

Nothing yet.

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
