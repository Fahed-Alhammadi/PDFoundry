# Getting help

PDFoundry is made by one person. A question with the right details gets a good answer much sooner.

## Look here first

| What you see | Try this |
| --- | --- |
| Windows says it protected your PC | The installer is not code-signed. If it came from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest), choose **More info**, then **Run anyway**. |
| The computer app says it is up to date, but there is a newer version | Versions 1.x and the Mac app 2.0.x no longer find updates. [Download the new version once](docs/guides/install.md#coming-from-an-older-version). |
| The AppImage does not start | Make it executable with `chmod +x`. It needs glibc 2.35 or later. |
| Your changes are not in the file (computer) | They are written when you choose **Save**. |
| The document is read-only: "This document's owner doesn't allow changes", "Password-protected documents are read-only" or "This PDF is protected" | The owner limits changes with a second password. If PDFoundry asks for a password when you open the file, enter that one. If it does not ask, ask the author for a version without limits. |
| You forgot the password of a PDF | It cannot be recovered. PDFoundry never stores it. |
| Text in a scan can't be searched or selected | Run **Make Searchable** from the menu or the Tools tab. It reads English and Arabic. |
| The file "was changed" outside PDFoundry | Another app or device changed it. [What the three choices do](docs/guides/your-files.md#when-something-else-changed-the-file). |
| A mark can't be moved | Highlights, underlines and strikethroughs can only be deleted. |
| Scanning doesn't start on Android | It uses Google's document scanner, which needs Google Play services. |

The [documentation](docs/README.md) has the rest.

## Ask

- **A question or a problem:** [open an issue](https://github.com/Fahed-Alhammadi/PDFoundry/issues/new/choose). Look through the
  [existing ones](https://github.com/Fahed-Alhammadi/PDFoundry/issues?q=is%3Aissue) first, also the closed ones. Say which app and
  version you use: **Settings › About PDFoundry**, where a tap or click on the version copies it.
- **A security problem:** [report it privately](https://github.com/Fahed-Alhammadi/PDFoundry/security/advisories/new).

Please don't attach private documents or signatures. A made-up PDF that shows the problem is best.

Only the latest version of each app is supported. If yours is older, update first: the problem may be gone.
