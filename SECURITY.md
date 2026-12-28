# Security Policy

PDFoundry handles people's documents and signatures, so security reports get priority. Thank you for helping keep
PDFoundry and its users safe.

## Supported versions

Only the latest release of each app gets security fixes. Please update before you report, and check that the problem
still exists there.

| App | Supported | Where to get it |
|---|---|---|
| iPhone and iPad | Latest beta | [TestFlight](https://testflight.apple.com/join/grpTscFZ) (not on the App Store yet) |
| Android | Latest release | Google Play |
| macOS, Windows and Linux | Latest release | [Releases](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) (updates itself) |

## Reporting a vulnerability

**Please don't open a public issue for security problems.**

Report it privately through GitHub:
[**Report a vulnerability**](https://github.com/Fahed-Alhammadi/PDFoundry/security/advisories/new)
(Security tab → *Report a vulnerability*). Only the maintainer can see it.

Please include:

- the app (iPhone, iPad, Android or desktop) and its version (Settings → About PDFoundry);
- the device and operating system version;
- what an attacker can do, and what they need for it (a crafted PDF, another app on the device, physical access);
- steps to reproduce;
- a sample file or proof-of-concept code, if you have one.

Please **don't** include real personal documents or signatures. Use test files.

## What happens next

- You get an answer within a few days, saying whether the report is confirmed.
- Confirmed issues are fixed in a new release of the affected app, usually together with a GitHub security advisory.
- With your permission, you're credited in the advisory.
- Please keep the details private until a fixed release is out.

## Known advisories

One advisory for a library in the desktop app is known and not fixed yet:

- **RUSTSEC-2026-0724, `zbus` (Linux only, versions 2.0.0 to 3.1.2).** Another program of the same user can send a
  message that cuts PDFoundry off from the desktop's message bus. Opening links, and handing a file to the PDFoundry
  window that is already open, can then stop working until you start the app again. According to the advisory,
  it gives nobody access to your documents. The repair is in `zbus` 6.9.0, but the two Tauri plugins that
  bring `zbus` in still ask for version 5. The security check in our workflow lets this one advisory pass until they
  are updated.

## Scope

In scope:

- the iPhone, iPad, Android and desktop apps: opening, displaying, editing, merging, signing and saving PDFs;
- the desktop app's updates: how it checks for, verifies and installs a new version;
- how the apps store documents and signatures on the device;
- how the apps receive files from other apps (share menu, "Open with") and hand files to them (share, print);
- the release workflows in this repository.

Out of scope:

- problems that need a jailbroken or rooted device, or an unlocked device in the attacker's hands;
- bugs in the operating system's own PDF, camera or scanner components (PDFKit, PdfRenderer, VisionKit, the Google
  Play services document scanner); please report those to Apple or Google;
- PDFs whose owner restricts changes opening read-only: this is intended, so those restrictions are not removed;
- reports from automated scanners without a working example.

## How PDFoundry protects your documents

- **Nothing leaves the device.** The apps have no account, no server, no analytics and no advertising. The Android
  app does not have the internet permission. The desktop app goes online only to check GitHub for its own updates,
  and its window is blocked from the network. A web link inside a PDF is shown in full first, and opens in your own
  browser only when you agree.
- **Desktop updates are verified** before they are installed: by the Tauri updater's signature on macOS, Windows
  and Linux, and on macOS also by Apple's Developer ID signature and notarization. An update that fails the check is
  never installed.
- **Documents and signatures are stored on the device**, protected by the device's own file encryption. A document
  leaves the app only when you share or print it. On Android they are left out of Google's cloud backup.
- **Minimal permissions.** On iPhone and iPad, the camera, asked only when you tap Scan Document, and adding to
  your photo library, asked only when you tap Save Image after Export as Images. On Android and on the desktop, none.

## Running PDFoundry safely

- **Keep the app and your device updated.** On the desktop, leave **Automatic updates** on in Settings, or use
  **Check for updates** now and then.
- **Get the app only from the places above:** the TestFlight link, Google Play, or this repository's
  [Releases](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest) page. Copies from elsewhere are not
  checked by us.
- **Treat PDFs from strangers with care,** as with any file. PDFoundry runs no scripts inside PDFs, but a reader
  bug is still possible; report one through the link above.
- **Redact before you share.** Use **Redact** to remove text for good. A black box drawn with Shapes only covers
  the text, and the text stays in the file.
- **Pick a strong password** when you protect a PDF. PDFoundry keeps no copy of it and cannot recover it.
