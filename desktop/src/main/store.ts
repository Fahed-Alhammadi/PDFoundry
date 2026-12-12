// What PDFoundry keeps on this computer: the list of recently opened files, saved signatures and settings.
// Documents themselves stay wherever the user keeps them: a PDF is opened in place and saved back to the same file.
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, existsSync, fchmodSync, fstatSync, fsyncSync, mkdirSync, openSync, readFileSync, readSync, readdirSync, realpathSync, renameSync, rmSync, statSync, writeFileSync, writeSync,
} from 'node:fs';
import path from 'node:path';

/** `pin`: its place among the pinned files (0 = pinned first), or -1 when it is not pinned. */
export type RecentFile = { path: string; name: string; folder: string; size: number; modified: number; opened: number; pin: number };
/** What Save did: written, or not written because the file changed since it was read (or can't be reached now). */
export type SaveResult = { saved: true } | { conflict: 'changed' | 'missing' };
/** Unsaved changes kept from an earlier run (userData/Recovery). */
export type RecoveryRecord = { id: string; path: string; name: string; time: number };

/** A file as it was when it was read or last written: its stamp (date + size) and a SHA-256 of its bytes. */
type Baseline = { modified: number; size: number; hash: string };

const sha256 = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
/** `autoUpdate`: look for a new version once a day and download it (off: only when the user asks). */
export type Settings = { appearance: 'system' | 'light' | 'dark'; welcomed: boolean; autoUpdate: boolean };
/** Saved signatures and saved initials are kept apart, the same way. */
export type InkKind = 'signature' | 'initials';

const DEFAULTS: Settings = { appearance: 'system', welcomed: false, autoUpdate: true };
const MAX_RECENT = 60;

/** What Split and Export as Images may write into a picked folder. */
export type PartExtension = 'pdf' | 'png' | 'jpg';

function checkedExtension(extension: unknown): PartExtension {
  if (extension === 'pdf' || extension === 'png' || extension === 'jpg') return extension;
  throw new Error('Files of that kind can’t be saved.');
}

/** A file name without folders or reserved characters, at most 120 characters, without ".pdf". */
export function cleanName(name: string): string {
  const base = name
    .trim()
    .replace(/\.pdf$/i, '')
    .replace(/[\\/:*?"<>|\u0000-\u001f]/g, ' ')
    .replace(/\s+/g, ' ')
    .replace(/^[. ]+|[. ]+$/g, '')
    .slice(0, 120)
    .trim();
  return base || 'Document';
}

/** Refuses files that do not start like a PDF. */
function checkPdf(file: string): void {
  const head = Buffer.alloc(1024);
  const fd = openSync(file, 'r');
  try {
    const read = readSync(fd, head, 0, head.length, 0);
    if (!head.subarray(0, read).toString('latin1').includes('%PDF-')) throw new Error(`${path.basename(file)} is not a PDF.`);
  } finally {
    closeSync(fd);
  }
}

/** Are two paths the same file? Compared without case on macOS and Windows, whose disks usually ignore it. */
function sameFile(a: string, b: string): boolean {
  const [x, y] = [path.resolve(a), path.resolve(b)];
  if (x === y) return true;
  if (process.platform !== 'linux' && x.toLowerCase() === y.toLowerCase()) return true;
  try {
    const [sa, sb] = [statSync(x), statSync(y)];
    return sa.dev === sb.dev && sa.ino === sb.ino; // the same file under another name (a link)
  } catch {
    return false;
  }
}

/** A file's bytes and its stamp, both from the same open file (so they belong to the same version). */
function readStamped(file: string): { bytes: Uint8Array; stamp: { modified: number; size: number } } {
  const fd = openSync(file, 'r');
  try {
    const stat = fstatSync(fd);
    return { bytes: readFileSync(fd), stamp: { modified: stat.mtimeMs, size: stat.size } };
  } finally {
    closeSync(fd);
  }
}

/** Flushes a folder's entries (the rename) to the disk. Windows can't open folders for this: errors are ignored. */
function syncFolder(folder: string): void {
  let fd: number | null = null;
  try {
    fd = openSync(folder, 'r');
    fsyncSync(fd);
  } catch {
    // not supported here
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // already closed
      }
    }
  }
}

