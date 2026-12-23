# What was tested

PDFoundry is made by one person. This page says what has been checked, how, and what has not.

## Automatic tests

They run in GitHub Actions on every change to the app they belong to.

| App | Tests |
| --- | --- |
| iPhone and iPad | Unit tests on an iPhone simulator |
| Android | Tests of the PDF engine, the document list and opening in place, on an emulator |
| Mac, Windows and Linux | Unit tests of the PDF engine and of the Rust side, and a self-test that drives the real window on macOS, Windows and Linux. The Windows installers and the x64 `.deb` are installed and started, and the AppImages are started. The arm64 `.deb` is only built |

## Checked by hand

- **Accessibility on iPhone and iPad**, on real devices, with a test version from 8 December 2026: VoiceOver, the largest text size,
  Dark Mode, Reduce Motion and Increase Contrast, for opening, searching, highlighting, signing, reordering pages, a tool and sharing.
  The tool bars were rebuilt after that and have not been checked again on a real device.
- **Updates of the computer app:** on a Mac from 2.0.1 to 3.0.0 and from 3.0.0 to 3.0.1, on Windows from 3.0.0 to 3.0.1 and from 3.0.1 to 3.0.2, with the
  settings kept.

## Not checked yet

- **Everyday use on real devices.** Most testing was on simulators, emulators and CI machines.
- **The computer app by hand.** It is little used by hand so far. It passes its automatic tests, and its screenshots come from those
  runs.
- **Other PDF apps:** how marked, filled in and protected files look in Acrobat, Chrome and others.
- **Files in iCloud Drive or Google Drive:** opening, editing and saving them.
- **Screen readers** on Android and in the computer app.
- **An update on Linux:** the AppImage replacing itself.
- **Linux other than Ubuntu.**

## Known limits

- **Undo and Revert** work only while a document is open. After that you can still select a mark and choose
  **Delete**, but page numbers, watermarks, redactions and page changes stay.
- **iPhone and iPad:** passwords use AES-128 (the other apps use AES-256). Removing a password keeps the pages but loses links inside
  the document and page labels. Merged, split and extracted PDFs also lose links between pages and the table of contents. Saving drops custom metadata (XMP and unknown Info keys).
- **Mac, Windows and Linux:** no document scanning. The Windows installer is not code-signed. The `.deb` package does not update
  itself. Linux packages need glibc 2.35 or later.
- **Redaction** turns the page into an image, so its other text cannot be selected until you run **Make Searchable**.

Something does not work for you? [Tell us](https://github.com/Fahed-Alhammadi/PDFoundry/issues/new/choose). A report from a real device
helps a lot.
