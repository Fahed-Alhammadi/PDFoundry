// File access (src/main/store.ts): documents are opened in place, saved back to the same file, and the window may
// touch only files the user opened.
import { mock, test } from 'node:test';
import assert from 'node:assert/strict';
import fs, { chmodSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Store, cleanName } from '../src/main/store.ts';

const PDF = (body: string) => `%PDF-1.7\n${body}`;
const bytes = (text: string) => new TextEncoder().encode(text);

function setup() {
  const root = mkdtempSync(join(tmpdir(), 'pdfoundry-store-'));
  const desk = join(root, 'Desk');
  mkdirSync(desk);
  const file = (name: string, body: string) => {
    const path = join(desk, name);
    writeFileSync(path, PDF(body));
    return path;
  };
  return { root, desk, file, store: new Store(join(root, 'data')), done: () => rmSync(root, { recursive: true, force: true }) };
}

test('opening a file lists it where it is and copies nothing', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'one');
    assert.equal(t.store.remember(report), report);
    t.store.remember(report); // opening it again
    const recent = t.store.recent();
    assert.deepEqual(recent.map((f) => [f.path, f.name, f.folder]), [[report, 'Report.pdf', t.desk]]);
    assert.deepEqual(readdirSync(t.store.ownFolder), [], 'nothing is copied into the app folder');
    assert.deepEqual(readdirSync(t.desk), ['Report.pdf']);
  } finally {
    t.done();
  }
});

test('Save writes back to the same file, and leaves no stray files beside it', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.save(report, bytes(PDF('signed')));
    assert.equal(readFileSync(report, 'utf8'), PDF('signed'));
    assert.equal(new TextDecoder().decode(t.store.read(report)), PDF('signed'));
    assert.deepEqual(readdirSync(t.desk), ['Report.pdf']);
  } finally {
    t.done();
  }
});

test('Save As writes a new file, keeps the original, and lists the new one first', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    const copy = t.store.saveNew(join(t.desk, 'Report signed'), bytes(PDF('signed')));
    assert.equal(copy, join(t.desk, 'Report signed.pdf'), '.pdf is added when it is missing');
    assert.equal(readFileSync(report, 'utf8'), PDF('original'));
    assert.equal(readFileSync(copy, 'utf8'), PDF('signed'));
    assert.deepEqual(t.store.recent().map((f) => f.name), ['Report signed.pdf', 'Report.pdf']);
  } finally {
    t.done();
  }
});

test('the window can read and save only files the user opened', () => {
  const t = setup();
  try {
    const secret = t.file('Secret.pdf', 'not opened');
    assert.throws(() => t.store.read(secret), /not open in PDFoundry/);
    assert.throws(() => t.store.save(secret, bytes(PDF('overwritten'))), /not open in PDFoundry/);
    assert.throws(() => t.store.read(join(t.root, 'data', 'settings.json')), /not open in PDFoundry/);
    assert.equal(readFileSync(secret, 'utf8'), PDF('not opened'));
    assert.equal(t.store.knows(secret), false);
  } finally {
    t.done();
  }
});

test('files that are not PDFs are refused', () => {
  const t = setup();
  try {
    const notes = join(t.desk, 'notes.pdf');
    writeFileSync(notes, 'plain text');
    assert.throws(() => t.store.remember(notes), /not a PDF/);
    assert.throws(() => t.store.remember(join(t.desk, 'missing.pdf')));
    assert.deepEqual(t.store.recent(), []);
  } finally {
    t.done();
  }
});

test('removing a file from the list, or clearing the list, never deletes the file', () => {
  const t = setup();
  try {
    const a = t.file('A.pdf', 'a');
    const b = t.file('B.pdf', 'b');
    t.store.remember(a);
    t.store.remember(b);
    t.store.forget(a);
    assert.deepEqual(t.store.recent().map((f) => f.name), ['B.pdf']);
    assert.throws(() => t.store.read(a), /not open/, 'a forgotten file can no longer be read by the window');
    t.store.clearRecent();
    assert.deepEqual(t.store.recent(), []);
    assert.ok(existsSync(a) && existsSync(b));
  } finally {
    t.done();
  }
});

