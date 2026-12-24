<h1 align="center">
  <a href="https://fahed-alhammadi.github.io/PDFoundry/"><img src="docs/assets/header.png" alt="PDFoundry: mark it up, black it out, sign it. On your phone and your computer, never on a server." width="100%"></a>
</h1>

<p align="center">
  <b>The PDF jobs you actually have, done on your own device.</b><br>
  A free app to read, merge, mark up, fill in and sign PDFs, for iPhone, iPad, Android, Mac, Windows and Linux.
</p>

<p align="center">
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest"><img src="https://img.shields.io/github/v/release/Fahed-Alhammadi/PDFoundry?display_name=release&label=desktop&color=E2511B" alt="Latest desktop release"></a>
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/ios.yml"><img src="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/ios.yml/badge.svg?branch=main" alt="iOS build and tests"></a>
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/android.yml"><img src="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/android.yml/badge.svg?branch=main" alt="Android build and tests"></a>
  <a href="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/desktop.yml"><img src="https://github.com/Fahed-Alhammadi/PDFoundry/actions/workflows/desktop.yml/badge.svg?branch=main" alt="Desktop build and tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2B3042" alt="MIT License"></a>
</p>

<p align="center">
  <a href="#download"><b>Download</b></a> ·
  <a href="https://fahed-alhammadi.github.io/PDFoundry/">Website</a> ·
  <a href="docs/README.md">Documentation</a> ·
  <a href="CHANGELOG.md">What's new</a> ·
  <a href="SUPPORT.md">Get help</a>
</p>

---

Somebody sends you a contract to sign, a form to fill in, or three files that should be one. The quick way is a website that wants
your document first, or an app that wants a subscription. PDFoundry does these jobs on your phone or computer. There is no account,
and your documents are never uploaded.

## Contents

