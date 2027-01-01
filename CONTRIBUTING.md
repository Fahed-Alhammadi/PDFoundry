# Contributing to PDFoundry

Thank you for wanting to help. You do not have to write code for that: a clear bug report, a PDF that opens wrongly, or a word that
confused you is just as useful. Reports from real devices help most, because [most testing is automatic](docs/tested.md).

| You want to | Do this |
| --- | --- |
| report a bug | [Open a bug report](https://github.com/Fahed-Alhammadi/PDFoundry/issues/new?template=bug_report.yml) |
| suggest something | [Open a suggestion](https://github.com/Fahed-Alhammadi/PDFoundry/issues/new?template=feature_request.yml) |
| report a security problem | [Report it privately](https://github.com/Fahed-Alhammadi/PDFoundry/security/advisories/new), never in an issue |
| fix a text or a guide | Send a pull request right away |
| change how PDFoundry works | Open an issue first, so that we agree on the way before you spend an evening on it |

## Set up

```bash
git clone https://github.com/Fahed-Alhammadi/PDFoundry.git
cd PDFoundry
```

You only need the tools for the app you want to change.

### iPhone and iPad

You need Xcode 27 or later and XcodeGen (`brew install xcodegen`). The Xcode project is made from `project.yml`.

```bash
xcodegen generate
open PDFoundry.xcodeproj
```

Choose the **PDFoundry** scheme and run. For a real device, set your own team under **Signing & Capabilities**, or
`DEVELOPMENT_TEAM` in `project.yml`.

### Android

You need JDK 21 and the Android SDK. Open the `android/` folder in Android Studio, or:

```bash
cd android
./gradlew :app:assembleDebug
```

The debug build installs next to the one from Google Play, as `io.pdfoundry.app.debug`. [android/README.md](android/README.md) has
more, also about signing a release.

### Mac, Windows and Linux

You need Node.js 24 or later and stable Rust (with `rustup`), and:

- on a Mac, the Xcode command line tools
- on Windows, the Microsoft C++ Build Tools
- on Linux, `sudo apt install libwebkit2gtk-4.1-dev libgtk-3-dev librsvg2-dev`

```bash
cd desktop
npm install
npm run tauri:dev       # a debug build of the app
npm run tauri:build     # the installers, in desktop/src-tauri/target/release/bundle/
```

If PDFoundry is installed on the same computer, close it first: only one copy runs at a time, so a debug build would hand over to it
and quit. Then set `PDFOUNDRY_DATA` to a scratch folder, and the debug build keeps its data there. [desktop/README.md](desktop/README.md) has more.

## Check your change

```bash
# iPhone and iPad: unit tests and a few checks with real taps, on a simulator
xcodegen generate
xcodebuild test -project PDFoundry.xcodeproj -scheme PDFoundry \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro'

# Android: needs a running emulator or a connected device
cd android && ./gradlew :app:connectedDebugAndroidTest

# Mac, Windows and Linux: unit tests, Rust tests, then the self-test in a real window
cd desktop && npm run build && npm test && (cd src-tauri && cargo test) && npm run selftest
```

GitHub runs these on every pull request that touches the app. For the computer app it also runs `cargo fmt --check` and
`cargo clippy --all-targets -- -D warnings`. For Android it also runs `lintDebug` and uses the release build once. For the self-test alone,
without a new Rust build, run `npm run build:selftest` first.

A pull request can be merged when its check **CI passed** is green: every app it touches was tested and passed. A change
of only texts starts no tests and gets it after about a minute.

## What a good pull request looks like

- **One thing at a time.** Two small pull requests are easier than one big one.
- **A test that fails without your change**, if the change is in code.
- **Say how you tried it**, and on which device or system, not only that the tests pass.
- **A line in [CHANGELOG.md](CHANGELOG.md)** under "Unreleased" when users notice the change.
- **The other apps in mind.** The three apps have the same tools and the same words. If yours changes one of them, say in the pull
  request what should happen to the others.
- **No secrets, real documents or real signatures** in code, tests or pictures.

## How PDFoundry is made

- Nothing leaves the device. A change that needs a server or an account does not fit.
- The user's file is never damaged: check for outside changes, write completely, then replace.
- Marks are standard PDF annotations with their own appearance, so other readers show them.
- Ask for a permission only at the moment it is needed, and prefer the system's own pickers, which need none.
- Texts are plain and short. Say what happens and what to do.

[How it is built](docs/how-it-is-built.md) has the libraries and the reasons.

## Where things are

```
project.yml              the Xcode project of the iPhone and iPad app (XcodeGen)
PDFoundry/               the iPhone and iPad app
  App/                   start and tabs
  Core/                  library, PDF operations, marks, saving, signatures, text recognition
  Features/              Library, Reader, Pages, Sign, Tools, Settings
  Resources/             pictures, privacy manifest, What's new
PDFoundryTests/          its tests
PDFoundryUITests/        a few checks with real taps
android/                 the Android app
  app/src/main/          Kotlin: data/ (PDF engine, library), ui/ (screens)
  app/src/androidTest/   its tests
  play/, whatsnew/       Google Play texts and pictures, release notes
desktop/                 the Mac, Windows and Linux app
  src/core/              the PDF engine
  src/ui/                the window: recent files, reader, organizer, tools, settings
  src-tauri/             the Rust side: files, updates, menus, window
  scripts/, test/        build, self-test and update scripts; unit tests
AppStore/                App Store texts and pictures, TestFlight notes
Tools/                   scripts that draw the icons, the store pictures and the README pictures
scripts/                 release helpers for GitHub Actions
Website/                 the website (GitHub Pages)
docs/                    the guides, and assets/ with the README pictures
screenshots/             screenshots by system
```

The pictures in `docs/assets/` are made from `screenshots/` by `node Tools/readme-pictures.mjs` (needs Google Chrome). Run it when
the screenshots change.

## Releases

Only the maintainer releases. Each app has its own version and its own tag:

| Tag | What happens |
| --- | --- |
| `ios-X.Y.Z` | The signed app goes to TestFlight for internal testers. The public beta and the App Store are done by hand |
| `android-X.Y.Z` | The signed app is installed over the version before on an emulator and used. Then the same file goes to Google Play and reaches everybody after Google's review |
| `desktop-X.Y.Z` | The Mac app is signed and notarized, the Windows and Linux packages are built, each is started over the version before, and all wait in a draft of the GitHub release with the signed update feed (`latest.json`). After a look at them, `scripts/publish-release.sh` publishes the same files |

The iOS and Android workflows can also be started by hand with "upload" ticked. Before a release, add its entry to
[CHANGELOG.md](CHANGELOG.md) and edit the notes the app shows under **About › What's new**: `PDFoundry/Resources/WhatsNew.txt`
(and `AppStore/whatsnew/en-US.txt` for TestFlight), `android/whatsnew/whatsnew-en-US`, or `desktop/whatsnew.txt`.

The notes on the GitHub release of the computer app are the titles of the commits that touched `desktop/`, so write those titles for
readers.

## License

What you contribute is released under the [MIT License](LICENSE), like the rest of PDFoundry.