test('a file that was moved or deleted simply drops off the list', () => {
  const t = setup();
  try {
    const a = t.file('A.pdf', 'a');
    t.store.remember(a);
    rmSync(a);
    assert.deepEqual(t.store.recent(), []);
  } finally {
    t.done();
  }
});

test('documents kept by versions before 1.1 show up as recent files', () => {
  const root = mkdtempSync(join(tmpdir(), 'pdfoundry-store-'));
  try {
    const old = join(root, 'data', 'Documents');
    mkdirSync(old, { recursive: true });
    writeFileSync(join(old, 'Old contract.pdf'), PDF('kept by 1.0'));
    const store = new Store(join(root, 'data'));
    assert.deepEqual(store.recent().map((f) => f.name), ['Old contract.pdf']);
    assert.equal(new TextDecoder().decode(store.read(join(old, 'Old contract.pdf'))), PDF('kept by 1.0'));
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('suggested names are cleaned', () => {
  assert.equal(cleanName('../../etc/passwd'), 'etc passwd');
  assert.equal(cleanName('  Invoice.pdf '), 'Invoice');
  assert.equal(cleanName('a/b:c'), 'a b c');
  assert.equal(cleanName('...'), 'Document');
});

// Save safety (spec 2026-12-12 §1, §2): every write to the source first checks that the file is still the one that
// was opened; writes are durable; unsaved changes are kept in Recovery; pins survive restarts.

test('Save checks for outside changes: a changed file is never written over', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.open(report);
    writeFileSync(report, PDF('changed elsewhere, and longer'));
    assert.deepEqual(t.store.save(report, bytes(PDF('mine'))), { conflict: 'changed' });
    assert.equal(readFileSync(report, 'utf8'), PDF('changed elsewhere, and longer'), 'nothing is written');
  } finally {
    t.done();
  }
});

test('the same contents with a new date is no conflict; new contents of the same size is one', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.open(report);
    const later = new Date(Date.now() + 60_000);
    utimesSync(report, later, later); // touched, not changed
    assert.equal(t.store.check(report), 'unchanged');
    assert.deepEqual(t.store.save(report, bytes(PDF('first save'))), { saved: true });
    // Changed elsewhere to contents of the same length: only the date and the contents tell.
    writeFileSync(report, PDF('other save'));
    const evenLater = new Date(Date.now() + 120_000);
    utimesSync(report, evenLater, evenLater);
    assert.equal(t.store.check(report), 'changed');
    assert.deepEqual(t.store.save(report, bytes(PDF('second'))), { conflict: 'changed' });
    assert.equal(readFileSync(report, 'utf8'), PDF('other save'));
  } finally {
    t.done();
  }
});

test('after a save the new contents are the baseline, so the next save goes through', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.open(report);
    assert.deepEqual(t.store.save(report, bytes(PDF('one'))), { saved: true });
    assert.deepEqual(t.store.save(report, bytes(PDF('two'))), { saved: true });
    assert.equal(readFileSync(report, 'utf8'), PDF('two'));
  } finally {
    t.done();
  }
});

test('Replace writes over the other version and takes a new baseline; Reload (open again) takes a new baseline', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.open(report);
    writeFileSync(report, PDF('changed elsewhere'));
    assert.deepEqual(t.store.save(report, bytes(PDF('mine')), true), { saved: true });
    assert.equal(readFileSync(report, 'utf8'), PDF('mine'));
    assert.equal(t.store.check(report), 'unchanged');
    writeFileSync(report, PDF('changed again'));
    assert.equal(new TextDecoder().decode(t.store.open(report)), PDF('changed again'));
    assert.deepEqual(t.store.save(report, bytes(PDF('after reload'))), { saved: true });
  } finally {
    t.done();
  }
});

test('a file that is missing at save time is not written', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.open(report);
    rmSync(report);
    assert.deepEqual(t.store.save(report, bytes(PDF('mine'))), { conflict: 'missing' });
    assert.equal(existsSync(report), false);
  } finally {
    t.done();
  }
});