- [Why PDFoundry](#why-pdfoundry)
- [Download](#download)
- [Features](#features)
- [How it works](#how-it-works)
- [Updating](#updating) and [backup](#backup)
- [Documentation](#documentation)
- [Screenshots](#screenshots)
- [Development](#development)
- [Security](#security), [support](#support), [contributing](#contributing) and [license](#license)

## Why PDFoundry

- **Your documents stay with you.** The phone apps make no network requests at all. The computer app goes online only for its own
  updates, and you can switch that off.
- **Your files stay where they are.** A PDF opens in the folder you keep it in, and changes go to that same file.
- **Other PDF apps see what you did.** Highlights, comments, signatures and form values are standard PDF annotations and fields.
- **Redacted means gone.** A redacted page becomes a picture, so the text under the black bar is no longer in the file.
- **Free and open source.** No ads, no subscription, no locked features.

## Download

| Your device | Get PDFoundry |
| --- | --- |
| **Android** 8 or later | [Google Play](https://play.google.com/store/apps/details?id=io.pdfoundry.app) |
| **iPhone and iPad**, iOS 26 or later | [TestFlight beta](https://testflight.apple.com/join/grpTscFZ). Not on the App Store yet |
| **Mac**, macOS 13 or later | [Latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest), the `.dmg` file |
| **Windows** 10 or 11 | [Latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest), the `windows-x64.exe` file (`arm64` for ARM) |
| **Linux**, Ubuntu 22.04, Debian 12 or newer | [Latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest), the `.AppImage` or `.deb` file |

Then open the sample document **Welcome to PDFoundry**, or a PDF of your own, and tap **Fill & Sign**. Draw your signature, drag it
onto the line and tap **Place**. On a computer, choose **Save** when you are done.

> [!IMPORTANT]
> The Windows installer is not code-signed, so SmartScreen may warn you the first time. If the file came from the page above, choose
> **More info**, then **Run anyway**.

Using the Mac app 2.0.x, or version 1.x on a computer? It does not find updates any more:
[download the new version once](docs/guides/install.md#coming-from-an-older-version).

## Features

### Fill in and sign

<p align="center">
  <img src="docs/assets/iphone-sign.png" width="260" alt="A membership form on an iPhone with three fields filled in, a signature and a date, above the Fill &amp; Sign tools">
  <img src="docs/assets/android-sign.png" width="260" alt="The same kind of form on Android, with the fields filled in, one box ticked, a signature and a date">
</p>

- Type into a PDF's own form fields and tick its boxes. They stay real fields that other apps can change
- Draw your signature and initials once and use them again, or use a photo of them: the paper is removed
- Add text, the date, a check mark or a cross
- Drag each one onto the line and resize it before you place it

### Mark up and redact

<img src="docs/assets/redact.png" alt="A rental agreement in the computer app with two phrases marked for redaction, and the Markup bar with an Apply button" width="100%">

- Highlight in four colors, underline and strike through
- Type in the size and color you want and change it later, draw, and add rectangles, ellipses, lines, arrows and comments
- Tap a mark later to move, resize or delete it, also after you reopened the file
- Redact by drawing boxes or selecting text, then **Apply**
- Undo, redo, or go back to the file as you opened it

### Put pages in order

<img src="docs/assets/pages.png" alt="The page organizer with three pages, the second one selected, and buttons to rotate, move and delete" width="100%">

- Merge several PDFs, or split one into pages, groups of pages or the ranges you type
- Move, rotate, crop, duplicate, extract and delete pages, and add blank ones
- Make a PDF from photos, and on a phone from paper with the camera
- Add page numbers or a watermark

### Protect, shrink and search

<img src="docs/assets/tools.png" alt="The Tools page: Create, Combine and split, Protect and optimize, and Enhance, with eleven tools" width="100%">

- Make scanned pages searchable. Text recognition reads English and Arabic, without the internet
- Protect a PDF with a password, or remove one you know
- Make a smaller copy with the text still selectable
- Save pages as PNG or JPEG pictures

[**See the full list, app by app**](docs/features.md)

## How it works

```mermaid
flowchart LR
    file[("Your PDF<br>where you keep it")] <--> app["<b>PDFoundry</b><br>on your device"]
    app --> out["Signed, merged<br>or smaller PDF"]
    app -. "computer app only:<br>is there a new version?" .-> gh["GitHub Releases"]
```

PDFoundry opens the file where it is and works on it there. On a phone each change is saved to that file at once, and **Revert to
Original** takes it back while the document is open. On a computer your edits are written when you choose **Save**; only
adding or removing a password writes the file at once. If something else
changed the file in the meantime, PDFoundry asks instead of writing over it.

Text recognition and everything else runs on the device. The Android app does not even have the permission to use the network.
[How it is built](docs/how-it-is-built.md) has the details.

## Updating

The Mac, Windows and AppImage versions look for an update once a day and offer **Restart to update**. The `.deb` tells you when there
is a new version. The phone apps are updated by Google Play and TestFlight. See [updating](docs/guides/install.md#updating).

## Backup

There is no cloud copy, so back up the folder you keep your PDFs in. On Android, scans and new PDFs are inside the app: use **Share** to
put them somewhere else. See [your files](docs/guides/your-files.md#backup).

## Documentation

| Guide | What is in it |
| --- | --- |
| [Installing and updating](docs/guides/install.md) | Every system step by step, and moving from an older version |
| [Everyday use](docs/guides/everyday-use.md) | How to do each thing, in each app |
| [Your files](docs/guides/your-files.md) | Where they are, when they are saved, passwords and backup |
| [All features](docs/features.md) | The apps side by side |
| [What was tested](docs/tested.md) | What was checked, what was not, and known limits |
| [How it is built](docs/how-it-is-built.md) | Languages, libraries and the decisions behind them |

## Screenshots

<details>
<summary><b>Show more of PDFoundry</b></summary>

<p align="center">
  <img src="docs/assets/android-library.png" width="260" alt="The document list on Android: a rental agreement, a form, a proposal and an invoice as page previews">
  <img src="docs/assets/iphone-markup.png" width="260" alt="A rental agreement on an iPhone with a highlight, a red box, an arrow and a comment">
</p>

<img src="docs/assets/form.png" alt="A membership form in the computer app with typed fields, one of them in Arabic, and the Fill &amp; Sign bar" width="100%">

More are in [`screenshots/`](screenshots), by system.

</details>

The pictures show sample documents, in Android 1.3.2, desktop 3.0.2 and the coming iPhone version 1.1.0.

## Development

The iPhone and iPad app is Swift with SwiftUI and PDFKit. The Android app is Kotlin with Jetpack Compose. The computer app is one
[Tauri](https://tauri.app) app: Rust, with a TypeScript interface in the web view of the system.

```bash
git clone https://github.com/Fahed-Alhammadi/PDFoundry.git
cd PDFoundry/desktop && npm install && npm run tauri:dev
```

[CONTRIBUTING.md](CONTRIBUTING.md) has the setup for all three, the checks and a map of the code. Thanks to the people behind
[PDF.js](https://mozilla.github.io/pdf.js/), [pdf-lib](https://github.com/cantoo-scribe/pdf-lib),
[PdfBox-Android](https://github.com/TomRoush/PdfBox-Android), [Tesseract](https://github.com/tesseract-ocr/tesseract) and Tauri.

## Security

Found a weak spot? Please [report it privately](https://github.com/Fahed-Alhammadi/PDFoundry/security/advisories/new), not in an
issue. [SECURITY.md](SECURITY.md) says what happens then. The
[privacy policy](https://fahed-alhammadi.github.io/PDFoundry/privacy.html) is short: PDFoundry collects nothing.

## Support

Questions and problems go to [GitHub Issues](https://github.com/Fahed-Alhammadi/PDFoundry/issues). [SUPPORT.md](SUPPORT.md) has a few
things to look at first, which often solve it.

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and please keep to the
[code of conduct](CODE_OF_CONDUCT.md).

## License

PDFoundry is free and open source under the [MIT License](LICENSE), and comes without warranty of any kind. The libraries and fonts
in the Android and computer apps keep their own licenses, listed in the app under **Settings › About PDFoundry › Third-party
licenses**. The iPhone and iPad app has no third-party code.

---

© 2026 Fahed Alhammadi. All rights reserved.