export class Store {
  /** Where the welcome guide lives, and where documents of versions before 1.1 were kept. */
  readonly ownFolder: string;
  private readonly signatures: string;
  private readonly initials: string;
  private readonly settingsFile: string;
  private readonly recentFile: string;
  private readonly pinsFile: string;
  private readonly recoveryFolder: string;
  /** Per file the window has open for editing: what it was when read or last written (spec: check before every write). */
  private readonly baselines = new Map<string, Baseline>();
  /** Recover: the baseline kept with the record (the file before the crash), used by the next `open` of that file. */
  private readonly recoveredBaselines = new Map<string, Baseline>();
  /**
   * Recovery records this run wrote or recovered. Only these are replaced or removed by the document's own saves and
   * edits; a record left by an earlier run stays until the user answers (Recover or Discard).
   */
  private readonly ownRecoveries = new Set<string>();

  constructor(root: string) {
    this.ownFolder = path.join(root, 'Documents');
    this.signatures = path.join(root, 'Signatures');
    this.initials = path.join(root, 'Initials');
    this.settingsFile = path.join(root, 'settings.json');
    this.recentFile = path.join(root, 'recent.json');
    this.pinsFile = path.join(root, 'pins.json');
    this.recoveryFolder = path.join(root, 'Recovery');
    mkdirSync(this.ownFolder, { recursive: true });
    mkdirSync(this.signatures, { recursive: true });
    mkdirSync(this.initials, { recursive: true });
    this.adoptOldLibrary();
  }

  // Recent files. This list is also what the window is allowed to touch: it can read and save only files the
  // user opened (or created) through a system dialog, a drop, or "Open with".

  private get saved(): { path: string; opened: number }[] {
    try {
      const list = JSON.parse(readFileSync(this.recentFile, 'utf8'));
      return Array.isArray(list) ? list.filter((e) => e && typeof e.path === 'string' && typeof e.opened === 'number') : [];
    } catch {
      return [];
    }
  }

  /** The document open in the window: it stays on the list (so it can still be saved) however long the list gets. */
  private current: string | null = null;

  /** Tells the store which document the window has open (null: none). Only a file on the list can be the current one. */
  setCurrent(file: string | null): void {
    this.current = typeof file === 'string' && this.knows(file) ? path.resolve(file) : null;
  }

  private write(list: { path: string; opened: number }[]): void {
    const kept = list.slice(0, MAX_RECENT);
    // The open document and pinned files stay on the list however long it gets.
    const pins = this.pins;
    for (const entry of list.slice(MAX_RECENT)) if (entry.path === this.current || pins.includes(entry.path)) kept.push(entry);
    writeFileSync(this.recentFile, JSON.stringify(kept, null, 2));
    // A pin goes with its file.
    const listed = pins.filter((p) => kept.some((e) => e.path === p));
    if (listed.length !== pins.length) this.writePins(listed);
  }

  // Pinned files: shown first in the recent list, in the order they were pinned (pins.json, paths).

  private get pins(): string[] {
    try {
      const list = JSON.parse(readFileSync(this.pinsFile, 'utf8'));
      return Array.isArray(list) ? list.filter((p): p is string => typeof p === 'string') : [];
    } catch {
      return [];
    }
  }

  private writePins(pins: string[]): void {
    writeFileSync(this.pinsFile, JSON.stringify(pins, null, 2));
  }

  /** Pins a file on the recent list (it goes last among the pinned). Never copies or moves the file. */
  pin(file: string): void {
    if (!this.knows(file)) throw new Error('That file is not open in PDFoundry.');
    const resolved = path.resolve(file);
    const pins = this.pins;
    if (!pins.includes(resolved)) this.writePins([...pins, resolved]);
  }

  unpin(file: string): void {
    const resolved = path.resolve(String(file));
    this.writePins(this.pins.filter((p) => p !== resolved));
  }

  /** Versions before 1.1 copied every document into the app's folder. Those copies are listed as recent files. */
  private adoptOldLibrary(): void {
    if (existsSync(this.recentFile)) return;
    const old = readdirSync(this.ownFolder, { withFileTypes: true })
      .filter((entry) => entry.isFile() && /\.pdf$/i.test(entry.name) && !entry.name.startsWith('.'))
      .map((entry) => {
        const file = path.join(this.ownFolder, entry.name);
        return { path: file, opened: statSync(file).mtimeMs };
      })
      .sort((a, b) => b.opened - a.opened);
    this.write(old);
  }

