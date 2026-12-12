# Save safety and small features (all platforms)

Date: 2026-12-12. Scope chosen by the owner from the review of an outside "agent implementation kit": the save-safety fixes plus five small features, on iOS/iPadOS, Android and desktop. Out of scope: desktop tabs, split tablet layout, read aloud, reflow, batch tools, editing existing text, digital signatures, PDF/A, Office conversion, changing when phones autosave.

Keep the current stacks, file model and decisions: phones save automatically after each change, desktop saves on Save (Ctrl/Cmd+S). No network, no new permissions, no new third-party dependencies unless unavoidable (ask first).

## 1. Check for outside changes before every save (all platforms)

Today no platform checks whether the file was changed by another app or device since it was read, so a save can silently overwrite that newer version.

**Baseline.** When a document is read from its source, and after every successful write to it, keep a baseline: the file's stamp (modification date + size) and a SHA-256 of its bytes.

**Check, right before every write to the source** (autosave, Save, Revert, Undo/Redo pushes, password changes, page tools): read the current stamp. If it is known and equal to the baseline, the file is unchanged. Otherwise (different, or the provider reports no date) read the file and compare its SHA-256 with the baseline: equal means unchanged (and update the stamp). A provider that reports no date is therefore never trusted blindly, without asking the user every time.

**On a change: never write.** Keep the edits (in memory / the working copy), stop autosaving that document, and show:

- Title: `“<name>” was changed outside PDFoundry`
- Message: `Another app or device changed this file after you opened it. Your edits haven't been saved to it.`
- **Save a Copy** (default, non-destructive): saves the edited document as a new file (phones: the existing "Save a copy in PDFoundry" path; desktop: a Save dialog), and the reader continues on that copy. The original is not touched.
- **Reload**: asks `Discard your edits and open the changed file?` then reloads from the source (new baseline, undo/redo cleared).
- **Replace**: asks `Replace the other version with yours? The changes made elsewhere will be lost.` (destructive style) then writes, and takes a new baseline.
- **Cancel**: closes the dialog; the document keeps its edits and stays unsaved. Phones show a persistent notice in the reader (`Not saved: file changed elsewhere`) with a button that brings the dialog back; leaving the reader with this pending asks the same question. Desktop keeps the dirty mark; the next Save checks again.

Library documents inside the app's own folder are checked the same way (cheap; other apps can reach them through Files).

A file that is missing or unreadable at save time: don't write, keep the edits, offer Save a Copy (message: `“<name>” can't be reached right now.`).

## 2. Interrupted saves

**Android, stale retry.** `DocumentStore.update` currently rewrites the working copy over the real file whenever `pushing` is set, before looking at the file. New rule, using hashes kept with the link in `opened.json` (`before` = baseline hash when the push started, `after` = hash of the working copy being written):
- real file hash == `after`: the save finished; clear `pushing`.
- real file hash == `before`: the write never reached it; retry the write.
- real file is not a readable PDF: it is our half-written file; write the working copy.
- anything else (a readable PDF that is neither): changed elsewhere; do not write; keep the working copy and mark the document so opening it shows the conflict dialog of section 1.

**iOS, recovery copy for non-atomic writes.** Files opened in place outside the app's Documents folder are written without `.atomic` (needed to keep file identity), and today the only backup is in memory. Before such a write, save the file's current bytes (exactly as on disk: a protected file stays encrypted) to `Application Support/Recovery/<id>.pdf` plus `<id>.json` (bookmark of the target, SHA-256 of the bytes being written). After the write, read the file back; if its hash matches, delete both. On launch, for each leftover record: if the target now matches the expected hash, delete the record; otherwise show `A save of “<name>” was interrupted.` with **Restore Previous Version** and **Keep Current File** (deletes the record). Check free space for the recovery copy too.

**Desktop, durable write and crash recovery.**
- `Store.writeFile`: create the temp file exclusively (`wx`) with the target's mode (0o600 for new files), write, `fsync`, close, rename, then `fsync` the folder where supported (ignore errors from folder fsync on Windows). Keep the existing error messages.
- Recovery: while a document has unsaved changes, write its bytes (debounced ~2 s after an edit) to `userData/Recovery/<id>.pdf` + `<id>.json` (source path, time). Delete on successful Save, Don't Save, or close without changes. On start, if records exist, ask per file: `PDFoundry closed before “<name>” was saved.` **Recover** (opens the source with the recovered bytes as unsaved changes; the source itself is not touched) / **Discard**. Documents opened with a password are never written to Recovery (their unsaved bytes are decrypted); say nothing about it.

## 3. Redo (all platforms)

Undo exists on every platform; add Redo. A redo stack filled by Undo and cleared by any new edit, with the same limits as undo. A Redo button next to Undo, disabled when there is nothing to redo (the same for Undo if it is not already). Desktop: Edit menu Redo, Cmd+Shift+Z on macOS, Ctrl+Y and Ctrl+Shift+Z on Windows/Linux. Each redo step is saved through the same path as any edit (so section 1 applies).

## 4. Outline (all platforms)

If the PDF has an embedded outline (table of contents), the reader offers **Contents** (More menu on phones; a toolbar/menu entry on desktop) showing the nested entries; choosing one goes to its page. Hidden when the document has no outline. Read-only: no editing of the outline.

## 5. Document info and metadata (all platforms)

More › **Document Info**: shows file name, location, file size, page count, page size of page 1, created/modified dates, producer/creator (read-only), and editable **Title, Author, Subject, Keywords**. Saving the sheet is an edit (autosave on phones, unsaved on desktop, undoable). Other metadata (XMP, custom keys) is preserved; empty fields remove that key. Not editable when the document is read-only.

## 6. Pinned files (all platforms)

In the documents/recent list, a file can be **Pinned** / **Unpinned** from its menu (context menu on desktop). Pinned files are shown first under a "Pinned" heading, in the order pinned; the rest keep today's order. Pins are stored by the file's identity (library file name, bookmark/link id, desktop path) and survive restarts; a pin of a file that disappears is dropped with it. Pinning never copies or moves the file.

## 7. Crop pages (all platforms)

In the page organizer, **Crop** for the selected page: a preview with a draggable rectangle (corner handles, minimum size), applied to **This page**, **All pages** or a **range**. Sets the CropBox in the page's unrotated coordinates (rotation-aware), clamped to the MediaBox; **Reset Crop** puts the CropBox back to the MediaBox. A one-line note in the sheet: `Cropping hides the edges; the content is still in the file. Use Redact to remove content.` It is an ordinary undoable edit.

## Tests and done

- Add tests before changing save behaviour. Per platform: conflict detected (stamp changed; no-date provider with changed contents; unchanged contents with a new date = no conflict), no write on conflict, Replace writes, Reload reloads; Android retry cases (finished, never started, half-written, changed elsewhere); iOS recovery record created/removed/offered; desktop fsync path and recovery records; redo after undo, redo cleared by a new edit; outline read; metadata round-trip preserving other keys; pins persist; crop box set correctly on rotated pages and reset.
- Existing suites must still pass: iOS `xcodebuild test`, Android instrumented tests on an emulator, desktop `npm test` + `npm run selftest` (update the expected check count in `scripts/selftest.mjs` if checks are added).
- See it working in the running app (simulator / emulator / dev window), including the conflict dialog after changing the file outside the app.
- No version bumps, no releases, no README/website changes in these branches (done after merge).
