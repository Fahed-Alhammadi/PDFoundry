# What was tested

PDFoundry is made by one person. This page says what has been checked, how, and what has not.

## Automatic tests

They run in GitHub Actions on every change to the app they belong to.

| App | Tests |
| --- | --- |
| iPhone and iPad | Unit tests, and a few checks with real taps, on an iPhone simulator |
| Android | Tests of the PDF engine, the document list, opening in place and the screens, on an emulator. The release build is then installed and used once. Before a release, the file for Google Play is installed over the version before and used |
| Mac, Windows and Linux | Unit tests of the PDF engine and of the Rust side, and a self-test that drives the real window on macOS, Windows and Linux. The Windows installers and the x64 `.deb` are installed and started, and the AppImages and the Mac app are started, each over the settings and documents of the version before. The arm64 `.deb` is only built |

## Checked by hand

- **Accessibility on iPhone and iPad**, on real devices, with a test version from 8 December 2026: VoiceOver, the largest text size,
  Dark Mode, Reduce Motion and Increase Contrast, for opening, searching, highlighting, signing, reordering pages, a tool and sharing.
  The tool bars were rebuilt after that and have not been checked again on a real device.
- **Updates of the computer app:** on a Mac from 2.0.1 to 3.0.0 and from 3.0.0 to 3.0.1, on Windows from 3.0.0 to 3.0.1, from 3.0.1 to 3.0.2,
  from 3.0.2 to 3.1.0, from 3.1.0 to 3.1.1, from 3.1.1 to 3.1.2, from 3.1.2 to 3.1.3,
  from 3.1.3 to 3.2.0, from 3.2.0 to 3.2.2 and from 3.2.2 to 3.2.3, with the
  settings kept. On Linux the AppImage was seen replacing itself on 31 December 2026, and on Windows the changed update of 3.2.2,
  both with test builds. The new way to restart on the Mac was tried with a separate test app that updated itself: one icon in the Dock all the time.
- **Quitting on the Mac with unsaved changes**, with the same test app: Quit asks, Cancel keeps the document open, Don't Save ends the app.

- **Printing from the computer app**, on 23 December 2026: a document with upright and wide pages, through the system's own dialog to a
  PDF, on Windows and Linux. Not on paper, and not yet from the Mac app.
- **Android versions:** version 1.5.0 was tested on emulators with Android 15 (all tests) and with Android 8.0, 10 and 16 (all tests, and
  those of the reader once more after a correction). Version 1.4.2 also on Android 9. Not on Android 8.1 and 11 to 14.
- **Speed on Android**, on an emulator: saving one change takes about 0.3 to 0.5 seconds in a text document of 500 pages, and 1.6 to 4.5
  seconds in a 100 MB file of pictures. A real phone can be slower.

## Not checked yet

- **Everyday use on real devices.** Most testing was on simulators, emulators and CI machines.
- **The computer app by hand.** It is little used by hand so far. It passes its automatic tests, and its screenshots come from those
  runs.
- **Other PDF apps:** how marked, filled in and protected files look in Acrobat, Chrome and others.
- **Files in iCloud Drive or Google Drive:** opening, editing and saving them.
- **Screen readers** on Android and in the computer app, and VoiceOver on the newest iPhone and iPad screens.
- **Scanning** on a real device since scans are read page by page, and memory use with very long scans.
- **Saving to a network drive** from the Mac app.
- **A link in a real browser on Linux:** it was tried with a stand-in for the browser, which got no path into the AppImage.
- **Linux other than Ubuntu.**

## Known limits

- **Undo and Revert** work only while a document is open. After that you can still select a mark and choose
  **Delete**, but page numbers, watermarks, redactions and page changes stay.
- **iPhone and iPad:** passwords use AES-128 (the other apps use AES-256). Removing a password loses page labels.
  Merged, split and extracted PDFs lose the table of contents. Saving drops unknown Info keys.
  Hidden document information (XMP metadata, such as a title or author another app wrote) stays in the file, also after **Redact**:
  Apple's PDF library has no way to remove it. The other apps remove it.
- **Android:** extracted and split PDFs have no table of contents. Very long pages look soft when zoomed in far.
- **Text placed with Android 1.3.2 or older** can be moved and deleted, but not edited.
- **Android and computer:** a signature with a certificate in a copied page keeps its picture, but is no longer a digital signature.
- **Android and computer:** the names some programs give to places in a document stay after **Redact**. They are not shown, but can repeat a heading.
- **Mac, Windows and Linux:** deleting pages removes the accessibility tags of the document, because they can repeat the deleted text.
- **Mac, Windows and Linux:** no document scanning. The Windows installer is not code-signed. The `.deb` package does not update
  itself. Linux packages need glibc 2.35 or later.
- **Linux:** an AppImage that runs unpacked (`APPIMAGE_EXTRACT_AND_RUN`, for systems without FUSE) does not open a file that is named
  without its folder in a terminal. A full path works, and so does the AppImage started the normal way.
- **Redaction** turns the page into an image, so its other text cannot be selected until you run **Make Searchable**.

Something does not work for you? [Tell us](https://github.com/Fahed-Alhammadi/PDFoundry/issues/new/choose). A report from a real device
helps a lot.