  /** Recently opened files that still exist, newest first. */
  recent(): RecentFile[] {
    const files: RecentFile[] = [];
    const pins = this.pins;
    const gone: string[] = [];
    for (const entry of this.saved) {
      try {
        const stat = statSync(entry.path);
        if (!stat.isFile()) throw new Error('not a file');
        files.push({ path: entry.path, name: path.basename(entry.path), folder: path.dirname(entry.path), size: stat.size, modified: stat.mtimeMs, opened: entry.opened, pin: -1 });
      } catch {
        gone.push(entry.path); // moved or deleted since: simply not shown, and its pin is dropped
      }
    }
    const kept = pins.filter((p) => !gone.includes(p) && files.some((f) => f.path === p));
    if (kept.length !== pins.length) this.writePins(kept);
    for (const file of files) file.pin = kept.indexOf(file.path);
    return files;
  }

  /** May the window read and save this file? Only files on the recent list. */
  knows(file: string): boolean {
    const wanted = path.resolve(file);
    return this.saved.some((e) => e.path === wanted);
  }

  /** Puts a PDF at the top of the recent list. Refuses files that are not PDFs. */
  remember(file: string): string {
    const resolved = path.resolve(file);
    checkPdf(resolved);
    this.write([{ path: resolved, opened: Date.now() }, ...this.saved.filter((e) => e.path !== resolved)]);
    return resolved;
  }

  /** Takes a file off the list. The file itself is not touched. */
  forget(file: string): void {
    const resolved = path.resolve(file);
    this.write(this.saved.filter((e) => e.path !== resolved));
    this.unpin(resolved);
    this.baselines.delete(resolved);
  }

  clearRecent(): void {
    this.write([]);
    this.writePins([]);
  }

  /**
   * Reads a PDF the user has just picked in an open dialog, for a tool that only reads it (Extract Pages). It is not
   * listed as recent, so this gives the window no lasting access to the file: it can never read or save it again.
   */
  readOnce(file: string): Uint8Array {
    if (typeof file !== 'string' || !path.isAbsolute(file)) throw new Error('That file could not be found.');
    checkPdf(file);
    return readFileSync(file);
  }

  /** Reads a file on the list (thumbnails, merge). Does not change what Save compares against: see `open`. */
  read(file: string): Uint8Array {
    if (!this.knows(file)) throw new Error('That file is not open in PDFoundry.');
    return readFileSync(path.resolve(file));
  }

  /**
   * Reads a file to edit it, and keeps its baseline: Save writes only while the file is still what was read here.
   * Right after Recover the baseline is the one kept with the record (the file as it was before the crash), so a
   * file changed since then is a conflict at the first Save.
   */
  open(file: string): Uint8Array {
    if (!this.knows(file)) throw new Error('That file is not open in PDFoundry.');
    const resolved = path.resolve(file);
    const { bytes, stamp } = readStamped(resolved);
    const recovered = this.recoveredBaselines.get(resolved);
    this.recoveredBaselines.delete(resolved);
    this.baselines.set(resolved, recovered ?? { ...stamp, hash: sha256(bytes) });
    return bytes;
  }

  /**
   * Is the file still what was read (or last written)? The same date and size: unchanged. Otherwise its contents
   * decide (a file touched but not changed is unchanged, and its new date is kept). 'missing': it can't be reached.
   * A file without a baseline (never opened for editing) counts as unchanged: there is nothing to compare.
   */
  check(file: string): 'unchanged' | 'changed' | 'missing' {
    const resolved = path.resolve(file);
    const base = this.baselines.get(resolved);
    let stat;
    try {
      stat = statSync(resolved);
      if (!stat.isFile()) return 'missing';
    } catch {
      return 'missing';
    }
    if (!base) return 'unchanged';
    if (stat.mtimeMs === base.modified && stat.size === base.size) return 'unchanged';
    let read: { bytes: Uint8Array; stamp: { modified: number; size: number } };
    try {
      read = readStamped(resolved);
    } catch {
      return 'missing';
    }
    if (sha256(read.bytes) !== base.hash) return 'changed';
    this.baselines.set(resolved, { ...base, ...read.stamp });
    return 'unchanged';
  }

