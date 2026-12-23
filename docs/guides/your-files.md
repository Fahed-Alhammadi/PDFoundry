# Your files

Where your PDFs are, when they are written, and how to keep them safe.

## Where they are

| | iPhone and iPad | Android | Mac, Windows and Linux |
| --- | --- | --- | --- |
| A PDF you open from your files | Stays where it is | Stays where it is | Stays where it is |
| A PDF another app sends to PDFoundry | Copied into the PDFoundry folder of the Files app. A PDF opened from the Files app itself stays where it is | Copied into the app | Opened where it is |
| Scans and new PDFs | In the PDFoundry folder of the Files app | Inside the app | Where you choose to save them |

On Android, a file stays where it is when you pick it with **Open PDF** in PDFoundry. A PDF opened from another app, also from a file
manager with "Open with", is copied into the app, and your changes go to that copy. The same happens when the place a file is in does
not allow changes; PDFoundry then says that it works on a copy.

You can also share several PDFs to PDFoundry on Android, to merge them, or photos, to make a PDF. If a drawing or redaction boxes are
not on the page yet when another file arrives, both phone apps ask before they leave the document.

A file opened where it is can be taken off the list with **Remove from PDFoundry** (on a computer: **Remove from list**). The file
itself is not touched. On the phones, **Save a Copy in PDFoundry** puts a copy into the app.

## When they are saved

**On a computer, only when you choose Save** (⌘S or Ctrl+S). **Save As** makes a new file and leaves the first one alone. Closing a
document with unsaved changes asks first. The one exception is a password: adding or removing one writes the file at once, together
with your unsaved changes.

**On a phone, after every change**, to the same file. **Revert to Original** in the menu puts the file back as it was when you
opened it. Undo and Revert work until you close the document. After that you can still tap a mark and choose **Delete**, but
page numbers, watermarks, redactions and page changes stay.

On iPhone and iPad, removing a password empties the Undo list. Page changes can be undone like any other edit.

## When something else changed the file

Before each save, PDFoundry looks whether another app or device changed the file in the meantime. If so, it writes nothing and asks:

- **Save a Copy** keeps both versions.
- **Reload** opens the changed file and drops your edits.
- **Replace** writes your version over the other one.

If a file can't be saved at all, because the device is full or the file can't be reached or changed, PDFoundry says why. Your edits stay
on screen, and it asks before it closes the document.

## When a save was interrupted

- **iPhone and iPad:** the next launch offers to undo it.
- **Android:** the save is finished at the next launch, but only when the file is still the old version or certainly the
  half-written one. If another app changed it, nothing is written over: your edits are kept, and PDFoundry asks what to do when you
  open the document.
- **Computer:** the new file is complete on the disk before it takes the place of the old one. Unsaved changes are kept for recovery
  if the app closes unexpectedly, except for password-protected files.

## Passwords

- PDFoundry asks for the password of a protected PDF each time you open it, and never stores it.
- With a password that allows changes you can edit the file. Every save protects it again with that password. If the file had a
  different password for opening, that one stops working after the first save.
- When the owner restricts changes with a second password that you don't have, the file opens read-only.
- A protected PDF cannot be merged. Remove its password first, if you know it.
- **A forgotten password cannot be recovered**, not by PDFoundry either.
- iPhone and iPad protect with AES-128, the other apps with AES-256.

## Backup

PDFoundry has no account and no cloud copy. Your documents are as safe as the place you keep them.

- **Files you open** are backed up with the place they are in: iCloud Drive, Google Drive, a folder on your computer.
- **iPhone and iPad:** the PDFoundry folder in Files is part of the device backup.
- **Android:** scans, new PDFs and received files are inside the app. Use **Share** to put a copy elsewhere. They are not part of
  Google's cloud backup, only the app's settings are. The direct transfer from an old phone to a new one can move them. Versions up to
  1.3.2 did not leave them out of the cloud backup.
- **Signatures and initials** stay in each app and are not synced. On a new device they may be missing: draw them again or choose a
  picture of them.
