// The reader: one document, shown page by page, with the tools that change it (Markup: highlight, underline and
// strikethrough on selected text, typed text, drawing; Fill & Sign: signatures, initials, text, the date, ✓ and ✗;
// Pages: the organizer), the document's own form fields (filled in place whenever it can be changed),
// search, zoom, printing and undo. The file is opened where it is. Changes are kept in memory until the user
// chooses Save (back to the same file) or Save As; leaving with unsaved changes asks first.
//
// A protected file opened with a password that gives full access is decrypted once: every change, and every Undo
// step, works on the decrypted bytes in memory, and Save and Save As encrypt them again with the same password. The
// password is kept here only while the document is open.
import { SaveConflict, api, revealLabel, title } from './api.ts';
import type { MenuState, RecoveryRecord } from './api.ts';
import { button, choose, confirm, dialog, h, icon, iconButton, message, promptPassword, showMenu, toast, topDialog } from './dom.ts';
import type { MenuItem } from './dom.ts';
import { TEXT_INK, emptyCanvas, fieldListPng, fieldTextPng, isRtl, markPng, paintStrokes, placedFromPng, textImage, toPng } from './images.ts';
import type { Placed, Stroke } from './images.ts';
import { HIGHLIGHT_COLOURS, MARK_RED, SHAPE_COLOURS, SHAPE_NAMES, modeBar } from './modebar.ts';
import type { ShapeTool, TextTool, ToolMode } from './modebar.ts';
import { organizer } from './organizer.ts';
import { alreadyProtected, passwordTitle, protectSheet } from './protect.ts';
import { PasswordNeeded, annotationAt, linkTarget, openPdf, pageLinks, pageSizes, renderFormLayer, renderPage, renderTextLayer, search, searchPage, within, sameRadio } from './pdfview.ts';
import { infoSheet } from './info.ts';
import { readOutline } from '../core/outline.ts';
import type { OutlineEntry } from '../core/outline.ts';
import { documentInfo, setDocumentInfo } from '../core/info.ts';
import type { Match, PDFDocumentProxy, PageLink, RenderTask, Size, Widget } from './pdfview.ts';
import { Thumbs } from './thumbs.ts';
import { signatureDialog } from './sign.ts';
import { todayText } from '../core/dates.ts';
import * as pdf from '../core/pdf.ts';
import type { FieldInfo, FieldValue, MarkInfo, PagePoint, PageRect, Rgba, ShapeKind, TextMark, TypedText } from '../core/pdf.ts';
import { joinBoxes } from '../core/rects.ts';
import { redact } from '../core/redaction.ts';
import { addPageNumbers, addWatermark } from '../core/pagestamps.ts';
import { ocrSheet, pageNumbersSheet, watermarkPng, watermarkSheet } from './pagetools.ts';
import { addInvisibleText, pagesWithoutText } from '../core/ocrtext.ts';
import type { TextDirection } from '../core/rects.ts';
import { trimHistory } from '../core/history.ts';

/** Unsaved changes are kept in Recovery this long after the last edit. */
const RECOVERY_DELAY = 2000;
const PENS = [
  { name: 'Black', color: TEXT_INK },
  { name: 'Blue', color: '#1a3fb0' },
  { name: 'Red', color: '#c62828' },
];
/** The sizes typed text can have, in points, and the one it starts with. */
const TEXT_SIZES = [8, 10, 12, 14, 18, 24, 36];
const TEXT_SIZE = 12;
/** The height ✓ and ✗ start with, in points. */
const MARK_SIZE = 14;
/** Nothing is placed smaller than this, in points. */
const SMALLEST = 6;
/** How long the printed pages are kept once the window is used again after printing (the print may still be running). */
const PRINT_KEPT = 5 * 60_000;
/** Once scrolling has stopped this long, pages far away are let go and the page is remembered. */
const SCROLL_REST = 250;
/** Pages further than this from what is shown (in CSS pixels, or two windows if that is more) are let go. */
const FAR = 2000;
/** Draw's highlighter pen: the freehand marker of earlier versions. */
const MARKER = { name: 'Highlighter', color: '#ffe14d' };
const NO_TEXT = 'This page has no text to mark up. Use Draw instead.';
const MARK_HINTS: Record<TextMark, string> = {
  highlight: 'Select text to highlight it.',
  underline: 'Select text to underline it.',
  strikethrough: 'Select text to strike it through.',
};

/** A drawing in progress. `marker`: the highlighter pen is the one in use. */
/** `order`: the page of each stroke, in the order they were drawn. */
type Ink = { marker: boolean; color: string; strokes: Map<number, Stroke[]>; order: number[] };
/** `typed`: the item is typed text, `points` wide as it was made (its size follows when it is resized). */
/** The rows of a dropdown or list as the form shows them. */
type Choices = { list: boolean; rows: { text: string; chosen: boolean }[] };
type Placement = { item: Placed; page: number; x: number; y: number; width: number; box: HTMLElement; typed?: TypedText; points: number };

export type ReaderHost = {
  back: () => void;
  opened: (file: string) => void;
  /** A file is being read to be opened ('': no longer). */
  opening: (file: string) => void;
  /** The open document, or what can be done with it (Save, Undo, Contents), is another than before. */
  changed: () => void;
};

/**
 * A page as it is shown (its content, marks and form fields as saved) at 300 dpi, with `rects` painted solid black,
 * as a PNG (lossless, so it stays crisp). Very large pages are drawn at fewer dots, up to about 16 megapixels.
 */
async function redactedPicture(doc: PDFDocumentProxy, index: number, size: Size, rects: PageRect[]): Promise<Uint8Array> {
  const canvas = document.createElement('canvas');
  await (await renderPage(doc, index, canvas, (size.width * 300) / 72, 1)).promise;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = '#000000';
  for (const r of rects) {
    // Rounded outwards, so no sliver of what is under the edge stays.
    const left = Math.floor(r.x * canvas.width);
    const top = Math.floor(r.y * canvas.height);
    ctx.fillRect(left, top, Math.ceil((r.x + r.width) * canvas.width) - left, Math.ceil((r.y + r.height) * canvas.height) - top);
  }
  return toPng(canvas).finally(() => emptyCanvas(canvas));
}

/** `rect` moved by (dx, dy), kept on the page. */
function moved(rect: PageRect, dx: number, dy: number): PageRect {
  return { ...rect, x: Math.min(1 - rect.width, Math.max(0, rect.x + dx)), y: Math.min(1 - rect.height, Math.max(0, rect.y + dy)) };
}

/**
 * `rect` resized by dragging one corner (nw, ne, sw, se) by (dx, dy), kept on the page and at least `min` wide.
 * `keep`: the proportions stay as they are, and the size follows the larger of the two movements.
 */
function resized(rect: PageRect, corner: string, dx: number, dy: number, keep: boolean, min = 0.01): PageRect {
  let left = rect.x, top = rect.y, right = rect.x + rect.width, bottom = rect.y + rect.height;
  const [west, north] = [corner.includes('w'), corner.includes('n')];
  if (keep) {
    const ratio = rect.height / rect.width;
    const sideways = west ? -dx : dx;
    const upDown = (north ? -dy : dy) / ratio; // as a change of the width, to compare like with like
    const room = Math.min(west ? right : 1 - left, (north ? bottom : 1 - top) / ratio);
    const width = Math.max(min, Math.min(room, rect.width + (Math.abs(sideways) >= Math.abs(upDown) ? sideways : upDown)));
    // The corner opposite the one dragged stays where it is.
    return { x: west ? right - width : left, y: north ? bottom - width * ratio : top, width, height: width * ratio };
  }
  if (west) left = Math.min(right - min, Math.max(0, left + dx));
  else right = Math.max(left + min, Math.min(1, right + dx));
  if (north) top = Math.min(bottom - min, Math.max(0, top + dy));
  else bottom = Math.max(top + min, Math.min(1, bottom + dy));
  return { x: left, y: top, width: right - left, height: bottom - top };
}

export class Reader {
  readonly el = h('section.view.reader', { 'aria-label': 'Document' });
  /** The open file's full path; empty when nothing is open. */
  file = '';
  private bytes: Uint8Array = new Uint8Array();
  /** The bytes as they are on disk. The document has unsaved changes whenever `bytes` is something else. */
  private savedBytes: Uint8Array = this.bytes;
  /** The password of a protected document that was unlocked with full access. Every write is encrypted with it. */
  private password: string | null = null;
  private doc: PDFDocumentProxy | null = null;
  private sizes: Size[] = [];
  private editable = true;
  private undoStack: Uint8Array[] = [];
  /** Versions taken back by Undo, for Redo. Any new change clears it. */
  private redoStack: Uint8Array[] = [];
  /** The document's outline (Contents); empty when it has none. */
  private outline: OutlineEntry[] = [];
  private recoveryTimer: ReturnType<typeof setTimeout> | undefined;
  /** Unsaved bytes of the open document were kept in Recovery (or recovered) in this run. */
  private kept = false;
  /**
   * A field change is written into `bytes` without redrawing the pages (the inputs already show it), so the open
   * pdf.js document is older than `bytes` until the next redraw. Printing and the organizer redraw first.
   */
  private stale = false;
  /** Field changes, applied one after another in the order they were made. */
  private fieldWork: Promise<void> = Promise.resolve();
  /** A form field has been typed in and not yet left: its value is only in the input so far. */
  private typing = false;
  /** That field. A redraw can take it off the page, and WebKit then sends no event for leaving it. */
  private typingIn: HTMLElement | null = null;
  /** Field changes queued or being written. Until they are done the document counts as changed. */
  private pendingFields = 0;
  /** Opened with an owner password that is not the open password: the next save sets the open password to it. */
  private passwordNote = false;
  // The field behind each input on screen, and the document it was drawn from. Kept with the input itself, so that
  // typing also counts in the moment before a page is drawn again.
  private readonly inputs = new WeakMap<Element, { widget: Widget; doc: PDFDocumentProxy }>();
  /** The document's signature fields (drawn over the page as "Sign here" boxes). */
  private signatureFields: Promise<FieldInfo[]> | null = null;
  /** A share of the page's size in points, or fitted: the widest page to the window's width, or the whole page. */
  private zoom: number | 'fit' | 'page' = 'fit';
  private scale = 1;
  private busy = false;
  /** Changes with every document that is opened or closed: what was begun for one must not be applied to another. */
  private session = 0;
  /** The version of the open document the user agreed to leave (saved, given up, or without changes). */
  private left: Uint8Array | null = null;
  /** Removes the pages prepared for the last print. */
  private releasePrint: (() => void) | null = null;
  private ink: Ink | null = null;
  private placement: Placement | null = null;
  /** The bar's mode. The reader always opens in the reading bar, and stays in a mode until its close button. */
  toolMode: ToolMode = 'none';
  /** Highlight, Underline or Strikethrough waiting for the user to select text (Markup only). */
  private textTool: TextTool | null = null;
  /** Markup › Shapes: each drag on a page draws one. */
  private shapeTool: ShapeTool | null = null;
  /** The colour shapes are drawn in (kept when another shape is picked). */
  private shapeColour: Rgba = SHAPE_COLOURS[0].rgba;
  /** Markup › Comment: a click on a page places a comment there. */
  private commentTool = false;
  /** Markup › Redact: drags on a page (or selected text) mark areas to redact. */
  private redactTool = false;
  /** Ends the drag of a shape or an area under way, with nothing added. */
  private cancelDrag: (() => void) | null = null;
  /**
   * Areas marked for redaction and not yet applied, per page. Held here only, never written to the file: Apply turns
   * them into a redaction (one change), and leaving asks about them.
   */
  private pending = new Map<number, PageRect[]>();
  /** The mark selected on a page (to move, resize or delete it), and the box drawn around it. */
  private selected: { page: number; mark: MarkInfo; box: HTMLElement } | null = null;
  /** A move of the selected mark is being written; `nextMove` is the latest place asked for meanwhile. */
  private moving = false;
  private nextMove: PageRect | null = null;
  /** The selected mark as it was before the moves now being written (put back when they fail). */
  private moveFrom: MarkInfo | null = null;
  private matches: Match[] = [];
  /** The match Next and Previous are at, or -1. */
  private matchAt = -1;
  /** Counts searches: one that is no longer the latest draws nothing. */
  private searches = 0;
  private findTimer: ReturnType<typeof setTimeout> | undefined;
  private observer: IntersectionObserver | null = null;
  /** The pages drawn or being drawn. A page's newer drawing takes the place of an older one, which is stopped. */
  private readonly paints = new Map<HTMLElement, { task?: RenderTask }>();
  private readonly links = new WeakMap<Element, PageLink>();
  private restTimer: ReturnType<typeof setTimeout> | undefined;
  /** The page the file was last known to be read at. */
  private lastPage = 0;
  /** Where the reader was when another view took its place (nothing has a place or a size while it is hidden). */
  private away: { index: number; offset: number } | null = null;
  private shownWidth = 0;
  private shownHeight = 0;
  /** The height of the bar while its tools show their names, and the room Fit Page last left for the bar. */
  private namedHeight = 0;
  private toolsRoom = 0;
  /** The file being opened. Asking for it again waits for it; asking for another one gives it up. */
  private opening: { file: string; done: Promise<boolean> } | null = null;
  private loads = 0;
  private thumbs: Thumbs | null = null;
  private readonly host: ReaderHost;

  private readonly heading = h('h1.doc-title');
  private readonly edited = h('span.edited', { hidden: true }, 'Edited');
  private readonly locked = h('span.locked', { hidden: true, title: 'Protected with a password', 'aria-label': 'Protected with a password', role: 'img' }, icon('lock', 16));
  private readonly contentsButton = iconButton('contents', 'Contents', () => this.showContents());
  private readonly saveButton = h('button.button.save', { type: 'button', disabled: true, title: document.documentElement.dataset.platform === 'darwin' ? 'Save (⌘S)' : 'Save (Ctrl+S)', onclick: () => void this.save() }, 'Save');
  private readonly counter = h('button.page-counter', { type: 'button', title: 'Go to page', onclick: () => this.goToPage() });
  private readonly zoomLabel: HTMLButtonElement = h('button.zoom-label', {
    type: 'button', title: 'Zoom', 'aria-haspopup': 'menu', onclick: () => showMenu(this.zoomLabel, [
      { label: 'Fit Width', action: () => this.zoomFit() },
      { label: 'Fit Page', action: () => this.zoomPage() },
      { label: 'Actual Size (100%)', action: () => this.zoomActual() },
      'separator',
      { label: 'Zoom in', icon: 'zoomIn', action: () => this.zoomBy(1.2) },
      { label: 'Zoom out', icon: 'zoomOut', action: () => this.zoomBy(1 / 1.2) },
    ]),
  });
  private readonly panelButton = iconButton('panel', 'Page thumbnails', () => this.toggleThumbnails());
  private readonly panel = h('nav.page-panel', { 'aria-label': 'Page thumbnails', hidden: true });
  private readonly notice = h('div.notice', { hidden: true });
  private readonly findBar = h('div.find-bar', { hidden: true });
  private readonly scroller = h('div.pages', { tabIndex: 0, 'aria-label': 'Pages' });
  private readonly dock = h('div.dock', { role: 'toolbar', 'aria-label': 'Editing tools' });
  private readonly dockNote = h('div.dock-note', { role: 'status', hidden: true });