test('reading a file for a thumbnail does not move the baseline', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.open(report);
    writeFileSync(report, PDF('changed elsewhere'));
    t.store.read(report); // the recent list's picture
    assert.deepEqual(t.store.save(report, bytes(PDF('mine'))), { conflict: 'changed' });
  } finally {
    t.done();
  }
});

test('writes are durable: exclusive temp file, fsync before rename, then the folder; the mode is kept', () => {
  const t = setup();
  const log: string[] = [];
  const real = { fsync: fs.fsyncSync, rename: fs.renameSync };
  const fsync = mock.method(fs, 'fsyncSync', (fd: number) => {
    log.push('fsync');
    real.fsync(fd);
  });
  const rename = mock.method(fs, 'renameSync', (a: string, b: string) => {
    log.push('rename');
    real.rename(a, b);
  });
  syncBuiltinESMExports();
  try {
    const report = t.file('Report.pdf', 'original');
    chmodSync(report, 0o640);
    t.store.remember(report);
    t.store.open(report);
    t.store.save(report, bytes(PDF('signed')));
    assert.equal(readFileSync(report, 'utf8'), PDF('signed'));
    assert.equal(log[0], 'fsync', 'the file is flushed before it replaces the old one');
    assert.equal(log[1], 'rename');
    if (process.platform !== 'win32') {
      assert.equal(log[2], 'fsync', 'then the folder');
      assert.equal(statSync(report).mode & 0o777, 0o640, 'the file keeps its mode');
      const fresh = t.store.saveNew(join(t.desk, 'New.pdf'), bytes(PDF('new')));
      assert.equal(statSync(fresh).mode & 0o777, 0o600, 'a new file is private');
    }
    assert.deepEqual(readdirSync(t.desk).filter((f) => f.endsWith('.part')), []);
  } finally {
    fsync.mock.restore();
    rename.mock.restore();
    syncBuiltinESMExports();
    t.done();
  }
});

test('Recovery keeps unsaved changes of the open document until they are saved or dropped', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.setCurrent(report);
    t.store.writeRecovery(report, bytes(PDF('unsaved edits')));
    const records = new Store(join(t.root, 'data')).recoveries(); // after a restart
    assert.equal(records.length, 1);
    assert.equal(records[0].path, report);
    assert.equal(records[0].name, 'Report.pdf');
    const taken = t.store.takeRecovery(records[0].id);
    assert.equal(taken.path, report);
    assert.equal(new TextDecoder().decode(taken.bytes), PDF('unsaved edits'));
    assert.equal(readFileSync(report, 'utf8'), PDF('original'), 'the source is not touched');
    t.store.dropRecovery(report);
    assert.deepEqual(t.store.recoveries(), []);
  } finally {
    t.done();
  }
});

test('Recovery is written only for the document open in the window', () => {
  const t = setup();
  try {
    const a = t.file('A.pdf', 'a');
    const b = t.file('B.pdf', 'b');
    t.store.remember(a);
    t.store.remember(b);
    t.store.setCurrent(a);
    assert.throws(() => t.store.writeRecovery(b, bytes(PDF('x'))), /not open/);
    assert.throws(() => t.store.takeRecovery('../../settings'), /could not be found/);
    assert.deepEqual(t.store.recoveries(), []);
  } finally {
    t.done();
  }
});