  /**
   * Saves over a file the user opened, unless it was changed since it was read: then nothing is written and the
   * result says so. `replace`: the user chose to write over the other version. Written durably beside it first, so a
   * crash never leaves half a PDF. Afterwards what was written is the new baseline.
   */
  save(file: string, bytes: Uint8Array, replace = false): SaveResult {
    if (!this.knows(file)) throw new Error('That file is not open in PDFoundry.');
    const resolved = path.resolve(file);
    const state = this.check(resolved);
    if (state === 'missing') return { conflict: 'missing' };
    if (state === 'changed' && !replace) return { conflict: 'changed' };
    const stamp = this.writeFile(resolved, bytes);
    this.baselines.set(resolved, { ...stamp, hash: sha256(bytes) });
    this.dropRecovery(resolved); // saved: the kept changes of this run are no longer needed
    return { saved: true };
  }

  /**
   * Writes a new file at a place the user just chose in a save dialog, and lists it as recent.
   * `keep`: files that must not be replaced: the ones the new file is made from (extract, merge) and the document
   * open in the reader. When ".pdf" had to be added to the name, the system dialog never asked about replacing a
   * file of that name (the Linux dialog does not add it), so an existing file is refused rather than overwritten.
   */
  saveNew(file: string, bytes: Uint8Array, keep: string[] = []): string {
    const typed = /\.pdf$/i.test(file);
    const target = typed ? path.resolve(file) : `${path.resolve(file)}.pdf`;
    if (keep.some((k) => typeof k === 'string' && k !== '' && sameFile(target, k))) {
      throw new Error('Choose another name: that would replace a file it is made from, or the open document.');
    }
    if (!typed && existsSync(target)) throw new Error(`“${path.basename(target)}” already exists. Choose another name.`);
    const stamp = this.writeFile(target, bytes);
    const saved = this.remember(target);
    this.baselines.set(saved, { ...stamp, hash: sha256(bytes) }); // Save As continues in the new file: it is what was last written
    return saved;
  }

  /** Split PDF and Export as Images: which of these names (without their extension) are already taken in `folder`. */
  existing(folder: string, names: string[], extension: PartExtension = 'pdf'): string[] {
    const ext = checkedExtension(extension);
    return names.filter((name) => existsSync(path.join(path.resolve(folder), `${cleanName(name)}.${ext}`)));
  }

  /**
   * Split PDF: writes each part into `folder` as "<name>.pdf". The parts are not listed as recent (a split of a long
   * document would push everything else off the list). `keepBoth`: a name that is taken gets " 2", " 3"… instead of
   * being replaced. Nothing is written when any part would replace a file in `keep` (the source), the open document
   * or any file on the recent list. Returns the paths written, in order.
   */
  saveParts(folder: string, parts: { name: string; bytes: Uint8Array }[], keepBoth: boolean, keep: string[] = [], extension: PartExtension = 'pdf'): string[] {
    const ext = checkedExtension(extension);
    const dir = path.resolve(folder);
    if (!statSync(dir).isDirectory()) throw new Error('That folder could not be found.');
    const used = new Set<string>();
    const targets = parts.map(({ name }) => {
      const base = cleanName(name);
      let target = path.join(dir, `${base}.${ext}`);
      for (let n = 2; keepBoth && (existsSync(target) || used.has(target.toLowerCase())); n++) target = path.join(dir, `${base} ${n}.${ext}`);
      used.add(target.toLowerCase());
      return target;
    });
    const protectedFiles = [...keep, ...(this.current ? [this.current] : []), ...this.saved.map((e) => e.path)];
    if (targets.some((t) => protectedFiles.some((k) => typeof k === 'string' && k !== '' && sameFile(t, k)))) {
      throw new Error('A part would replace the file it is made from, the open document or one of your recent files. Choose Keep Both or another folder.');
    }
    targets.forEach((target, i) => this.writeFile(target, parts[i].bytes));
    return targets;
  }

