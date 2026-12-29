// The window's typed view of the app side (commands in src-tauri/src/commands.rs), over bridge.ts. Make Searchable
// stays in the window (ocr.ts).
import { bridge } from './bridge.ts';
import { Recognizer, appFiles } from './ocr.ts';
import type { Shortcut } from './shortcuts.ts';
import type { InkKind, OcrWord, PartExtension, RecentFile, RecoveryRecord, SaveResult, Settings, UpdateState } from './types.ts';

export type { InkKind, RecentFile, RecoveryRecord, Settings, UpdateState };

/** Save did not write: another app changed the file since it was read (`changed`), or it can't be reached (`missing`). */
export class SaveConflict extends Error {
  readonly reason: 'changed' | 'missing';
  constructor(reason: 'changed' | 'missing', file: string) {
    const name = file.replace(/^.*[\\/]/, '');
    super(reason === 'changed' ? `“${name}” was changed outside PDFoundry` : `“${name}” can’t be reached right now.`);
    this.reason = reason;
  }
}
export type { OcrWord };

export type AppInfo = {
  version: string;
  platform: 'darwin' | 'win32' | 'linux';
  packaged: boolean;
  settings: Settings;
  update: UpdateState;
  canUpdate: boolean;
  dark: boolean;
  /** The menu's shortcuts the window must pass on: Windows only (shortcuts.ts). */
  shortcuts: Shortcut[];
  selfTest: string | null;
  shots: string | null;
};
/** `document`: the commands that need an open document. */
export type MenuState = { document: boolean; save: boolean; undo: boolean; redo: boolean; contents: boolean };
export type Opened = { opened: string[]; errors: string[] };
export type PickedPdf = { path: string; name: string; bytes: Uint8Array };
/** `file`: its whole name, to say which one could not be read. */
export type PickedImage = { name: string; file: string; type: 'png' | 'jpeg'; bytes: Uint8Array };
export type LinkName = 'website' | 'privacy' | 'help' | 'feedback' | 'releases' | 'license' | 'source';