test('pinned files come first in the order pinned, survive a restart, and drop off with the file', () => {
  const t = setup();
  try {
    const a = t.file('A.pdf', 'a');
    const b = t.file('B.pdf', 'b');
    const c = t.file('C.pdf', 'c');
    for (const f of [a, b, c]) t.store.remember(f);
    t.store.pin(b);
    t.store.pin(a);
    const again = new Store(join(t.root, 'data'));
    assert.deepEqual(again.recent().filter((f) => f.pin >= 0).sort((x, y) => x.pin - y.pin).map((f) => f.name), ['B.pdf', 'A.pdf']);
    assert.equal(again.recent().find((f) => f.name === 'C.pdf')!.pin, -1);
    again.unpin(b);
    assert.deepEqual(again.recent().filter((f) => f.pin >= 0).map((f) => f.name), ['A.pdf']);
    rmSync(a);
    again.recent();
    writeFileSync(a, PDF('a again'));
    again.remember(a);
    assert.equal(again.recent().find((f) => f.name === 'A.pdf')!.pin, -1, 'a pin of a file that disappeared is dropped');
    again.pin(c);
    again.forget(c);
    again.remember(c);
    assert.equal(again.recent().find((f) => f.name === 'C.pdf')!.pin, -1, 'removing a file from the list drops its pin');
    assert.throws(() => again.pin(join(t.desk, 'Never opened.pdf')), /not open/);
    assert.ok(existsSync(b) && existsSync(c), 'pinning never touches files');
  } finally {
    t.done();
  }
});

// Review fixes: a recovery record is never lost before the user answers, and recovered edits never overwrite a file
// changed since the crash.

test('a recovery record survives opening its file, and editing it again does not overwrite it before the user answers', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.setCurrent(report);
    t.store.open(report);
    t.store.writeRecovery(report, bytes(PDF('edits before the crash')));
    const after = new Store(join(t.root, 'data')); // the next run
    after.open(report); // opened (double-click) before the question is answered
    after.setCurrent(report);
    after.dropRecovery(report); // e.g. the reader reports the freshly opened, unedited document
    after.writeRecovery(report, bytes(PDF('new edits')));
    const [record] = after.recoveries();
    assert.ok(record, 'the record is still there');
    assert.equal(new TextDecoder().decode(after.takeRecovery(record.id).bytes), PDF('edits before the crash'));
    after.discardRecovery(record.id);
    assert.deepEqual(after.recoveries(), []);
  } finally {
    t.done();
  }
});

test('records written in this run go when that document is saved or dropped', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.setCurrent(report);
    t.store.open(report);
    t.store.writeRecovery(report, bytes(PDF('edits')));
    t.store.save(report, bytes(PDF('saved')));
    assert.deepEqual(t.store.recoveries(), [], 'Save removes it');
    t.store.writeRecovery(report, bytes(PDF('more edits')));
    t.store.dropRecovery(report); // Don't Save
    assert.deepEqual(t.store.recoveries(), []);
  } finally {
    t.done();
  }
});

test('recovered edits keep the baseline from before the crash: a file changed since then is a conflict', () => {
  const t = setup();
  try {
    const report = t.file('Report.pdf', 'original');
    t.store.remember(report);
    t.store.setCurrent(report);
    t.store.open(report);
    t.store.writeRecovery(report, bytes(PDF('edits')));
    writeFileSync(report, PDF('changed by another app after the crash'));
    const after = new Store(join(t.root, 'data'));
    const [record] = after.recoveries();
    after.takeRecovery(record.id); // Recover
    after.open(report); // the reader reads the file to show the edits over it
    assert.deepEqual(after.save(report, bytes(PDF('edits'))), { conflict: 'changed' });
    // Opening it again later (not as a recovery) takes the file as it is now.
    after.open(report);
    assert.deepEqual(after.save(report, bytes(PDF('edits'))), { saved: true });
  } finally {
    t.done();
  }
});

test('saving over a link to a PDF writes the file it points to and keeps the link', { skip: process.platform === 'win32' }, () => {
  const t = setup();
  try {
    const real = t.file('Real.pdf', 'original');
    const link = join(t.desk, 'Link.pdf');
    symlinkSync(real, link);
    t.store.remember(link);
    t.store.open(link);
    assert.deepEqual(t.store.save(link, bytes(PDF('saved'))), { saved: true });
    assert.ok(lstatSync(link).isSymbolicLink(), 'the link is still a link');
    assert.equal(readFileSync(real, 'utf8'), PDF('saved'));
    assert.deepEqual(t.store.save(link, bytes(PDF('again'))), { saved: true }, 'and the next save is no conflict');
  } finally {
    t.done();
  }
});
