// What the window and the app side (src-tauri) agree on: the shapes of the answers to the window's calls.
import type { PageRect } from '../core/geometry.ts';

/** `pin`: its place among the pinned files (0 = pinned first), or -1 when it is not pinned. `page`: the page it was last read at (0 = the first). */
export type RecentFile = { path: string; name: string; folder: string; size: number; modified: number; opened: number; pin: number; page: number };
/** What Save did: written, or not written because the file changed since it was read (or can't be reached now). */
export type SaveResult = { saved: true } | { conflict: 'changed' | 'missing' };
/** Unsaved changes kept from an earlier run (the app data folder's Recovery). */
export type RecoveryRecord = { id: string; path: string; name: string; time: number };
/** `autoUpdate`: look for a new version once a day and download it (off: only when the user asks). `narrowSidebar`: only its icons. */
export type Settings = { appearance: 'system' | 'light' | 'dark'; welcomed: boolean; autoUpdate: boolean; narrowSidebar: boolean };
/** Saved signatures and saved initials are kept apart, the same way. */
export type InkKind = 'signature' | 'initials';
/** What Split and Export as Images may write into a picked folder. */
export type PartExtension = 'pdf' | 'png' | 'jpg';

export type UpdateState =
  | { state: 'idle' | 'checking' }
  /** up to date; `checkedAt` changes on every check so a manual check is visibly acknowledged */
  | { state: 'none'; checkedAt: number }
  | { state: 'downloading' | 'ready'; version: string; percent?: number }
  /** newer version, but this build can't install it (development run, .deb): link to the release page */
  | { state: 'available'; version: string; url: string }
  | { state: 'error'; message: string };

/** A recognised word: its text (in reading order) and where it is on the page. `rtl`: Arabic, or another right-to-left script. */
export type OcrWord = { text: string; box: PageRect; rtl: boolean };
