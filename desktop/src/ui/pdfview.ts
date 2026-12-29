// Showing PDFs with pdf.js: opening (with a password when needed), page sizes, rendering and text search.
// Everything pdf.js loads at run time (worker, character maps, fonts, decoders) ships inside the app.
import * as pdfjs from 'pdfjs-dist';
import type { PDFDocumentProxy, PDFPageProxy, PageViewport, RenderTask } from 'pdfjs-dist';
import { findText } from '../core/find.ts';
import type { PieceRange } from '../core/find.ts';
import type { PagePoint, PageRect } from '../core/geometry.ts';
import { findDestination } from '../core/outline.ts';
import { h } from './dom.ts';

pdfjs.GlobalWorkerOptions.workerSrc = new URL('pdf.worker.min.mjs', location.href).toString();

export type { PDFDocumentProxy, PDFPageProxy, RenderTask };
export type Size = { width: number; height: number };

export class PasswordNeeded extends Error {}

/**
 * Opens a PDF for display. `password` is asked for when the document needs one: it returns the password to try,
 * or null to give up (the open then fails with PasswordNeeded).
 */
export async function openPdf(bytes: Uint8Array, password?: (wrong: boolean) => Promise<string | null>): Promise<PDFDocumentProxy> {
  const task = pdfjs.getDocument({
    data: bytes.slice(), // pdf.js takes the buffer for its worker
    cMapUrl: new URL('pdfjs/cmaps/', location.href).toString(),
    cMapPacked: true,
    standardFontDataUrl: new URL('pdfjs/standard_fonts/', location.href).toString(),
    wasmUrl: new URL('pdfjs/wasm/', location.href).toString(),
    enableXfa: false,
    stopAtErrors: false,
  });
  task.onPassword = (update: (password: string) => void, reason: number) => {
    const wrong = reason === pdfjs.PasswordResponses.INCORRECT_PASSWORD;
    void (password ? password(wrong) : Promise.resolve(null)).then((answer) => {
      if (answer === null) void task.destroy();
      else update(answer);
    });
  };
  let doc: PDFDocumentProxy;
  try {
    doc = await task.promise;
  } catch (e) {
    const name = (e as { name?: string })?.name;
    if (name === 'PasswordException' || /destroyed|password/i.test(String((e as Error)?.message))) throw new PasswordNeeded('This PDF needs its password.');
    throw new Error('This file is not a PDF that PDFoundry can read.');
  }
  if (doc.numPages) return doc;
  void task.destroy();
  throw new Error('This PDF has no pages, so there is nothing to show.');
}

/** Every page's size in points, as displayed (after rotation). */
export async function pageSizes(doc: PDFDocumentProxy): Promise<Size[]> {
  const sizes: Size[] = [];
  for (let n = 1; n <= doc.numPages; n++) {
    const viewport = (await doc.getPage(n)).getViewport({ scale: 1 });
    sizes.push({ width: viewport.width, height: viewport.height });
  }
  return sizes;
}

/**
 * Draws page `index` (0-based) into `canvas`, `width` CSS pixels wide. Returns the task so it can be cancelled.
 * Form fields are drawn as they are saved (their appearances), unless `forms` is given: then they are left to the
 * form layer (`renderFormLayer`), and `forms` collects the pictures of checkboxes and radio buttons it needs.
 * `turn`: degrees to turn the page further, clockwise.
 */
export async function renderPage(doc: PDFDocumentProxy, index: number, canvas: HTMLCanvasElement, width: number, pixelRatio = window.devicePixelRatio || 1, forms?: Map<string, HTMLCanvasElement>, turn = 0): Promise<RenderTask> {
  const page = await doc.getPage(index + 1);
  const rotation = (page.rotate + turn) % 360;
  const base = page.getViewport({ scale: 1, rotation });
  // Sharp on high-density screens, but never more than ~16 megapixels per page.
  const scale = Math.min((width / base.width) * pixelRatio, Math.sqrt(16_000_000 / (base.width * base.height)));
  const viewport = page.getViewport({ scale, rotation });
  canvas.width = Math.round(viewport.width);
  canvas.height = Math.round(viewport.height);
  const task = page.render({
    canvas, viewport, background: '#ffffff',
    annotationMode: forms ? pdfjs.AnnotationMode.ENABLE_FORMS : pdfjs.AnnotationMode.ENABLE,
    annotationCanvasMap: forms,
  });
  return task;
}