export const api = {
  info: (): Promise<AppInfo> => bridge.call('info'),
  open: (link: LinkName): Promise<void> => bridge.call('open', link),
  /** Opens a web or mail address from a document in the system's browser or mail app (http, https and mailto only). */
  openLink: (address: string): Promise<void> => bridge.call('openLink', address),
  /** Puts plain text on the clipboard (About's version number). */
  copyText: (text: string): Promise<void> => bridge.call('copyText', text),
  setAppearance: (appearance: Settings['appearance']): Promise<Settings> => bridge.call('setAppearance', appearance),
  /** The sidebar with only its icons, also at the next start. */
  setNarrowSidebar: (narrow: boolean): Promise<Settings> => bridge.call('setNarrowSidebar', narrow),

  recent: (): Promise<RecentFile[]> => bridge.call('recent'),
  openDialog: (): Promise<Opened> => bridge.call('openDialog'),
  read: async (file: string): Promise<Uint8Array> => new Uint8Array(await bridge.call('read', file)),
  /** Reads a file to edit it: the main process keeps its baseline, so a later Save can tell whether it changed. */
  openDocument: async (file: string): Promise<Uint8Array> => new Uint8Array(await bridge.call('openDocument', file)),
  /** Writes over the file, unless it changed since it was opened: then throws SaveConflict. `replace`: write anyway. */
  save: async (file: string, bytes: Uint8Array, replace = false): Promise<void> => {
    const result = (await bridge.call('save', file, bytes, replace)) as SaveResult | undefined;
    if (result && 'conflict' in result) throw new SaveConflict(result.conflict, file);
  },
  /** Asks where to save, writes the file and returns its path; null when the user cancels. */
  /** `keep`: files the new one must not replace (its sources, the open document). */
  saveAs: (suggested: string, bytes: Uint8Array, beside?: string, keep: string[] = []): Promise<string | null> => bridge.call('saveAs', suggested, bytes, beside, keep),
  /** Extract Pages: asks for one PDF and reads it once, without listing it as recent. Null when cancelled. */
  pickPdf: async (title?: string): Promise<PickedPdf | null> => {
    const picked = await bridge.call('pickPdf', title);
    return picked ? { ...picked, bytes: new Uint8Array(picked.bytes) } : null;
  },
  /** Asks for the folder new files go into. Only a folder picked here can be written to. Null when cancelled. */
  pickFolder: (heading: string): Promise<string | null> => bridge.call('pickFolder', heading),
  partsExisting: (folder: string, names: string[], extension: PartExtension = 'pdf'): Promise<string[]> => bridge.call('partsExisting', folder, names, extension),
  saveParts: (folder: string, parts: { name: string; bytes: Uint8Array }[], keepBoth: boolean, keep: string[] = [], extension: PartExtension = 'pdf'): Promise<string[]> =>
    bridge.call('saveParts', folder, parts, keepBoth, keep, extension),
  forget: (file: string): Promise<void> => bridge.call('forget', file),
  pin: (file: string): Promise<void> => bridge.call('pin', file),
  unpin: (file: string): Promise<void> => bridge.call('unpin', file),
  /** Keeps the open document's unsaved bytes for a crash (never those of a document opened with a password). */
  writeRecovery: (file: string, bytes: Uint8Array): Promise<void> => bridge.call('writeRecovery', file, bytes),
  recoveries: (): Promise<RecoveryRecord[]> => bridge.call('recoveries'),
  /** This run's kept changes of `file` are no longer needed (saved elsewhere, given up, or none left). */
  dropRecovery: (file: string): Promise<void> => bridge.call('dropRecovery', file),
  recover: async (id: string): Promise<{ path: string; bytes: Uint8Array; missing: boolean }> => {
    const found = await bridge.call('recover', id);
    return { ...found, bytes: new Uint8Array(found.bytes) };
  },
  discardRecovery: (id: string): Promise<void> => bridge.call('discardRecovery', id),
  /** Keeps the page a listed file was last read at (0 = the first). */
  setPage: (file: string, page: number): Promise<void> => bridge.call('setPage', file, page),
  clearRecent: (): Promise<void> => bridge.call('clearRecent'),
  reveal: (file: string): Promise<void> => bridge.call('reveal', file),
  /** `failed`: the names of those that could not be read. Both are empty when cancelled. */
  pickImages: (): Promise<{ images: PickedImage[]; failed: string[] }> => bridge.call('pickImages'),
  /** Signatures and initials from a picture: one PNG, JPEG or WebP, read once. Null when cancelled. */
  pickSignatureImage: async (): Promise<{ name: string; bytes: Uint8Array } | null> => {
    const picked = await bridge.call('pickSignatureImage');
    return picked ? { name: picked.name, bytes: new Uint8Array(picked.bytes) } : null;
  },
  setDocument: (file: string | null, edited: boolean, redactions = 0): Promise<void> => bridge.call('setDocument', file, edited, redactions),
  /** Which commands of the menu bar can be chosen now. */
  setMenu: (available: MenuState): Promise<void> => bridge.call('setMenu', available),
  /** A shortcut of the menu bar was pressed here: does what choosing its item does. */
  shortcut: (id: string): Promise<void> => bridge.call('shortcut', id),
  /** Closes the window (asking again about unsaved changes, as closing it does). */
  closeWindow: (): Promise<void> => bridge.call('closeWindow'),
  /** Make Searchable: the words on one page drawn as a PNG (recognised in a worker of this window, offline). */
  ocrPage: (png: Uint8Array): Promise<OcrWord[]> => recognizer().read(png),
  /** Stops a page being read (it then fails) and frees the recogniser's memory. */
  ocrStop: (): Promise<void> => ocr?.stop() ?? Promise.resolve(),
  closeNow: (): Promise<void> => bridge.call('closeNow'),
  /** The window stays after the close question (its save or redaction step did not happen). */
  closeCancelled: (): Promise<void> => bridge.call('closeCancelled'),

  /** Saved signatures, or saved initials (kept apart). */
  signatures: async (kind: InkKind = 'signature'): Promise<{ id: string; png: Uint8Array }[]> =>
    ((await bridge.call('signatures', kind)) as { id: string; png: Uint8Array }[]).map((s) => ({ id: s.id, png: new Uint8Array(s.png) })),
  addSignature: (png: Uint8Array, kind: InkKind = 'signature'): Promise<string> => bridge.call('addSignature', png, kind),
  removeSignature: (id: string, kind: InkKind = 'signature'): Promise<void> => bridge.call('removeSignature', id, kind),

  setAutoUpdate: (on: boolean): Promise<Settings> => bridge.call('setAutoUpdate', on),
  checkForUpdates: (): Promise<void> => bridge.call('checkForUpdates'),
  installUpdate: (): Promise<void> => bridge.call('installUpdate'),

  on: bridge.on,
  ready: bridge.ready,
};

/** Make Searchable's engine: made the first time it is used, with the app's own files only (src/ui/ocr.ts). */
let ocr: Recognizer | null = null;
const recognizer = (): Recognizer => (ocr ??= new Recognizer(appFiles(location.href), location.href));

/** A file's name without its folder and without ".pdf". */
export function title(file: string): string {
  return file.replace(/^.*[\\/]/, '').replace(/\.pdf$/i, '');
}

/** "Show in Finder" on macOS, "Show in Explorer" on Windows, "Show in folder" elsewhere. */
export function revealLabel(): string {
  const platform = document.documentElement.dataset.platform;
  return platform === 'darwin' ? 'Show in Finder' : platform === 'win32' ? 'Show in Explorer' : 'Show in folder';
}