  constructor(host: ReaderHost) {
    this.host = host;
    const more = iconButton('more', 'More', () => showMenu(more, this.moreMenu()));
    const dockArea = h('div.dock-area', this.dockNote, this.dock);
    this.el.append(
      h('header.reader-bar',
        iconButton('back', 'Close document', () => void this.close()),
        this.heading,
        this.locked,
        this.edited,
        this.counter,
        this.panelButton,
        h('span.spacer'),
        this.contentsButton,
        iconButton('search', 'Search in document', () => this.toggleFind()),
        iconButton('zoomOut', 'Zoom out', () => this.zoomBy(1 / 1.2), 'zoom-step'),
        this.zoomLabel,
        iconButton('zoomIn', 'Zoom in', () => this.zoomBy(1.2), 'zoom-step'),
        iconButton('pages', 'Organize pages', () => this.organize()),
        this.saveButton,
        more,
      ),
      this.findBar,
      this.notice,
      h('div.reader-body', this.panel, this.scroller),
      dockArea,
    );
    this.panelButton.setAttribute('aria-pressed', 'false');
    this.scroller.addEventListener('scroll', () => {
      this.updateCounter();
      this.rest();
    }, { passive: true });
    this.listenForZoom();
    this.panel.addEventListener('keydown', (e) => this.panelKey(e));
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && !e.defaultPrevented && this.doc && !this.el.hidden && !topDialog()) this.escape(e);
    });
    // With a text tool chosen, letting go of the mouse after selecting text marks it.
    this.scroller.addEventListener('pointerup', (e) => {
      if (this.textTool) setTimeout(() => void this.markSelection(e), 0);
      else if (this.redactTool) setTimeout(() => this.redactSelection(), 0);
    });
    // A form field changed (text when it loses focus, a box when it is ticked, a choice when picked): write it.
    this.scroller.addEventListener('change', (e) => this.fieldChanged(e.target));
    // Typing in a field already counts as a change (the Save button, the window's close question).
    this.scroller.addEventListener('input', (e) => {
      if (!(e.target as HTMLElement)?.closest?.('.annotationLayer')) return;
      this.typingIn = e.target as HTMLElement;
      if (this.typing) return;
      this.typing = true;
      this.report();
    });
    // Leaving a field that was typed in writes it, even when no change event came (a value set by a script, an
    // input method): a change event, when there is one, comes first and has already cleared `typing`.
    this.scroller.addEventListener('focusout', (e) => {
      if (!(e.target as HTMLElement)?.closest?.('.annotationLayer') || !this.typing) return;
      this.fieldChanged(e.target);
    });
    // Pressing a tool must not take away the text selection it is meant for.
    this.dock.addEventListener('mousedown', (e) => e.preventDefault());
    this.contentsButton.hidden = true;
    new ResizeObserver(() => {
      const { clientWidth, clientHeight } = this.scroller;
      if (clientWidth === this.shownWidth && clientHeight === this.shownHeight) return; // only the space after the last page (makeRoom)
      if (this.doc && typeof this.zoom !== 'number' && clientWidth) this.layout(true);
    }).observe(this.scroller);
    new ResizeObserver(() => this.makeRoom(dockArea)).observe(dockArea);
    this.buildFindBar();
  }

  // Opening and closing

  /** Opens `file`. One file is opened at a time: a second click on it changes nothing, another file takes its place. */
  open(file: string): Promise<boolean> {
    if (this.opening?.file === file) return this.opening.done;
    const done = (file === this.file ? Promise.resolve(true) : this.openNow(file)).finally(() => {
      if (this.opening?.done !== done) return;
      this.opening = null;
      this.host.opening('');
    });
    if (file === this.file) this.loads++; // back to the open one: whatever else was on its way is given up
    this.opening = { file, done };
    this.host.opening(file === this.file ? '' : file);
    return done;
  }

  private async openNow(file: string): Promise<boolean> {
    const turn = ++this.loads;
    if (!(await this.leave())) return false;
    // Unsaved changes of this file left by a run that ended before they were saved: asked about first.
    const record = (await api.recoveries()).find((r) => r.path === file);
    if (turn !== this.loads) return false;
    if (record) {
      const answer = await this.askRecovery(record);
      if (answer === 'recover') return this.recover(record);
      if (answer === 'discard') await api.discardRecovery(record.id);
    }
    return this.load(file);
  }

  /**
   * Reads `file` from disk (the main process keeps what it was, for the check before every save) and shows it.
   * `recovered`: unsaved changes kept from a run that ended before they were saved; they are shown as unsaved
   * changes over the file, which itself is not touched.
   */
  private async load(file: string, recovered?: Uint8Array): Promise<boolean> {
    const turn = ++this.loads;
    const outdated = () => turn !== this.loads; // another file was asked for meanwhile
    const known = file === this.file ? this.password : null; // Reload: try the password it was opened with first
    try {
      const bytes = await api.openDocument(file);
      let tried: string | null = null; // the password pdf.js was last given: the one that worked, once it opens
      const doc = await openPdf(bytes, async (wrong) => (tried = outdated() ? null : !wrong && known && tried === null ? known
        : await promptPassword(passwordTitle(file, wrong), 'Password')));
      // Protected: editable only when the password gives full access. Then the document is worked on decrypted.
      // Anything else (a password that only opens it, protection PDFoundry can't undo itself) is shown read-only.
      const access = await pdf.access(bytes, tried);
      const shown = recovered ? await openPdf(recovered) : doc;
      if (recovered) void doc.loadingTask.destroy();
      const sizes = await pageSizes(shown);
      const editable = access.editable && (!recovered || (await pdf.isEditable(recovered)));
      const page = file === this.file ? this.currentPage() : (await api.recent()).find((f) => f.path === file)?.page ?? 0;
      // What was done to the open document while this one was being read is asked about like anything else. From here
      // to the end nothing waits, so no change can come in between.
      while (this.file && (this.busy || this.typing || this.pendingFields || this.pending.size || this.unfinished || this.bytes !== this.left)) {
        if (!outdated() && (await this.leave())) continue;
        void shown.loadingTask.destroy();
        return false;
      }
      if (outdated()) {
        void shown.loadingTask.destroy();
        return false;
      }
      this.reset();
      this.file = file;
      this.bytes = recovered ?? access.bytes;
      this.savedBytes = access.bytes;
      this.password = access.password;
      this.passwordNote = access.changesPassword;
      this.doc = shown;
      this.sizes = sizes;
      this.editable = editable;
      this.kept = !!recovered;
      this.heading.textContent = title(file);
      this.heading.title = file;
      this.showProtection();
      this.zoom = 'fit';
      this.host.opened(file); // on screen first: hidden, the pages would have no size
      this.layout(false);
      if (page > 0) this.scrollToPage(Math.min(page, sizes.length - 1));
      this.lastPage = this.currentPage();
      this.drawDock();
      this.report();
      void this.loadOutline();
      return true;
    } catch (e) {
      if (!(e instanceof PasswordNeeded) && !outdated()) toast(message(e), true);
      return false;
    }
  }

  /**
   * After a run that ended with unsaved changes: asks about each one (Recover / Discard). Recover opens the file
   * with those changes, unsaved; the file itself is not touched.
   */
  async offerRecoveries(): Promise<void> {
    for (const record of await api.recoveries()) {
      const answer = await this.askRecovery(record);
      if (answer === 'discard') await api.discardRecovery(record.id);
      if (answer === 'recover' && (await this.leave())) await this.recover(record);
    }
  }

  /** Recover / Discard for one record. Dismissed: 'later' (the record stays and is asked about again). */
  private askRecovery(record: RecoveryRecord): Promise<'discard' | 'recover' | 'later'> {
    return choose<'discard' | 'recover' | 'later'>(`PDFoundry closed before “${title(record.name)}” was saved.`,
      'Recover opens it with the changes that weren’t saved. The file itself hasn’t been changed.', [
        { label: 'Discard', value: 'discard' },
        { label: 'Recover', value: 'recover', kind: 'primary' },
      ], 'later');
  }

  /**
   * Opens the record's file with its kept changes, unsaved. The first Save compares with the file as it was before
   * the crash, so a file changed since then brings up the conflict dialog. Call after `leave`.
   */
  private async recover(record: RecoveryRecord): Promise<boolean> {
    try {
      const found = await api.recover(record.id);
      if (!found.missing) return await this.load(found.path, found.bytes);
      // The file is gone or damaged: the changes can only become a new file.
      const saved = await api.saveAs(title(record.name), found.bytes);
      if (!saved) return false;
      await api.discardRecovery(record.id);
      return this.load(saved);
    } catch (e) {
      toast(message(e), true);
      return false;
    }
  }

  /** The lock beside the title, and the notice of a protected file that can only be read. */
  private showProtection(): void {
    this.locked.hidden = !this.password;
    this.notice.hidden = this.editable && !this.passwordNote;
    this.notice.replaceChildren(icon('lock', 18), this.editable
      ? 'Saving will set this document’s password to the one you entered.'
      : 'This PDF is protected, so it can be read but not changed.');
  }

  private reset(): void {
    this.rememberPage();
    this.session++;
    this.observer?.disconnect();
    clearTimeout(this.restTimer);
    this.paints.forEach((_, page) => this.release(page));
    this.away = null;
    this.password = null;
    this.passwordNote = false;
    this.typing = false;
    this.stale = false;
    this.signatureFields = null;
    void this.doc?.loadingTask.destroy();
    this.doc = null;
    this.undoStack = [];
    this.redoStack = [];
    this.outline = [];
    this.contentsButton.hidden = true;
    this.ink = null;
    this.placement = null;
    this.toolMode = 'none';
    this.disarm();
    this.selected = null;
    this.pending.clear();
    this.toggleFind(false);
    this.scroller.replaceChildren();
    this.drawPanel();
  }

  /** Closes the document and goes back to the recent files. Asks first when there are unsaved changes. */
  async close(): Promise<boolean> {
    if (!(await this.leave())) return false;
    this.reset();
    this.file = '';
    this.bytes = this.savedBytes = new Uint8Array();
    this.showProtection();
    this.report();
    this.host.back();
    return true;
  }

  // Saving

  get dirty(): boolean {
    return !!this.file && (this.bytes !== this.savedBytes || this.typing || this.pendingFields > 0);
  }

  /** Writes the field being typed in (by leaving it) and waits for every field change to be in `bytes`. */
  private async commitFields(): Promise<void> {
    const active = document.activeElement;
    if (active instanceof HTMLElement && active.closest('.annotationLayer')) {
      active.blur(); // fires its change
    }
    // No event came: the window doesn't have the focus, or a redraw took the field off the page. Write it directly.
    if (this.typing && this.typingIn) this.fieldChanged(this.typingIn);
    await this.fieldWork;
  }

  /** The user is typing in a form field: Undo is the field's own until it is left. */
  get typingInField(): boolean {
    return this.typing;
  }

  /** A drawing, or something being placed, that is not on the page yet. */
  private get unfinished(): boolean {
    return !!this.placement || [...(this.ink?.strokes.values() ?? [])].some((strokes) => strokes.length > 0);
  }

  /** Puts a drawing or an item being placed on the page, as Done and Place do. False when that failed. */
  async finishUnfinished(): Promise<boolean> {
    if (this.unfinished) await (this.ink ? this.saveInk() : this.place());
    return !this.unfinished;
  }

  /** Before something that would end a drawing or a placing: asks whether to keep it. False = stay. */
  private async settleUnfinished(): Promise<boolean> {
    if (!this.unfinished) {
      if (this.ink) this.endInk();
      return true;
    }
    const answer = await choose(this.ink ? 'Keep your drawing?' : 'Keep what you are placing?', 'It isn’t on the page yet.', [
      { label: 'Cancel', value: 'cancel' },
      { label: 'Discard', value: 'discard' },
      { label: 'Keep', value: 'keep', kind: 'primary' },
    ]);
    if (answer === 'keep') return this.finishUnfinished();
    if (answer !== 'discard') return false;
    if (this.ink) this.endInk();
    this.endPlacement();
    return true;
  }

  /** Waits for the change being applied. False, and said so, when it takes long. */
  private async changeDone(): Promise<boolean> {
    if (this.busy) toast('Finishing the last change…');
    await this.idle();
    if (this.busy) toast('PDFoundry is still working on this document. Please try again in a moment.', true);
    return !this.busy;
  }

  /** Shows whether there are unsaved changes, here and in the window's title bar, and keeps them for a crash. */
  report(): void {
    this.edited.hidden = !this.dirty;
    this.saveButton.disabled = !this.dirty;
    this.saveButton.classList.toggle('primary', this.dirty);
    void api.setDocument(this.file || null, this.dirty || this.unfinished, this.pendingCount);
    this.host.changed();
    this.keepForRecovery();
  }

  /**
   * A couple of seconds after the last edit, the unsaved bytes are kept in Recovery (in case PDFoundry ends before
   * they are saved). Never for a document opened with a password: its bytes in memory are decrypted.
   */
  private keepForRecovery(): void {
    clearTimeout(this.recoveryTimer);
    if (!this.dirty || this.password) {
      // Nothing left unsaved (saved, or undone back to the file): what this run kept for it goes. A record left by
      // an earlier run is untouched (the main process only removes its own).
      if (this.kept && this.file && !this.dirty) {
        this.kept = false;
        void api.dropRecovery(this.file).catch(() => {});
      }
      return;
    }
    const file = this.file;
    this.recoveryTimer = setTimeout(() => {
      if (!this.dirty || this.password || this.file !== file) return;
      this.kept = true;
      void api.writeRecovery(file, this.bytes).catch(() => {});
    }, RECOVERY_DELAY);
  }

  /** Before closing or opening something else: with unsaved changes, asks whether to save them. False = stay. */
  private async leave(): Promise<boolean> {
    if (!this.file) return true;
    if (!(await this.changeDone())) return false;
    await this.commitFields();
    if (!(await this.settleUnfinished()) || !(await this.settleRedactions())) return false;
    if (this.dirty && !(await this.askToSave())) return false;
    this.left = this.bytes;
    this.typing = false;
    return true;
  }

  /** The save question. False = stay. */
  private async askToSave(): Promise<boolean> {
    const answer = await choose(`Save the changes to “${title(this.file)}”?`, 'Your changes will be lost if you don’t save them.', [
      { label: 'Cancel', value: 'cancel' },
      { label: 'Don’t Save', value: 'discard' },
      { label: 'Save', value: 'save', kind: 'primary' },
    ]);
    if (answer === 'save') return this.save();
    if (answer === 'discard') {
      clearTimeout(this.recoveryTimer);
      this.kept = false;
      await api.dropRecovery(this.file); // Don't Save: the kept changes go too
    }
    return answer === 'discard';
  }

  /** Writes the changes back to the file that was opened. Returns false when it could not be saved. */
  async save(): Promise<boolean> {
    await this.commitFields(); // the field being typed in (Ctrl+S, the close question) is written first
    if (!this.file || !(await this.changeDone())) return false;
    if (!(await this.settleRedactions())) return false; // never a file saved with areas the user meant to remove
    if (!this.dirty) return true;
    if (this.ink || this.placement) {
      toast('Finish what you are placing or drawing first.', true);
      return false;
    }
    const { bytes, session, file } = this;
    try {
      if (!(await this.writeSource(file, await this.encrypted(bytes)))) return false;
      if (session !== this.session) return true; // written; another document is open now
      this.savedBytes = bytes;
      this.passwordNote = false; // done: the file now opens with the password that was entered
      this.showProtection();
      this.report();
      toast('Saved.');
      return true;
    } catch (e) {
      toast(message(e), true);
      return false;
    }
  }

  /**
   * Writes `disk` over `file` (the open one), unless another app changed (or removed) it since it was read: then nothing is
   * written and the user chooses. Save a Copy (the default) writes it as a new file and continues there; Reload
   * drops the edits and opens the changed file; Replace writes over the other version; Cancel keeps the edits
   * unsaved. True when `disk` was written (to the file or to the copy).
   */
  private async writeSource(file: string, disk: Uint8Array): Promise<boolean> {
    const { session } = this;
    let replace = false;
    for (;;) {
      try {
        await api.save(file, disk, replace);
        return true;
      } catch (e) {
        if (!(e instanceof SaveConflict)) throw e;
        const name = title(file);
        const answer = e.reason === 'missing'
          ? await choose(`“${name}” can’t be reached right now.`, 'Your edits haven’t been saved to it.', [
            { label: 'Cancel', value: 'cancel' },
            { label: 'Save a Copy…', value: 'copy', kind: 'primary' },
          ], 'cancel')
          : await choose(`“${name}” was changed outside PDFoundry`, 'Another app or device changed this file after you opened it. Your edits haven’t been saved to it.', [
            { label: 'Cancel', value: 'cancel' },
            { label: 'Replace', value: 'replace', kind: 'danger' },
            { label: 'Reload', value: 'reload' },
            { label: 'Save a Copy…', value: 'copy', kind: 'primary' },
          ], 'cancel');
        if (answer === 'copy') {
          const saved = await api.saveAs(name, disk, file, [file]);
          if (!saved) return false;
          if (session === this.session) this.continueIn(saved);
          return true;
        }
        if (answer === 'reload') {
          if (await confirm('Discard your edits and open the changed file?', 'Your edits will be lost.', 'Reload')) {
            if (this.kept) await api.dropRecovery(file); // the edits are given up
            this.left = this.bytes;
            await this.load(file);
          }
          return false;
        }
        if (answer !== 'replace') return false;
        if (!(await confirm('Replace the other version with yours?', 'The changes made elsewhere will be lost.', 'Replace'))) return false;
        replace = true;
      }
    }
  }

  /** The reader goes on in `file` (written by Save As or Save a Copy); the file it came from is left as it is. */
  private continueIn(file: string): void {
    if (this.kept) void api.dropRecovery(this.file).catch(() => {}); // the changes are saved in the new file
    this.kept = false;
    this.file = file;
    this.heading.textContent = title(file);
    this.heading.title = file;
    void api.setPage(file, this.lastPage).catch(() => {});
    this.host.opened(file);
  }

  /** Saves the document, changes included, as a new file and continues in that file. The original is left as it was. */
  async saveAs(): Promise<boolean> {
    await this.commitFields();
    if (!this.file || !(await this.changeDone())) return false;
    if (!(await this.settleRedactions())) return false;
    if (this.ink || this.placement) {
      toast('Finish what you are placing or drawing first.', true);
      return false;
    }
    const { bytes, session, file } = this;
    try {
      const saved = await api.saveAs(title(file), await this.encrypted(bytes), file);
      if (!saved) return false;
      if (session !== this.session) return true;
      this.continueIn(saved);
      this.savedBytes = bytes;
      this.passwordNote = false;
      this.showProtection();
      this.report();
      toast('Saved.');
      return true;
    } catch (e) {
      toast(message(e), true);
      return false;
    }
  }

  /** What goes to disk: the bytes encrypted with the document's password, when it has one. */
  private encrypted(bytes: Uint8Array): Promise<Uint8Array> {
    return this.password ? pdf.protect(bytes, this.password) : Promise.resolve(bytes);
  }

  // Passwords (More › Protect with Password / Remove Password, and Tools › Password-protect on the open document)

  /** The open document's password, when `file` is that document and it is protected; otherwise null. */
  passwordFor(file: string): string | null {
    return file && file === this.file ? this.password : null;
  }

  /**
   * Protects the open file with a new password, in place. With unsaved changes it asks first, because protecting
   * writes the file (Save and Protect). From then on every save is encrypted with this password.
   */
  async protectWithPassword(): Promise<boolean> {
    await this.commitFields();
    if (!this.file || this.busy) return false;
    if (!(await this.settleRedactions())) return false;
    if (this.password || (await pdf.isProtected(this.bytes))) {
      alreadyProtected(this.file);
      return false;
    }
    if (!this.editable) {
      toast('This PDF can’t be changed by PDFoundry.', true);
      return false;
    }
    if (this.ink || this.placement) {
      toast('Finish what you are placing or drawing first.', true);
      return false;
    }
    if (this.dirty) {
      const answer = await choose(`Save the changes to “${title(this.file)}” first?`, 'Protecting saves the file, with your changes.', [
        { label: 'Cancel', value: 'cancel' },
        { label: 'Save and Protect', value: 'save', kind: 'primary' },
      ]);
      if (answer !== 'save') return false;
    }
    const { session, file } = this;
    const password = await protectSheet(file);
    if (!password || session !== this.session) return false;
    const bytes = this.bytes;
    try {
      if (!(await this.writeSource(file, await pdf.protect(bytes, password)))) return false;
      if (session !== this.session) return true;
      this.password = password;
      this.savedBytes = bytes;
      this.passwordNote = false;
      this.showProtection();
      this.report();
      toast(`“${title(this.file)}” is now protected with a password.`);
      return true;
    } catch (e) {
      toast(message(e), true);
      return false;
    }
  }

  /** Takes the password off: the file is written without encryption (with any unsaved changes), after asking. */
  async removePassword(): Promise<boolean> {
    await this.commitFields();
    if (!this.file || this.busy || !this.password) return false;
    if (!(await this.settleRedactions())) return false;
    if (this.ink || this.placement) {
      toast('Finish what you are placing or drawing first.', true);
      return false;
    }
    const { session, file } = this;
    const ok = await confirm(`Remove the password from “${title(this.file)}”?`,
      `Anyone who has the file will be able to open it.${this.dirty ? ' Your unsaved changes are saved too.' : ''}`, 'Remove Password');
    if (!ok || session !== this.session) return false;
    const bytes = this.bytes;
    try {
      if (!(await this.writeSource(file, bytes))) return false;
      if (session !== this.session) return true;
      this.password = null;
      this.savedBytes = bytes;
      this.passwordNote = false;
      this.showProtection();
      this.report();
      toast('The password was removed.');
      return true;
    } catch (e) {
      toast(message(e), true);
      return false;
    }
  }

  // Layout and rendering

  private pageEls(): HTMLElement[] {
    return [...this.scroller.querySelectorAll<HTMLElement>('.page')];
  }

  /** Builds (or resizes) the page boxes. Pages are drawn only when they scroll into view. */
  private layout(keepPosition: boolean): void {
    if (!this.doc) return;
    const anchor = keepPosition ? this.position() : null;
    this.shownWidth = this.scroller.clientWidth || this.shownWidth;
    this.shownHeight = this.scroller.clientHeight;
    const available = Math.max(200, this.shownWidth - 64);
    const widest = this.sizes.reduce((most, s) => Math.max(most, s.width), 1);
    if (this.zoom === 'fit') this.scale = Math.min(available / widest, 1.6);
    else if (this.zoom === 'page') {
      const size = this.sizes[Math.min(anchor ? this.currentPage() : 0, this.sizes.length - 1)];
      this.toolsRoom = this.roomForTools();
      this.scale = Math.max(0.1, Math.min(available / size.width, (this.scroller.clientHeight - 16 - this.toolsRoom) / size.height, 1.6));
    } else this.scale = this.zoom;
    this.zoomLabel.textContent = `${Math.round(this.scale * 100)}%`;

    this.observer?.disconnect();
    this.observer = new IntersectionObserver((entries) => {
      for (const entry of entries) if (entry.isIntersecting) void this.paint(entry.target as HTMLElement);
    }, { root: this.scroller, rootMargin: '600px 0px' });

    const existing = this.pageEls();
    const reuse = existing.length === this.sizes.length;
    if (!reuse) {
      this.paints.forEach((_, page) => this.release(page));
      this.scroller.replaceChildren();
    }
    this.sizes.forEach((size, index) => {
      const page = reuse ? existing[index] : h('div.page', { dataset: { index: String(index) }, 'aria-label': `Page ${index + 1}` }, h('canvas.sheet'));
      page.style.width = `${Math.round(size.width * this.scale)}px`;
      page.style.height = `${Math.round(size.height * this.scale)}px`;
      // The text and form layers are sized by this. A page out of view keeps them until it is drawn again: with the old
      // size they would stick out of a page that became smaller.
      page.style.setProperty('--total-scale-factor', String(Math.round(size.width * this.scale) / size.width));
      delete page.dataset.painted;
      if (!reuse) {
        this.scroller.append(page);
        page.addEventListener('pointerdown', (e) => this.pagePointerDown(e, index));
        page.addEventListener('click', (e) => void this.pageClick(e, index));
      }
      this.observer!.observe(page);
    });
    if (anchor) this.restore(anchor);
    this.updateCounter();
    if (!reuse) this.drawMatches();
    this.drawPending();
    this.redrawInk();
    this.rest();
  }

  /** How much of the bottom of the pages `tools` (the bar, or the bar with its note) covers, with some room above it. */
  private covered(tools: HTMLElement): number {
    return tools.offsetHeight ? this.scroller.getBoundingClientRect().bottom - tools.getBoundingClientRect().top + 12 : 0;
  }

  /**
   * The room Fit Page leaves for the bar: as high as the bar is with the names of its tools, also while they are left
   * out. So another mode or tool neither changes the zoom nor draws the page again, which would take away selected text.
   */
  private roomForTools(): number {
    const height = this.dock.getBoundingClientRect().height;
    return height ? Math.round(this.covered(this.dock) + Math.max(0, this.namedHeight - height)) : 16;
  }

  /** The bar changed its size: the end of the document can still be scrolled clear of it, and Fit Page fits above it. */
  private makeRoom(dockArea: HTMLElement): void {
    this.fitDock();
    this.scroller.style.paddingBottom = `${Math.max(120, Math.ceil(this.covered(dockArea)))}px`;
    if (this.doc && this.zoom === 'page' && this.scroller.clientWidth && this.roomForTools() !== this.toolsRoom) this.layout(true);
  }

  private async paint(page: HTMLElement): Promise<void> {
    const key = `${this.scale}`;
    if (!this.doc || page.dataset.painted === key) return;
    page.dataset.painted = key;
    const doc = this.doc;
    this.paints.get(page)?.task?.cancel();
    const job: { task?: RenderTask } = {};
    this.paints.set(page, job);
    const outdated = () => doc !== this.doc || this.paints.get(page) !== job; // drawn again, or let go
    const fresh = h('canvas.sheet');
    try {
      const index = Number(page.dataset.index);
      // An editable document gets its form fields as inputs; otherwise they are drawn as saved.
      const forms = this.editable ? new Map<string, HTMLCanvasElement>() : undefined;
      job.task = await renderPage(doc, index, fresh, page.clientWidth, undefined, forms);
      if (outdated()) job.task.cancel();
      await job.task.promise;
      if (outdated()) return;
      const old = page.querySelector<HTMLCanvasElement>('canvas.sheet');
      old?.replaceWith(fresh); // swapped in when ready, so a redraw never flashes blank
      if (old) emptyCanvas(old);
      // The selectable text over the picture, sized by the page box's pixels per point.
      const layer = h('div');
      const pixelsPerPoint = page.clientWidth / this.sizes[index].width;
      const pieces = await renderTextLayer(doc, index, layer, pixelsPerPoint);
      // A newer paint of this page (a zoom, a change) may have replaced the picture meanwhile; its own text layer wins.
      if (outdated()) return;
      page.querySelector('.textLayer')?.remove();
      fresh.after(layer);
      page.dataset.text = String(pieces);
      void this.placeMatches(doc, index).catch(() => {});
      if (forms) await this.paintForms(doc, index, page, layer, forms);
      const links = await pageLinks(doc, index);
      if (outdated()) return;
      page.querySelectorAll('.page-link').forEach((el) => el.remove());
      page.append(...links.map((link) => this.linkButton(link)));
    } catch {
      if (!outdated()) delete page.dataset.painted;
    } finally {
      if (!fresh.isConnected) emptyCanvas(fresh); // never shown: a newer drawing took its place
    }
  }

  /** Lets go of a drawn page (its picture and the layers over it); it is drawn again when it comes into view. */
  private release(page: HTMLElement): void {
    this.paints.get(page)?.task?.cancel();
    this.paints.delete(page);
    delete page.dataset.painted;
    page.querySelectorAll('.textLayer, .annotationLayer, .sign-field, .page-link').forEach((el) => el.remove());
    const canvas = page.querySelector<HTMLCanvasElement>('canvas.sheet');
    if (canvas) emptyCanvas(canvas);
    void this.doc?.getPage(Number(page.dataset.index) + 1).then((p) => p.cleanup()).catch(() => {});
  }

  /** After scrolling, zooming or a change: once it is quiet, lets go of pages far away and remembers the page. */
  private rest(): void {
    clearTimeout(this.restTimer);
    this.restTimer = setTimeout(() => {
      if (!this.doc || !this.scroller.clientHeight) return;
      const view = this.scroller.getBoundingClientRect();
      const far = Math.max(FAR, view.height * 2);
      const selection = window.getSelection();
      for (const page of [...this.paints.keys()]) {
        const box = page.getBoundingClientRect();
        // Kept: a page being typed in, and one with selected text (it may still be copied).
        const inUse = page.contains(document.activeElement) || (selection && !selection.isCollapsed && selection.containsNode(page, true));
        if ((box.bottom < view.top - far || box.top > view.bottom + far) && !inUse) this.release(page);
      }
      this.rememberPage();
    }, SCROLL_REST);
  }

  /** Keeps the page being read, so the file opens there next time. Only its number, on this computer. */
  private rememberPage(): void {
    if (!this.file || !this.doc || !this.scroller.clientHeight) return;
    const page = this.currentPage();
    if (page === this.lastPage) return;
    this.lastPage = page;
    void api.setPage(this.file, page).catch(() => {});
  }

  /** Shows the reader, or hides it behind another view and keeps its place. */
  setShown(on: boolean): void {
    if (on !== this.el.hidden) return;
    if (!on) this.away = this.doc ? this.position() : null;
    this.el.hidden = !on;
    if (!on || !this.away) return;
    this.layout(true);
    this.away = null;
  }

  /** The page nearest the top of the view and how far into it we are, to restore after a redraw. */
  private position(): { index: number; offset: number } {
    if (this.away) return this.away;
    const top = this.scroller.scrollTop;
    const els = this.pageEls();
    const index = Math.max(0, els.findIndex((el) => el.offsetTop + el.offsetHeight > top));
    const el = els[index];
    return { index, offset: el ? (top - el.offsetTop) / el.offsetHeight : 0 };
  }

  private restore(at: { index: number; offset: number }): void {
    const el = this.pageEls()[Math.min(at.index, this.sizes.length - 1)];
    if (el) this.scroller.scrollTop = el.offsetTop + at.offset * el.offsetHeight;
  }

  /** The page that fills most of the view. */
  currentPage(): number {
    if (this.away) return Math.min(this.away.index, this.sizes.length - 1);
    const { scrollTop, clientHeight, scrollHeight } = this.scroller;
    if (scrollTop > 0 && scrollTop + clientHeight >= scrollHeight - 1) return Math.max(0, this.sizes.length - 1); // at the very end
    const middle = scrollTop + clientHeight / 2;
    const index = this.pageEls().findIndex((el) => el.offsetTop + el.offsetHeight >= middle);
    return index === -1 ? Math.max(0, this.sizes.length - 1) : index;
  }

  private updateCounter(): void {
    if (!this.sizes.length) return;
    const page = this.currentPage();
    this.counter.textContent = `${page + 1} of ${this.sizes.length}`;
    this.counter.setAttribute('aria-label', `Page ${page + 1} of ${this.sizes.length}. Go to page`);
    this.markPanel(page);
  }

  /** Scrolls to a page: its top, or `y` (0 to 1) of the way down it. */
  scrollToPage(index: number, y: number | null = null): void {
    const el = this.pageEls()[index];
    if (!el) return;
    // A page much lower than the window goes to its middle, so that it is the page being read.
    const room = this.scroller.clientHeight;
    const above = y === null && el.offsetHeight < room / 2 ? (room - el.offsetHeight) / 2 : 16;
    this.scroller.scrollTop = el.offsetTop + (y ?? 0) * el.offsetHeight - above;
  }

  /** View › Next Page and Previous Page. */
  turnPage(by: 1 | -1): void {
    this.scrollToPage(this.currentPage() + by);
  }

  /** The page counter, View › Go to Page: asks for a page's number and goes there. */
  goToPage(): void {
    if (!this.doc) return;
    const count = this.sizes.length;
    const input = h('input', { type: 'number', min: '1', max: String(count), step: '1', value: String(this.currentPage() + 1), 'aria-label': 'Page number' });
    const problem = h('p.field-error', { role: 'alert' });
    const go = () => {
      const page = Number(input.value);
      if (!Number.isInteger(page) || page < 1 || page > count) {
        problem.textContent = count === 1 ? 'This document has only page 1.' : `Enter a page number from 1 to ${count}.`;
        return input.select();
      }
      d.close();
      this.scrollToPage(page - 1);
    };
    input.addEventListener('input', () => (problem.textContent = ''));
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') go();
    });
    const d = dialog('Go to Page', [h('label.go-to-page', input, h('span.hint', `1 to ${count}`)), problem], [button('Cancel', () => d.close()), button('Go', go, 'primary')]);
    input.select();
  }

  /** Zooms by `factor`, keeping what is under `at` (a place in the window; the middle of the pages when not given) where it is. */
  zoomBy(factor: number, at?: { x: number; y: number }): void {
    if (!this.doc || !this.scroller.clientHeight) return;
    const view = this.scroller.getBoundingClientRect();
    const { x, y } = at ?? { x: view.left + view.width / 2, y: view.top + view.height / 2 };
    const els = this.pageEls();
    const page = els.find((el) => el.getBoundingClientRect().bottom >= y) ?? els[els.length - 1];
    const before = page.getBoundingClientRect();
    this.zoom = Math.min(4, Math.max(0.25, this.scale * factor));
    this.layout(true);
    const after = page.getBoundingClientRect();
    this.scroller.scrollLeft += after.left + ((x - before.left) / before.width) * after.width - x;
    this.scroller.scrollTop += after.top + ((y - before.top) / before.height) * after.height - y;
  }

  zoomFit(): void {
    this.setZoom('fit');
  }

  zoomPage(): void {
    if (!this.doc) return;
    const page = this.currentPage();
    this.setZoom('page');
    this.scrollToPage(page);
  }

  zoomActual(): void {
    if (this.doc) this.zoomBy(1 / this.scale);
  }

  private setZoom(zoom: 'fit' | 'page'): void {
    if (!this.doc) return;
    this.zoom = zoom;
    this.layout(true);
  }

  /** Ctrl and the mouse wheel, and a pinch on a trackpad: zoom around the pointer. */
  private listenForZoom(): void {
    let factor = 1;
    let at = { x: 0, y: 0 };
    let waiting = false;
    const zoom = (by: number, e: { clientX: number; clientY: number }) => {
      factor *= by;
      at = { x: e.clientX, y: e.clientY };
      if (waiting) return;
      waiting = true;
      requestAnimationFrame(() => {
        waiting = false;
        const all = factor;
        factor = 1;
        this.zoomBy(all, at);
      });
    };
    // A pinch comes as a wheel turned with Ctrl on Windows and Linux, in small steps; a mouse wheel's are large.
    this.scroller.addEventListener('wheel', (e) => {
      if (!e.ctrlKey) return;
      e.preventDefault();
      const turned = e.deltaMode === WheelEvent.DOM_DELTA_PIXEL ? e.deltaY : e.deltaY * 16;
      zoom(Math.exp(-Math.min(20, Math.max(-20, turned)) / 100), e);
    }, { passive: false });
    // On the Mac it is a gesture of its own, which says how much larger than at its start.
    let last = 1;
    const gesture = (e: Event) => {
      const { scale, clientX, clientY } = e as Event & { scale: number; clientX: number; clientY: number };
      e.preventDefault();
      if (e.type === 'gesturechange' && scale > 0) zoom(scale / last, { clientX, clientY });
      last = e.type === 'gesturechange' && scale > 0 ? scale : 1;
    };
    for (const type of ['gesturestart', 'gesturechange', 'gestureend']) this.scroller.addEventListener(type, gesture);
  }

  // The page panel: small pictures of the pages beside the document

  toggleThumbnails(): void {
    if (!this.doc) return;
    this.panel.hidden = !this.panel.hidden;
    this.panelButton.setAttribute('aria-pressed', String(!this.panel.hidden));
    this.drawPanel();
    this.updateCounter();
  }

  private drawPanel(): void {
    this.thumbs?.close();
    this.thumbs = null;
    if (!this.doc || this.panel.hidden) return this.panel.replaceChildren();
    const thumbs = (this.thumbs = new Thumbs(this.doc, this.panel));
    const at = this.panel.scrollTop;
    this.panel.replaceChildren(...this.sizes.map((size, index) =>
      h('button.panel-page', { type: 'button', tabIndex: -1, 'aria-label': `Page ${index + 1}`, onclick: () => this.scrollToPage(index) },
        thumbs.canvas(index, size, 104, 136), h('span', String(index + 1)))));
    this.panel.scrollTop = at;
  }

  /** Marks the page being read in the panel and keeps it in view. */
  private markPanel(index: number): void {
    const item = this.panel.children[index] as HTMLElement | undefined;
    if (!item || item.hasAttribute('aria-current')) return;
    const before = this.panel.querySelector<HTMLElement>('[aria-current]');
    before?.removeAttribute('aria-current');
    if (before) before.tabIndex = -1;
    item.setAttribute('aria-current', 'page');
    item.tabIndex = 0;
    const { offsetTop: top, offsetHeight: height } = item;
    if (top < this.panel.scrollTop) this.panel.scrollTop = top - 8;
    else if (top + height > this.panel.scrollTop + this.panel.clientHeight) this.panel.scrollTop = top + height + 8 - this.panel.clientHeight;
  }

  /** Up and Down in the panel go from page to page. */
  private panelKey(e: KeyboardEvent): void {
    const by = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    const items = [...this.panel.children] as HTMLElement[];
    const next = by && items[items.indexOf(document.activeElement as HTMLElement) + by];
    if (!next) return;
    e.preventDefault();
    next.focus();
    next.click();
  }

  // Links in the document

  private linkButton(link: PageLink): HTMLElement {
    const el = h('button.page-link', { type: 'button', title: link.url, 'aria-label': link.url ? `Link: ${link.url}` : 'Link to another place in this document' });
    Object.assign(el.style, { left: `${link.rect.x * 100}%`, top: `${link.rect.y * 100}%`, width: `${link.rect.width * 100}%`, height: `${link.rect.height * 100}%` });
    this.links.set(el, link);
    return el;
  }

  /** A link inside the document goes there. A web or mail address is shown in full first; the system opens it. */
  private async followLink(link: PageLink, from: number): Promise<void> {
    const { url } = link;
    if (!url) {
      const { doc } = this;
      const target = doc && (await linkTarget(doc, link, from));
      if (doc !== this.doc) return;
      if (target) this.scrollToPage(target.page, target.y);
      else toast('This link doesn’t lead anywhere in this document.');
      return;
    }
    const d = dialog('Open this link?', [
      h('p.link-address', url),
      h('p', /^mailto:/i.test(url) ? 'It opens in your mail app.' : 'It opens in your web browser.'),
    ], [
      button('Cancel', () => d.close()),
      button('Open', () => {
        d.close();
        void api.openLink(url).catch((e) => toast(message(e), true));
      }, 'primary'),
    ], { light: true });
  }

  // Changing the document

  /** Applies a change and shows the result. Nothing is written to the file until Save. The previous version is kept for Undo. */
  async change(action: (bytes: Uint8Array) => Promise<Uint8Array>, done?: string, quiet = false): Promise<boolean> {
    if (this.busy || !this.doc) return false;
    if (!this.editable) {
      toast('This PDF is protected, so it can only be read.', true);
      return false;
    }
    this.busy = true;
    this.el.classList.add('busy');
    const { session } = this;
    try {
      const before = this.bytes;
      const after = await action(before);
      if (session !== this.session) return false; // for a document that is no longer open
      if (after !== before) {
        if (quiet) {
          this.bytes = after;
          this.stale = true;
        } else if (!(await this.show(after))) return false;
        this.redoStack = []; // a new edit: what was undone can no longer be redone
        this.undoStack.push(before);
        trimHistory(this.undoStack);
      }
      if (done) toast(done);
      return true;
    } catch (e) {
      toast(message(e), true);
      return false;
    } finally {
      this.busy = false;
      this.el.classList.remove('busy');
      this.drawDock();
      this.report();
    }
  }

  /** Reloads the view from new bytes, staying at the same place. False when another document was opened meanwhile. */
  private async show(bytes: Uint8Array): Promise<boolean> {
    const { session } = this;
    const doc = await openPdf(bytes);
    const sizes = await pageSizes(doc);
    if (session !== this.session) {
      void doc.loadingTask.destroy();
      return false;
    }
    void this.doc?.loadingTask.destroy();
    this.bytes = bytes;
    this.doc = doc;
    this.sizes = sizes;
    this.stale = false;
    this.signatureFields = null;
    this.layout(true);
    // Text being typed goes on in the page's new input (paintForms). When its page was replaced, it is written now.
    if (this.typing && this.typingIn && !this.typingIn.isConnected) this.fieldChanged(this.typingIn);
    this.drawPanel();
    this.updateCounter();
    void this.loadOutline();
    void this.find(false); // the matches are where they are now
    return true;
  }

  /** Redraws from `bytes` when field changes were written without a redraw (before printing or organizing). */
  private async fresh(): Promise<void> {
    if (this.stale) await this.show(this.bytes);
  }

  async undo(): Promise<void> {
    await this.commitFields(); // the field being typed in comes first, so Undo takes back the latest step
    if (this.busy || !this.undoStack.length || this.ink || this.placement) return;
    // Areas waiting to be redacted are places on pages as they are now: an older version may have other pages, so
    // they are settled first. Apply is a change of its own, so Undo stops there.
    const redactions = await this.askRedactions();
    if (redactions === 'stay' || redactions === 'applied' || this.busy) return;
    await this.step(this.undoStack, this.redoStack);
  }

  /** Redo: puts back the last version Undo took away. Like any edit it is saved with Save (which checks the file first). */
  async redo(): Promise<void> {
    await this.commitFields(); // typed text is a new edit: then there is nothing left to redo
    if (this.busy || !this.redoStack.length || this.ink || this.placement) return;
    const redactions = await this.askRedactions();
    if (redactions === 'stay' || redactions === 'applied' || this.busy) return;
    await this.step(this.redoStack, this.undoStack);
  }

  /** Shows the last version of `from` and keeps the current one on `to` (Undo: from undo to redo; Redo: back). */
  private async step(from: Uint8Array[], to: Uint8Array[]): Promise<void> {
    this.deselect();
    this.busy = true;
    try {
      const target = from[from.length - 1];
      const current = this.bytes;
      if (!(await this.show(target))) return;
      from.pop();
      to.push(current);
      trimHistory(to, from);
    } catch (e) {
      toast(message(e), true);
    } finally {
      this.busy = false;
      this.drawDock();
      this.report();
    }
  }

  get canUndo(): boolean {
    return this.undoStack.length > 0;
  }

  get canRedo(): boolean {
    return this.redoStack.length > 0;
  }

  /** The commands of the menu bar that would do something now. */
  get available(): MenuState {
    const free = !this.ink && !this.placement;
    return {
      document: !!this.file,
      save: this.dirty || this.pendingCount > 0,
      undo: free && this.canUndo,
      redo: free && this.canRedo,
      contents: this.hasContents,
    };
  }

  get data(): Uint8Array {
    return this.bytes;
  }

  /** The open document's bytes when `file` is it and it has unsaved changes; otherwise null. */
  unsaved(file: string): Uint8Array | null {
    return this.dirty && file === this.file ? this.bytes : null;
  }

  // The dock: the mode bar (modebar.ts), or the controls of the tool in use

  private drawDock(): void {
    this.dock.hidden = !this.doc || !this.editable; // a protected PDF is only read: no tools
    this.dockNote.hidden = true;
    if (this.placement) {
      this.dock.replaceChildren(
        h('span.dock-hint', 'Drag it into place. Drag the corner to resize.'),
        button('Cancel', () => this.endPlacement()),
        button('Place', () => void this.place(), 'primary'),
      );
    } else if (this.ink) {
      const ink = this.ink;
      const choice = (name: string, color: string, marker: boolean) =>
        h('button.swatch', {
          type: 'button', title: name, 'aria-label': name, 'aria-pressed': String(ink.marker === marker && ink.color === color),
          onclick: () => {
            ink.color = color;
            ink.marker = marker;
            this.drawDock();
          },
        }, h('span', { class: marker ? 'colour-marker' : `colour-${name.toLowerCase()}` }));
      const count = [...ink.strokes.values()].reduce((n, s) => n + s.length, 0);
      this.dock.replaceChildren(
        h('span.dock-hint', ink.marker ? 'Drag over what you want to mark.' : 'Draw on the page.'),
        ...PENS.map((pen) => choice(pen.name, pen.color, false)),
        choice(MARKER.name, MARKER.color, true),
        h('button.tool.compact', { type: 'button', disabled: !count, onclick: () => this.removeLastStroke() }, icon('undo', 20), h('span', 'Remove last')),
        button('Cancel', () => this.endInk()),
        h('button.button.primary', { type: 'button', disabled: !count, onclick: () => void this.saveInk() }, 'Done'),
      );
    } else {
      this.dock.replaceChildren(...modeBar(this.toolMode, {
        canUndo: this.undoStack.length > 0,
        canRedo: this.redoStack.length > 0,
        armed: { text: this.textTool, shape: this.shapeTool, comment: this.commentTool, redact: this.redactTool },
        pending: this.pendingCount,
      }, {
        shapes: (anchor) => this.shapesMenu(anchor),
        comment: () => this.armComment(),
        redact: () => this.armRedact(),
        applyRedactions: () => void this.applyRedactions(),
        setMode: (mode) => void this.requestMode(mode),
        highlight: (anchor) => this.highlightMenu(anchor),
        textMark: (mark) => this.chooseTextTool({ mark, rgba: MARK_RED }, true),
        text: () => {
          this.disarm();
          this.textDialog();
        },
        draw: () => this.beginInk(),
        signature: () => this.pickSignature(0.32),
        initials: () => this.pickSignature(0.12, 'initials'),
        date: () => {
          this.disarm();
          this.textDialog({ text: todayText() }, 'Add date');
        },
        mark: (mark) => void this.placeMark(mark),
        pages: () => this.organize(),
        undo: () => void this.undo(),
        redo: () => void this.redo(),
      }));
      const hint = this.textTool ? MARK_HINTS[this.textTool.mark]
        : this.shapeTool ? `Drag on the page to draw ${this.shapeTool.kind === 'ellipse' || this.shapeTool.kind === 'arrow' ? 'an' : 'a'} ${SHAPE_NAMES[this.shapeTool.kind].toLowerCase()}.`
          : this.commentTool ? 'Click the page where the comment goes.'
            : this.redactTool ? 'Drag over what to remove, or select text. Then choose Apply.' : '';
      if (hint) {
        this.dockNote.textContent = hint;
        this.dockNote.hidden = false;
      }
    }
    const free = !this.ink && !this.placement;
    this.el.classList.toggle('inking', !!this.ink);
    this.el.classList.toggle('placing', !!this.placement);
    this.el.classList.toggle('marking', !!this.textTool && free);
    this.el.classList.toggle('picking', (!!this.shapeTool || this.commentTool) && free);
    this.el.classList.toggle('redacting', this.redactTool && free);
    this.scroller.querySelectorAll<HTMLElement>('.sign-field').forEach((field) => (field.inert = this.toolInUse)); // nor with Tab
    this.fitDock();
  }

  /** The tools show their names while all of them fit on one line. */
  private fitDock(): void {
    this.dock.classList.remove('icons');
    const [first, last] = [this.dock.firstElementChild, this.dock.lastElementChild];
    if (!first || !last || !this.dock.clientWidth) return; // not on screen: looked at again when it is
    const named = this.dock.querySelector('.tool-label')?.parentElement;
    if (named) this.namedHeight = named.getBoundingClientRect().height + 2 * parseFloat(getComputedStyle(this.dock).paddingTop);
    this.dock.classList.toggle('icons', last.getBoundingClientRect().top >= first.getBoundingClientRect().bottom);
  }

  /** Switches the bar's mode, first asking about redactions not yet applied when Markup closes. */
  async requestMode(mode: ToolMode): Promise<void> {
    // Nothing waiting: at once, so the bar changes with the click.
    if (mode !== 'markup' && this.pending.size && !(await this.settleRedactions())) return;
    this.setMode(mode);
  }

  /** Switches the bar to a mode (or back to reading with 'none'). */
  setMode(mode: ToolMode): void {
    if (!this.editable && mode !== 'none') return;
    this.toolMode = mode;
    this.disarm();
    this.drawDock();
  }

  /** Puts away whichever Markup tool was waiting for the page (text, shape, comment). */
  private disarm(): void {
    this.cancelDrag?.();
    this.deselect();
    this.textTool = null;
    this.shapeTool = null;
    this.commentTool = false;
    this.redactTool = false;
  }

  /** Escape, step by step: what is being drawn or placed, the selected mark, the tool in use, then the mode. */
  private escape(e: KeyboardEvent): void {
    if ((e.target as HTMLElement | null)?.closest?.('input, textarea, select')) return; // the field's own
    if (this.ink) void this.settleUnfinished();
    else if (this.placement) this.endPlacement();
    else if (this.selected) this.deselect();
    else if (this.toolInUse) {
      this.disarm();
      this.drawDock();
    } else if (this.toolMode !== 'none') void this.requestMode('none');
    else return;
    e.preventDefault();
  }

  /** A tool is waiting for the page, or something is being drawn or placed: clicks and links on the page are its own. */
  private get toolInUse(): boolean {
    return !!(this.ink || this.placement || this.textTool || this.shapeTool || this.commentTool || this.redactTool);
  }

  // Marking selected text (Markup: Highlight, Underline, Strikethrough)

  private highlightMenu(anchor: HTMLElement): void {
    const waiting = this.selectedBoxes(); // the menu may take the selection away; remember it now
    showMenu(anchor, [
      ...HIGHLIGHT_COLOURS.map((colour) => ({
        label: colour.name,
        swatch: colour.css,
        action: () => this.chooseTextTool({ mark: 'highlight', rgba: colour.rgba }, false, waiting),
      })),
      ...(this.textTool?.mark === 'highlight' ? ['separator' as const, { label: 'Stop highlighting', icon: 'close', action: () => { this.disarm(); this.drawDock(); } }] : []),
    ]);
  }

  /**
   * Picks a text tool. Text that is already selected is marked at once; otherwise the tool waits for a selection.
   * `toggle`: choosing the tool that is already waiting puts it away again.
   */
  private chooseTextTool(tool: TextTool, toggle: boolean, waiting = this.selectedBoxes()): void {
    const next = toggle && this.textTool?.mark === tool.mark ? null : tool;
    this.disarm();
    this.deselect();
    this.textTool = next;
    this.drawDock();
    if (this.textTool && waiting.size) void this.applyMark(waiting);
  }

  /** The selected text as boxes on each page (fractions of the page), one box per line. Empty when nothing is selected. */
  private selectedBoxes(): Map<number, pdf.TextRect[]> {
    const found = new Map<number, pdf.TextRect[]>();
    const selection = window.getSelection();
    if (!selection || selection.isCollapsed) return found;
    // Boxes are joined per page and per turn of the text, which comes from the page's rotation plus the span's
    // own (pdf.js sets --rotate on rotated runs); a box's shape says nothing about it.
    const byLine = new Map<string, { index: number; turn: number; boxes: PageRect[] }>();
    const pages = this.pageEls();
    for (let r = 0; r < selection.rangeCount; r++) {
      const range = selection.getRangeAt(r);
      // Only the text itself: a range also reports whole elements it covers (a page, a canvas), which must not count.
      const walker = document.createTreeWalker(range.commonAncestorContainer, NodeFilter.SHOW_TEXT);
      const nodes: Node[] = range.commonAncestorContainer.nodeType === Node.TEXT_NODE ? [range.commonAncestorContainer] : [];
      for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node);
      for (const node of nodes) {
        const layer = node.parentElement?.closest<HTMLElement>('.textLayer');
        const page = layer?.closest<HTMLElement>('.page');
        if (!layer || !page || !range.intersectsNode(node)) continue;
        const index = pages.indexOf(page);
        const degrees = Number(layer.getAttribute('data-main-rotation') || 0) + (parseFloat(node.parentElement!.style.getPropertyValue('--rotate')) || 0);
        const turn = ((Math.round(degrees / 90) % 4) + 4) % 4;
        const key = `${index}:${turn}`;
        const line = byLine.get(key) ?? { index, turn, boxes: [] };
        byLine.set(key, line);
        const part = document.createRange();
        part.selectNodeContents(node);
        if (node === range.startContainer) part.setStart(node, range.startOffset);
        if (node === range.endContainer) part.setEnd(node, range.endOffset);
        const box = page.getBoundingClientRect();
        for (const rect of part.getClientRects()) {
          const x = Math.max(0, (rect.left - box.left) / box.width);
          const y = Math.max(0, (rect.top - box.top) / box.height);
          const right = Math.min(1, (rect.right - box.left) / box.width);
          const bottom = Math.min(1, (rect.bottom - box.top) / box.height);
          if (right > x && bottom > y) line.boxes.push({ x, y, width: right - x, height: bottom - y });
        }
      }
    }
    for (const { index, turn, boxes } of byLine.values()) {
      const direction: TextDirection = turn % 2 ? 'down' : 'across';
      const joined = joinBoxes(boxes, direction).map((box) => ({ ...box, turn }));
      if (joined.length) found.set(index, [...(found.get(index) ?? []), ...joined]);
    }
    return found;
  }

  /** After a selection with a text tool chosen: marks it, or explains why a page without text cannot be marked. */
  private async markSelection(e: PointerEvent): Promise<void> {
    if (!this.textTool || this.ink || this.placement || this.busy) return;
    const boxes = this.selectedBoxes();
    if (boxes.size) return void this.applyMark(boxes);
    const page = (e.target as HTMLElement | null)?.closest?.<HTMLElement>('.page');
    if (page?.dataset.text === '0') toast(NO_TEXT);
  }

  private async applyMark(boxes: Map<number, pdf.TextRect[]>): Promise<void> {
    const tool = this.textTool;
    if (!tool) return;
    window.getSelection()?.removeAllRanges();
    await this.change(async (bytes) => {
      let out = bytes;
      for (const [index, rects] of boxes) out = await pdf.markText(out, index, rects, tool.mark, tool.rgba);
      return out;
    });
  }

  // Drawing (Markup > Draw), with the highlighter pen

  private beginInk(): void {
    if (!this.editable) return;
    this.disarm();
    this.ink = { marker: false, color: PENS[0].color, strokes: new Map(), order: [] };
    this.drawDock();
    this.host.changed();
  }

  private endInk(): void {
    this.ink = null;
    this.scroller.querySelectorAll('canvas.ink').forEach((c) => c.remove());
    this.drawDock();
    this.report();
  }

  private inkCanvas(page: HTMLElement): HTMLCanvasElement {
    let canvas = page.querySelector<HTMLCanvasElement>('canvas.ink');
    if (!canvas) {
      canvas = h('canvas.ink');
      page.append(canvas);
    }
    const ratio = window.devicePixelRatio || 1;
    const width = Math.round(page.clientWidth * ratio);
    const height = Math.round(page.clientHeight * ratio);
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    return canvas;
  }

  private redrawInk(): void {
    if (!this.ink) return;
    const els = this.pageEls();
    for (const [index, strokes] of this.ink.strokes) if (els[index]) paintStrokes(this.inkCanvas(els[index]), strokes);
  }

  private pagePointerDown(e: PointerEvent, index: number): void {
    const page = e.currentTarget as HTMLElement;
    if (this.placement) {
      // A click on another page moves what is being placed there.
      if (!(e.target as HTMLElement).closest('.placement') && this.placement.page !== index) {
        const box = page.getBoundingClientRect();
        this.movePlacement(index, (e.clientX - box.left) / box.width, (e.clientY - box.top) / box.height);
      }
      return;
    }
    if (e.button !== 0) return;
    if (!this.ink && !this.busy && !(e.target as HTMLElement).closest('.mark-selection')) {
      if (this.shapeTool) return this.drawShape(e, index);
      if (this.commentTool) return this.newComment(e, index);
      // Redact: a drag marks an area; on the text itself the drag selects text instead (marked when it ends).
      if (this.redactTool && !(e.target as HTMLElement).closest('.textLayer span, .redact-box')) return this.drawRedaction(e, index);
    }
    if (!this.ink) return;
    e.preventDefault();
    const ink = this.ink;
    const box = page.getBoundingClientRect();
    const point = (ev: PointerEvent) => ({
      x: Math.min(1, Math.max(0, (ev.clientX - box.left) / box.width)),
      y: Math.min(1, Math.max(0, (ev.clientY - box.top) / box.height)),
    });
    // Widths are in points, stored as a fraction of the page width: a 14 pt marker, a 2 pt pen.
    const stroke: Stroke = { points: [point(e)], color: ink.color, width: (ink.marker ? 14 : 2) / this.sizes[index].width, marker: ink.marker };
    const strokes = ink.strokes.get(index) ?? [];
    strokes.push(stroke);
    ink.strokes.set(index, strokes);
    ink.order.push(index);
    const canvas = this.inkCanvas(page);
    try { page.setPointerCapture(e.pointerId); } catch { /* not a live pointer */ }
    const move = (ev: PointerEvent) => {
      stroke.points.push(point(ev));
      paintStrokes(canvas, strokes);
    };
    const up = () => {
      page.removeEventListener('pointermove', move);
      page.removeEventListener('pointerup', up);
      page.removeEventListener('pointercancel', up);
      this.drawDock();
      this.report();
    };
    page.addEventListener('pointermove', move);
    page.addEventListener('pointerup', up);
    page.addEventListener('pointercancel', up);
    paintStrokes(canvas, strokes);
  }

  private removeLastStroke(): void {
    if (!this.ink) return;
    const index = this.ink.order.pop();
    if (index === undefined) return;
    const strokes = this.ink.strokes.get(index)!;
    strokes.pop();
    if (!strokes.length) {
      this.ink.strokes.delete(index);
      this.pageEls()[index]?.querySelector('canvas.ink')?.remove();
    } else paintStrokes(this.inkCanvas(this.pageEls()[index]), strokes);
    this.drawDock();
    this.report();
  }

  private async saveInk(): Promise<void> {
    const ink = this.ink;
    if (!ink) return;
    const ok = await this.change(async (bytes) => {
      let out = bytes;
      for (const [index, strokes] of ink.strokes) {
        // Pen strokes cover the page; marker strokes darken it, so they are a second, see-through Ink annotation.
        const pen = strokes.filter((s) => !s.marker);
        if (pen.length) out = await pdf.ink(out, index, pen);
        const marker = strokes.filter((s) => s.marker);
        if (marker.length) out = await pdf.ink(out, index, marker, { multiply: true, opacity: 0.55 });
      }
      return out;
    });
    if (ok) this.endInk();
  }

  // Shapes and comments (Markup › Shapes, Comment)

  private shapesMenu(anchor: HTMLElement): void {
    const pick = (kind: ShapeKind) => {
      this.disarm();
      this.shapeTool = { kind, rgba: this.shapeColour };
      this.drawDock();
    };
    const colour = (rgba: Rgba) => {
      this.shapeColour = rgba;
      const kind = this.shapeTool?.kind ?? 'rectangle';
      pick(kind);
    };
    const same = (a: Rgba, b: Rgba) => a.every((v, i) => Math.abs(v - b[i]) < 1e-6);
    showMenu(anchor, [
      ...(Object.keys(SHAPE_NAMES) as ShapeKind[]).map((kind) => ({ label: SHAPE_NAMES[kind], icon: kind, action: () => pick(kind) })),
      'separator',
      ...SHAPE_COLOURS.map((c) => ({ label: same(c.rgba, this.shapeColour) ? `${c.name} ✓` : c.name, swatch: c.css, action: () => colour(c.rgba) })),
      ...(this.shapeTool ? ['separator' as const, { label: 'Stop drawing shapes', icon: 'close', action: () => { this.disarm(); this.drawDock(); } }] : []),
    ]);
  }

  private armComment(): void {
    const on = !this.commentTool;
    this.disarm();
    this.commentTool = on;
    this.drawDock();
  }

  /** The point of a pointer event on a page, in page fractions, kept on the page. */
  private pointOn(page: HTMLElement, e: { clientX: number; clientY: number }): PagePoint {
    const box = page.getBoundingClientRect();
    return { x: Math.min(1, Math.max(0, (e.clientX - box.left) / box.width)), y: Math.min(1, Math.max(0, (e.clientY - box.top) / box.height)) };
  }

  /** A drag on the page with a shape tool: shows the shape as it is dragged, and adds it when the button goes up. */
  private drawShape(e: PointerEvent, index: number): void {
    const tool = this.shapeTool!;
    const page = e.currentTarget as HTMLElement;
    e.preventDefault();
    const start = this.pointOn(page, e);
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg.setAttribute('class', 'shape-preview');
    svg.setAttribute('viewBox', '0 0 1 1');
    svg.setAttribute('preserveAspectRatio', 'none');
    const css = `rgb(${tool.rgba.slice(0, 3).map((v) => Math.round(v * 255)).join(',')})`;
    const el = document.createElementNS('http://www.w3.org/2000/svg', tool.kind === 'rectangle' ? 'rect' : tool.kind === 'ellipse' ? 'ellipse' : 'line');
    el.setAttribute('stroke', css);
    el.setAttribute('fill', 'none');
    el.setAttribute('stroke-width', '2');
    el.setAttribute('vector-effect', 'non-scaling-stroke');
    svg.append(el);
    page.append(svg);
    let end = start;
    const update = () => {
      const [x, y, w, hgt] = [Math.min(start.x, end.x), Math.min(start.y, end.y), Math.abs(end.x - start.x), Math.abs(end.y - start.y)];
      if (tool.kind === 'rectangle') Object.entries({ x, y, width: w, height: hgt }).forEach(([k, v]) => el.setAttribute(k, String(v)));
      else if (tool.kind === 'ellipse') Object.entries({ cx: x + w / 2, cy: y + hgt / 2, rx: w / 2, ry: hgt / 2 }).forEach(([k, v]) => el.setAttribute(k, String(v)));
      else Object.entries({ x1: start.x, y1: start.y, x2: end.x, y2: end.y }).forEach(([k, v]) => el.setAttribute(k, String(v)));
    };
    update();
    try { page.setPointerCapture(e.pointerId); } catch { /* not a live pointer */ }
    const move = (ev: PointerEvent) => {
      end = this.pointOn(page, ev);
      update();
    };
    const stop = () => {
      page.removeEventListener('pointermove', move);
      page.removeEventListener('pointerup', up);
      page.removeEventListener('pointercancel', up);
      this.cancelDrag = null;
    };
    this.cancelDrag = () => {
      stop();
      svg.remove();
    };
    const up = (ev: PointerEvent) => {
      stop();
      end = this.pointOn(page, ev);
      const size = this.sizes[index];
      const dx = (end.x - start.x) * size.width;
      const dy = (end.y - start.y) * size.height;
      const big = tool.kind === 'line' || tool.kind === 'arrow' ? Math.hypot(dx, dy) >= 4 : Math.abs(dx) >= 4 && Math.abs(dy) >= 4;
      if (ev.type === 'pointercancel' || !big) return svg.remove();
      void this.change((bytes) => pdf.shape(bytes, index, tool.kind, start, end, tool.rgba)).finally(() => svg.remove());
    };
    page.addEventListener('pointermove', move);
    page.addEventListener('pointerup', up);
    page.addEventListener('pointercancel', up);
  }

  /** A click on the page with Comment chosen: asks for the text and puts the note there. */
  private newComment(e: PointerEvent, index: number): void {
    e.preventDefault();
    const at = this.pointOn(e.currentTarget as HTMLElement, e);
    const { session } = this;
    this.commentDialog('', async (text) => {
      if (session !== this.session) return;
      await this.change((bytes) => pdf.comment(bytes, index, at, text));
    });
  }

  /** The comment sheet: type (or change) the text; Done saves it. An empty comment is not kept. */
  private commentDialog(value: string, done: (text: string) => Promise<void>, remove?: () => Promise<void>): void {
    const input = h('textarea.comment-text', { rows: 5, placeholder: 'Type your comment', 'aria-label': 'Comment', dir: 'auto' });
    input.value = value;
    const d = dialog(value ? 'Comment' : 'Add comment', [input], [
      ...(remove ? [h('span.spacer-left', button('Delete', () => {
        d.close();
        void remove();
      }, 'danger'))] : []),
      button('Cancel', () => d.close()),
      button('Done', () => {
        d.close();
        if (input.value.trim() || value) void done(input.value);
      }, 'primary'),
    ]);
    input.focus();
  }

  // Selecting marks: a click on a mark (with no tool waiting) selects it; drag to move, corners to resize, Delete.

  /** A click on a page with no tool waiting: selects the mark under the pointer, or follows the link there. */
  private async pageClick(e: MouseEvent, index: number): Promise<void> {
    if (this.busy || this.toolInUse) return;
    const target = e.target as HTMLElement;
    if (target.closest('.mark-selection, .annotationLayer, .sign-field, .placement')) return;
    const linked = target.closest('.page-link');
    const link = linked ? this.links.get(linked) : undefined;
    const selection = window.getSelection();
    if (!link && selection && !selection.isCollapsed) return; // the click ended a text selection
    const page = e.currentTarget as HTMLElement;
    const point = this.pointOn(page, e);
    const { bytes, doc } = this;
    let found: MarkInfo | undefined;
    // (A link chosen with the keyboard has no place of its own: no mark is looked for.)
    if (this.editable && doc && !(link && e.detail === 0)) {
      try {
        // A few pixels of slack, so thin lines and underlines can be hit; the topmost mark wins. The open document says
        // whether anything is there at all: only then is the file itself read for its marks.
        const box = page.getBoundingClientRect();
        const slack = { x: 5 / box.width, y: 5 / box.height };
        if (await annotationAt(doc, index, point, slack)) found = (await pdf.marks(bytes, index)).reverse().find((m) => within(m.rect, point, slack));
      } catch {
        found = undefined;
      }
    }
    if (bytes !== this.bytes || this.toolInUse) return; // changed meanwhile
    if (found) return this.select(index, found);
    this.deselect();
    if (link) await this.followLink(link, index);
  }

  /** The selected mark's page and id, for the self-test. */
  get selectedMark(): { page: number; mark: MarkInfo } | null {
    return this.selected ? { page: this.selected.page, mark: this.selected.mark } : null;
  }

  deselect(): void {
    this.selected?.box.remove();
    this.selected = null;
  }

  /** Draws the selection box around a mark: handles to resize (marks that can be), and its menu. */
  select(index: number, mark: MarkInfo): void {
    this.deselect();
    const page = this.pageEls()[index];
    if (!page) return;
    const resizable = mark.movable && mark.kind !== 'comment';
    const box = h('div.mark-selection', {
      tabIndex: 0, role: 'group', class: mark.movable ? 'movable' : '',
      'aria-label': `Selected ${mark.typed ? 'text' : mark.kind === 'stamp' ? 'item' : mark.kind}. ${mark.movable ? 'Drag to move, arrow keys to nudge. ' : ''}Delete removes it.`,
    });
    if (resizable) for (const corner of ['nw', 'ne', 'sw', 'se']) box.append(h('span.corner', { class: corner, dataset: { corner }, 'aria-hidden': 'true' }));
    const menu = h('div.mark-menu', { role: 'toolbar', 'aria-label': 'Selected mark' },
      ...(mark.kind === 'comment' ? [h('button', { type: 'button', onclick: () => void this.openComment() }, icon('comment', 16), 'Open')] : []),
      ...(mark.typed ? [h('button', { type: 'button', onclick: () => this.editText() }, icon('rename', 16), 'Edit')] : []),
      h('button.danger', { type: 'button', onclick: () => void this.deleteSelected() }, icon('trash', 16), 'Delete'));
    box.append(menu);
    this.selected = { page: index, mark, box };
    this.placeSelection(mark.rect);
    page.append(box);
    box.addEventListener('pointerdown', (e) => this.dragSelection(e));
    box.addEventListener('keydown', (e) => this.selectionKey(e));
    box.addEventListener('dblclick', () => {
      if (mark.kind === 'comment') void this.openComment();
      else if (mark.typed) this.editText();
    });
    box.focus({ preventScroll: true });
  }

  private placeSelection(rect: PageRect): void {
    const s = this.selected!;
    Object.assign(s.box.style, { left: `${rect.x * 100}%`, top: `${rect.y * 100}%`, width: `${rect.width * 100}%`, height: `${rect.height * 100}%` });
    s.box.classList.toggle('menu-below', rect.y < 0.08);
  }

  /** Dragging the selection: inside moves it, a corner resizes it. Stamps and drawings keep their proportions. */
  private dragSelection(e: PointerEvent): void {
    const s = this.selected;
    if (!s || e.button !== 0 || (e.target as HTMLElement).closest('.mark-menu')) return;
    e.preventDefault();
    e.stopPropagation();
    if (!s.mark.movable) return;
    const page = this.pageEls()[s.page].getBoundingClientRect();
    const corner = (e.target as HTMLElement).dataset.corner;
    const keep = s.mark.kind === 'stamp' || s.mark.kind === 'ink';
    const from = s.mark.rect;
    const start = { x: e.clientX, y: e.clientY };
    let rect = from;
    try { s.box.setPointerCapture(e.pointerId); } catch { /* not a live pointer */ }
    const move = (ev: PointerEvent) => {
      const dx = (ev.clientX - start.x) / page.width;
      const dy = (ev.clientY - start.y) / page.height;
      rect = corner ? resized(from, corner, dx, dy, keep) : moved(from, dx, dy);
      this.placeSelection(rect);
    };
    const up = () => {
      s.box.removeEventListener('pointermove', move);
      s.box.removeEventListener('pointerup', up);
      s.box.removeEventListener('pointercancel', up);
      if (rect !== from && (Math.abs(rect.x - from.x) + Math.abs(rect.y - from.y) + Math.abs(rect.width - from.width) + Math.abs(rect.height - from.height)) > 1e-4) void this.moveSelected(rect);
    };
    s.box.addEventListener('pointermove', move);
    s.box.addEventListener('pointerup', up);
    s.box.addEventListener('pointercancel', up);
  }

  private selectionKey(e: KeyboardEvent): void {
    const s = this.selected;
    if (!s) return;
    if (e.key === 'Delete' || e.key === 'Backspace') {
      e.preventDefault();
      void this.deleteSelected();
    } else if (e.key === 'Escape') {
      e.preventDefault();
      this.deselect();
      this.scroller.focus({ preventScroll: true });
    } else if (e.key === 'Enter' && s.mark.kind === 'comment' && e.target === s.box) {
      e.preventDefault();
      void this.openComment();
    } else if (e.key === 'Enter' && s.mark.typed && e.target === s.box) {
      e.preventDefault();
      this.editText();
    } else if (s.mark.movable && e.key.startsWith('Arrow')) {
      e.preventDefault();
      // One point at a time, ten with Shift.
      const size = this.sizes[s.page];
      const step = e.shiftKey ? 10 : 1;
      const [dx, dy] = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[e.key] ?? [0, 0];
      void this.moveSelected(moved(s.mark.rect, dx / size.width, dy / size.height));
    }
  }

  /** Moves or resizes the selected mark (one Undo step) and keeps it selected. */
  private async moveSelected(rect: PageRect): Promise<void> {
    const s = this.selected;
    if (!s) return;
    // The box shows the new place at once, and further nudges build on it. While a move is being written, only the
    // latest place waits: quick nudges become one move instead of being dropped.
    const { page } = s;
    const id = s.mark.id;
    const before = this.moveFrom ?? { ...s.mark };
    this.moveFrom = before;
    s.mark = { ...s.mark, rect };
    this.placeSelection(rect);
    this.nextMove = rect;
    if (this.moving) return;
    this.moving = true;
    let ok = true;
    try {
      while (this.nextMove && ok) {
        const target = this.nextMove;
        this.nextMove = null;
        await this.idle();
        ok = await this.change((bytes) => pdf.moveMark(bytes, page, id, target));
      }
    } finally {
      this.moving = false;
      this.nextMove = null;
      this.moveFrom = null;
    }
    if (!ok) return void this.reselect(page, id, before);
    // Still the same mark selected (not deselected or another picked meanwhile): show it as written.
    if (this.selected?.mark.id === id) await this.reselect(page, id);
  }

  /** Selects the mark with this id again after a change (or `fallback` as it was, when the change failed). */
  private async reselect(page: number, id: string, fallback?: MarkInfo): Promise<void> {
    const mark = fallback ?? (await pdf.marks(this.bytes, page).catch(() => [])).find((m) => m.id === id);
    if (mark) this.select(page, mark);
    else this.deselect();
  }

  async deleteSelected(): Promise<void> {
    const s = this.selected;
    if (!s) return;
    const { session } = this;
    this.deselect();
    this.nextMove = null; // a move still waiting is not needed any more
    while (this.moving && session === this.session) await new Promise((r) => setTimeout(r, 25)); // the one being written
    await this.idle();
    if (session !== this.session) return;
    if (!(await this.change((bytes) => pdf.deleteMark(bytes, s.page, s.mark.id))) && session === this.session) await this.reselect(s.page, s.mark.id);
  }

  /** Opens the selected comment to read, change or delete it. */
  private async openComment(): Promise<void> {
    const s = this.selected;
    if (!s || s.mark.kind !== 'comment') return;
    const { page, mark } = s;
    const { session } = this;
    const text = await pdf.commentText(this.bytes, page, mark.id).catch(() => '');
    if (session !== this.session) return;
    this.commentDialog(text, async (changed) => {
      if (changed.trim() === text.trim() || session !== this.session) return;
      await this.change((bytes) => pdf.updateComment(bytes, page, mark.id, changed));
      await this.reselect(page, mark.id);
    }, async () => {
      if (session !== this.session) return;
      this.deselect();
      await this.change((bytes) => pdf.deleteMark(bytes, page, mark.id));
    });
  }

  // Redaction (Markup › Redact): areas are marked first (red outlines, held in memory only), then Apply removes
  // everything under them for good: each page with boxes becomes a picture of itself with the boxes painted black.

  get pendingCount(): number {
    return [...this.pending.values()].reduce((n, rects) => n + rects.length, 0);
  }

  /** Tools › Redact: the open document in Markup with Redact chosen. */
  startRedact(): void {
    if (!this.editable) return void toast('This PDF is protected, so it can only be read.', true);
    this.setMode('markup');
    this.armRedact();
  }

  private armRedact(): void {
    const on = !this.redactTool;
    this.disarm();
    this.redactTool = on;
    this.drawDock();
  }

  /** Marks an area of a page for redaction (the self-test, and the drags and selections below). */
  addRedaction(index: number, rect: PageRect): void {
    const r = { x: Math.max(0, rect.x), y: Math.max(0, rect.y), width: Math.min(1, rect.x + rect.width) - Math.max(0, rect.x), height: Math.min(1, rect.y + rect.height) - Math.max(0, rect.y) };
    if (!(r.width > 0 && r.height > 0)) return;
    this.pending.set(index, [...(this.pending.get(index) ?? []), r]);
    this.drawPending();
    this.drawDock();
    this.report();
  }

  private drawRedaction(e: PointerEvent, index: number): void {
    const page = e.currentTarget as HTMLElement;
    e.preventDefault();
    window.getSelection()?.removeAllRanges();
    const start = this.pointOn(page, e);
    const outline = h('div.redact-box.drawing');
    page.append(outline);
    let rect: PageRect = { ...start, width: 0, height: 0 };
    const update = (ev: PointerEvent) => {
      const end = this.pointOn(page, ev);
      rect = { x: Math.min(start.x, end.x), y: Math.min(start.y, end.y), width: Math.abs(end.x - start.x), height: Math.abs(end.y - start.y) };
      Object.assign(outline.style, { left: `${rect.x * 100}%`, top: `${rect.y * 100}%`, width: `${rect.width * 100}%`, height: `${rect.height * 100}%` });
    };
    try { page.setPointerCapture(e.pointerId); } catch { /* not a live pointer */ }
    const stop = (this.cancelDrag = () => {
      page.removeEventListener('pointermove', update);
      page.removeEventListener('pointerup', up);
      page.removeEventListener('pointercancel', up);
      outline.remove();
      this.cancelDrag = null;
    });
    const up = (ev: PointerEvent) => {
      stop();
      if (ev.type === 'pointercancel') return;
      update(ev);
      const size = this.sizes[index];
      if (rect.width * size.width >= 3 && rect.height * size.height >= 3) this.addRedaction(index, rect);
    };
    page.addEventListener('pointermove', update);
    page.addEventListener('pointerup', up);
    page.addEventListener('pointercancel', up);
  }

  /** Text selected with Redact chosen: its lines are marked for redaction. */
  private redactSelection(): void {
    if (!this.redactTool) return;
    const boxes = this.selectedBoxes();
    if (!boxes.size) return;
    window.getSelection()?.removeAllRanges();
    for (const [index, rects] of boxes) for (const { x, y, width, height } of rects) this.addRedaction(index, { x, y, width, height });
  }

  /** The red outlines of the areas waiting to be redacted, each with a button that takes it away again. */
  private drawPending(): void {
    this.scroller.querySelectorAll('.redact-box:not(.drawing)').forEach((b) => b.remove());
    const els = this.pageEls();
    for (const [index, rects] of this.pending) {
      rects.forEach((rect, i) => {
        const box = h('div.redact-box', { role: 'img', 'aria-label': 'Area to redact' },
          h('button.redact-remove', {
            type: 'button', title: 'Remove this area', 'aria-label': 'Remove this area',
            onpointerdown: (e: PointerEvent) => e.stopPropagation(),
            onclick: (e: MouseEvent) => {
              e.stopPropagation();
              const left = (this.pending.get(index) ?? []).filter((_, n) => n !== i);
              if (left.length) this.pending.set(index, left);
              else this.pending.delete(index);
              this.drawPending();
              this.drawDock();
              this.report();
            },
          }, icon('close', 12)));
        Object.assign(box.style, { left: `${rect.x * 100}%`, top: `${rect.y * 100}%`, width: `${rect.width * 100}%`, height: `${rect.height * 100}%` });
        els[index]?.append(box);
      });
    }
  }

  /** Forgets the areas marked for redaction (nothing was written). */
  dropRedactions(): true {
    this.discardRedactions();
    return true;
  }

  private discardRedactions(): void {
    this.pending.clear();
    this.drawPending();
    this.drawDock();
    this.report();
  }

  /** Before leaving (closing Markup or the document, organizing pages): asks about areas not yet redacted. False = stay. */
  async settleRedactions(): Promise<boolean> {
    return (await this.askRedactions()) !== 'stay';
  }

  /** The question itself: 'none' (nothing waiting), 'applied', 'discarded', or 'stay' (Cancel, or Apply failed). */
  private async askRedactions(): Promise<'none' | 'applied' | 'discarded' | 'stay'> {
    if (!this.pending.size) return 'none';
    const answer = await choose('Apply the redactions?', '', [
      { label: 'Cancel', value: 'cancel' },
      { label: 'Discard', value: 'discard' },
      { label: 'Apply', value: 'apply', kind: 'primary' },
    ]);
    if (answer === 'discard') {
      this.discardRedactions();
      return 'discarded';
    }
    if (answer === 'apply') return (await this.applyRedactions(false)) ? 'applied' : 'stay';
    return 'stay';
  }

  /**
   * Applies the marked areas, after asking (unless `ask` is false: the leaving question already did): every page with
   * areas is drawn at 300 dpi as it is shown, the areas painted black, and becomes that picture (one Undo step).
   */
  async applyRedactions(ask = true): Promise<boolean> {
    if (!this.pending.size || !this.doc) return true;
    if (ask) {
      const ok = await confirm('Apply Redactions?', 'Redacting removes everything under the boxes for good. Each redacted page becomes an image, so its text can no longer be selected or searched, and its form fields and marks are pressed into it.', 'Apply');
      if (!ok) return false;
    }
    await this.commitFields();
    await this.fresh(); // the pictures are drawn from the document as it is now, field values included
    const boxes = new Map(this.pending);
    const doc = this.doc;
    const ok = await this.change(async (bytes) => {
      const pictures = new Map<number, Uint8Array>();
      for (const [index, rects] of boxes) pictures.set(index, await redactedPicture(doc, index, this.sizes[index], rects));
      return redact(bytes, pictures);
    }, boxes.size === 1 ? 'The page was redacted.' : `${boxes.size} pages were redacted.`);
    if (ok) this.discardRedactions();
    return ok;
  }

  // Placing a signature or typed text

  /** Signature or Initials: the sheet, then the chosen one is placed. */
  private pickSignature(widthFraction: number, kind: 'signature' | 'initials' = 'signature'): void {
    const { session } = this;
    void signatureDialog((picked) => {
      if (session === this.session) this.beginPlacement(picked, widthFraction);
    }, kind);
  }

  beginPlacement(item: Placed, widthFraction: number, typed?: TypedText): void {
    if (!this.editable) return;
    this.endPlacement();
    const box = h('div.placement', { tabIndex: 0, 'aria-label': 'Item to place. Drag to move.' },
      h('img', { src: item.url, alt: '', draggable: false }), h('span.handle', { 'aria-label': 'Resize' }));
    const page = this.currentPage();
    const width = Math.min(0.9, widthFraction);
    this.placement = { item, page, x: 0, y: 0, width, box, typed, points: width * this.sizes[page].width };
    this.movePlacement(this.placement.page, 0.5, this.visibleCentre(this.placement.page));
    box.addEventListener('pointerdown', (e) => this.dragPlacement(e));
    box.addEventListener('keydown', (e) => {
      const step = e.shiftKey ? 0.02 : 0.005;
      const p = this.placement!;
      const by: Record<string, [number, number]> = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] };
      if (by[e.key]) {
        e.preventDefault();
        this.setPlacement(p.x + by[e.key][0], p.y + by[e.key][1], p.width);
      } else if (e.key === 'Enter') void this.place();
    });
    this.drawDock();
    this.report();
    box.focus();
  }

  /** How far down the page (0…1) the middle of the visible part is, so new items appear where the user is looking. */
  private visibleCentre(index: number): number {
    const el = this.pageEls()[index];
    if (!el) return 0.5;
    const middle = this.scroller.scrollTop + this.scroller.clientHeight / 2;
    return Math.min(0.9, Math.max(0.1, (middle - el.offsetTop) / el.offsetHeight));
  }

  private placementHeight(p: Placement, width = p.width): number {
    const size = this.sizes[p.page];
    return (width * size.width) / p.item.aspect / size.height;
  }

  /** Puts the item on a page, centred on a point given in page fractions. */
  private movePlacement(index: number, cx: number, cy: number): void {
    const p = this.placement!;
    p.width *= this.sizes[p.page].width / this.sizes[index].width; // as large as before on a page of another size
    p.page = index;
    this.pageEls()[index].append(p.box);
    this.setPlacement(0, 0, p.width); // the size it can have there
    this.setPlacement(cx - p.width / 2, cy - this.placementHeight(p) / 2, p.width);
  }

  private setPlacement(x: number, y: number, width: number): void {
    const p = this.placement!;
    const size = this.sizes[p.page];
    const most = Math.min(1, (p.item.aspect * size.height) / size.width); // as wide, or as high, as the page
    p.width = Math.min(most, Math.max(SMALLEST / size.width, width));
    const height = this.placementHeight(p);
    p.x = Math.min(1 - p.width, Math.max(0, x));
    p.y = Math.min(Math.max(0, 1 - height), Math.max(0, y));
    p.box.style.left = `${p.x * 100}%`;
    p.box.style.top = `${p.y * 100}%`;
    p.box.style.width = `${p.width * 100}%`;
    p.box.style.height = `${height * 100}%`;
  }

  private dragPlacement(e: PointerEvent): void {
    const p = this.placement!;
    e.preventDefault();
    e.stopPropagation();
    const page = this.pageEls()[p.page].getBoundingClientRect();
    const resizing = (e.target as HTMLElement).classList.contains('handle');
    const start = { x: e.clientX, y: e.clientY };
    const from = { x: p.x, y: p.y, width: p.width, height: this.placementHeight(p) };
    try { p.box.setPointerCapture(e.pointerId); } catch { /* not a live pointer */ }
    const move = (ev: PointerEvent) => {
      const dx = (ev.clientX - start.x) / page.width;
      const dy = (ev.clientY - start.y) / page.height;
      if (resizing) this.setPlacement(from.x, from.y, resized(from, 'se', dx, dy, true, SMALLEST / this.sizes[p.page].width).width);
      else this.setPlacement(from.x + dx, from.y + dy, from.width);
    };
    const up = () => {
      p.box.removeEventListener('pointermove', move);
      p.box.removeEventListener('pointerup', up);
      p.box.removeEventListener('pointercancel', up);
    };
    p.box.addEventListener('pointermove', move);
    p.box.addEventListener('pointerup', up);
    p.box.addEventListener('pointercancel', up);
  }

  private endPlacement(): void {
    if (!this.placement) return;
    this.placement.box.remove();
    URL.revokeObjectURL(this.placement.item.url);
    this.placement = null;
    this.drawDock();
    this.report();
  }

  private async place(): Promise<void> {
    const p = this.placement;
    if (!p) return;
    const rect = { x: p.x, y: p.y, width: p.width, height: this.placementHeight(p) };
    this.placement = null; // the page is rebuilt by the change; the box goes with it
    p.box.remove();
    const grown = (p.width * this.sizes[p.page].width) / p.points;
    const typed = p.typed && { ...p.typed, size: Math.round(p.typed.size * grown * 10) / 10 };
    const { session } = this;
    const ok = await this.change((bytes) => pdf.stamp(bytes, p.page, p.item.png, rect, { typed }));
    if (ok || session !== this.session) URL.revokeObjectURL(p.item.url);
    else {
      this.placement = p;
      this.pageEls()[p.page]?.append(p.box);
      this.drawDock();
      this.report();
    }
  }

  /** Edit on selected text: the sheet with its text, size and colour. The mark is replaced where it is. */
  private editText(): void {
    const { page, mark } = this.selected ?? {};
    if (page !== undefined && mark?.typed) this.textDialog(mark.typed, 'Edit text', { page, mark });
  }

  /** Text (or Date, with today's date filled in and editable) to place on the page, or to change (`edited`). */
  private textDialog(start: Partial<TypedText> = {}, heading = 'Add text', edited?: { page: number; mark: MarkInfo }): void {
    const { session } = this;
    const input = h('textarea', { rows: 4, placeholder: 'Type your text', 'aria-label': 'Text to add', dir: 'auto' });
    input.value = start.text ?? '';
    const chosen = start.size ?? TEXT_SIZE;
    // Text that was resized on the page has a size of its own.
    const sizes = [...new Set([...TEXT_SIZES, chosen])].sort((a, b) => a - b);
    const size = h('select', { 'aria-label': 'Size' }, ...sizes.map((points) => h('option', { value: String(points), selected: points === chosen }, String(points))));
    let color: TypedText['color'] = start.color ?? 'black';
    const swatches = PENS.map(({ name }) => {
      const value = name.toLowerCase() as TypedText['color'];
      return h('button.swatch', {
        type: 'button', title: name, 'aria-label': name, 'aria-pressed': String(value === color),
        onclick: (e: MouseEvent) => {
          color = value;
          for (const s of swatches) s.setAttribute('aria-pressed', String(s === e.currentTarget));
        },
      }, h('span', { class: `colour-${value}` }));
    });
    const problem = h('p.field-error', { role: 'alert', hidden: true });
    const add = button(edited ? 'Done' : 'Add', async () => {
      const typed: TypedText = { text: input.value.trim(), size: Number(size.value), color };
      if (!typed.text || session !== this.session) return;
      const index = edited?.page ?? this.currentPage();
      const page = this.sizes[index];
      const image = await textImage(typed.text, PENS.find((pen) => pen.name.toLowerCase() === color)!.color, typed.size, page.width * 0.9);
      if (image.heightPoints > page.height) {
        URL.revokeObjectURL(image.url);
        problem.textContent = 'This text doesn’t fit on one page. Choose a smaller size or use less text.';
        problem.hidden = false;
        return;
      }
      d.close();
      if (session !== this.session) return;
      if (!edited) return this.beginPlacement(image, image.widthPoints / page.width, typed);
      URL.revokeObjectURL(image.url);
      const { rect, id } = edited.mark;
      const [width, height] = [image.widthPoints / page.width, image.heightPoints / page.height];
      // It stays where its first line begins: at the left, or at the right for right-to-left text.
      const x = isRtl(typed.text) ? rect.x + rect.width - width : rect.x;
      const at = moved({ x, y: rect.y, width, height }, 0, 0);
      this.deselect();
      if (await this.change((bytes) => pdf.stamp(bytes, index, image.png, at, { typed, replaces: id }))) await this.reselect(index, id);
    }, 'primary');
    const update = () => {
      add.disabled = !input.value.trim();
      problem.hidden = true;
    };
    for (const control of [input, size]) control.addEventListener('input', update);
    const d = dialog(heading, [input, h('div.pad-tools', h('span.hint', 'Size'), size, h('span.spacer'), h('span.hint', 'Color'), ...swatches), problem],
      [button('Cancel', () => d.close()), add]);
    update();
  }

  /** ✓ or ✗, placed and resized like a signature. */
  private async placeMark(mark: 'check' | 'cross'): Promise<void> {
    this.disarm();
    const item = await placedFromPng(await markPng(mark));
    this.beginPlacement(item, (MARK_SIZE * item.aspect) / this.sizes[this.currentPage()].width);
  }

  // Form fields: pdf.js's inputs over each page; every committed change is written into the document (one Undo step)

  private async paintForms(doc: PDFDocumentProxy, index: number, page: HTMLElement, after: HTMLElement, forms: Map<string, HTMLCanvasElement>): Promise<void> {
    const layer = h('div');
    const widgets = await renderFormLayer(doc, index, layer, forms);
    const signing = (await (this.signatureFields ??= pdf.fields(this.bytes).then((all) => all.filter((f) => f.kind === 'signature' && !f.readOnly)).catch(() => [])))
      .filter((f) => f.page === index);
    if (doc !== this.doc || !after.isConnected) return;
    for (const el of layer.querySelectorAll('[data-element-id]')) {
      const widget = widgets.find((w) => w.id === el.getAttribute('data-element-id'));
      if (widget) this.inputs.set(el, { widget, doc });
    }
    const typed = this.typing && this.typingIn && page.contains(this.typingIn) ? this.typingIn : null;
    const focused = typed === document.activeElement;
    // Taking the field away counts as leaving it in some web views, which would end the typing.
    const moved = typed && this.fieldLike(typed, layer);
    if (moved) this.typing = false;
    page.querySelectorAll('.annotationLayer, .sign-field').forEach((el) => el.remove());
    after.after(layer);
    if (moved) this.goOnTyping(typed, moved, focused);
    for (const field of signing) {
      const box = h('button.sign-field', { type: 'button', inert: this.toolInUse, title: `Sign ${field.name}`, 'aria-label': `Sign here (${field.name})`, onclick: () => this.signField(field) },
        icon('sign', 16), h('span', 'Sign here'));
      Object.assign(box.style, { left: `${field.rect.x * 100}%`, top: `${field.rect.y * 100}%`, width: `${field.rect.width * 100}%`, height: `${field.rect.height * 100}%` });
      layer.after(box);
    }
  }

  /** The same text field in a newly drawn layer. */
  private fieldLike(field: HTMLElement, layer: HTMLElement): HTMLInputElement | HTMLTextAreaElement | null {
    const same = layer.querySelector(`[data-element-id="${CSS.escape(field.getAttribute('data-element-id') ?? '')}"]`);
    return same instanceof HTMLTextAreaElement || (same instanceof HTMLInputElement && same.type === 'text') ? same : null;
  }

  /** The page was drawn again (a zoom, a new window size) while the user types: the new field takes over text and cursor. */
  private goOnTyping(from: HTMLElement, to: HTMLInputElement | HTMLTextAreaElement, focused: boolean): void {
    const old = from as HTMLInputElement | HTMLTextAreaElement;
    const [start, end] = [old.selectionStart, old.selectionEnd];
    if (focused) to.focus({ preventScroll: true });
    to.value = old.value;
    if (focused) to.setSelectionRange(start, end);
    // Tells pdf.js, which else puts the old text back when the field is left, and starts `typing` again.
    to.dispatchEvent(new Event('input', { bubbles: true }));
  }

  /** A signature field: the chosen signature is stamped to fit its box (the field itself stays an unsigned field). */
  private signField(field: FieldInfo): void {
    if (this.busy || this.toolInUse) return;
    const { session } = this;
    void signatureDialog(async (signature) => {
      if (session !== this.session) return;
      const size = this.sizes[field.page];
      const box = { width: field.rect.width * size.width, height: field.rect.height * size.height };
      const tall = Math.min(box.width / signature.aspect, box.height); // the signature's height that fits, in points
      const width = (tall * signature.aspect) / size.width;
      const height = tall / size.height;
      const rect = { x: field.rect.x + (field.rect.width - width) / 2, y: field.rect.y + (field.rect.height - height) / 2, width, height };
      await this.change((bytes) => pdf.stamp(bytes, field.page, signature.png, rect));
      URL.revokeObjectURL(signature.url);
    });
  }

  /** A pdf.js form input changed: its value is written into the document's field (an Undo step; saved on Save). */
  private fieldChanged(target: EventTarget | null): void {
    const input = target as HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement;
    const drawn = input?.closest?.('.annotationLayer') ? this.inputs.get(input) : undefined;
    if (!drawn || !this.editable || drawn.widget.readOnly) return;
    const { widget, doc } = drawn;
    let value: FieldValue;
    let choices: Choices | null = null;
    if (input instanceof HTMLSelectElement) {
      choices = { list: widget.combo !== true, rows: [...input.options].map((o) => ({ text: o.text, chosen: o.selected })) };
      const chosen = [...input.selectedOptions].map((o) => o.value); // export values: what the form stores
      value = input.multiple ? chosen : chosen[0] ?? '';
      this.repeatChoice(input, widget, doc);
    } else if (input instanceof HTMLInputElement && input.type === 'checkbox') value = input.checked && (widget.exportValue || true); // a field may have a box for each answer
    else if (input instanceof HTMLInputElement && input.type === 'radio') {
      if (!input.checked) return; // the button that was turned off: the one turned on reports the choice
      value = widget.buttonValue ?? '';
      if (widget.buttonValue != null) void sameRadio(doc, widget.fieldName, widget.buttonValue).catch(() => {});
    } else value = input.value;
    const name = widget.fieldName;
    const size = { width: Math.abs(widget.rect[2] - widget.rect[0]), height: Math.abs(widget.rect[3] - widget.rect[1]) };
    this.typing = false;
    this.pendingFields++;
    this.report();
    this.fieldWork = this.fieldWork.then(() => this.writeField(name, value, size, !!widget.multiLine, doc, choices)).finally(() => {
      this.pendingFields--;
      this.report();
    });
  }

  /** The same list elsewhere in the document shows the choice too (pdf.js does this for the other kinds of field). */
  private repeatChoice(from: HTMLSelectElement, { id, fieldName }: Widget, doc: PDFDocumentProxy): void {
    const chosen = new Set([...from.selectedOptions].map((o) => o.value));
    for (const other of this.el.querySelectorAll<HTMLSelectElement>('.annotationLayer select')) {
      if (other === from || this.inputs.get(other)?.widget.fieldName !== fieldName) continue;
      for (const option of other.options) option.selected = chosen.has(option.value);
    }
    void doc.getFieldObjects().then((all) => {
      const same = (all?.get(fieldName) ?? []) as { id: string }[];
      const value = doc.annotationStorage.getRawValue(id);
      for (const field of same) if (field.id !== id && value) doc.annotationStorage.setValue(field.id, { ...value });
    }).catch(() => {});
  }

  private async writeField(name: string, value: FieldValue, size: { width: number; height: number }, multiline: boolean, doc: PDFDocumentProxy, choices: Choices | null): Promise<void> {
    const { file } = this;
    await this.idle(); // after any change under way
    if (!this.doc || file !== this.file) return; // closed meanwhile
    // Drawn from an older version (another change came first): the new inputs don't show this value, so redraw once it is written.
    const quiet = doc === this.doc;
    let written = false;
    if (this.busy) toast('That field couldn’t be changed because PDFoundry was busy. Please try again.', true);
    else {
      try {
        const images: Record<string, Uint8Array> = {};
        // Text the standard font can't show (Arabic, say) is drawn here and becomes the field's appearance; the
        // field's value is still the text itself.
        if (choices) {
          const { list, rows } = choices;
          const chosen = rows.filter((r) => r.chosen).map((r) => r.text);
          const drawn = pdf.drawnChoices({ multiple: list, options: rows.map((r) => r.text) }, chosen);
          if (!pdf.canEncode(drawn.join(' '))) images[name] = await (list ? fieldListPng(rows, size) : fieldTextPng(drawn.join(' '), size, false));
        } else if (typeof value === 'string' && value && !pdf.canEncode(value)) images[name] = await fieldTextPng(value, size, multiline);
        written = await this.change((bytes) => pdf.fillFields(bytes, { [name]: value }, images), undefined, quiet); // errors are shown
      } catch (e) {
        toast(message(e), true);
      }
    }
    // Not written: the inputs go back to what the document holds, so nothing shows that isn't in it.
    if (!written) {
      await this.idle();
      if (!this.busy && this.doc) await this.show(this.bytes).catch(() => false);
    }
  }

  /** Waits (up to about 10 seconds) until no other change is being applied. */
  private async idle(): Promise<void> {
    for (let i = 0; this.busy && i < 400; i++) await new Promise((r) => setTimeout(r, 25));
  }

  /** Waits for field changes still being written (the self-test, and before saving). */
  settle(): Promise<void> {
    return this.fieldWork;
  }

  // Search

  private readonly findInput = h('input', { type: 'search', placeholder: 'Word or phrase', 'aria-label': 'Search in document' });
  private readonly findStatus = h('span.find-status', { role: 'status' });

  private buildFindBar(): void {
    this.findInput.addEventListener('input', () => {
      clearTimeout(this.findTimer);
      this.findTimer = setTimeout(() => void this.find(true), 250);
    });
    this.findInput.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') this.stepMatch(e.shiftKey ? -1 : 1);
      if (e.key === 'Escape') {
        e.preventDefault();
        this.toggleFind(false);
        this.scroller.focus({ preventScroll: true });
      }
    });
    this.findBar.append(this.findInput, this.findStatus, h('span.spacer'),
      iconButton('up', 'Previous match', () => this.stepMatch(-1)),
      iconButton('down', 'Next match', () => this.stepMatch(1)),
      iconButton('close', 'Close search', () => this.toggleFind(false)));
  }

  /** Searches for what is in the search bar. `move`: goes to the first match from the page being read on; otherwise the view stays. */
  private async find(move: boolean): Promise<void> {
    clearTimeout(this.findTimer);
    this.findTimer = undefined;
    const turn = ++this.searches;
    if (!this.doc || this.findBar.hidden) return;
    const stopped = () => turn !== this.searches; // typed on, closed, or changed
    const found = await search(this.doc, this.findInput.value, stopped).catch(() => []);
    if (stopped()) return;
    const page = move ? this.currentPage() : this.matches[this.matchAt]?.page ?? this.currentPage();
    this.matches = found;
    // Pages drawn while the search ran: it may have measured them before their fonts were there.
    if (this.doc) for (const el of this.paints.keys()) void this.placeMatches(this.doc, Number(el.dataset.index)).catch(() => {});
    const next = found.findIndex((m) => m.page >= page);
    this.matchAt = move ? Math.max(next, found.length ? 0 : -1) : Math.min(Math.max(this.matchAt, 0), found.length - 1);
    this.drawMatches();
    this.showMatch(move);
  }

  /** Next and Previous: one match on, round from the last to the first. */
  private stepMatch(by: number): void {
    if (this.findTimer !== undefined) return void this.find(true); // just typed: search now
    if (!this.matches.length) return;
    this.matchAt = (this.matchAt + by + this.matches.length) % this.matches.length;
    this.showMatch(true);
  }

  /** Says which match it is and shows it in a stronger colour; `move`: scrolls it into view. */
  private showMatch(move: boolean): void {
    this.findStatus.textContent = this.matches.length ? `${this.matchAt + 1} of ${this.matches.length}` : this.findInput.value.trim() ? 'No matches' : '';
    this.scroller.querySelectorAll('.match.current').forEach((m) => m.classList.remove('current'));
    const boxes = this.scroller.querySelectorAll<HTMLElement>(`.match[data-match="${this.matchAt}"]`);
    boxes.forEach((m) => m.classList.add('current'));
    if (!move || !boxes.length) return;
    const view = this.scroller.getBoundingClientRect();
    const box = boxes[0].getBoundingClientRect();
    // Out of view, near an edge or under the tools: to the middle.
    if (box.top < view.top + 40 || box.bottom > view.bottom - 110) this.scroller.scrollTop += box.top + box.height / 2 - (view.top + view.height / 2);
    if (box.left < view.left + 20 || box.right > view.right - 20) this.scroller.scrollLeft += box.left + box.width / 2 - (view.left + view.width / 2);
  }

  toggleFind(show = this.findBar.hidden): void {
    if (show && !this.doc) return;
    this.findBar.hidden = !show;
    if (show) {
      this.findInput.focus();
      return this.findInput.select();
    }
    this.searches++; // a search still running shows nothing any more
    clearTimeout(this.findTimer);
    this.findTimer = undefined;
    this.findInput.value = '';
    this.findStatus.textContent = '';
    this.matches = [];
    this.matchAt = -1;
    this.drawMatches();
  }

  /** A page was drawn: its fonts are there now, so the places of its matches can be measured exactly. */
  private async placeMatches(doc: PDFDocumentProxy, index: number): Promise<void> {
    if (!this.matches.some((m) => m.page === index)) return;
    const turn = this.searches;
    const exact = await searchPage(doc, index, this.findInput.value);
    if (doc !== this.doc || turn !== this.searches) return;
    const known = this.matches.filter((m) => m.page === index);
    // Another number: the search bar says something else by now. The same places: nothing to draw again.
    if (exact.length !== known.length || JSON.stringify(exact) === JSON.stringify(known)) return;
    this.matches.splice(this.matches.indexOf(known[0]), exact.length, ...exact);
    this.drawMatches();
  }

  private drawMatches(): void {
    this.scroller.querySelectorAll('.match').forEach((m) => m.remove());
    const els = this.pageEls();
    this.matches.forEach((match, i) => {
      for (const rect of match.rects) {
        const mark = h('span.match', { class: i === this.matchAt ? 'current' : '', dataset: { match: String(i) } });
        mark.style.left = `${rect.x * 100}%`;
        mark.style.top = `${rect.y * 100}%`;
        mark.style.width = `${rect.width * 100}%`;
        mark.style.height = `${rect.height * 100}%`;
        els[match.page]?.append(mark);
      }
    });
  }

  // Menu actions

  private moreMenu(): MenuItem[] {
    return [
      ...(this.outline.length ? [{ label: 'Contents…', icon: 'contents', action: () => this.showContents() }] : []),
      { label: 'Document Info…', icon: 'info', action: () => void this.documentInfo() },
      { label: 'Organize pages', icon: 'pages', action: () => this.organize() },
      ...(this.editable ? [
        { label: 'Make Searchable…', icon: 'searchable', action: () => void this.makeSearchable() },
        { label: 'Page Numbers…', icon: 'numbers', action: () => void this.pageNumbers() },
        { label: 'Watermark…', icon: 'watermark', action: () => void this.watermark() },
      ] : []),
      'separator',
      { label: 'Save', icon: 'save', disabled: !this.dirty, action: () => void this.save() },
      { label: 'Save As…', icon: 'copy', action: () => void this.saveAs() },
      'separator',
      this.password
        ? { label: 'Remove Password', icon: 'unlock', action: () => void this.removePassword() }
        : { label: 'Protect with Password', icon: 'lock', disabled: !this.editable, action: () => void this.protectWithPassword() },
      'separator',
      { label: revealLabel(), icon: 'folder', action: () => void api.reveal(this.file) },
      { label: 'Print…', icon: 'print', action: () => void this.print() },
      'separator',
      { label: 'Close document', icon: 'close', action: () => void this.close() },
    ];
  }

  // Contents (the document's own outline) and Document Info

  /** Reads the outline of the document shown; the Contents button shows only when it has one. */
  private async loadOutline(): Promise<void> {
    const doc = this.doc;
    if (!doc) return;
    const outline = await readOutline(doc as never);
    if (doc !== this.doc) return;
    this.outline = outline;
    this.contentsButton.hidden = !outline.length;
    this.host.changed();
  }

  get hasContents(): boolean {
    return this.outline.length > 0;
  }

  /** Contents: the outline's entries, nested; choosing one goes to its page. */
  showContents(): void {
    if (!this.outline.length) return;
    const list = (entries: OutlineEntry[]): HTMLElement =>
      h('ul.contents-list', ...entries.map((entry) => h('li',
        h('button.contents-entry', {
          type: 'button', disabled: entry.page === null, 'aria-label': entry.page === null ? entry.title : `${entry.title}, page ${entry.page + 1}`,
          onclick: () => {
            d.close();
            if (entry.page !== null) this.scrollToPage(entry.page);
          },
        }, h('span', entry.title), entry.page === null ? null : h('span.contents-page', String(entry.page + 1))),
        entry.items.length ? list(entry.items) : null)));
    const d = dialog('Contents', [list(this.outline)], [button('Close', () => d.close())], { light: true });
    d.el.classList.add('contents');
  }

  /** Document Info (More menu): what the file and the document say about themselves; Title, Author, Subject and Keywords can be changed (one Undo step, saved with Save). */
  async documentInfo(): Promise<boolean> {
    if (!this.doc || this.busy) return false;
    await this.commitFields();
    await this.fresh();
    const { file, session } = this;
    const info = await documentInfo(this.bytes);
    const onDisk = (await api.recent()).find((f) => f.path === file);
    const change = await infoSheet({
      file, size: onDisk?.size ?? this.savedBytes.length, modifiedOnDisk: onDisk?.modified ?? null, pages: this.sizes.length, firstPage: this.sizes[0], info,
    }, this.editable);
    if (!change || session !== this.session) return false;
    return this.change((bytes) => setDocumentInfo(bytes, change));
  }

  /** Page Numbers (More menu, Tools › Enhance): the sheet, then one change to the open document. */
  async pageNumbers(): Promise<boolean> {
    if (!(await this.readyForPageTool())) return false;
    const { session } = this;
    const style = await pageNumbersSheet(this.bytes, this.sizes.length);
    if (!style || session !== this.session) return false;
    return this.change((bytes) => addPageNumbers(bytes, style), 'Page numbers were added.');
  }

  /** Watermark (More menu, Tools › Enhance): the sheet, then one change. Text the PDF font can't write is drawn here. */
  async watermark(): Promise<boolean> {
    if (!(await this.readyForPageTool())) return false;
    const { session } = this;
    const style = await watermarkSheet(this.bytes);
    if (!style) return false;
    const image = pdf.canEncode(style.text) ? undefined : await watermarkPng(style);
    if (session !== this.session) return false;
    return this.change((bytes) => addWatermark(bytes, style, image), 'The watermark was added.');
  }

  /** Make Searchable (More menu, Tools › Enhance): reads the pages with no text and adds it invisibly, as one change. */
  async makeSearchable(): Promise<boolean> {
    if (!(await this.readyForPageTool())) return false;
    const doc = this.doc!;
    const found = await ocrSheet(doc, await pagesWithoutText(doc), this.sizes.length);
    if (!found || doc !== this.doc) return false;
    return this.change(async (bytes) => {
      let out = bytes;
      for (const [index, words] of found) out = await addInvisibleText(out, index, words);
      return out;
    }, found.size === 1 ? 'Text was added to 1 page.' : `Text was added to ${found.size} pages.`);
  }

  /** Before a tool that changes every page: an editable document, nothing half placed, field changes written. */
  private async readyForPageTool(): Promise<boolean> {
    if (!this.doc || this.busy) return false;
    if (!this.editable) {
      toast('This PDF is protected, so it can only be read.', true);
      return false;
    }
    if (this.ink || this.placement) {
      toast('Finish what you are placing or drawing first.', true);
      return false;
    }
    await this.commitFields();
    await this.fresh();
    return true;
  }

  async organize(): Promise<void> {
    if (!this.doc) return;
    if (!this.editable) return void toast('This PDF is protected, so its pages cannot be changed.', true);
    if (!(await this.settleUnfinished())) return;
    if (!(await this.settleRedactions())) return; // pages may move: the boxes would no longer be on theirs
    await this.commitFields();
    await this.fresh();
    this.deselect(); // the mark may be elsewhere afterwards
    organizer(this);
  }

  /** The open document, for the page organizer's thumbnails. */
  get pdf(): PDFDocumentProxy {
    return this.doc!;
  }

  get pageSizes(): Size[] {
    return this.sizes;
  }

  /** Prints through the system dialog: each page is drawn as an image on its own sheet. */
  async print(): Promise<void> {
    if (!this.doc || this.busy || !(await this.settleUnfinished())) return;
    if (!(await this.settleRedactions())) return; // without Apply the text under the boxes would be printed
    await this.commitFields();
    await this.fresh();
    if (!this.doc || this.busy) return;
    this.busy = true;
    this.releasePrint?.();
    const holder = document.getElementById('print')!;
    const urls: string[] = [];
    const release = () => {
      if (this.releasePrint !== release) return;
      this.releasePrint = null;
      holder.replaceChildren();
      urls.forEach((u) => URL.revokeObjectURL(u));
    };
    this.releasePrint = release;
    try {
      toast('Preparing to print…');
      for (let index = 0; index < this.sizes.length; index++) {
        const canvas = document.createElement('canvas');
        // Every sheet is upright (app.css); a wide page is turned to fill it.
        const { width, height } = this.sizes[index];
        const turned = width > height;
        await (await renderPage(this.doc, index, canvas, turned ? height : width, 2.5, undefined, turned ? 270 : 0)).promise;
        const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.92));
        emptyCanvas(canvas);
        if (!blob) continue;
        const url = URL.createObjectURL(blob);
        urls.push(url);
        const image = h('img', { src: url, alt: '' });
        await image.decode();
        holder.append(h('div.print-page', image));
      }
      // On the Mac this only opens the print sheet, and the pages are drawn from the window while it is open and
      // after. The sheet holds the window, so the next click or key in it means the sheet is closed.
      await (window.print() as unknown as Promise<void> | undefined);
      const used = () => {
        window.removeEventListener('pointerdown', used, true);
        window.removeEventListener('keydown', used, true);
        setTimeout(release, PRINT_KEPT);
      };
      window.addEventListener('pointerdown', used, true);
      window.addEventListener('keydown', used, true);
    } catch (e) {
      release();
      toast(message(e), true);
    } finally {
      this.busy = false;
    }
  }
}