/** A form widget as pdf.js describes it (the parts the reader uses). */
export type Widget = {
  id: string;
  fieldName: string;
  fieldType: 'Tx' | 'Btn' | 'Ch' | 'Sig';
  rect: [number, number, number, number];
  multiLine?: boolean;
  /** A choice shown as a dropdown, not as a list. */
  combo?: boolean;
  checkBox?: boolean;
  radioButton?: boolean;
  buttonValue?: string | null;
  exportValue?: string;
  options?: { exportValue: string; displayValue: string }[];
  readOnly?: boolean;
};

// The form layer holds only the fields: links are the reader's own (`pageLinks`), and the window never navigates.
const noLinks = {
  externalLinkEnabled: false,
  addLinkAttributes: () => {},
  getDestinationHash: () => '',
  getAnchorUrl: () => '',
  goToDestination: () => {},
  executeNamedAction: () => {},
  executeSetOCGState: () => {},
};

/**
 * Lays the page's form fields over its picture as real inputs (pdf.js's annotation layer, form widgets only), so
 * they can be filled in. What is typed is kept in the document's annotation storage until the reader writes it into
 * the file. `container` gets the class "annotationLayer"; `forms` is the map the page was rendered with. Returns the
 * page's widgets (none: the layer stays empty).
 */
export async function renderFormLayer(doc: PDFDocumentProxy, index: number, container: HTMLElement, forms: Map<string, HTMLCanvasElement>): Promise<Widget[]> {
  const page = await doc.getPage(index + 1);
  // Form widgets, and the marks pdf.js draws on canvases of their own instead of on the page's picture (comments, and
  // anything marked "no rotate"): only this layer puts those canvases on the page, so without them they never show.
  const all = await page.getAnnotations({ intent: 'display' });
  // pdf.js shows a field's printed text (`textContent`) rather than what was typed since: without it, a page drawn again
  // after typing would show the old text.
  const widgets = all.filter((a) => a.annotationType === pdfjs.AnnotationType.WIDGET)
    .map((a) => (doc.annotationStorage.has(a.id) ? { ...a, textContent: undefined } : a));
  const ownCanvas = all.filter((a) => a.annotationType !== pdfjs.AnnotationType.WIDGET && a.hasOwnCanvas && forms.has(a.id));
  const annotations = [...widgets, ...ownCanvas];
  const pictures = ownCanvas.map((a) => [a, forms.get(a.id)] as const);
  container.classList.add('annotationLayer');
  if (!annotations.length) return [];
  const viewport = page.getViewport({ scale: 1 }).clone({ dontFlip: true });
  const layer = new pdfjs.AnnotationLayer({
    div: container, page, viewport, annotationCanvasMap: forms, annotationStorage: doc.annotationStorage,
    accessibilityManager: null, annotationEditorUIManager: null, structTreeLayer: null, commentManager: null, linkService: noLinks,
  } as unknown as ConstructorParameters<typeof pdfjs.AnnotationLayer>[0]);
  // With these a field that is on several pages gets its value on all of them, also on pages not drawn yet.
  // (pdf.js passes over those whose page the file doesn't name, though they may be on this one.)
  const known = widgets.length ? await doc.getFieldObjects().catch(() => null) : null;
  const fieldObjects = known && new Map([...known].map(([name, list]) => [name, list.map((field) => ({ ...field, page: Math.max(0, (field as { page?: number }).page ?? 0) }))]));
  await layer.render({
    annotations, page, viewport, linkService: noLinks, renderForms: true, enableScripting: false, hasJSActions: false, fieldObjects,
    imageResourcesPath: new URL('pdfjs/images/', location.href).toString(), downloadManager: null,
  } as unknown as Parameters<typeof layer.render>[0]);
  for (const { radioButton, fieldName, buttonValue } of widgets as unknown as Widget[]) {
    if (radioButton && buttonValue != null) await sameRadio(doc, fieldName, buttonValue).catch(() => {});
  }
  // Those marks are only pictures here: the reader selects and opens them itself (no pdf.js popups or clicks).
  // (The layer takes the canvases it placed out of the map, so they were picked up before it ran.)
  for (const [mark, canvas] of pictures) {
    canvas?.classList.add('mark-canvas');
    const section = container.querySelector(`[data-annotation-id="${CSS.escape(mark.id)}"]`);
    section?.classList.add('mark-picture');
    section?.querySelectorAll(':scope > img').forEach((img) => img.remove()); // pdf.js's stand-in icon: the appearance is drawn instead
  }
  return widgets as unknown as Widget[];
}