  /**
   * Writes a file durably: a new temporary file beside it (created exclusively, with the target's mode, 0600 for a new
   * file), flushed to the disk, renamed over the target, then the folder flushed (where the system allows it).
   * A link is followed: the file it points to is replaced and the link stays. Returns the written file's stamp (the
   * rename keeps it).
   */
  private writeFile(file: string, bytes: Uint8Array): { modified: number; size: number } {
    let target = file;
    try {
      target = realpathSync(file);
    } catch {
      // a new file
    }
    let stamp = { modified: 0, size: bytes.length };
    const partial = path.join(path.dirname(target), `.${path.basename(target)}.${randomUUID()}.part`);
    let mode = 0o600;
    try {
      mode = statSync(target).mode & 0o777;
    } catch {
      // a new file
    }
    let fd: number | null = null;
    try {
      fd = openSync(partial, 'wx', mode);
      try {
        fchmodSync(fd, mode); // the mode asked for, whatever the umask
      } catch {
        // not supported here (some network and Windows disks)
      }
      for (let at = 0; at < bytes.length;) at += writeSync(fd, bytes, at, bytes.length - at);
      fsyncSync(fd);
      const written = fstatSync(fd);
      stamp = { modified: written.mtimeMs, size: written.size };
      closeSync(fd);
      fd = null;
      renameSync(partial, target);
    } catch (e) {
      if (fd !== null) {
        try {
          closeSync(fd);
        } catch {
          // already closed
        }
      }
      rmSync(partial, { force: true });
      const code = (e as NodeJS.ErrnoException).code;
      if (code === 'EACCES' || code === 'EPERM' || code === 'EROFS') throw new Error('This file cannot be changed here. Use Save As to save it somewhere else.');
      if (code === 'EBUSY') throw new Error('This file is open in another app. Close it there, or use Save As.');
      throw e;
    }
    syncFolder(path.dirname(target));
    return stamp;
  }

  // Recovery: while the open document has unsaved changes, the window hands its bytes here (a couple of seconds after
  // each edit), so a crash loses nothing. userData/Recovery/<id>.pdf + <id>.json (the source's path and the time).
  // Never for documents opened with a password: the window does not send them (their bytes are decrypted).

  private recoveryId(file: string): string {
    return sha256(new TextEncoder().encode(path.resolve(file))).slice(0, 32);
  }

  /**
   * Keeps the open document's unsaved bytes, with the file's baseline (so Recover can tell whether the file changed
   * since). Only the document open in the window. A record left by an earlier run and not yet answered is never
   * replaced. `own` false: the record is left as an earlier run would leave it (the self-test).
   */
  writeRecovery(file: string, bytes: Uint8Array, own = true): void {
    if (typeof file !== 'string' || !this.current || path.resolve(file) !== this.current) throw new Error('That file is not open in PDFoundry.');
    const resolved = path.resolve(file);
    const id = this.recoveryId(resolved);
    if (!this.ownRecoveries.has(id) && existsSync(path.join(this.recoveryFolder, `${id}.json`))) return;
    mkdirSync(this.recoveryFolder, { recursive: true });
    this.writeFile(path.join(this.recoveryFolder, `${id}.pdf`), bytes);
    const record = { path: resolved, time: Date.now(), baseline: this.baselines.get(resolved) ?? null };
    this.writeFile(path.join(this.recoveryFolder, `${id}.json`), new TextEncoder().encode(JSON.stringify(record)));
    if (own) this.ownRecoveries.add(id);
  }

  /**
   * Removes the kept bytes of `file` written (or recovered) in this run: it was saved, or its changes were given up.
   * A record from an earlier run that the user hasn't answered yet is left alone (only Discard removes it).
   */
  dropRecovery(file: string): void {
    if (typeof file !== 'string' || !file) return;
    const id = this.recoveryId(file);
    if (!this.ownRecoveries.has(id)) return;
    this.removeRecord(id);
  }

  private removeRecord(id: string): void {
    this.ownRecoveries.delete(id);
    rmSync(path.join(this.recoveryFolder, `${id}.json`), { force: true });
    rmSync(path.join(this.recoveryFolder, `${id}.pdf`), { force: true });
  }

