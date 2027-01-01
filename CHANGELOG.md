# Changelog

PDFoundry ships three apps with their own version numbers: iPhone and iPad (iOS), Android, and desktop (macOS, Windows and Linux). Newest first.

## Unreleased

iPhone and iPad

**Check redacted files you shared:** the edges that a crop hides stayed in the picture of a redacted page and showed again after Reset Crop, and bookmarks kept their titles, which often repeat a heading of the page. If you shared a redacted file and that matters, redact the original again with this version.

- A new look: clear panels over a warm background, in light and dark, with the same tools and names as before. Tool icons use PDFoundry's own colours.
- The questions before deleting documents or pages, reverting a document and removing a password stand in the middle of the screen, with Cancel. They lay over the bar at the bottom.
- **Redact** leaves out what the crop hides. A bookmark to a redacted page is now called "Page 5", after the page's number, and still leads there.
- Redacting many pages shows its progress and can be cancelled.
- **Compress** no longer damages pictures that are stored in one unusual way, keeps the colours of pictures with a colour profile, and leaves pictures on a layer alone.
- A signature from a picture with a see-through background keeps its lighter ink.
- Saving, protecting and recovering a document that another app changes at the same moment is safer.

Desktop

- Windows: uninstalling PDFoundry also removes the installer's registry key with the folder and language of the install. It stayed behind unless **Delete the application data** was ticked.
- Windows: uninstalling PDFoundry leaves the PDF file type as it was. Windows kept an entry for a program that was gone, a program that opened PDFs before could be forgotten after an update, and one chosen for PDFs since was overwritten.

## Desktop 3.2.3 (2027-01-01)

**Newer libraries for Linux, one with a security fix.** Nothing else changes, also not on Mac and Windows.