/**
 * How much larger than shown the text layer is laid out (its CSS scales it back down). WebKitGTK on Linux rounds the
 * width of every letter to whole pixels: at the size shown, that added up to several letters over a line, so a
 * selection and its highlight sat beside the words. At this size the rounding is too small to see.
 */
const TEXT_LAYOUT_SCALE = 20;

/**
 * Web views have a largest font size, and text laid out beyond it comes out too small. The lowest is 10000 device
 * pixels (WebView2); this stays well below it. Large text needs less enlarging: the rounding hardly shows there.
 */
const LARGEST_LAYOUT_FONT = 8000;

/**
 * Lays the page's text over its picture as invisible, selectable text (pdf.js's text layer), so the user can select
 * words to mark up or copy. `container` gets the class "textLayer" and fills the page box; the page box must set
 * --total-scale-factor to its CSS pixels per point, which is also given as `pixelsPerPoint`. Returns how many pieces of text the page has (0 = a scan).
 */
export async function renderTextLayer(doc: PDFDocumentProxy, index: number, container: HTMLElement, pixelsPerPoint: number): Promise<number> {
  const page = await doc.getPage(index + 1);
  const content = await page.getTextContent();
  container.classList.add('textLayer');
  // pdf.js measures the text at the viewport's scale (without the zoom) and the layer shows it with the zoom.
  const tallest = content.items.reduce((most, item) => ('str' in item ? Math.max(most, Math.hypot(item.transform[2], item.transform[3])) : most), 1);
  const largest = tallest * Math.max(1, pixelsPerPoint) * (window.devicePixelRatio || 1);
  const enlarge = Math.max(1, Math.min(TEXT_LAYOUT_SCALE, LARGEST_LAYOUT_FONT / largest));
  const layer = new pdfjs.TextLayer({ textContentSource: content, container, viewport: page.getViewport({ scale: enlarge }) });
  const smallest = parseFloat(container.style.getPropertyValue('--min-font-size')) || 1; // the web view's own limit, set by pdf.js
  container.style.setProperty('--min-font-size', String(Math.max(smallest, enlarge)));
  await layer.render();
  return content.items.filter((item) => 'str' in item && item.str.trim()).length;
}

/** A small picture of the first page, as an object URL, and the page count. */
export async function thumbnail(bytes: Uint8Array, width = 360): Promise<{ url: string; pages: number }> {
  const doc = await openPdf(bytes);
  try {
    const canvas = document.createElement('canvas');
    await (await renderPage(doc, 0, canvas, width, 1)).promise;
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.82));
    return { url: blob ? URL.createObjectURL(blob) : '', pages: doc.numPages };
  } finally {
    void doc.loadingTask.destroy();
  }
}

/** A match on a page (0-based): a box, as fractions of the page, for each piece of text it is made of. */
export type Match = { page: number; rects: PageRect[] };

