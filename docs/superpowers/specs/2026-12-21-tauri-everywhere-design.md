# Desktop 3.0.0: one Tauri app for macOS, Windows and Linux

Date: 2026-12-21. Owner's decision: every desktop system runs the Tauri app; the phones stay native (iOS Swift,
Android Kotlin). The native Mac app (`PDFoundryMac`, Swift, released in 2.0.0) is retired.

## Why

Four apps were four places to build every feature: iOS, Android, the native Mac app (about 8,000 lines of its own)
and the Tauri app. One desktop app makes it three. The cost is accepted: the Mac app loses its native document model
(autosave with Versions, document tabs) and uses pdf.js and tesseract.js instead of PDFKit and Vision. The Mac
behaves like the Windows and Linux app: files open in place and are written on Save.

## What ships

One release, `desktop-3.0.0`, Tauri on every system.

- **Mac app:** the Tauri app built for `universal-apple-darwin` (Apple silicon and Intel in one app), bundle ID
  `io.pdfoundry.desktop` (the same as the native app), Developer ID signed with the hardened runtime, notarized and
  stapled. Not sandboxed: like Windows and Linux it keeps paths of recent files, which a sandboxed app could not
  reopen without security-scoped bookmarks (Tauri has none). Minimum macOS 13.
- **Release files for the Mac:** `PDFoundry-X.Y.Z.dmg` (people), `PDFoundry-X.Y.Z.zip` (Sparkle, for installed 2.0.x
  apps), `PDFoundry-X.Y.Z-macos.app.tar.gz` (Tauri's updater), `appcast.xml`. `latest.json` gains `darwin-aarch64`
  and `darwin-x86_64`, both pointing at the one universal tar.gz.

## Moving 2.0.x Mac users over (the bridge is the 3.0.0 release itself)

- **Update path.** Installed 2.0.x apps read `appcast.xml` with Sparkle. Its 3.0.0 item points at the zip of the
  Tauri app. Sparkle accepts it because the zip carries an EdDSA signature made with the project's update key, the new
  app has the same bundle ID and the same Developer ID team, and its `CFBundleVersion` (the workflow run number, as
  for the native app) is higher than 2.0.x's. The Tauri app also carries `SUPublicEDKey` (the same key) in its
  Info.plist, so Sparkle's key checks see what they saw before. After that the app updates through Tauri's updater.
- **Every later release keeps `appcast.xml`** (pointing at that release's zip), so a 2.0.x Mac that was offline for
  months still finds its way. The appcast is written and signed by a script (`desktop/scripts/sparkle-feed.mjs`,
  Ed25519 over the zip, Sparkle's format), so CI no longer needs Sparkle's tools or Xcode.
- **Data.** On its first start on a Mac (no `settings.json` yet), the Tauri app looks in the native app's sandbox
  container (`~/Library/Containers/<bundle id>/Data/Library`) and copies over: saved signatures and initials (PNG,
  renamed to the Tauri store's ids, dates kept so the order stays), the appearance and the automatic-updates switch
  (from the container's preferences, read with `/usr/bin/plutil`). Users who come from the native app do not get the
  welcome guide again. Pinned and recent files are not carried over: the native app kept them as security-scoped
  bookmarks only it can resolve. The native app's own files stay where they are (nothing is deleted).
- **If the local test shows the swap or the data step cannot work** (Sparkle refuses, or macOS blocks the container),
  fall back to two releases: a native 2.1.0 that copies settings and signatures to a shared place, then 3.0.0.

## App changes (Rust side)

- `RunEvent::Opened` (Finder "Open With", double-click, drop on the Dock icon) hands PDFs over like `argv` does on
  Windows and Linux.
- `updater::installable` is true on macOS (release builds).
- `migrate.rs`: the data step above, macOS only, run once before the store opens; unit-tested with a fake container.
- The window's content and menus are unchanged; `menu.rs` already has the macOS menu layout.

## CI and release

- `desktop.yml` job `macos`: drops the Xcode/XcodeGen native build and tests; builds the Tauri app (universal),
  runs the self-test on macOS, and for a tag signs, notarizes and packages it (`scripts/mac-package.sh`, rewritten
  for the Tauri app). The appcast is written in the release job with the update key.
- The release job signs the tar.gz for Tauri, writes `latest.json` with the darwin targets, writes `appcast.xml`, and
  `scripts/github-release.sh` requires the new file list.
- `scripts/check-desktop-version.sh` no longer reads the Mac target's MARKETING_VERSION.

## Removed

`PDFoundryMac/`, `PDFoundryMacTests/` and their targets in `project.yml` (and the Sparkle package). The shared code
in `PDFoundry/` stays for iOS; `#if os(macOS)` branches in it may stay until they are next touched.

## Tests

- Rust: `migrate.rs` (signatures, initials, settings, nothing to move, already moved), updater `installable` on
  macOS, `Opened` paths.
- Self-test (128 checks) on macOS, Windows and Linux in CI.
- By hand on this Mac, with a test bundle ID so the owner's installed app is never touched: install a native build,
  save settings and a signature, update it through Sparkle from a local feed to the Tauri build, check the data and
  that the Tauri updater then works. Also: open a PDF from Finder, save, close with unsaved changes.
- Not testable here: macOS 13 to 26 (this Mac runs 27), an Intel Mac.