- Linux: `zbus` 5.19.3 (RUSTSEC-2026-0752, a deadlock that can stop a program from answering calls on the desktop's message bus). From reading the code, PDFoundry does not use `zbus` in the way that leads to it.
- Linux: `field-offset` 0.3.8. Its author withdrew the older versions, because they let a programming mistake go unnoticed when a program is built.

## Desktop 3.2.2 (2027-01-01)

**Security fixes for Linux, and faults around updates, links and the menu bar.** 3.2.1 was not published: its last check showed the menu bar fault.

- Linux: another program of the same user can no longer cut PDFoundry off from the desktop's message bus or make it use a lot of memory (RUSTSEC-2026-0724, 0740 and 0741 in the libraries `zbus` and `zvariant`).
- Linux, AppImage: a link opens the browser or mail program without the AppImage's own library paths. With them it could fail to start on newer systems.
- Linux, AppImage: `PDFoundry.AppImage letter.pdf` in a terminal opens the file. Only a full path worked.
- Linux: the menu bar follows the appearance chosen in PDFoundry. In Dark its text could hardly be read on some desktops, always with the AppImage on a light one. Menus and dialogs now use GTK's own theme, also with the `.deb`.
- In Dark, the window no longer shows a light page for a moment when PDFoundry starts.
- Windows and Linux: after **Restart to update**, the document PDFoundry was first started with no longer opens again by itself. The version before starts the update, so the fault can show one last time with this one.

## Android 1.5.0 (2026-12-30)

- A new look: clear panels of glass over a warm background, in light and dark, with the same tools and names as before. The tabs and tool bars float, and lists and pages go on below them.
- Tool icons use PDFoundry's own colours.

## Desktop 3.2.0 (2026-12-30)

- A new look: clear panels of glass over a warm background, in light and dark, with the same colours, tools and names as before.
- The sidebar can be made narrow, with only its icons, for more room beside it. It stays that way at the next start.
- Light, dark or as the computer is set can also be chosen at the foot of the sidebar.

## Android 1.4.3 (2026-12-29)

**Check redacted files you shared:** bookmarks to a redacted page kept their titles, which often repeat a heading of the page, and hidden document information stayed in the file. If you shared a redacted file and that matters, redact the original again with this version.

- **Redact:** a bookmark to a redacted page is now called "Page 5", after the page's number, and still leads there. Hidden document information, the names of layers only that page used, and the choices of form buttons on it are removed.
- **Make Searchable:** Arabic text, and numbers in it, can now be found and copied correctly, and no word is left out. A file you made searchable before keeps its wrong text: do it again from the original.
- **Compress** can be cancelled. In **Export as Images**, Cancel also works while the pictures are being saved in a folder.
- **Merge** deletes the originals, when you ask for that, only after the merged document was opened again and has every page.
- PDFs with something written before their beginning open now.
- **Make Searchable**, **Compress** and **Merge** say when there is not enough memory instead of closing the app.
- A signature from a picture with a see-through background keeps its lighter ink.

## Desktop 3.1.3 (2026-12-29)

**Check redacted files you shared:** Redact made the page a picture, as it should, but when several pages share one list of pictures and drawings, as in many PDFs, those of the redacted page could stay hidden in the file. Bookmark titles, form fields and hidden document information could stay too. If you shared a redacted file and that matters, redact the original again with this version.

- **Redact** leaves nothing of the page in the file. A bookmark to it is now called "Page 5", after the page's number, and still leads there.
- Deleting a signature or text you placed also removes the hidden outline of its letters. A file saved before keeps it.
- **Split** and **Export as Images** with a very long file name: the files no longer replace each other.
- PDF/A files, as used for archives, can be changed and protected with a password. A protected file no longer says it is PDF/A.
- **Make Searchable:** numbers in Arabic text can now be found and copied correctly. A file you made searchable before keeps its wrong numbers: do it again from the original.
- **Underline** and **Strikethrough** follow the text on pages that are stored on their side.
- Forms: choices in Arabic and other scripts show instead of question marks, and a box ticked on a duplicated page is the right one.
- **Document Info** also changes the title and author in the document's hidden information.
- After a crash, unsaved changes can also be recovered when the file itself was damaged: they are saved as a new file.
- When an update can't be installed, unsaved changes are asked about again and kept for a crash.
- The names of all Markup tools show in a new window, which is a little wider now.
- Escape cancels a shape or a redaction box you are still drawing, form fields don't react while you draw them, and a placed item can't become larger than the page.
- A second click on a menu's button closes the menu. Dark appearance: dark colours and dialogs have a visible edge.
- **Clear list** in Settings also empties the Recent page at once. Large documents use less memory.
- A signature from a picture with a see-through background keeps its lighter ink.
- Windows: zooming in works with Ctrl and + on every keyboard, and with the number pad.

## Android 1.4.2 (2026-12-25)

- **Android 8:** one password-protected or damaged PDF no longer keeps all other documents from opening.
- **Older Android versions** (seen on Android 10): what you fill into a form can be seen in the reader. The answers were always saved.
- **Extract Pages** and **Split** keep hidden layers hidden. Before, a layer that was switched off was visible in the new file. If you shared such a file, look at it once more. The names of layers from the left-out pages are not in the new file.
- **Merge**, and **Share** and **Save a copy** in the document list, use the newest version of a file that another app changed. You can cancel while a file is being fetched.
- A change is no longer lost when saving fails just after you close a document. The list says **Not saved**, and the document is saved when you open it again.
- Checkboxes and options that could not be ticked in some forms work now. Some official forms keep a second copy of the answers; it no longer hides what you filled in.
- **Reload** after another app changed or removed the password uses the new one.
- **Compress**, **Split**, **Export as Images** and **Make Searchable** stay on the screen until they finish.
- Turning the phone keeps your place in the document, and a signature drawn sideways stays whole.
- On a phone held sideways, nothing lies under the navigation buttons or the camera.
- The clock and the system's icons can be read in light and dark appearance, the read-only message is above the navigation buttons, and the last search results can be scrolled above the keyboard.

## Desktop 3.1.2 (2026-12-25)

**Check printed copies:** Print did not ask about redaction boxes that were not applied yet, and the text under them was printed. If you printed or made a PDF through Print while boxes were waiting, look at those copies. Files you saved are not affected: Save has always asked.

**When you update (Mac):** this update is still restarted by the old version, so a second PDFoundry icon may appear in the Dock one last time. Quit PDFoundry and open it from your own icon.

Mac

- Fixed: **Restart to update** opened the new version under a second icon in the Dock, beside the one you keep there.
- Fixed: Quit in the Dock's menu, logging out and shutting down closed the app without asking about unsaved changes.
- A click on the Dock icon brings a minimized window back.
- Saving to network drives that refuse one kind of disk flush should work now. This is tested with a simulated drive, not with a real one.

Mac, Windows and Linux

- **Print** asks about redaction boxes that are not applied yet.
- Form fields: a field with a box for each answer, such as Yes and No, saves the box you ticked. Before, it could save the first one.
- A form field that is on several pages shows its new value on all of them.
- Text typed while another change was being applied is no longer lost, and **Undo** while typing takes back the typing only.
- **Draw:** Remove last takes the strokes back in the order you drew them, also over several pages.
- **Merge:** layers that are switched off in a document stay off in the merged file.
- **Extract Pages**, **Split** and deleting pages no longer leave the names of layers from the left-out pages in the file. Only names were left, nothing of what was on those pages.
- **Compress** no longer damages pictures that are stored in one unusual way.
- Page numbers and watermarks are visible on scans with invisible text, and marks land in the right place on pages with an unusual crop.
- Delete right after moving a mark works, and Enter on a comment's **Delete** button deletes it instead of opening it.
- Linux: files with very long names can be saved.

## iOS 1.1.0 TestFlight build (2026-12-24, second build)

iPhone and iPad

- Fixed: when you turned the phone, or resized the window on an iPad, while drawing, the drawing was saved in the wrong place, even on another page. **Undo** removed it.
- A signature, text or mark you are placing stays on the screen when you turn the phone.
- Each document has a **…** button with Open, Pin, Rename, Duplicate, Merge with Others, Share and Delete. Until now they were only behind press and hold.
- In a read-only PDF, the tools of the **…** menu stay listed and say why they can't be used.
- The welcome document has a signature field and links to try. It is added once to installs that have the earlier one.
- The warning about a forgotten password is easier to read, **Use Signature** fits on a phone held sideways, the buttons over a selected mark are larger, and VoiceOver reads the messages in **Pages**.

## Android 1.4.1, iOS 1.1.0 TestFlight build (2026-12-24)

Android

- **Fill & Sign** shows all its tools with their names, on two rows on a phone. The **Mark** and **More** menus are gone.
- **Shapes** remembers the color you used last.
- **Pages** on a phone held sideways: the page numbers are no longer partly hidden by the tool bar.

iPhone and iPad

- The page no longer shows through the sheets for signatures and initials.

## Desktop 3.1.1 (2026-12-24)

Mac, Windows and Linux

- Fixed: text typed in a form field right after another change, while the page was still being drawn again, was not in the file when you saved in that moment. It stayed on screen, and the document stayed marked as edited.

## Desktop 3.1.0, Android 1.4.0, iOS 1.1.0 TestFlight build (2026-12-24)

**A full review of all three apps: safer page removal, safer saving, and many things that were missing.**

**Check files you shared (Android and computer):** in earlier versions, a PDF made with **Extract Pages** or **Split**, or saved after deleting pages, could still contain text or pictures of the pages you left out. They were not visible, but could be found inside the file. If you sent such a file to keep those pages private, make it again from the original with the new version. On iPhone and iPad, only the title of a deleted page could stay in the table of contents.

**Before you update (Android):** documents and signatures are no longer part of Google's cloud backup. If you relied on it, use **Share** to keep copies elsewhere.

All apps

- **Go to Page:** the page counter is a button now. A document opens again on the page you last read.
- **Links in a PDF work.** A link to a page goes there. A web or mail address is shown in full first, and opens in your browser or mail app only when you agree.
- **Typed text** starts at 12 pt, can have several lines, and has a size and a color. You can change it after placing it: select it, then **Edit**.
- Checks and crosses start at the size of a printed box.
- Highlight, Underline and Strikethrough stay on until you are done.
- Links, form fields and buttons lead to the right place after pages are moved, extracted, split or merged.
- Long work (Merge, Split, Export as Images, Create from Photos) shows its progress.
- Text and pictures of left-out pages no longer stay in extracted, split or page-deleted files (see above).

iPhone and iPad

- **Fixed (iOS 27):** nothing could be chosen in the menus of **Highlight** and **Shapes** in the tool bar.
- **Share** and **Print** ask about redaction boxes that are not applied yet. Before, the text under them went out readable.
- Typed text, dates, signatures, initials, checks and crosses are as sharp as the page, also when you zoom in. Before, they looked coarse on the screen. Your files were always fine.
- New initials start at a small size that suits them. Before, they started about half a page wide.
- If your last edits can't be saved after you close a document, PDFoundry says so and lets you open it again with the edits still there. When a file can't be saved, it says why, keeps a notice on the page and asks before closing.
- Opening another PDF from Mail or Files no longer drops unsaved edits or redaction boxes. It asks first.
- Redact now also covers signatures and text added just before it, in PDFs whose pages have an unusual origin.
- **Pages:** changes are saved as you make them and can be undone. Move several pages at once, and add pages from another PDF, photos or a scan.
- Duplicating or extracting a page keeps a signature, drawing, page number or watermark you have just added.
- Text and dates placed on a turned page are upright and no longer cut off.
- One highlight over several lines is one mark. Those made with older versions are deleted in one step too.
- **Draw** has Undo and Redo, and two fingers scroll and zoom while you draw.
- Password-protected documents can be printed. A title or author you set is also in shared copies.
- PDFs in folders inside the PDFoundry folder are listed.
- **Cancel** really stops Split, Extract, Compress and Export as Images. A page that can't be read stops the work with a message instead of being left out.
- The top of a short document is no longer stuck under the bar, and Find no longer covers the page.
- Documents: landscape pages are shown whole, locked PDFs show a lock, a selection survives a search, and names are not cut at the largest text sizes.
- VoiceOver can move and resize marks and says the names of form fields. More keyboard shortcuts.
- Every Markup, Fill & Sign and Pages tool is on screen with its name. Before, Underline, Strikethrough, Comment and Redact could be inside a **More** menu, and many phones showed icons without names.
- **Scan Document** is always listed. On a device that can't scan it says so, instead of missing.
- **Contents** is always in the reader's menu, and says so when a PDF has no table of contents.
- The sample document "Welcome to PDFoundry" is new: it says where everything is and has text to mark up, a form, a scanned page and a table of contents. Installs that had the old one get it once, next to it.
- Fixed: **Contents** led to the wrong page after Redact or Make Searchable had replaced a page, also in the saved file.
- Fixed: **Make Searchable** said "Every page already has text" for a scanned page that had been on screen, so it could not be started.
- When adding to Photos is turned off, Export as Images says the pictures weren't saved and offers **Open Settings**.
- Fixed: choosing Black or Blue after drawing a signature or initials did not change what was already drawn.
- Fixed: a signature, text or mark being placed followed the finger only about half the way, when moved and when resized.
- PDFs made from photos and scans have pages the size of paper. Before, a phone photo became a page over a metre wide, so page numbers were tiny on it, Compress saved little, and Make Searchable and Export as Images needed hundreds of megabytes. The pictures keep all their pixels.
- Export as Images and Make Searchable use a lower resolution for very large pages instead of running out of memory.
- Fixed: Compress could crash on a damaged PDF.
- Redact says so, and changes nothing, when a page can't be redacted. Before, that page would have been skipped without a word.
- Create from Photos says when photos couldn't be read and were left out. A failed scan and a failed Save a Copy say so too.
- The temporary copy made for sharing is removed afterwards.
- Fixed: **Pages › Extract** on a password-protected PDF saved the new PDF without a password. It now has the same password, as with **Extract Pages** in the Tools tab.
- Settings has **Initials** next to Signatures.
- About no longer has a **Rate PDFoundry** row: its link leads nowhere until the app is on the App Store.
- A PDF sent from another app that can't be opened now says so, with its name and the reason, and offers **Open from Files**. Before, nothing happened.

Android

- **Redact** no longer leaves the text of a redacted page in parts of the file that other pages share.
- Every **Markup** and **Pages** tool is on screen with its name. Before, Underline, Strikethrough, Comment and Redact were inside a **More** menu on phones, and the Pages tools were icons without names.
- **Hold a word** to select text, then copy, highlight, underline, strike through or share it.
- **Search** shows the word on the page, with buttons for the next and the previous match.
- **Pages:** hold and drag to move pages, or use **Move to…**. This replaces the two arrow buttons. Undo and Redo are there too, and a double tap opens a page.
- Zoom with two fingers while drawing, signing, marking or redacting. The tools open where you were reading.
- Share several PDFs to PDFoundry to merge them, or photos to make a PDF.
- **Documents and signatures are no longer part of Google's cloud backup**, only the app's settings. If you relied on that backup, use **Share** to keep copies elsewhere. The direct transfer from an old phone to a new one can still move them.
- Moving or editing a mark on a duplicated page no longer changes the original page.
- Share, Print, Save a copy and Compress wait until your last change is saved.
- A PDF from another app no longer opens a second PDFoundry screen, and asks before a drawing or redaction boxes would be lost.
- PDFoundry says when it works on a copy because a file can't be changed where it is.
- A blank page has the size of the page next to it. Extracted pages keep their fonts, size and form fields.
- PDFs with restrictions set by their author can no longer be merged, as with Extract and Split.
- Fixed: zooming into a very long page could close the app.
- Fixed: files with very long Arabic, Chinese or Japanese names could not be opened or saved.
- Fixed: dots in signatures and drawings were lost, and a drawing moved when the phone was turned.
- A deleted signature can be brought back with Undo. Initials can be managed in Settings.
- Password fields can show the password, and form fields show their length limit.
- Buttons stay reachable on a phone held sideways, tools keep their names with large text, and the screen reader names form fields and selected documents.

Mac, Windows and Linux

- **Fixed (Windows):** the shortcuts of the menu bar, such as Ctrl+S and Ctrl+P, did not work while you were in a document. Ctrl+P printed one blank sheet, and F5 reloaded the window without your unsaved changes.
- **Fixed (mainly Mac and Linux):** text typed in a form field could be missing from the saved file when you zoomed or resized the window while typing. A changed field could also show its old text again after a zoom.
- **Fixed (Mac):** Print was blocked inside the app. On every system printed pages now fill the sheet, one page on each, and wide pages are turned.
- **Fixed:** opening another file while a change was still running could mix two documents.
- **Fixed:** in Organize Pages, Extract Pages and the file picker, the buttons could be outside the window when there were many pages or files.
- A file marked read-only is no longer replaced by Save on Mac and Linux. PDFoundry says so and suggests Save As. Saving keeps Finder tags and the creation date.
- A full disk or a crash no longer empties the recent list, the pinned files or the settings.
- Merged, extracted and split PDFs keep fillable forms and their table of contents.
- A panel with small pictures of the pages can be shown beside the document.
- Zoom with Ctrl and the mouse wheel or a pinch, and choose Fit Width, Fit Page or Actual Size.
- Search finds phrases that go over two lines and goes from match to match. The marks cover exactly the words found. Before, they could be about two letters off.
- The end of a document can always be scrolled clear of the tool bar.
- The open document has its own row in the side bar and stays open while you look at Recent, Tools or Settings.
- **File** has Open Recent, **View** has Next Page, Previous Page and Go to Page (Ctrl+G, on the Mac ⌘G). Menu items that would do nothing are greyed out.
- Cancel stops Export as Images, Split, Compress, Merge and Extract. Splitting a long PDF is much faster.
- A drawing, a signature or typing you have not finished is no longer lost by a click beside a dialog or by opening another file.
- Photos taken with a phone are upright in Create from Images, and Compress no longer turns or stretches them.
- Crop works on all selected pages. Long documents use less memory while you read.
- Dialogs and menus work with the keyboard. The window opens again where it was.
- The Mac app has the right icon shape. What's new no longer says that signatures from Mac version 2.0 come over: they do not.

## Desktop 3.0.2, Android 1.3.2 (2026-12-23)

**Selected text on Linux lines up with the words, and Android shows the whole page count.**

**Check your documents (Linux):** if you redacted text by selecting it in an earlier desktop version on Linux, check that the black areas cover the right words.

Linux

- Fixed: selected text, and the highlight, underline, strikethrough or redaction made from it, could sit up to several letters beside the words. The further along a line, the more it was off.

Mac and Windows

- Nothing changes for you in this release, except the version number.

Android

- Fixed: the bottom left corner of a document's card cut into the page count.
- Newer versions of Google's building blocks for the app's screens (AndroidX Activity, Lifecycle and Core).

## Desktop 3.0.1 (2026-12-21)

**Updates come only through the app's own updater.**

- Releases no longer carry the update feed of the old Swift Mac app (`appcast.xml` and a `.zip`). Every Mac, Windows and Linux app now updates only through `latest.json`. A Mac still on 2.0.x does not find updates by itself any more: download the newest `.dmg` once.
- Removed the code that copied signatures and settings from the old Mac app on the first start of 3.0.0.

## Desktop 3.0.0 (2026-12-21)

**One desktop app: the Mac now runs the same Tauri app as Windows and Linux.**

**Before you update (Mac):** the Mac app 2.0.x updates itself to 3.0.0 like any other update, and nothing needs to be done by hand. Read what changes first:

- Documents are written when you choose **Save** (⌘S) or **Save As**, as on Windows and Linux, instead of automatically. Closing a document with unsaved changes asks first, and unsaved changes are kept for recovery if the app closes unexpectedly.
- Saved signatures and initials, the appearance and the **Automatic updates** switch come over from 2.0. The list of recent and pinned files starts empty; your PDFs are not touched.
- **File › Revert To** (older versions kept by macOS) and **File › Import from iPhone** (Continuity Camera) are gone. Older versions macOS already kept stay with the files.
- One window with the recent files, the reader and the Tools, as on Windows and Linux, instead of a window per document.

Mac

- Runs on macOS 13 or later (2.0 needed macOS 26), as one universal app for Apple silicon and Intel. Signed and notarized by Apple.
- Opens PDFs from Finder (**Open With**, double-click) and from a drop on the app or its window, also when PDFoundry was not running.
- Updates through the same signed update feed (`latest.json`) as Windows and Linux, and offers **Restart to update** when one is ready.

Windows and Linux

- Nothing changes for you in this release, except that the version number moves to 3.0.0 with the Mac.

Behind the scenes

- The native Swift Mac app (`PDFoundryMac`) and its tests are removed. The iPhone and iPad app is unchanged.
- The release keeps a `.zip` and `appcast.xml` signed with the same key, so Macs on 2.0.x can still find this version through their old updater.

## Desktop 2.0.1, Android 1.3.1 (2026-12-19)

**Fixes from a project review.**

Windows and Linux

- Save now always compares the file's contents before writing over it. A change made in another app that kept the file's size and date (or one on a network share or USB drive, where dates are rough) was written over without asking. Now it brings up the same choice as any other outside change.
- Undo and Redo use at most 256 MB together, besides the limit of ten steps, so long editing of a large scan no longer fills the computer's memory. The last step can always be undone.
- The side bar's **Files** is now **Recent**, the same as the page it opens. With no files opened yet, the start page shows only its own **Open** button; search, sort and Select appear once there is something to search.
- **Organize pages** keeps its actions on one line: Rotate and Move together, Delete at the end, and Crop, Duplicate, Extract and Blank page under **More** when the window is narrow. In a very narrow window the buttons show icons, with their names as tooltips. The **Pages** button shows the same "Organize pages" tooltip as the header button.

Mac

- Tab and Shift-Tab follow form fields row by row in a steady order. Fields set slightly lower and lower across a row could make Tab jump back and forth.

Android

- **Fill & Sign** on the smallest phones (under 400 dp wide) keeps Signature and Text with their whole labels and puts Initials, Date, ✓ and ✗ under **More**. The Signature label was cut off at 320 dp.
- **Export as Images › Save to Folder** reports each picture the folder refused ("Saved 2 of 3 pictures. Page 2 couldn't be saved.") and offers **Retry** for just those. A picture cut off while writing is removed instead of being left half written.

## Desktop 2.0.0, iOS 1.1.0 TestFlight build (2026-12-18)

**A native Mac app, and Windows and Linux apps without Electron.**

**Before you update:** PDFoundry 1.x on a computer does not update itself to 2.0.0. It keeps saying it is up to date. Download 2.0.0 once from the [releases page](https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest); after that, updates arrive by themselves again.

- **Mac:** open `PDFoundry-2.0.0.dmg` and drag PDFoundry to Applications. Choose **Replace** to remove the old app.
- **Windows:** uninstall PDFoundry 1.x first (**Settings › Apps › Installed apps**). The 2.0.0 installer puts the app in a different folder and does not remove the old one, so you would otherwise have two copies.
- **Linux:** delete the old `.AppImage`, or remove the old package (`sudo apt remove pdfoundry-desktop`) before you install the new `.deb`.
- Settings, saved signatures and initials, and the list of recent and pinned files are not carried over from 1.x. Your PDFs are not touched. Add your signature again after updating. The old app's data folder stays on disk until you delete it.

Mac

- PDFoundry for Mac is now a native app, written in Swift with SwiftUI and AppKit and built from the iPhone and iPad code. It needs macOS 26 or later and runs on Apple silicon and Intel.
- Same tools as before: Markup, Fill & Sign (with signatures from an image), Pages and every tool in the Tools menu.
- Saving works like Apple's own apps: files open where they are and are saved automatically. **File › Revert To** goes back to the file as you opened it or to an older version, and **Duplicate** makes a copy. Apply Redaction and Password-protect first warn that older versions of the file will be deleted, so the hidden content can't be recovered from them.
- Text on scanned pages is found after **Tools › Make Searchable**. PDFoundry does not read scanned pages in the background.
- **File › Import from iPhone** scans a page or takes a photo with a nearby iPhone or iPad and opens it as a new PDF.
- Window tabs, full screen, the menu bar with keyboard shortcuts, the system Share menu and printing.
- Updates come through Sparkle, from the same GitHub releases. The app checks once a day, downloads in the background and installs when you quit or choose to; it never restarts by itself. **Settings › Updates** has the Automatic updates switch. The Mac app goes online for nothing else.

Windows and Linux

- The app is now built with Tauri: a small Rust app around the system's own web view (WebView2 on Windows, WebKitGTK on Linux) instead of a bundled copy of Chromium. The Windows download is about 13 MB instead of 119 MB. The window, the tools and the PDF engine are the same as in 1.7.1.
- Windows: an installer for x64 and, new, for arm64. It is still not code-signed.
- Linux: `.AppImage` and `.deb` for x86_64 and arm64. They need glibc 2.35 or later (Ubuntu 22.04, Debian 12 and later).
- Updates are checked once a day, downloaded in the background and installed when you choose **Restart to update**. Each update is signed and checked before it is installed. The `.deb` does not update itself: the app links to the releases page instead.

iPhone and iPad (TestFlight build of 1.1.0)

- Saving a PDF that had no document information before no longer drops the title and author you set in Document Info.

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

Earlier releases are in the [list of releases](https://github.com/Fahed-Alhammadi/PDFoundry/releases) (desktop) and in the git history.