/** Every place `query` is in the document, in reading order (see core/find.ts). `stopped`: no longer wanted. */
export async function search(doc: PDFDocumentProxy, query: string, stopped: () => boolean = () => false): Promise<Match[]> {
  const matches: Match[] = [];
  if (!query.trim()) return matches;
  for (let index = 0; index < doc.numPages; index++) {
    matches.push(...(await searchPage(doc, index, query)));
    if (stopped()) return [];
  }
  return matches;
}

/** Every place `query` is on page `index` (0-based). */
export async function searchPage(doc: PDFDocumentProxy, index: number, query: string): Promise<Match[]> {
  const page = await doc.getPage(index + 1);
  const viewport = page.getViewport({ scale: 1 });
  const { items, styles } = await page.getTextContent();
  const pieces = items.filter((item) => 'str' in item);
  const found = findText(pieces, query);
  if (!found.length) return [];
  const shares = measureText(page, pieces, styles, found.flat());
  /** The box in page space of some of a piece's characters. */
  const box = (range: PieceRange): PageRect => {
    const item = pieces[range.piece];
    const [start, end] = shares.get(range)!.map((share) => share * item.width);
    const height = item.height || Math.hypot(item.transform[2], item.transform[3]);
    const angle = Math.atan2(item.transform[1], item.transform[0]);
    /** A place `along` the line and `up` from it. */
    const at = (along: number, up: number) => [
      item.transform[4] + Math.cos(angle) * along - Math.sin(angle) * up,
      item.transform[5] + Math.sin(angle) * along + Math.cos(angle) * up,
    ];
    return displayedBox(viewport, [...at(start, height * -0.2), ...at(end, height)]);
  };
  return found.map((ranges) => ({ page: index, rects: ranges.map(box) }));
}

/**
 * Where each range starts and ends, as shares of its piece's width from the left. pdf.js gives only the width of a whole
 * piece, so the web view lays the pieces out, out of sight: narrow and wide letters, joined ones and text from right to
 * left then all count as they are. The font is the one the page is drawn with; until a page with that font has been
 * drawn it is a similar one, and the places are a little less exact.
 */
function measureText(page: PDFPageProxy, pieces: { str: string; dir: string; fontName: string }[], styles: Record<string, { fontFamily: string }>, ranges: PieceRange[]): Map<PieceRange, [number, number]> {
  const lines = new Map<number, HTMLElement>();
  for (const { piece } of ranges) {
    if (lines.has(piece)) continue;
    const { str, dir, fontName } = pieces[piece];
    const line = h('span', { dir }, str);
    const font = page.commonObjs.has(fontName) ? page.commonObjs.get(fontName) : null;
    line.style.fontFamily = font?.systemFontInfo?.css || `"${fontName}", ${styles[fontName]?.fontFamily ?? 'sans-serif'}`;
    line.style.fontWeight = font?.black ? '900' : font?.bold ? 'bold' : 'normal';
    line.style.fontStyle = font?.italic ? 'italic' : 'normal';
    lines.set(piece, line);
  }
  const ruler = h('div.text-ruler', { 'aria-hidden': 'true' }, ...lines.values());
  document.body.append(ruler);
  const shares = new Map<PieceRange, [number, number]>();
  for (const range of ranges) {
    const line = lines.get(range.piece)!;
    const part = document.createRange();
    part.setStart(line.firstChild!, range.from);
    part.setEnd(line.firstChild!, range.to);
    const [all, box] = [line.getBoundingClientRect(), part.getBoundingClientRect()];
    shares.set(range, all.width ? [(box.left - all.left) / all.width, (box.right - all.left) / all.width] : [0, 1]);
  }
  ruler.remove();
  return shares;
}

/** A box in the page's own coordinates (two opposite corners) as fractions of the page as it is shown. */
function displayedBox(viewport: PageViewport, [x1, y1, x2, y2]: number[]): PageRect {
  const [ax, ay] = viewport.convertToViewportPoint(x1, y1);
  const [bx, by] = viewport.convertToViewportPoint(x2, y2);
  return { x: Math.min(ax, bx) / viewport.width, y: Math.min(ay, by) / viewport.height, width: Math.abs(ax - bx) / viewport.width, height: Math.abs(ay - by) / viewport.height };
}