  /** Unsaved changes left by a run that ended before they were saved, oldest first. */
  recoveries(): RecoveryRecord[] {
    if (!existsSync(this.recoveryFolder)) return [];
    const found: RecoveryRecord[] = [];
    for (const name of readdirSync(this.recoveryFolder)) {
      const match = /^([0-9a-f]{32})\.json$/.exec(name);
      if (!match) continue;
      try {
        const record = JSON.parse(readFileSync(path.join(this.recoveryFolder, name), 'utf8'));
        if (typeof record.path !== 'string' || typeof record.time !== 'number' || !existsSync(path.join(this.recoveryFolder, `${match[1]}.pdf`))) continue;
        found.push({ id: match[1], path: record.path, name: path.basename(record.path), time: record.time });
      } catch {
        // half written: ignored
      }
    }
    return found.sort((a, b) => a.time - b.time);
  }

  /**
   * Recover: the kept bytes of a record and the file they belong to. From now on the record belongs to this run (it
   * goes when the document is saved or its changes are given up), and the next `open` of the file uses the baseline
   * kept with it.
   */
  takeRecovery(id: string): { path: string; bytes: Uint8Array } {
    const record = typeof id === 'string' ? this.recoveries().find((r) => r.id === id) : undefined;
    if (!record) throw new Error('Those changes could not be found.');
    const bytes = readFileSync(path.join(this.recoveryFolder, `${record.id}.pdf`));
    try {
      const { baseline } = JSON.parse(readFileSync(path.join(this.recoveryFolder, `${record.id}.json`), 'utf8'));
      if (baseline && typeof baseline.hash === 'string' && typeof baseline.modified === 'number' && typeof baseline.size === 'number') {
        this.recoveredBaselines.set(path.resolve(record.path), { modified: baseline.modified, size: baseline.size, hash: baseline.hash });
      }
    } catch {
      // no baseline kept: the file is taken as it is when opened
    }
    this.ownRecoveries.add(record.id);
    return { path: record.path, bytes };
  }

  /** Discard: the record and its bytes are deleted. */
  discardRecovery(id: string): void {
    const record = typeof id === 'string' ? this.recoveries().find((r) => r.id === id) : undefined;
    if (record) this.removeRecord(record.id);
  }

  // Signatures and initials: PNG files named by a random id, each kind in its own folder.

  private inkFolder(kind: InkKind = 'signature'): string {
    return kind === 'initials' ? this.initials : this.signatures;
  }

  listSignatures(kind: InkKind = 'signature'): { id: string; png: Uint8Array }[] {
    const folder = this.inkFolder(kind);
    return readdirSync(folder)
      .filter((f) => /^[0-9a-f-]{36}\.png$/.test(f))
      .map((f) => ({ id: f.slice(0, -4), file: path.join(folder, f) }))
      .sort((a, b) => statSync(b.file).mtimeMs - statSync(a.file).mtimeMs)
      .map(({ id, file }) => ({ id, png: readFileSync(file) }));
  }

  addSignature(png: Uint8Array, kind: InkKind = 'signature'): string {
    if (png.length > 4_000_000 || Buffer.from(png.subarray(0, 8)).toString('hex') !== '89504e470d0a1a0a') throw new Error('That signature could not be saved.');
    const id = randomUUID();
    writeFileSync(path.join(this.inkFolder(kind), `${id}.png`), png, { mode: 0o600 });
    return id;
  }

  removeSignature(id: string, kind: InkKind = 'signature'): void {
    if (!/^[0-9a-f-]{36}$/.test(id)) throw new Error('That signature does not exist.');
    rmSync(path.join(this.inkFolder(kind), `${id}.png`), { force: true });
  }

  // Settings

  get settings(): Settings {
    try {
      const saved = JSON.parse(readFileSync(this.settingsFile, 'utf8')) as Partial<Settings>;
      return {
        appearance: saved.appearance === 'light' || saved.appearance === 'dark' ? saved.appearance : 'system',
        welcomed: saved.welcomed === true,
        autoUpdate: saved.autoUpdate !== false,
      };
    } catch {
      return { ...DEFAULTS };
    }
  }

  update(change: Partial<Settings>): Settings {
    const next = { ...this.settings, ...change };
    writeFileSync(this.settingsFile, JSON.stringify(next, null, 2));
    return next;
  }
}
