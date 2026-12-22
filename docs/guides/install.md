# Installing and updating

- [Android](#android)
- [iPhone and iPad](#iphone-and-ipad)
- [Mac](#mac)
- [Windows](#windows)
- [Linux](#linux)
- [Updating](#updating)
- [Coming from an older version](#coming-from-an-older-version)

## Android

Install PDFoundry from [Google Play](https://play.google.com/store/apps/details?id=io.pdfoundry.app). It runs on Android 8 or later
and asks for no permissions.

Scanning uses Google's document scanner, so it needs Google Play services. Everything else works without them.

## iPhone and iPad

The app is not on the App Store yet. Until it is, you can use the beta:

1. Install Apple's [TestFlight](https://apps.apple.com/app/testflight/id899247664) app.
2. [Join the PDFoundry beta](https://testflight.apple.com/join/grpTscFZ).

It needs iOS 26 or iPadOS 26 or later. You can send feedback with a screenshot from the TestFlight app.

## Mac

For macOS 13 or later, on Apple silicon and Intel.

1. Download the `.dmg` file from the [latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest).
2. Open it and drag PDFoundry to Applications.

The app is signed and notarized by Apple, so it opens without a warning.

## Windows

For Windows 10 or 11.

1. Download the installer from the [latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest):
   `PDFoundry-X.Y.Z-windows-x64.exe`, or `-windows-arm64.exe` for a computer with an ARM processor.
2. Run it. It installs for your user account only and needs no administrator rights.

The installer is not code-signed, because a certificate costs money every year. Windows SmartScreen may say that it protected your
PC. If you downloaded the file from the page above, choose **More info**, then **Run anyway**.

## Linux

There are two kinds of file on the [latest release](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest), each for x64 and
arm64. Both need glibc 2.35 or later (Ubuntu 22.04, Debian 12, or newer).

**AppImage**, which keeps itself up to date:

```bash
chmod +x PDFoundry-X.Y.Z-linux-x64.AppImage
./PDFoundry-X.Y.Z-linux-x64.AppImage
```

**Debian package**, which does not update itself:

```bash
sudo apt install ./PDFoundry-X.Y.Z-linux-x64.deb
```

The app uses WebKitGTK 4.1. It is built on Ubuntu 22.04 and tested on Ubuntu 24.04. Other distributions are not tested.

## Updating

| App | How it updates |
| --- | --- |
| Android | Through Google Play |
| iPhone and iPad | Through TestFlight, and through the App Store once the app is there |
| Mac, Windows, Linux AppImage | By itself: it looks for a new version once a day, downloads it in the background and offers **Restart to update** |
| Linux `.deb` | It says that a new version is out and links to the releases page |

The computer app never restarts by itself. To decide yourself when it looks, switch **Automatic updates** off in Settings and use
**Check for updates**. Every update is signed, and the app checks the signature before it installs anything.

**What's new** is in the app under **Settings › About PDFoundry**, and for all versions in the [changelog](../../CHANGELOG.md).

## Coming from an older version

**Mac app 2.0.x.** It no longer finds updates by itself. Download the newest `.dmg` once and choose **Replace** when you drag
PDFoundry to Applications. After that it updates itself again. Some things are different: documents are written when you choose
**Save** (⌘S), and **File › Revert To** and **File › Import from iPhone** are gone. Settings, saved signatures and initials, and the
list of recent files start empty. Your PDFs are not touched.

**Any 1.x version on a computer.** The 1.x app does not update itself and keeps saying that it is up to date. Download the new
version once:

- Mac: choose **Replace** when you drag it to Applications.
- Windows: uninstall PDFoundry 1.x first.
- Linux: remove the old package or AppImage.

Settings, saved signatures and the list of recent files start empty. Your PDFs are not touched.