/**
 * The same choice of a radio field elsewhere in the document is on too. (pdf.js turns every other button of the field
 * off, also one that stands for the same choice, as on a form that repeats its questions.)
 */
export async function sameRadio(doc: PDFDocumentProxy, fieldName: string, choice: string): Promise<void> {
  const all = ((await doc.getFieldObjects())?.get(fieldName) ?? []) as { id: string; exportValues?: string }[];
  const same = all.filter((button) => button.exportValues === choice);
  const on = (id: string) => (doc.annotationStorage.getRawValue(id) as { value?: unknown } | undefined)?.value === true;
  if (!same.some(({ id }) => on(id))) return;
  for (const { id } of same) if (!on(id)) doc.annotationStorage.setValue(id, { value: true });
}

/** A link on a page: where it is, and its web or mail address, or its place in this document. */
export type PageLink = { rect: PageRect; url?: string; dest?: string | unknown[]; action?: string };

/** The page's links that PDFoundry can follow. */
export async function pageLinks(doc: PDFDocumentProxy, index: number): Promise<PageLink[]> {
  const page = await doc.getPage(index + 1);
  const viewport = page.getViewport({ scale: 1 });
  return (await page.getAnnotations({ intent: 'display' }))
    .filter((a) => a.annotationType === pdfjs.AnnotationType.LINK && (a.url ? /^(https?|mailto):/i.test(a.url) : a.dest || a.action))
    .map((a) => ({ rect: displayedBox(viewport, a.rect), url: a.url, dest: a.dest, action: a.action }));
}

/** Where a link inside the document goes: the page (0-based) and how far down it (0 to 1; null: its top). */
export async function linkTarget(doc: PDFDocumentProxy, link: PageLink, from: number): Promise<{ page: number; y: number | null } | null> {
  const named: Record<string, number> = { NextPage: from + 1, PrevPage: from - 1, FirstPage: 0, LastPage: doc.numPages - 1 };
  if (link.action) return named[link.action] >= 0 && named[link.action] < doc.numPages ? { page: named[link.action], y: null } : null;
  const found = await findDestination(doc as never, link.dest ?? null);
  if (!found || found.page < 0 || found.page >= doc.numPages) return null;
  const [, how, first, second] = found.dest as [unknown, { name?: string } | undefined, unknown, unknown];
  const top = how?.name === 'XYZ' ? second : how?.name === 'FitH' || how?.name === 'FitBH' ? first : null;
  if (typeof top !== 'number') return { page: found.page, y: null };
  const viewport = (await doc.getPage(found.page + 1)).getViewport({ scale: 1 });
  const y = viewport.convertToViewportPoint(how?.name === 'XYZ' && typeof first === 'number' ? first : 0, top)[1] / viewport.height;
  return { page: found.page, y: Math.min(1, Math.max(0, y)) };
}

/** Is there an annotation other than a link or a form field at a point of the page, give or take `slack` (all in fractions)? */
export async function annotationAt(doc: PDFDocumentProxy, index: number, point: PagePoint, slack: PagePoint): Promise<boolean> {
  const page = await doc.getPage(index + 1);
  const viewport = page.getViewport({ scale: 1 });
  const { LINK, WIDGET } = pdfjs.AnnotationType;
  return (await page.getAnnotations({ intent: 'display' })).some((a) => {
    if (a.annotationType === LINK || a.annotationType === WIDGET || !a.rect) return false;
    return within(displayedBox(viewport, a.rect), point, slack);
  });
}

/** Is `point` in `rect`, give or take `slack`? */
export function within(rect: PageRect, point: PagePoint, slack: PagePoint): boolean {
  return point.x >= rect.x - slack.x && point.x <= rect.x + rect.width + slack.x && point.y >= rect.y - slack.y && point.y <= rect.y + rect.height + slack.y;
}
