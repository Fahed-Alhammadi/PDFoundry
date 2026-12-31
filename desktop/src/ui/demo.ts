// The self-test and the screenshots, bundled only for scripts/selftest.mjs (`npm run build:selftest`).
//   PDFOUNDRY_SELFTEST=<result.json>  checks, in real pixels, that edits land where they were placed.
//   PDFOUNDRY_SHOTS=<folder>          fills the library with sample documents and captures each screen.
import { PDFDict, PDFDocument, PDFName, PDFString, StandardFonts, degrees, rgb } from '@cantoo/pdf-lib';
import { api } from './api.ts';
import { bridge } from './bridge.ts';
import type { AppInfo, Opened } from './api.ts';
import { placedFromPng, textImage, toPng } from './images.ts';
import { signatureDialog } from './sign.ts';
import { exportImages } from './export.ts';
import { compressSheet, reencode } from './pagetools.ts';
import type { Library } from './library.ts';
import { openPdf, renderPage, search } from './pdfview.ts';
import type { Reader } from './reader.ts';
import type { SettingsView } from './settings.ts';
import type { ToolsView } from './tools.ts';
import type { Route } from './app.ts';
import { todayText } from '../core/dates.ts';
import * as pdf from '../core/pdf.ts';
import { addOutline } from '../core/outline.ts';
import { documentInfo } from '../core/info.ts';
import { addInvisibleText } from '../core/ocrtext.ts';

type App = { library: Library; reader: Reader; settings: SettingsView; tools: ToolsView; show: (route: Route) => void; menu: (command: string) => void; arrived: (files: Opened) => void };

/** The calls only a development build of the app answers (src-tauri/src/dev.rs). */
const dev = {
  create: (name: string, bytes: Uint8Array): Promise<string> => bridge.call('devCreate', name, bytes),
  write: (name: string, bytes: Uint8Array, extension: 'pdf' | 'png' = 'pdf'): Promise<string> => bridge.call('devWrite', name, bytes, extension),
  answer: (answer: { save?: string; pick?: string; folder?: string; image?: string }): Promise<void> => bridge.call('devAnswer', answer),
  read: async (file: string): Promise<Uint8Array> => new Uint8Array(await bridge.call('devRead', file)),
  writeOver: (file: string, bytes: Uint8Array): Promise<void> => bridge.call('devWriteOver', file, bytes),
  recovery: (file: string, bytes: Uint8Array): Promise<void> => bridge.call('devRecovery', file, bytes),
  capture: (name: string): Promise<void> => bridge.call('devCapture', name),
  /** The menu bar as the system has it. */
  menu: (): Promise<{ enabled: Record<string, boolean>; recent: string[] }> => bridge.call('devMenu'),
  /** Notes how far the self-test is, for a run that never ends. */
  step: (name: string): void => void bridge.call('devStep', name).catch(() => {}),
  done: (result: unknown): Promise<void> => bridge.call('devDone', result),
};

const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));

export async function runDemo(info: AppInfo, app: App): Promise<void> {
  const result: { checks: { name: string; pass: boolean; detail?: string }[]; error?: string } = { checks: [] };
  window.addEventListener('error', noteWindowError);
  try {
    if (info.selfTest) await selfTest(result.checks);
    if (info.selfTest && !info.shots) await interfaceTest(result.checks, app, info);
    if (info.shots) await screenshots(app);
  } catch (e) {
    result.error = e instanceof Error ? `${e.message}\n${e.stack}` : String(e);
  }
  await dev.done(result);
}

// Self-test

function solid(color: string, width = 40, height = 20): Promise<Uint8Array> {
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = color;
  ctx.fillRect(0, 0, width, height);
  return toPng(canvas);
}

/** Renders a page at one pixel per point and returns a reader for its pixels, addressed in page fractions. */
async function pixels(bytes: Uint8Array, index: number): Promise<{ at: (x: number, y: number) => [number, number, number]; width: number; height: number }> {
  const doc = await openPdf(bytes);
  const page = await doc.getPage(index + 1);
  const size = page.getViewport({ scale: 1 });
  const canvas = document.createElement('canvas');
  await (await renderPage(doc, index, canvas, size.width, 1)).promise;
  const ctx = canvas.getContext('2d')!;
  void doc.loadingTask.destroy();
  return {
    width: canvas.width,
    height: canvas.height,
    at: (x, y) => {
      const d = ctx.getImageData(Math.round(x * canvas.width), Math.round(y * canvas.height), 1, 1).data;
      return [d[0], d[1], d[2]];
    },
  };
}

/** The centre of the page's pixels that are not white, in page fractions (rendered at one pixel per point). Null when there are none. */
async function colouredCentre(bytes: Uint8Array, index: number): Promise<{ x: number; y: number } | null> {
  const doc = await openPdf(bytes);
  const page = await doc.getPage(index + 1);
  const canvas = document.createElement('canvas');
  await (await renderPage(doc, index, canvas, page.getViewport({ scale: 1 }).width, 1)).promise;
  void doc.loadingTask.destroy();
  const { data, width, height } = canvas.getContext('2d')!.getImageData(0, 0, canvas.width, canvas.height);
  let sx = 0, sy = 0, n = 0;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      if (data[i] < 235 || data[i + 1] < 235 || data[i + 2] < 235) {
        sx += x;
        sy += y;
        n++;
      }
    }
  }
  return n ? { x: (sx / n + 0.5) / width, y: (sy / n + 0.5) / height } : null;
}

async function blank(width: number, height: number, pages = 1): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  for (let i = 0; i < pages; i++) doc.addPage([width, height]);
  return doc.save();
}

async function selfTest(checks: { name: string; pass: boolean; detail?: string }[]): Promise<void> {
  const check = (name: string, pass: boolean, detail?: string) => {
    dev.step(`after the check “${name}”`);
    checks.push({ name, pass, detail });
  };
  const isRed = (c: number[]) => c[0] > 200 && c[1] < 70 && c[2] < 70;
  const isWhite = (c: number[]) => c[0] > 245 && c[1] > 245 && c[2] > 245;
  const red = await solid('#ff0000');

  // A stamp in the top-right area of the displayed page must show up there, and only there, at every rotation.
  const rect = { x: 0.6, y: 0.1, width: 0.3, height: 0.15 };
  for (const turn of [0, 90, 180, 270]) {
    let doc = await blank(300, 500);
    if (turn) doc = await pdf.rotatePages(doc, [0], turn);
    doc = await pdf.stamp(doc, 0, red, rect);
    const px = await pixels(doc, 0);
    const shown = turn % 180 ? px.width === 500 && px.height === 300 : px.width === 300 && px.height === 500;
    const inside = [px.at(0.62, 0.12), px.at(0.75, 0.175), px.at(0.88, 0.23)];
    const outside = [px.at(0.5, 0.175), px.at(0.95, 0.175), px.at(0.75, 0.05), px.at(0.75, 0.3), px.at(0.25, 0.8), px.at(0.1, 0.1), px.at(0.9, 0.9)];
    check(`stamp lands in place on a page turned ${turn}°`, shown && inside.every(isRed) && outside.every(isWhite),
      JSON.stringify({ size: [px.width, px.height], inside, outside }));
  }

  // The same with a crop box that hides part of the page.
  {
    const made = await PDFDocument.create();
    made.addPage([400, 400]).setCropBox(100, 50, 200, 300);
    const doc = await pdf.stamp(await made.save(), 0, red, rect);
    const px = await pixels(doc, 0);
    check('stamp lands in place on a cropped page', px.width === 200 && px.height === 300 && isRed(px.at(0.75, 0.175)) && isWhite(px.at(0.3, 0.6)) && isWhite(px.at(0.5, 0.175)),
      JSON.stringify({ size: [px.width, px.height], inside: px.at(0.75, 0.175) }));
  }

  // A drawn line is saved where it was drawn.
  {
    const stroke = { points: [{ x: 0.1, y: 0.5 }, { x: 0.9, y: 0.5 }], color: '#000000', width: 6 / 300 };
    const doc = await pdf.ink(await blank(300, 500), 0, [stroke]);
    const px = await pixels(doc, 0);
    const on = px.at(0.5, 0.5);
    check('a drawn line is saved where it was drawn', on[0] < 60 && on[1] < 60 && isWhite(px.at(0.5, 0.4)) && isWhite(px.at(0.5, 0.6)), JSON.stringify({ on }));
  }

  // A highlight darkens what is under it instead of hiding it.
  {
    const made = await PDFDocument.create();
    const page = made.addPage([300, 500]);
    page.drawRectangle({ x: 100, y: 240, width: 100, height: 20, color: rgb(0, 0, 0) }); // a black bar, like text
    const yellow = await solid('#ffe14d');
    const doc = await pdf.stamp(await made.save(), 0, yellow, { x: 0.2, y: 0.4, width: 0.6, height: 0.2 }, { multiply: true, opacity: 0.55 });
    const px = await pixels(doc, 0);
    const bar = px.at(0.5, 0.5);
    const paper = px.at(0.25, 0.42);
    check('a highlight tints the paper and keeps the text readable', bar[0] < 40 && bar[1] < 40 && paper[0] > 200 && paper[2] < 200 && paper[2] < paper[0], JSON.stringify({ bar, paper }));
  }

  // Typed text becomes ink, including right-to-left scripts.
  for (const [label, text] of [['Latin', 'Approved'], ['Arabic', 'تمت الموافقة']]) {
    const image = await textImage(text, '#000000', 14);
    const doc = await pdf.stamp(await blank(300, 500), 0, image.png, { x: 0.1, y: 0.1, width: 0.5, height: (0.5 * 300) / image.aspect / 500 });
    const px = await pixels(doc, 0);
    let dark = 0;
    for (let x = 0.1; x < 0.6; x += 0.004) for (let y = 0.1; y < 0.16; y += 0.004) if (px.at(x, y)[0] < 120) dark++;
    check(`typed ${label} text is drawn on the page`, dark > 20 && image.aspect > 1.5, JSON.stringify({ dark, aspect: image.aspect }));
  }

  // Marks are annotations: on a page turned 90° with a crop box, pdf.js draws each kind where it was placed (the
  // centre of its coloured pixels within 2% of the page of the intended centre).
  {
    const made = await PDFDocument.create();
    const p = made.addPage([300, 400]);
    p.setCropBox(20, 40, 260, 320);
    p.setRotation(degrees(90));
    const page = await made.save();
    const kinds: [string, (b: Uint8Array) => Promise<Uint8Array>, { x: number; y: number }][] = [
      ['stamp', (b) => pdf.stamp(b, 0, red, { x: 0.1, y: 0.1, width: 0.2, height: 0.15 }), { x: 0.2, y: 0.175 }],
      ['highlight', (b) => pdf.markText(b, 0, [{ x: 0.5, y: 0.1, width: 0.3, height: 0.1 }], 'highlight', [1, 0.8, 0, 0.5]), { x: 0.65, y: 0.15 }],
      ['strikethrough', (b) => pdf.markText(b, 0, [{ x: 0.5, y: 0.4, width: 0.3, height: 0.1 }], 'strikethrough', [1, 0.23, 0.19, 1]), { x: 0.65, y: 0.45 }],
      ['ink', (b) => pdf.ink(b, 0, [{ points: [{ x: 0.2, y: 0.6 }, { x: 0.6, y: 0.6 }], color: '#1a3fb0', width: 4 / 320 }]), { x: 0.4, y: 0.6 }],
      ['marker', (b) => pdf.ink(b, 0, [{ points: [{ x: 0.3, y: 0.8 }, { x: 0.7, y: 0.85 }], color: '#ffe14d', width: 14 / 320 }], { multiply: true, opacity: 0.55 }), { x: 0.5, y: 0.825 }],
    ];
    const found: Record<string, unknown> = {};
    let pass = true;
    for (const [kind, make, expected] of kinds) {
      const centre = await colouredCentre(await make(page), 0);
      found[kind] = centre;
      pass &&= !!centre && Math.abs(centre.x - expected.x) < 0.02 && Math.abs(centre.y - expected.y) < 0.02;
    }
    check('every mark kind is drawn where it was placed on a turned, cropped page', pass, JSON.stringify(found));
  }

  // A highlight over text keeps the text dark (it multiplies), and tints the paper around it.
  {
    const made = await PDFDocument.create();
    made.addPage([300, 500]).drawRectangle({ x: 100, y: 240, width: 100, height: 20, color: rgb(0, 0, 0) });
    const doc = await pdf.markText(await made.save(), 0, [{ x: 0.2, y: 0.4, width: 0.6, height: 0.2 }], 'highlight', [1, 0.8, 0, 0.5]);
    const px = await pixels(doc, 0);
    const bar = px.at(0.5, 0.5);
    const paper = px.at(0.25, 0.42);
    check('a highlight annotation multiplies: text under it stays dark', bar[0] < 40 && bar[1] < 40 && paper[0] > 200 && paper[2] < 200, JSON.stringify({ bar, paper }));
  }

  // The viewer agrees with the engine about page counts after merging.
  {
    const merged = await pdf.merge([await blank(200, 200, 2), await blank(300, 300, 3)]);
    const doc = await openPdf(merged);
    check('a merged document opens with every page', doc.numPages === 5, String(doc.numPages));
    void doc.loadingTask.destroy();
  }
}

// The interface, driven the way a person would: pointer events on the page and clicks on the buttons.

function pointer(el: Element, type: string, x: number, y: number): void {
  el.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0, pointerId: 1, isPrimary: true }));
}

function findButton(scope: ParentNode, label: string): HTMLButtonElement | undefined {
  return [...scope.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === label || b.getAttribute('aria-label') === label);
}

function hasButton(scope: ParentNode, label: string): boolean {
  return !!findButton(scope, label);
}

function clickButton(scope: ParentNode, label: string): void {
  const found = findButton(scope, label);
  if (!found) throw new Error(`No "${label}" button`);
  if (found.disabled) throw new Error(`"${label}" is disabled`);
  found.click();
}

/** Drags organizer page `from` onto page `to` with pointer events, the way a mouse does (press, move, release). */
async function dragPage(from: number, to: number): Promise<void> {
  const centre = (i: number) => {
    const r = document.querySelectorAll('.organizer-page')[i].getBoundingClientRect();
    return { clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
  };
  const pointer = (type: string, target: Element, at: { clientX: number; clientY: number }) =>
    target.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerId: 7, pointerType: 'mouse', button: 0, buttons: type === 'pointerup' ? 0 : 1, ...at }));
  const pages = () => document.querySelectorAll('.organizer-page');
  const start = centre(from);
  pointer('pointerdown', pages()[from], start);
  await wait(50);
  pointer('pointermove', pages()[from], { clientX: start.clientX + 10, clientY: start.clientY });
  await wait(50);
  pointer('pointermove', pages()[to], centre(to));
  await wait(50);
  pointer('pointerup', pages()[to], centre(to));
}

/** The last error the window threw outside the checks (a click handler, say), named when a wait times out. */
let lastWindowError = '';
function noteWindowError(e: ErrorEvent): void {
  lastWindowError = e.error instanceof Error ? `${e.error.name}: ${e.error.message}` : String(e.message);
}

async function until(test: () => boolean, what: string, seconds = 5): Promise<void> {
  const before = lastWindowError;
  dev.step(`after or while waiting for ${what}`);
  for (let i = 0; i < seconds * 20; i++) {
    if (test()) return;
    await wait(50);
  }
  const thrown = lastWindowError !== before ? ` (the window threw ${lastWindowError})` : '';
  throw new Error(`Timed out waiting for ${what}${thrown}`);
}

/** Waits up to 10 seconds for something that has to be read from the document; false when it never came. */
async function becomes(test: () => Promise<boolean>): Promise<boolean> {
  for (let i = 0; i < 200; i++) {
    if (await test()) return true;
    await wait(50);
  }
  return false;
}

async function interfaceTest(checks: { name: string; pass: boolean; detail?: string }[], app: App, info: AppInfo): Promise<void> {
  const check = (name: string, pass: boolean, detail?: string) => {
    dev.step(`after the check “${name}”`);
    checks.push({ name, pass, detail });
  };
  const isWhite = (c: number[]) => c[0] > 245 && c[1] > 245 && c[2] > 245;
  const original = await blank(300, 500, 2);
  const file = await dev.create('Interface test', original);
  const onDisk = () => dev.read(file);
  const same = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((v, i) => v === b[i]);
  await app.library.refresh();
  const card = () => document.querySelector('.card[aria-label="Interface test"]') as HTMLElement | null;
  check('the opened file is listed under Recent with its folder', !!card() && /Test files$/.test(card()!.querySelector('.folder')?.textContent ?? ''), card()?.title);
  card()!.click();
  await until(() => document.querySelectorAll('.page').length === 2, 'the reader');
  const dock = document.querySelector('.dock')!;
  const bar = document.querySelector('.reader-bar')!;
  const save = bar.querySelector('.save') as HTMLButtonElement;
  const page = () => document.querySelector('.page') as HTMLElement;
  const editedShown = () => !bar.querySelector('.edited')!.hasAttribute('hidden');
  const settled = () => until(() => !document.querySelector('.reader.busy') && !!document.querySelector('.dock .tool'), 'the change to be applied');

  // The freehand marker (Markup > Draw > Highlighter): drag across the middle of page 1, then Done. The file must not
  // change until Save.
  clickButton(dock, 'Markup');
  clickButton(dock, 'Draw');
  clickButton(dock, 'Highlighter');
  let box = page().getBoundingClientRect();
  pointer(page(), 'pointerdown', box.left + box.width * 0.2, box.top + box.height * 0.5);
  pointer(page(), 'pointermove', box.left + box.width * 0.5, box.top + box.height * 0.5);
  pointer(page(), 'pointermove', box.left + box.width * 0.8, box.top + box.height * 0.5);
  pointer(page(), 'pointerup', box.left + box.width * 0.8, box.top + box.height * 0.5);
  clickButton(dock, 'Done');
  await settled();
  check('after drawing, the bar is back in Markup', hasButton(dock, 'Underline') && hasButton(dock, 'Close Markup') && !hasButton(dock, 'Fill & Sign'));
  check('an edit does not touch the file until Save', same(await onDisk(), original) && app.reader.dirty && !save.disabled && editedShown());
  let px = await pixels(app.reader.data, 0);
  const tint = px.at(0.5, 0.5);
  check('a dragged highlight shows on the page', tint[0] > 200 && tint[2] < 200 && isWhite(px.at(0.5, 0.3)), JSON.stringify({ tint }));

  // Save writes it to the same file.
  save.click();
  await until(() => !app.reader.dirty, 'the save');
  px = await pixels(await onDisk(), 0);
  check('Save writes the changes back to the same file', px.at(0.5, 0.5)[2] < 200 && save.disabled && !editedShown());
  const afterHighlight = await onDisk();

  // Sign: start placing an image, drag it to the lower left, then Place.
  app.reader.beginPlacement(await placedFromPng(await solid('#0000ff', 120, 40)), 0.3);
  const placed = document.querySelector('.placement') as HTMLElement;
  box = page().getBoundingClientRect();
  let at = placed.getBoundingClientRect();
  pointer(placed, 'pointerdown', at.left + at.width / 2, at.top + at.height / 2);
  pointer(placed, 'pointermove', box.left + box.width * 0.3, box.top + box.height * 0.8);
  pointer(placed, 'pointerup', box.left + box.width * 0.3, box.top + box.height * 0.8);
  at = placed.getBoundingClientRect();
  const centre = { x: (at.left + at.width / 2 - box.left) / box.width, y: (at.top + at.height / 2 - box.top) / box.height };
  clickButton(dock, 'Place');
  await settled();
  px = await pixels(app.reader.data, 0);
  const ink = px.at(centre.x, centre.y);
  check('a dragged signature lands where it was dropped', Math.abs(centre.x - 0.3) < 0.02 && Math.abs(centre.y - 0.8) < 0.02 && ink[2] > 200 && ink[0] < 60 && isWhite(px.at(0.8, 0.8)),
    JSON.stringify({ centre, ink }));

  // Undo takes the signature away again, keeps the highlight, and the document is no longer "edited".
  clickButton(dock, 'Undo');
  await wait(500);
  px = await pixels(app.reader.data, 0);
  check('undo removes the last change only', isWhite(px.at(centre.x, centre.y)) && px.at(0.5, 0.5)[2] < 200);
  check('undoing back to the saved state clears the unsaved mark', !app.reader.dirty && same(await onDisk(), afterHighlight));

  // Organize pages (the reading bar's Pages button): rotate page 2, drag it in front of page 1 with the pointer, then
  // delete the other page. Still nothing on disk until Save.
  clickButton(dock, 'Close Markup');
  clickButton(dock, 'Pages');
  await until(() => document.querySelectorAll('.organizer-page').length === 2, 'the organizer');
  const organizerEl = document.querySelector('.dialog.organizer')!;
  (document.querySelectorAll('.organizer-page')[1] as HTMLElement).click();
  clickButton(organizerEl, 'Rotate right');
  await until(() => !document.querySelector('.reader.busy') && document.querySelectorAll('.organizer-page.selected').length === 1, 'the rotation');
  await wait(300);
  await dragPage(1, 0);
  await until(() => !document.querySelector('.reader.busy') && document.querySelectorAll('.organizer-page')[0]?.classList.contains('selected'), 'the move');
  await wait(300);
  check('dragging a page with the pointer moves it', (await PDFDocument.load(app.reader.data)).getPage(0).getRotation().angle === 90);
  (document.querySelectorAll('.organizer-page')[0] as HTMLElement).click(); // deselect the moved page
  (document.querySelectorAll('.organizer-page')[1] as HTMLElement).click();
  clickButton(organizerEl, 'Delete');
  await until(() => document.querySelectorAll('.dialog').length === 2, 'the delete question');
  clickButton([...document.querySelectorAll('.dialog')].pop()!, 'Delete');
  await until(() => document.querySelectorAll('.organizer-page').length === 1, 'the page to go');
  clickButton(organizerEl, 'Done');
  let doc = await PDFDocument.load(app.reader.data);
  check('page changes apply to the open document', doc.getPageCount() === 1 && doc.getPage(0).getRotation().angle === 90);
  check('page changes are not on disk before Save', same(await onDisk(), afterHighlight) && app.reader.dirty);

  // Closing with unsaved changes asks. Cancel stays; Don't Save leaves the file alone.
  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  check('closing with unsaved changes asks first', /Save the changes to/.test(document.querySelector('.dialog h2')?.textContent ?? ''));
  clickButton(document.querySelector('.dialog')!, 'Cancel');
  check('Cancel keeps the document open with its changes', (await closing) === false && app.reader.dirty && document.querySelectorAll('.page').length === 1);
  const closing2 = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(document.querySelector('.dialog')!, 'Don’t Save');
  check('Don’t Save closes and leaves the file as it was', (await closing2) === true && !app.reader.file && same(await onDisk(), afterHighlight));

  // Search finds text and marks it.
  const guide = await dev.create('Search test', await pdf.welcomeGuide());
  await app.reader.open(guide);
  app.reader.toggleFind(true);
  const find = document.querySelector('.find-bar input') as HTMLInputElement;
  find.value = 'signature';
  find.dispatchEvent(new Event('input', { bubbles: true }));
  await until(() => document.querySelectorAll('.match').length > 0 || /No matches/.test(document.querySelector('.find-status')!.textContent ?? ''), 'the search');
  check('search marks the matches on the page', document.querySelectorAll('.match').length >= 2, document.querySelector('.find-status')!.textContent ?? '');
  app.reader.toggleFind(false);
  await app.reader.close();

  await modesTest(check, app);
  await selectionTest(check, app);
  await redactionTest(check, app);
  await pageToolsTest(check, app);
  await ocrTest(check, app);
  await newTilesTest(check, app);
  await toolsTest(check, app);
  await fillSignTest(check, app);
  await signatureImageTest(check, app);
  await splitTest(check, app);
  await passwordTest(check, app);
  await saveSafetyTest(check, app);
  await overlapTest(check, app);
  await unusualOrderTest(check, app);
  await typedTextTest(check, app);
  await turnedAndArabicTest(check, app);
  await longListsTest(check, app);
  await photoTest(check);
  await readingTest(check, app);
  await fitPageTest(check, app);
  await searchPlaceTest(check, app);
  await openingTest(check, app);
  await dialogsTest(check, app);
  await aboutTest(check, app);
  await toolOnPageTest(check, app);
  await resizeTest(check, app);
  await windowLookTest(check, app);
  await sidebarTest(check, app);
  await endsTest(check, app);

  // The window may touch only files the user opened, and cannot reach the network.
  let refused = false;
  await api.read(file.replace('Interface test.pdf', '../settings.json')).catch(() => (refused = true));
  let refusedSave = false;
  await api.save(file.replace('Interface test.pdf', 'Never opened.pdf'), original).catch(() => (refusedSave = true));
  check('the window cannot read or write files the user did not open', refused && refusedSave);
  let offline = false;
  await fetch('https://example.com/').catch(() => (offline = true));
  check('the window cannot reach the network', offline);

  // Removing a file from the list does not delete it.
  await api.forget(file);
  await app.library.refresh();
  check('removing a file from the list leaves the file alone', !card() && same(await onDisk(), afterHighlight));

  await menuTest(check, app, info); // last: it clears the list
}

/** The menu bar follows the window, and clearing the list does not take the open document's Save away. */
async function menuTest(check: Check, app: App, info: AppInfo): Promise<void> {
  const { reader } = app;
  /** Waits until the menu bar allows exactly these of the commands that depend on the document. */
  const depend = ['save', 'saveAs', 'closeDocument', 'print', 'undo', 'redo', 'find', 'nextPage', 'goToPage', 'pages', 'contents', 'info'];
  let shown = '';
  const allows = async (...wanted: string[]) => {
    for (let i = 0; i < 60; i++) {
      const { enabled } = await dev.menu();
      shown = depend.filter((id) => enabled[id]).join();
      if (shown === depend.filter((id) => wanted.includes(id)).join() && enabled.open) return true;
      await wait(50);
    }
    return false;
  };
  const open = ['saveAs', 'closeDocument', 'print', 'find', 'nextPage', 'goToPage', 'pages', 'info'];
  check('without a document the menu bar offers nothing that needs one', !reader.file && (await allows()), shown);
  const file = await dev.create('Menu test', await addOutline(await blank(300, 400, 3), [{ title: 'Second', page: 1 }]));
  const other = await dev.create('Menu test, other', await blank(300, 400));
  await reader.open(file);
  app.show('reader');
  const opened = await allows(...open, 'contents');
  await reader.change((bytes) => pdf.rotatePages(bytes, [0], 90));
  const edited = await allows(...open, 'contents', 'save', 'undo');
  await reader.undo();
  const undone = await allows(...open, 'contents', 'redo');
  check('with one, Save, Undo, Redo and Contents can be chosen when they would do something', opened && edited && undone, JSON.stringify({ opened, edited, undone, shown }));
  app.menu('goToPage');
  const inDialog = await allows('undo', 'redo'); // the text field's own
  clickButton(lastDialog(), 'Cancel');
  check('in a dialog only the Undo and Redo of its text field are left, and the rest comes back after it', inDialog && (await allows(...open, 'contents', 'redo')), shown);

  app.menu('nextPage');
  await until(() => reader.currentPage() === 1, 'the next page');
  app.menu('nextPage');
  await until(() => reader.currentPage() === 2, 'the last page');
  app.menu('nextPage'); // there is none: it stays
  await wait(100);
  const last = reader.currentPage();
  app.menu('previousPage');
  await until(() => reader.currentPage() === 1, 'the page before');
  check('Next Page and Previous Page turn one page, and stop at the last', last === 2);

  // Windows: the web view has the keyboard, so the window passes the menu's shortcuts on. Elsewhere there are none.
  if (info.platform === 'win32') {
    const press = (init: object) => document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, ctrlKey: true, ...init }));
    press({ keyCode: 34 });
    await until(() => reader.currentPage() === 2, 'the page after Ctrl+Page Down');
    press({ keyCode: 71 });
    await until(() => !!document.querySelector('.dialog'), 'Go to Page after Ctrl+G');
    clickButton(lastDialog(), 'Cancel');
    await allows(...open, 'contents', 'redo');
    app.menu('previousPage');
    await until(() => reader.currentPage() === 1, 'the page before');
  }
  check('the shortcuts of the menu bar work from the page', (info.platform === 'win32') === info.shortcuts.length > 0, JSON.stringify(info.shortcuts));

  const listed = (await dev.menu()).recent;
  check('Open Recent lists the newest files first', listed.length > 2 && listed.length <= 10 && listed[0] === `recent:${other}` && listed[1] === `recent:${file}`, listed.join());

  // Settings › Clear list with unsaved changes in the open document.
  await reader.change((bytes) => pdf.rotatePages(bytes, [0], 90));
  app.show('settings');
  await until(() => findButton(app.settings.el, 'Clear list')?.disabled === false, 'Clear list');
  clickButton(app.settings.el, 'Clear list');
  await until(() => findButton(app.settings.el, 'Clear list')?.disabled === true, 'the empty list');
  await until(() => !app.library.el.querySelector('.card'), 'Recent without its cards');
  const cleared = !(await api.recent()).length && !(await dev.menu()).recent.length;
  await wait(2600); // the time after which unsaved changes are kept for a crash
  const kept = (await api.recoveries()).some((r) => r.path === file);
  app.show('reader');
  const saved = await reader.save();
  check('after Clear list the open document is still kept for a crash and can be saved', cleared && kept && saved && !reader.dirty && sameBytes(await dev.read(file), reader.data),
    JSON.stringify({ cleared, kept, saved }));
  await reader.close();
}

/** A line of ordinary size on page 1 of the markup sample: small text shows best when the text layer is off. */
const SMALL_LINE = { text: 'The tenant agrees to pay the monthly rent on or before the first day of each month, to keep the', x: 56, y: 300, size: 11 };

/** A large title on the same page: at the largest zoom it would pass a web view's largest font size (WebView2: 10000 px). */
const BIG_LINE = { text: 'Big Golf', x: 40, y: 90, size: 144 };

/** Three pages: words to mark up, the same on a page turned 90 degrees, and a scanned-looking page with no text. */
async function markupSample(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const first = doc.addPage([612, 792]);
  for (const [line, y] of [['Highlight Bravo here', 660], ['Underline Delta here', 560], ['Strike Echo here', 460]] as const) {
    first.drawText(line, { x: 72, y, size: 36, font, color: rgb(0, 0, 0) });
  }
  for (const { text, ...at } of [SMALL_LINE, BIG_LINE]) first.drawText(text, { ...at, font, color: rgb(0, 0, 0) });
  const turned = doc.addPage([612, 792]);
  turned.drawText('Turned Foxtrot page', { x: 72, y: 660, size: 36, font, color: rgb(0, 0, 0) });
  turned.setRotation(degrees(90));
  const scan = doc.addPage([612, 792]);
  scan.drawRectangle({ x: 72, y: 500, width: 400, height: 40, color: rgb(0.2, 0.2, 0.2) }); // ink, but no text
  return doc.save();
}

const sameBytes = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((v, i) => v === b[i]);

type Px = Awaited<ReturnType<typeof pixels>>;
type Box = { x: number; y: number; width: number; height: number };

/** The share of points on a grid over part of `box` (fractions of its width and height) that pass `test`. */
function share(px: Px, box: Box, from: [number, number], to: [number, number], test: (c: number[]) => boolean): number {
  let hit = 0;
  let all = 0;
  for (let fx = from[0]; fx <= to[0]; fx += 0.05) {
    for (let fy = from[1]; fy <= to[1]; fy += 0.05) {
      all++;
      if (test(px.at(box.x + fx * box.width, box.y + fy * box.height))) hit++;
    }
  }
  return all ? hit / all : 0;
}

/** Reader modes (Markup, Fill & Sign), signing twice in a row, and text markup on selected words. */
async function modesTest(check: (name: string, pass: boolean, detail?: string) => void, app: App): Promise<void> {
  const readerData = () => app.reader.data;
  const reader = (document.querySelector('.reader') as HTMLElement);
  const dock = reader.querySelector('.dock')!;
  const pageAt = (i: number) => reader.querySelectorAll<HTMLElement>('.page')[i];
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const isWhite = (c: number[]) => c[0] > 245 && c[1] > 245 && c[2] > 245;
  const isTinted = (c: number[]) => c[0] > 200 && c[2] < 190; // yellow over paper
  const isRed = (c: number[]) => c[0] > 180 && c[1] < 120 && c[2] < 120;

  const sample = await markupSample();
  const file = await dev.create('Markup test', sample);
  await app.reader.open(file);
  await until(() => reader.querySelectorAll('.page').length === 3, 'the markup sample');
  check('the reader opens in the reading bar', ['Markup', 'Fill & Sign', 'Pages', 'Undo'].every((l) => hasButton(dock, l)) && !hasButton(dock, 'Highlight'),
    dock.textContent ?? '');

  // Fill & Sign: place a signature, and the bar is still Fill & Sign, so the second one is one click away.
  await api.addSignature(await solid('#0000ff', 120, 40));
  clickButton(dock, 'Fill & Sign');
  const signAt = async (x: number, y: number): Promise<boolean> => {
    clickButton(dock, 'Signature');
    await until(() => !!document.querySelector('.signature-use'), 'the saved signatures');
    (document.querySelector('.signature-use') as HTMLElement).click();
    await until(() => !!document.querySelector('.placement'), 'the signature to place');
    const placed = document.querySelector('.placement') as HTMLElement;
    const box = pageAt(0).getBoundingClientRect();
    const at = placed.getBoundingClientRect();
    pointer(placed, 'pointerdown', at.left + at.width / 2, at.top + at.height / 2);
    pointer(placed, 'pointermove', box.left + box.width * x, box.top + box.height * y);
    pointer(placed, 'pointerup', box.left + box.width * x, box.top + box.height * y);
    clickButton(dock, 'Place');
    await settled();
    return hasButton(dock, 'Signature') && hasButton(dock, 'Close Fill & Sign');
  };
  const first = await signAt(0.3, 0.9);
  const second = await signAt(0.7, 0.9);
  let px = await pixels(readerData(), 0);
  const blue = (c: number[]) => c[2] > 200 && c[0] < 60;
  check('signing twice in a row stays in Fill & Sign', first && second && blue(px.at(0.3, 0.9)) && blue(px.at(0.7, 0.9)),
    JSON.stringify({ first, second, a: px.at(0.3, 0.9), b: px.at(0.7, 0.9) }));
  clickButton(dock, 'Close Fill & Sign');

  // Markup on selected text. Where the words are is worked out by the search, not by the text layer that the selection
  // uses (searchPlaceTest checks the search against the font's own widths).
  const wordBox = async (word: string, index: number): Promise<Box> => {
    const doc = await openPdf(readerData());
    const found = (await search(doc, word)).find((m) => m.page === index)!;
    void doc.loadingTask.destroy();
    return found.rects[0];
  };
  const select = async (word: string, index: number) => {
    window.getSelection()?.removeAllRanges();
    pageAt(index).scrollIntoView();
    await until(() => [...pageAt(index).querySelectorAll('.textLayer span')].some((s) => s.textContent?.includes(word)), `the text of page ${index + 1}`);
    const span = [...pageAt(index).querySelectorAll('.textLayer span')].find((s) => s.textContent?.includes(word))!;
    const text = span.firstChild!;
    const range = document.createRange();
    const start = text.textContent!.indexOf(word);
    range.setStart(text, start);
    range.setEnd(text, start + word.length);
    window.getSelection()!.addRange(range);
  };
  const release = (index: number) => {
    const box = pageAt(index).getBoundingClientRect();
    pointer(pageAt(index), 'pointerup', box.left + box.width / 2, box.top + box.height / 2);
  };
  const changed = async (before: Uint8Array) => {
    await until(() => readerData() !== before && !reader.classList.contains('busy'), 'the mark');
    await wait(100);
  };
  clickButton(dock, 'Markup');

  // Selected words in a long line of small text lie over the drawn words at any zoom. Where they are drawn comes from
  // the font's own widths. (WebKitGTK rounds letter widths to whole pixels: they were up to three letters off.)
  {
    const font = await (await PDFDocument.create()).embedFont(StandardFonts.Helvetica);
    /** How far the selected word's ends are from the drawn word's, in points. */
    const distance = async (line: typeof SMALL_LINE, word: string): Promise<number> => {
      await select(word, 0);
      const drawn = pageAt(0).getBoundingClientRect();
      const box = window.getSelection()!.getRangeAt(0).getBoundingClientRect();
      const left = line.x + font.widthOfTextAtSize(line.text.slice(0, line.text.indexOf(word)), line.size);
      const right = left + font.widthOfTextAtSize(word, line.size);
      const points = 612 / drawn.width;
      return Math.max(Math.abs((box.left - drawn.left) * points - left), Math.abs((box.right - drawn.left) * points - right));
    };
    const rezoom = async (zoom: () => void) => {
      const old = pageAt(0).querySelector('.textLayer');
      zoom();
      await until(() => !!pageAt(0).querySelector('.textLayer') && pageAt(0).querySelector('.textLayer') !== old, 'the text at another zoom');
    };
    const off: Record<string, number> = {};
    for (const zoom of [1, 0.8, 1.7]) {
      if (zoom !== 1) await rezoom(() => app.reader.zoomBy(zoom));
      for (const word of ['tenant', 'monthly rent', 'before', 'keep']) off[`${word} at ${zoom}`] = await distance(SMALL_LINE, word);
    }
    check('selected words lie over the drawn words at any zoom', Object.values(off).every((o) => o < 3), JSON.stringify(off));
    await rezoom(() => app.reader.zoomBy(100)); // stops at the largest zoom
    const big = await distance(BIG_LINE, 'Golf');
    check('a selected word in a large title lies over the drawn word at the largest zoom', big < BIG_LINE.size * 0.05, JSON.stringify({ off: big, ratio: window.devicePixelRatio }));
    window.getSelection()?.removeAllRanges();
    pageAt(0).scrollIntoView();
    await rezoom(() => app.reader.zoomFit());
  }

  // Highlight: select first, then choose a colour.
  let before = readerData();
  await select('Bravo', 0);
  clickButton(dock, 'Highlight');
  await until(() => !!document.querySelector('.menu'), 'the highlight colours');
  clickButton(document.querySelector('.menu')!, 'Yellow');
  await changed(before);
  let word = await wordBox('Bravo', 0);
  px = await pixels(readerData(), 0);
  const above = { ...word, y: word.y - word.height * 1.5 };
  const neighbour = { ...word, x: word.x - word.width * 1.3 }; // inside "Highlight", the word before: not marked
  const marked = { word: share(px, word, [0.1, 0.1], [0.9, 0.9], isTinted), above: share(px, above, [0, 0], [1, 1], isWhite), neighbour: share(px, neighbour, [0, 0], [1, 1], isTinted) };
  check('highlight marks the selected text', marked.word > 0.3 && marked.above > 0.9 && marked.neighbour < 0.1 && !window.getSelection()?.toString(),
    JSON.stringify({ box: word, ...marked, selection: window.getSelection()?.toString() }));

  // Underline and strikethrough: choose the tool, then select (applied when the mouse button goes up).
  clickButton(dock, 'Underline');
  before = readerData();
  await select('Delta', 0);
  release(0);
  await changed(before);
  word = await wordBox('Delta', 0);
  px = await pixels(readerData(), 0);
  const lineAt = (from: number, to: number) => {
    let best = 0;
    for (let fy = from; fy <= to; fy += 0.02) best = Math.max(best, share(px, word, [0.2, fy], [0.8, fy], isRed));
    return best;
  };
  check('underline draws a line under the selected text', lineAt(0.6, 1.15) > 0.7 && lineAt(-0.3, 0.3) < 0.2, JSON.stringify({ word, low: lineAt(0.6, 1.15), high: lineAt(-0.3, 0.3) }));
  clickButton(dock, 'Strikethrough');
  before = readerData();
  await select('Echo', 0);
  release(0);
  await changed(before);
  word = await wordBox('Echo', 0);
  px = await pixels(readerData(), 0);
  check('strikethrough draws a line through the selected text', lineAt(0.3, 0.7) > 0.7 && lineAt(1.1, 1.5) < 0.2 && lineAt(-0.5, -0.1) < 0.2,
    JSON.stringify({ word, middle: lineAt(0.3, 0.7) }));

  // On a page turned 90 degrees the words run down the screen; the highlight must still cover them.
  clickButton(dock, 'Highlight');
  await until(() => !!document.querySelector('.menu'), 'the highlight colours');
  clickButton(document.querySelector('.menu')!, 'Yellow');
  before = readerData();
  await select('Foxtrot', 1);
  release(1);
  await changed(before);
  word = await wordBox('Foxtrot', 1);
  px = await pixels(readerData(), 1);
  const beside = { ...word, x: word.x + word.width * 2 };
  check('highlight lands on the selected words on a turned page', word.height > word.width && share(px, word, [0.1, 0.1], [0.9, 0.9], isTinted) > 0.3
    && share(px, beside, [0, 0], [1, 1], isWhite) > 0.9, JSON.stringify({ word, tinted: share(px, word, [0.1, 0.1], [0.9, 0.9], isTinted) }));

  // A page with no text (a scan): nothing is marked, and a hint points to Draw.
  before = readerData();
  window.getSelection()?.removeAllRanges();
  pageAt(2).scrollIntoView();
  await until(() => pageAt(2).dataset.text !== undefined, 'the scanned page');
  const box = pageAt(2).getBoundingClientRect();
  pointer(pageAt(2), 'pointerdown', box.left + box.width * 0.3, box.top + box.height * 0.35);
  pointer(pageAt(2), 'pointerup', box.left + box.width * 0.7, box.top + box.height * 0.35);
  await until(() => /no text to mark up/.test(document.querySelector('.toast')?.textContent ?? ''), 'the no-text hint');
  check('a page with no text shows a hint and marks nothing', readerData() === before && /Use Draw/.test(document.querySelector('.toast')?.textContent ?? ''));

  // Leave without saving: the sample file is left as it was.
  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(document.querySelector('.dialog')!, 'Don’t Save');
  check('leaving without saving keeps the file as it was', (await closing) === true && sameBytes(await dev.read(file), sample) && !app.reader.file);
}

/** The Tools view: today's tools, and Extract Pages from a recent file and from a picked one. Neither source changes. */
async function toolsTest(check: (name: string, pass: boolean, detail?: string) => void, app: App): Promise<void> {
  const rail = document.querySelector('.rail')!;
  const view = app.tools.el;
  const widths = async (bytes: Uint8Array) => (await PDFDocument.load(bytes)).getPages().map((p) => p.getWidth());
  const lastDialog = () => [...document.querySelectorAll<HTMLElement>('.dialog')].pop()!;
  const toastText = () => document.querySelector('.toast')?.textContent ?? '';

  const made = await PDFDocument.create();
  for (const width of [200, 300, 400]) made.addPage([width, 500]);
  const sourceBytes = await made.save();
  const source = await dev.create('Extract source', sourceBytes);
  const listedBefore = (await api.recent()).find((f) => f.path === source)!.opened;

  clickButton(rail, 'Tools');
  const sections = [...view.querySelectorAll('.tool-section h2')].map((e) => e.textContent);
  const tiles = [...view.querySelectorAll('.tool-section')].map((s) => [...s.querySelectorAll('.row-title')].map((t) => t.textContent));
  check('the Tools view lists every tool in its section, Enhance included', !view.hidden && JSON.stringify(sections) === '["Create","Combine & split","Protect & optimize","Enhance"]'
    && JSON.stringify(tiles) === JSON.stringify([['Create from Images', 'Export as Images'], ['Merge PDFs', 'Extract Pages', 'Split PDF'],
      ['Password-protect', 'Compress', 'Redact'], ['Make Searchable', 'Page Numbers', 'Watermark']])
    && !hasButton(view, 'Scan Document'), JSON.stringify({ sections, tiles }));

  // From a recent file: pick it, tick pages 1 and 3, Extract, and say where to save.
  const extractFrom = async (choose: () => void, tick: number[], out: string) => {
    clickButton(view, 'Extract Pages');
    await until(() => !!document.querySelector('.dialog.picker'), 'the document picker');
    await until(() => document.querySelectorAll('.picker-row').length > 1, 'the recent files');
    choose();
    await until(() => document.querySelectorAll('.dialog.extract .organizer-page').length > 0, 'the pages to extract');
    for (const i of tick) (document.querySelectorAll('.dialog.extract .organizer-page')[i] as HTMLElement).click();
    await dev.answer({ save: out });
    clickButton(lastDialog(), 'Extract');
    await until(() => !document.querySelector('.dialog.extract') && /^Saved/.test(toastText()), 'the extracted file');
  };
  const out = source.replace(/[^\\/]+$/, 'Extract out.pdf');
  await extractFrom(() => clickButton(document.querySelector('.dialog.picker')!, 'Extract source'), [0, 2], out);
  const entry = (await api.recent()).find((f) => f.path === source);
  check('Extract Pages saves the chosen pages and leaves the source alone',
    sameBytes(await dev.read(source), sourceBytes) && JSON.stringify(await widths(await dev.read(out))) === '[200,400]'
    && !app.reader.file && !view.hidden && entry?.opened === listedBefore && /2 pages/.test(toastText()),
    JSON.stringify({ toast: toastText(), reader: app.reader.file, opened: [entry?.opened, listedBefore] }));

  // From Browse…: the picked file is read once and is not added to the recent list.
  const picked = await dev.write('Picked source', sourceBytes);
  const out2 = source.replace(/[^\\/]+$/, 'Extract out 2.pdf');
  await dev.answer({ pick: picked });
  await extractFrom(() => clickButton(document.querySelector('.dialog.picker')!, 'Browse…'), [1], out2);
  const recent = (await api.recent()).map((f) => f.path);
  let readable = true;
  await api.read(picked).catch(() => (readable = false));
  check('Extract Pages from a picked file does not list it or open it', sameBytes(await dev.read(picked), sourceBytes) && !recent.includes(picked)
    && !readable && JSON.stringify(await widths(await dev.read(out2))) === '[300]' && !app.reader.file, JSON.stringify({ recent, readable }));

  // The new file may never replace its source.
  await dev.answer({ save: source });
  clickButton(view, 'Extract Pages');
  await until(() => document.querySelectorAll('.picker-row').length > 1, 'the recent files');
  clickButton(document.querySelector('.dialog.picker')!, 'Extract source');
  await until(() => document.querySelectorAll('.dialog.extract .organizer-page').length > 0, 'the pages to extract');
  (document.querySelector('.dialog.extract .organizer-page') as HTMLElement).click();
  clickButton(lastDialog(), 'Extract');
  await until(() => /would replace a file it is made from/.test(toastText()), 'the refusal');
  check('Extract Pages never saves over its source', sameBytes(await dev.read(source), sourceBytes) && !!document.querySelector('.dialog.extract'));
  clickButton(lastDialog(), 'Cancel');

  // The source open in the reader with an unsaved change (page 2 deleted): Extract takes the pages as they are shown,
  // says so, and its result may not replace the open file.
  await app.reader.open(source);
  await until(() => document.querySelectorAll('.reader .page').length === 3, 'the source in the reader');
  await app.reader.change((bytes) => pdf.deletePages(bytes, [1]));
  clickButton(rail, 'Tools');
  clickButton(view, 'Extract Pages');
  await until(() => document.querySelectorAll('.picker-row').length > 1, 'the recent files');
  clickButton(document.querySelector('.dialog.picker')!, 'Extract source');
  await until(() => document.querySelectorAll('.dialog.extract .organizer-page').length > 0, 'the pages to extract');
  const shown = document.querySelectorAll('.dialog.extract .organizer-page').length;
  const said = /unsaved changes/.test(document.querySelector('.dialog.extract')?.textContent ?? '');
  (document.querySelectorAll('.dialog.extract .organizer-page')[1] as HTMLElement).click();
  await dev.answer({ save: source });
  document.querySelector('.toast')?.remove();
  clickButton(lastDialog(), 'Extract');
  await until(() => /would replace a file it is made from, or the open document/.test(toastText()), 'the refusal');
  const out3 = source.replace(/[^\\/]+$/, 'Extract out 3.pdf');
  await dev.answer({ save: out3 });
  await until(() => !findButton(lastDialog(), 'Extract')?.disabled, 'Extract to be ready again');
  document.querySelector('.toast')?.remove();
  clickButton(lastDialog(), 'Extract');
  await until(() => !document.querySelector('.dialog.extract') && /^Saved/.test(toastText()), 'the extracted file');
  check('Extract Pages from the open document uses its unsaved changes and never saves over it',
    shown === 2 && said && JSON.stringify(await widths(await dev.read(out3))) === '[400]' && sameBytes(await dev.read(source), sourceBytes) && app.reader.dirty,
    JSON.stringify({ shown, said }));
  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(document.querySelector('.dialog')!, 'Don’t Save');
  await closing;
  app.show('documents');
}

type Check = (name: string, pass: boolean, detail?: string) => void;

/** The new Tools tiles open the right thing; the Markup bar and the More menu have every new item. */
async function newTilesTest(check: Check, app: App): Promise<void> {
  const rail = document.querySelector('.rail')!;
  const view = app.tools.el;
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const made = await PDFDocument.create();
  made.addPage([612, 792]);
  await dev.create('Tiles test', await made.save());
  const pick = async (tile: string) => {
    clickButton(rail, 'Tools');
    clickButton(view, tile);
    await until(() => !!document.querySelector('.dialog.picker .picker-row[aria-label="Tiles test"]'), `the ${tile} picker`);
    clickButton(document.querySelector('.dialog.picker')!, 'Tiles test');
  };
  const sheetFor = async (tile: string, sheet: string) => {
    await pick(tile);
    await until(() => !!document.querySelector(`.dialog.${sheet}`), `the ${tile} sheet`);
    const opened = app.reader.file.endsWith('Tiles test.pdf') && !reader.hidden;
    clickButton(document.querySelector(`.dialog.${sheet}`)!, 'Cancel');
    await wait(100);
    return opened;
  };
  const results = {
    numbers: await sheetFor('Page Numbers', 'page-numbers'),
    watermark: await sheetFor('Watermark', 'watermark'),
    ocr: await sheetFor('Make Searchable', 'ocr'),
  };
  await pick('Redact');
  await until(() => findButton(dock, 'Redact')?.getAttribute('aria-pressed') === 'true', 'Redact to be chosen');
  const labels = [...dock.querySelectorAll('.tool')].map((b) => b.textContent?.trim() || b.getAttribute('aria-label'));
  check('Page Numbers, Watermark, Make Searchable and Redact open the file in the reader with their tool on top',
    Object.values(results).every(Boolean) && app.reader.file.endsWith('Tiles test.pdf'), JSON.stringify(results));
  check('the Markup bar has every tool, in order', JSON.stringify(labels) === JSON.stringify(['Close Markup', 'Highlight', 'Underline', 'Strikethrough', 'Text', 'Draw', 'Shapes', 'Comment', 'Redact', 'Undo', 'Redo']),
    JSON.stringify(labels));
  const more = findButton(reader.querySelector('.reader-bar')!, 'More')!;
  more.click();
  await until(() => !!document.querySelector('.menu'), 'the More menu');
  const items = [...document.querySelectorAll('.menu button')].map((b) => b.textContent?.trim());
  document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  document.querySelector('.menu')?.remove();
  check('the More menu has Make Searchable, Page Numbers and Watermark', ['Make Searchable…', 'Page Numbers…', 'Watermark…'].every((l) => items.includes(l)), JSON.stringify(items));
  clickButton(dock, 'Close Markup');
  await app.reader.close();

  // Compress and Export as Images read the file once and never open it.
  const compressOpened = await (async () => {
    await pick('Compress');
    await until(() => !!document.querySelector('.dialog.compress'), 'the Compress sheet');
    clickButton(document.querySelector('.dialog.compress')!, 'Cancel');
    return !!app.reader.file;
  })();
  await pick('Export as Images');
  await until(() => !!document.querySelector('.dialog.export'), 'the Export sheet');
  clickButton(document.querySelector('.dialog.export')!, 'Cancel');
  check('Compress and Export as Images show their sheets without opening the file', !compressOpened && !app.reader.file);
}

/** A Letter page "scanned" at 150 dpi: a picture of text, with no text in the PDF. */
async function scannedPage(text: string, rtl: boolean): Promise<Uint8Array> {
  const canvas = document.createElement('canvas');
  canvas.width = 1275;
  canvas.height = 1650;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = '#ffffff';
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.fillStyle = '#16181d';
  ctx.font = '72px Arial, "Geeza Pro", "Noto Sans Arabic", sans-serif';
  ctx.textBaseline = 'top';
  ctx.direction = rtl ? 'rtl' : 'ltr';
  ctx.textAlign = rtl ? 'right' : 'left';
  ctx.fillText(text, rtl ? 1150 : 125, 220);
  return toPng(canvas);
}

/** Make Searchable on a document with two scanned pages and one with text; Cancel; the pages look the same. */
async function ocrTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const made = await PDFDocument.create();
  const font = await made.embedFont(StandardFonts.Helvetica);
  for (const scan of [await scannedPage('Invoice total 1250', false), null, await scannedPage('فاتورة الكهرباء', true)]) {
    const page = made.addPage([612, 792]);
    if (scan) page.drawImage(await made.embedPng(scan), { x: 0, y: 0, width: 612, height: 792 });
    else page.drawText('This page has real text', { x: 72, y: 700, size: 24, font });
  }
  const file = await dev.create('Searchable test', await made.save());
  await app.reader.open(file);
  await until(() => reader.querySelectorAll('.page').length === 3, 'the scanned sample');
  const opened = app.reader.data;
  const sheet = () => document.querySelector<HTMLElement>('.dialog.ocr');
  const found = async (bytes: Uint8Array, word: string) => {
    const doc = await openPdf(bytes);
    const matches = await search(doc, word);
    void doc.loadingTask.destroy();
    return matches.map((m) => m.page);
  };

  // Cancel while the first page is being read: nothing changes.
  void app.reader.makeSearchable();
  await until(() => !!sheet(), 'the Make Searchable sheet');
  const said = sheet()!.querySelector('.hint')?.textContent ?? '';
  clickButton(sheet()!, 'Make Searchable');
  await until(() => /Reading page/.test(sheet()?.textContent ?? ''), 'the first page to be read');
  clickButton(sheet()!, 'Cancel');
  await wait(1500);
  check('Make Searchable says which pages it reads, and Cancel changes nothing', /2 of 3 pages have no text yet/.test(said) && !sheet() && app.reader.data === opened && !app.reader.dirty, said);

  // The whole run: English on page 1 and Arabic on page 3 can be found; page 2 is left alone.
  void app.reader.makeSearchable();
  await until(() => !!sheet(), 'the Make Searchable sheet');
  clickButton(sheet()!, 'Make Searchable');
  for (let i = 0; i < 1200 && app.reader.data === opened && !/No text|could|Error/i.test(sheet()?.querySelector('.split-status')?.textContent ?? ''); i++) await wait(100);
  await settled();
  const after = app.reader.data;
  const [english, arabic, real] = [await found(after, 'Invoice'), await found(after, 'فاتورة'), await found(after, 'real text')];
  check('after Make Searchable an English word and an Arabic word on scanned pages are found by search', english.includes(0) && arabic.includes(2) && real.join() === '1' && app.reader.dirty,
    JSON.stringify({ english, arabic, real, status: sheet()?.textContent }));
  // The page looks exactly as before: the text is invisible.
  const [a, b] = [await pixels(opened, 0), await pixels(after, 0)];
  let differ = 0;
  let all = 0;
  for (let x = 0; x < 1; x += 0.005) {
    for (let y = 0; y < 1; y += 0.005) {
      all++;
      const [p, q] = [a.at(x, y), b.at(x, y)];
      if (p.some((v, k) => Math.abs(v - q[k]) > 8)) differ++;
    }
  }
  check('Make Searchable does not change how a page looks', differ / all <= 0.01, `${differ} of ${all} sample points differ`);
  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(document.querySelector('.dialog')!, 'Don’t Save');
  await closing;
}

/** Page Numbers and Watermark on the open document, Compress and Export as Images on a file. */
async function pageToolsTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const sheet = (name: string) => document.querySelector<HTMLElement>(`.dialog.${name}`);
  const made = await PDFDocument.create();
  made.addPage([612, 792]);
  made.addPage([612, 792]).setRotation(degrees(90));
  const file = await dev.create('Page tools test', await made.save());
  await app.reader.open(file);
  await until(() => reader.querySelectorAll('.page').length === 2, 'the page tools sample');
  const opened = app.reader.data;

  // Page Numbers: "Page 1 of 2" format, bottom centre, also on the turned page.
  void app.reader.pageNumbers();
  await until(() => !!sheet('page-numbers')?.querySelector('.preview-number'), 'the Page Numbers sheet');
  const format = sheet('page-numbers')!.querySelector('select[aria-label="Format"]') as HTMLSelectElement;
  format.value = 'page-n-of-total';
  format.dispatchEvent(new Event('input', { bubbles: true }));
  const previewed = sheet('page-numbers')!.querySelector('.preview-number')!.textContent;
  clickButton(sheet('page-numbers')!, 'Add');
  await until(() => app.reader.data !== opened, 'the page numbers');
  await settled();
  const numbered = app.reader.data;
  let doc = await openPdf(numbered);
  const second = (await search(doc, 'Page 2 of 2')).find((m) => m.page === 1)?.rects[0];
  void doc.loadingTask.destroy();
  check('Page Numbers previews and numbers every page at the foot of the page as shown', previewed === 'Page 1 of 2' && !!second && second.y > 0.9 && Math.abs(second.x + second.width / 2 - 0.5) < 0.03 && app.reader.dirty,
    JSON.stringify({ previewed, second }));

  // Watermark in Arabic: drawn by the window (shaped), see-through, in the middle of the page.
  void app.reader.watermark();
  await until(() => !!sheet('watermark'), 'the Watermark sheet');
  typeInto(sheet('watermark')!.querySelector('input[aria-label="Watermark text"]') as HTMLInputElement, 'سري للغاية');
  clickButton(sheet('watermark')!, 'Add');
  await until(() => app.reader.data !== numbered, 'the watermark');
  await settled();
  const px = await pixels(app.reader.data, 0);
  let inked = 0;
  for (let x = 0.2; x < 0.8; x += 0.01) for (let y = 0.3; y < 0.7; y += 0.01) if (px.at(x, y)[0] < 235) inked++;
  const corner = px.at(0.05, 0.05);
  check('an Arabic watermark is drawn across the middle, see-through', inked > 40 && corner[0] > 245 && px.at(0.5, 0.5)[0] > 60, JSON.stringify({ inked }));
  clickButton(dock, 'Undo');
  await until(() => app.reader.data === numbered, 'the undo');
  await settled();
  clickButton(dock, 'Undo');
  await until(() => app.reader.data === opened, 'the second undo');
  await settled();
  check('Undo takes the watermark and the numbers off again', !app.reader.dirty);
  await app.reader.close();

  // Compress: a file with a photo-like picture; the copy is smaller, the source is not changed.
  const canvas = document.createElement('canvas');
  canvas.width = 1200;
  canvas.height = 900;
  const ctx = canvas.getContext('2d')!;
  const noise = ctx.createImageData(1200, 900);
  for (let i = 0; i < noise.data.length; i++) noise.data[i] = i % 4 === 3 ? 255 : (Math.random() * 255) | 0;
  ctx.putImageData(noise, 0, 0);
  const photo = await pdf.imagesToPdf([{ bytes: await toPng(canvas), type: 'png' }]);
  const source = await dev.create('Compress source', photo);
  const folder = source.replace(/[\\/][^\\/]+$/, '');
  const target = `${folder}/Compress source (compressed).pdf`;
  await dev.answer({ save: target });
  const compressing = compressSheet({ name: 'Compress source', path: source, bytes: photo });
  await until(() => !!sheet('compress'), 'the Compress sheet');
  clickButton(sheet('compress')!, 'Compress');
  await until(() => /Saved|small|could/.test(sheet('compress')?.querySelector('.split-status')?.textContent ?? ''), 'the compressed copy', 60);
  const said = sheet('compress')!.querySelector('.split-status')!.textContent;
  clickButton(sheet('compress')!, 'Done');
  const savedAt = await compressing;
  const small = savedAt ? await dev.read(savedAt) : new Uint8Array();
  doc = await openPdf(small);
  const pagesThere = doc.numPages;
  void doc.loadingTask.destroy();
  // Windows gives the saved path with backslashes; compare the paths, not their separators.
  const samePath = (a: string | null | undefined, b: string) => a?.replace(/\\/g, '/') === b.replace(/\\/g, '/');
  check('Compress saves a smaller copy and leaves the source alone', samePath(savedAt, target) &&small.length < photo.length * 0.6 && pagesThere === 1
    && sameBytes(await dev.read(source), photo), JSON.stringify({ said, from: photo.length, to: small.length }));
  const plain = await dev.create('Compress plain', await pdf.welcomeGuide());
  void compressSheet({ name: 'Compress plain', path: plain, bytes: await dev.read(plain) });
  await until(() => !!sheet('compress'), 'the Compress sheet');
  clickButton(sheet('compress')!, 'Compress');
  await until(() => /small as it can be/.test(sheet('compress')?.querySelector('.split-status')?.textContent ?? ''), 'the no-gain message');
  check('Compress says when a file is already as small as it can be', sheet('compress')!.querySelector('.split-status')!.textContent === 'This file is already as small as it can be.');
  clickButton(sheet('compress')!, 'Cancel');

  // Export as Images: three Letter pages at 300 dpi, as PNGs named so they sort.
  const three = await blank(612, 792, 3);
  const exportSource = await dev.create('Export source', three);
  await dev.answer({ folder });
  const exporting = exportImages({ name: 'Export source', path: exportSource, bytes: three });
  await until(() => !!sheet('export'), 'the Export sheet');
  const print = sheet('export')!.querySelector('input[value="300"]') as HTMLInputElement;
  print.checked = true;
  print.dispatchEvent(new Event('change', { bubbles: true }));
  clickButton(sheet('export')!, 'Export');
  const written = (await exporting) ?? [];
  const first = written[0] ? await dev.read(written[0]) : new Uint8Array(24);
  const view = new DataView(first.buffer, first.byteOffset, first.byteLength);
  const size = [view.getUint32(16), view.getUint32(20)];
  check('Export as Images saves each page as a picture, named in order, at 300 dpi', written.map((f) => f.replace(/^.*[\\/]/, '')).join('|') === 'Export source page 1.png|Export source page 2.png|Export source page 3.png'
    && size[0] === 2550 && size[1] === 3300 && sameBytes(await dev.read(exportSource), three), JSON.stringify({ written, size }));
}

/** Markup › Redact: areas by dragging and by selecting text, the questions, Apply, and what is left in the file. */
async function redactionTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const pageAt = (i: number) => reader.querySelectorAll<HTMLElement>('.page')[i];
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const made = await PDFDocument.create();
  const font = await made.embedFont(StandardFonts.Helvetica);
  const first = made.addPage([612, 792]);
  first.drawText('Secret Kilo word', { x: 72, y: 660, size: 36, font });
  first.drawText('Keep Lima here', { x: 72, y: 560, size: 36, font });
  made.addPage([612, 792]).drawText('Second page November', { x: 72, y: 660, size: 36, font });
  const sample = await made.save();
  const file = await dev.create('Redaction test', sample);
  await app.reader.open(file);
  await until(() => reader.querySelectorAll('.page').length === 2, 'the redaction sample');
  const opened = app.reader.data;
  const found = async (bytes: Uint8Array, word: string) => {
    const doc = await openPdf(bytes);
    const matches = await search(doc, word);
    void doc.loadingTask.destroy();
    return matches;
  };
  const kilo = (await found(sample, 'Kilo'))[0].rects[0];
  const at = (i: number, fx: number, fy: number) => {
    const box = pageAt(i).getBoundingClientRect();
    return [box.left + box.width * fx, box.top + box.height * fy] as const;
  };
  const dragBox = (r: Box) => {
    const [x1, y1] = at(0, r.x - 0.01, r.y - 0.01);
    const [x2, y2] = at(0, r.x + r.width + 0.01, r.y + r.height + 0.01);
    pointer(pageAt(0), 'pointerdown', x1, y1);
    pointer(pageAt(0), 'pointermove', x2, y2);
    pointer(pageAt(0), 'pointerup', x2, y2);
  };

  clickButton(dock, 'Markup');
  clickButton(dock, 'Redact');
  dragBox(kilo);
  check('a dragged area is marked in red and waits for Apply; nothing is changed yet', app.reader.pendingCount === 1 && !!pageAt(0).querySelector('.redact-box')
    && hasButton(dock, 'Apply (1)') && app.reader.data === opened && !app.reader.dirty, JSON.stringify({ pending: app.reader.pendingCount }));

  // Closing Markup with areas waiting asks; Cancel keeps them, Discard drops them.
  clickButton(dock, 'Close Markup');
  await until(() => !!document.querySelector('.dialog'), 'the redaction question');
  const asked = document.querySelector('.dialog h2')?.textContent;
  clickButton(lastDialog(), 'Cancel');
  await wait(50);
  const kept = app.reader.pendingCount === 1 && hasButton(dock, 'Redact');
  clickButton(dock, 'Close Markup');
  await until(() => !!document.querySelector('.dialog'), 'the redaction question');
  clickButton(lastDialog(), 'Discard');
  await until(() => hasButton(dock, 'Markup'), 'the reading bar');
  check('leaving Markup with areas waiting asks “Apply the redactions?”; Cancel keeps them, Discard drops them',
    asked === 'Apply the redactions?' && kept && app.reader.pendingCount === 0 && !pageAt(0).querySelector('.redact-box') && app.reader.data === opened, asked ?? '');

  // Selected text is marked too. Then Apply, after the warning.
  clickButton(dock, 'Markup');
  clickButton(dock, 'Redact');
  await until(() => [...pageAt(0).querySelectorAll('.textLayer span')].some((s) => s.textContent?.includes('Lima')), 'the text layer');
  const span = [...pageAt(0).querySelectorAll('.textLayer span')].find((s) => s.textContent?.includes('Lima'))!;
  const range = document.createRange();
  const startAt = span.textContent!.indexOf('Lima');
  range.setStart(span.firstChild!, startAt);
  range.setEnd(span.firstChild!, startAt + 4);
  window.getSelection()!.removeAllRanges();
  window.getSelection()!.addRange(range);
  pointer(pageAt(0), 'pointerup', ...at(0, 0.5, 0.5));
  await until(() => app.reader.pendingCount === 1, 'the selected text to be marked');
  dragBox(kilo);
  clickButton(dock, 'Apply (2)');
  await until(() => !!document.querySelector('.dialog'), 'the apply warning');
  const warning = lastDialog().textContent ?? '';
  clickButton(lastDialog(), 'Apply');
  // Rendering the page at 300 dpi takes more than 5 seconds on a slow CI machine (seen on Linux).
  await until(() => app.reader.data !== opened, 'the redaction', 60);
  await settled();
  const after = app.reader.data;
  const px = await pixels(after, 0);
  const black = px.at(kilo.x + kilo.width / 2, kilo.y + kilo.height / 2);
  check('Apply warns first, then the words are gone from the text and the areas are black', /Apply Redactions\?/.test(warning) && /removes everything under the boxes for good/.test(warning)
    && (await found(after, 'Kilo')).length === 0 && (await found(after, 'Lima')).length === 0 && (await found(after, 'Secret')).length === 0
    && black.every((v) => v < 30) && !hasButton(dock, 'Apply (1)') && app.reader.pendingCount === 0 && app.reader.dirty, JSON.stringify({ black }));
  check('the other page keeps its text', (await found(after, 'November')).some((m) => m.page === 1));
  clickButton(dock, 'Undo');
  await until(() => app.reader.data !== after, 'the undo');
  await settled();
  check('Undo brings the redacted page back', (await found(app.reader.data, 'Kilo')).length === 1);

  check('back to the file as it was, nothing to save', !app.reader.dirty);

  // Undo with areas waiting asks first (an older version may have other pages): Discard drops them, then undoes.
  const red = await solid('#ff0000');
  await app.reader.change((b) => pdf.stamp(b, 1, red, { x: 0.1, y: 0.1, width: 0.2, height: 0.1 }));
  const stamped = app.reader.data;
  app.reader.addRedaction(0, { x: 0.1, y: 0.1, width: 0.3, height: 0.1 });
  clickButton(dock, 'Undo');
  await until(() => !!document.querySelector('.dialog'), 'the question on Undo');
  const askedOnUndo = document.querySelector('.dialog h2')?.textContent;
  clickButton(lastDialog(), 'Discard');
  await until(() => app.reader.data !== stamped, 'the undo after Discard');
  await settled();
  check('Undo with areas waiting asks first; Discard drops them and then undoes', askedOnUndo === 'Apply the redactions?' && app.reader.pendingCount === 0 && sameBytes(app.reader.data, opened),
    JSON.stringify({ askedOnUndo, pending: app.reader.pendingCount }));

  // Save and Save As with areas waiting ask too; Cancel saves nothing.
  await app.reader.change((b) => pdf.stamp(b, 1, red, { x: 0.1, y: 0.1, width: 0.2, height: 0.1 }));
  app.reader.addRedaction(0, { x: 0.1, y: 0.1, width: 0.3, height: 0.1 });
  const onDisk = await dev.read(file);
  const saving = app.reader.save();
  await until(() => !!document.querySelector('.dialog'), 'the question on Save');
  const askedOnSave = document.querySelector('.dialog h2')?.textContent;
  clickButton(lastDialog(), 'Cancel');
  const savedAnyway = await saving;
  check('Save with areas waiting asks first, and Cancel saves nothing', askedOnSave === 'Apply the redactions?' && savedAnyway === false
    && sameBytes(await dev.read(file), onDisk) && app.reader.pendingCount === 1, JSON.stringify({ askedOnSave, savedAnyway }));

  // Closing asks about the areas, then about the unsaved stamp.
  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the redaction question');
  clickButton(lastDialog(), 'Discard');
  await until(() => /Save the changes/.test(document.querySelector('.dialog h2')?.textContent ?? ''), 'the save question');
  clickButton(lastDialog(), 'Don’t Save');
  await closing;
}

/**
 * The share of what the reader shows inside `rect` (page fractions) of a page that passes `test`: the page picture
 * and the marks' own canvases laid over it, composited as on screen.
 */
function onScreen(pageEl: HTMLElement, rect: Box, test: (r: number, g: number, b: number) => boolean): number {
  const box = pageEl.getBoundingClientRect();
  const probe = document.createElement('canvas');
  probe.width = Math.max(1, Math.round(rect.width * box.width));
  probe.height = Math.max(1, Math.round(rect.height * box.height));
  const ctx = probe.getContext('2d')!;
  for (const c of pageEl.querySelectorAll<HTMLCanvasElement>('canvas.sheet, canvas.mark-canvas')) {
    const r = c.getBoundingClientRect();
    if (!r.width || !r.height) continue;
    ctx.drawImage(c, 0, 0, c.width, c.height, r.left - box.left - rect.x * box.width, r.top - box.top - rect.y * box.height, r.width, r.height);
  }
  const { data } = ctx.getImageData(0, 0, probe.width, probe.height);
  let hit = 0;
  for (let i = 0; i < data.length; i += 4) if (data[i + 3] > 200 && test(data[i], data[i + 1], data[i + 2])) hit++;
  return hit / (probe.width * probe.height);
}

/** Is a comment's yellow note drawn on the reader's page inside `rect`? */
function noteOnScreen(pageEl: HTMLElement, rect: Box): boolean {
  return onScreen(pageEl, rect, (r, g, b) => r > 200 && g > 170 && b < 140) > 0.2;
}

/** Selecting a mark (move, resize, Delete, Undo), Shapes and Comment, driven with pointer events and keys. */
async function selectionTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const page = () => reader.querySelector<HTMLElement>('.page')!;
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const blue = (c: number[]) => c[2] > 200 && c[0] < 60;
  const isWhite = (c: number[]) => c[0] > 245 && c[1] > 245 && c[2] > 245;
  const file = await dev.create('Selection test', await blank(612, 792, 1));
  await app.reader.open(file);
  await until(() => !!page() && page().dataset.painted !== undefined, 'the page');
  const placedAt = { x: 0.2, y: 0.2, width: 0.2, height: 0.05 };
  await app.reader.change(async (b) => pdf.stamp(b, 0, await solid('#0000ff', 160, 40), placedAt));
  const marks = () => pdf.marks(app.reader.data, 0);
  const at = (fx: number, fy: number) => {
    const box = page().getBoundingClientRect();
    return [box.left + box.width * fx, box.top + box.height * fy] as const;
  };
  const clickAt = (fx: number, fy: number) => {
    const [x, y] = at(fx, fy);
    page().dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0 }));
  };
  const drag = (el: Element, from: readonly [number, number], to: readonly [number, number]) => {
    pointer(el, 'pointerdown', ...from);
    pointer(el, 'pointermove', (from[0] + to[0]) / 2, (from[1] + to[1]) / 2);
    pointer(el, 'pointermove', ...to);
    pointer(el, 'pointerup', ...to);
  };
  const box = () => reader.querySelector<HTMLElement>('.mark-selection');

  // Click the signature: it is selected, with corner handles and Delete.
  window.getSelection()?.removeAllRanges();
  clickAt(0.3, 0.225);
  await until(() => !!box(), 'the selection');
  const original = (await marks())[0];
  check('clicking a mark selects it, with handles and Delete', !!box()?.querySelector('.corner.se') && hasButton(box()!, 'Delete') && app.reader.selectedMark?.mark.id === original.id,
    JSON.stringify(app.reader.selectedMark));

  // Drag it down and right, then resize it from its lower-right corner.
  let before = app.reader.data;
  drag(box()!, at(0.3, 0.225), at(0.6, 0.625));
  await until(() => app.reader.data !== before && !!box(), 'the move');
  await settled();
  const afterMove = (await marks())[0];
  let px = await pixels(app.reader.data, 0);
  check('dragging a selected signature moves it (the same mark, one Undo step)', afterMove.id === original.id && Math.abs(afterMove.rect.x - 0.5) < 0.01 && Math.abs(afterMove.rect.y - 0.6) < 0.01
    && Math.abs(afterMove.rect.width - 0.2) < 1e-6 && blue(px.at(0.6, 0.625)) && isWhite(px.at(0.3, 0.225)), JSON.stringify(afterMove.rect));
  before = app.reader.data;
  const corner = box()!.querySelector('.corner.se')!;
  const c = corner.getBoundingClientRect();
  const [cx, cy] = [c.left + c.width / 2, c.top + c.height / 2];
  drag(corner, [cx, cy], [cx + page().getBoundingClientRect().width * 0.1, cy]);
  await until(() => app.reader.data !== before && !!box(), 'the resize');
  await settled();
  const afterResize = (await marks())[0];
  check('dragging a corner resizes it and keeps its proportions', Math.abs(afterResize.rect.width - 0.3) < 0.01 && Math.abs(afterResize.rect.height / afterResize.rect.width - original.rect.height / original.rect.width) < 1e-3
    && Math.abs(afterResize.rect.x - 0.5) < 1e-3, JSON.stringify(afterResize.rect));

  // Delete with the keyboard, then Undo three times: back to the signature as it was placed.
  before = app.reader.data;
  box()!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Delete', bubbles: true, cancelable: true }));
  await until(() => app.reader.data !== before, 'the delete');
  await settled();
  const gone = (await marks()).length === 0 && !box();
  for (let i = 0; i < 3; i++) {
    clickButton(dock, 'Undo');
    await wait(300);
    await settled();
  }
  const back = (await marks())[0];
  px = await pixels(app.reader.data, 0);
  check('Delete removes it, and Undo three times puts it back where it was placed', gone && !!back && back.id === original.id
    && ['x', 'y', 'width', 'height'].every((k) => Math.abs(back.rect[k as 'x'] - original.rect[k as 'x']) < 1e-6) && blue(px.at(0.3, 0.225)), JSON.stringify(back?.rect));

  // Five quick Shift+Right nudges (10 pt each) while the first is still being written: none is dropped.
  window.getSelection()?.removeAllRanges();
  clickAt(0.3, 0.225);
  await until(() => !!box(), 'the selection again');
  for (let i = 0; i < 5; i++) box()!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', shiftKey: true, bubbles: true, cancelable: true }));
  const expectedX = back.rect.x + 50 / 612;
  for (let i = 0; i < 100; i++) {
    await wait(50);
    const now = (await marks())[0];
    if (Math.abs(now.rect.x - expectedX) < 1e-6 && !reader.classList.contains('busy')) break;
  }
  const nudged = (await marks())[0];
  check('quick arrow nudges all count: five Shift+Right move the mark 50 pt', Math.abs(nudged.rect.x - expectedX) < 1e-6 && Math.abs(nudged.rect.y - back.rect.y) < 1e-9
    && Math.abs((box()?.getBoundingClientRect().left ?? 0) - page().getBoundingClientRect().left - expectedX * page().getBoundingClientRect().width) < 3,
  JSON.stringify({ got: nudged.rect.x * 612, expected: expectedX * 612 }));
  box()?.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));

  // Shapes: a rectangle dragged on the page, and the bar stays in Shapes.
  clickButton(dock, 'Markup');
  const labels = [...dock.querySelectorAll('.tool')].map((b) => b.textContent?.trim() || b.getAttribute('aria-label'));
  check('the Markup bar has Shapes and Comment', ['Highlight', 'Underline', 'Strikethrough', 'Text', 'Draw', 'Shapes', 'Comment'].every((l) => labels.includes(l)), JSON.stringify(labels));
  clickButton(dock, 'Shapes');
  await until(() => !!document.querySelector('.menu'), 'the shapes menu');
  clickButton(document.querySelector('.menu')!, 'Rectangle');
  before = app.reader.data;
  drag(page(), at(0.1, 0.5), at(0.4, 0.7));
  await until(() => app.reader.data !== before, 'the rectangle');
  await settled();
  const rectangle = (await marks()).find((m) => m.kind === 'rectangle');
  px = await pixels(app.reader.data, 0);
  const edge = px.at(rectangle ? rectangle.rect.x + rectangle.rect.width / 2 : 0, rectangle ? rectangle.rect.y + 1.2 / 792 : 0);
  check('a dragged rectangle is a shape annotation drawn in graphite, and Shapes stays chosen', !!rectangle && Math.abs(rectangle.rect.x - 0.1) < 0.01 && Math.abs(rectangle.rect.y + rectangle.rect.height - 0.7) < 0.01
    && edge[0] < 90 && isWhite(px.at(0.25, 0.6)) && findButton(dock, 'Shapes')?.getAttribute('aria-pressed') === 'true', JSON.stringify({ rect: rectangle?.rect, edge }));

  // Comment: click the page, type (Arabic), Done. Then select it and open it again.
  clickButton(dock, 'Comment');
  const text = 'راجع هذا الرقم';
  pointer(page(), 'pointerdown', ...at(0.7, 0.3));
  pointer(page(), 'pointerup', ...at(0.7, 0.3));
  await until(() => !!document.querySelector('.dialog textarea.comment-text'), 'the comment sheet');
  (document.querySelector('.dialog textarea.comment-text') as HTMLTextAreaElement).value = text;
  before = app.reader.data;
  clickButton(lastDialog(), 'Done');
  await until(() => app.reader.data !== before, 'the comment');
  await settled();
  const note = (await marks()).find((m) => m.kind === 'comment');
  const saved = note ? await pdf.commentText(app.reader.data, 0, note.id) : '';
  // The note shows on the page in the reader itself (not only in the saved file): its yellow icon is on screen.
  await until(() => !!page().querySelector('canvas.mark-canvas'), 'the comment on the page').catch(() => undefined);
  check('a placed comment shows on the page in the reader', !!note && noteOnScreen(page(), note.rect), JSON.stringify({ rect: note?.rect, canvases: page().querySelectorAll('canvas.mark-canvas').length, sections: [...page().querySelectorAll('.annotationLayer section')].map((s) => s.className), layers: page().querySelectorAll('.annotationLayer').length }));
  // Every other kind shows on the reader's page too.
  {
    const before = app.reader.data;
    await app.reader.change(async (b) => {
      let out = await pdf.stamp(b, 0, await solid('#0000ff', 80, 40), { x: 0.05, y: 0.05, width: 0.15, height: 0.06 });
      out = await pdf.ink(out, 0, [{ points: [{ x: 0.05, y: 0.9 }, { x: 0.3, y: 0.9 }], color: '#1a3fb0', width: 6 / 612 }]);
      out = await pdf.shape(out, 0, 'ellipse', { x: 0.6, y: 0.85 }, { x: 0.8, y: 0.95 }, [0, 0, 0, 1]);
      return pdf.markText(out, 0, [{ x: 0.5, y: 0.05, width: 0.3, height: 0.04 }], 'highlight', [1, 0.8, 0, 0.5]);
    });
    await until(() => app.reader.data !== before && !reader.classList.contains('busy'), 'the marks');
    await wait(600);
    const dark = (r: number, g: number, b: number) => r < 200 || g < 200 || b < 200;
    const shown = {
      stamp: onScreen(page(), { x: 0.07, y: 0.06, width: 0.1, height: 0.04 }, (r, g, b) => b > 180 && r < 80),
      ink: onScreen(page(), { x: 0.1, y: 0.897, width: 0.15, height: 0.006 }, dark),
      ellipse: onScreen(page(), { x: 0.6, y: 0.85, width: 0.2, height: 0.1 }, dark),
      highlight: onScreen(page(), { x: 0.52, y: 0.06, width: 0.26, height: 0.02 }, (r, g, b) => r > 200 && b < 190),
    };
    check('stamps, drawings, shapes and highlights show on the page in the reader', shown.stamp > 0.8 && shown.ink > 0.5 && shown.ellipse > 0.02 && shown.highlight > 0.8, JSON.stringify(shown));
    clickButton(dock, 'Undo');
    await until(() => app.reader.data === before, 'the undo');
    await settled();
  }
  clickButton(dock, 'Close Markup');
  window.getSelection()?.removeAllRanges();
  if (note) clickAt(note.rect.x + note.rect.width / 2, note.rect.y + note.rect.height / 2);
  await until(() => !!box(), 'the comment to be selected');
  clickButton(box()!, 'Open');
  await until(() => !!document.querySelector('.dialog textarea.comment-text'), 'the comment to open');
  const shown = (document.querySelector('.dialog textarea.comment-text') as HTMLTextAreaElement).value;
  clickButton(lastDialog(), 'Cancel');
  check('a comment keeps its Arabic text and opens again when selected', saved === text && shown === text && Math.abs((note?.rect.x ?? 0) - 0.7) < 0.01, JSON.stringify({ saved, shown, rect: note?.rect }));

  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(document.querySelector('.dialog')!, 'Don’t Save');
  await closing;
}

const lastDialog = (): HTMLElement => [...document.querySelectorAll<HTMLElement>('.dialog')].pop() ?? document.createElement('div'); // none yet: an empty stand-in
const toastText = () => document.querySelector('.toast')?.textContent ?? '';
/** How many pixels inside `box` are dark (text), counted one by one. */
function darkCount(px: Px, box: Box): number {
  let n = 0;
  for (let x = box.x * px.width + 2; x < (box.x + box.width) * px.width - 2; x++) {
    for (let y = box.y * px.height + 2; y < (box.y + box.height) * px.height - 2; y++) {
      const c = px.at(x / px.width, y / px.height);
      if (c[0] < 120 && c[1] < 120 && c[2] < 120) n++;
    }
  }
  return n;
}

/** Types into an input as a person would: the value, then the events pdf.js and the reader listen to. */
function typeInto(input: HTMLInputElement | HTMLTextAreaElement, value: string, commit = false): void {
  input.focus();
  input.value = value;
  input.dispatchEvent(new Event('input', { bubbles: true }));
  if (commit) input.dispatchEvent(new Event('change', { bubbles: true }));
}

/** One page with two text fields and a checkbox, and room for stamps below them. */
async function formSample(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const page = doc.addPage([612, 792]);
  const form = doc.getForm();
  for (const [name, y] of [['name', 680], ['arabic', 620]] as const) {
    form.createTextField(name).addToPage(page, { x: 72, y, width: 300, height: 28, borderWidth: 0, backgroundColor: rgb(1, 1, 1) });
  }
  form.createCheckBox('agree').addToPage(page, { x: 72, y: 570, width: 20, height: 20 });
  return doc.save();
}

/** Fill & Sign's new items (Initials, Date, ✓, ✗) and the document's own form fields. */
async function fillSignTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const pageAt = (i: number) => reader.querySelectorAll<HTMLElement>('.page')[i];
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const sample = await formSample();
  const file = await dev.create('Form test', sample);
  await app.reader.open(file);
  await until(() => !!pageAt(0)?.querySelector('.annotationLayer input'), 'the form fields');

  app.reader.setMode('fillSign');
  const labels = [...dock.querySelectorAll('.tool')].map((b) => b.textContent?.trim() || b.getAttribute('aria-label'));
  check('the Fill & Sign bar has Signature, Initials, Text, Date, Check and Cross', JSON.stringify(labels) === JSON.stringify(['Close Fill & Sign', 'Signature', 'Initials', 'Text', 'Date', 'Check', 'Cross', 'Undo', 'Redo']),
    JSON.stringify(labels));

  // Drags what is being placed so its middle is at (x, y) of page 1, places it, and returns where it landed.
  const placeAt = async (x: number, y: number): Promise<Box> => {
    await until(() => !!document.querySelector('.placement'), 'the item to place');
    const placed = document.querySelector('.placement') as HTMLElement;
    const page = pageAt(0).getBoundingClientRect();
    const at = placed.getBoundingClientRect();
    pointer(placed, 'pointerdown', at.left + at.width / 2, at.top + at.height / 2);
    pointer(placed, 'pointermove', page.left + page.width * x, page.top + page.height * y);
    pointer(placed, 'pointerup', page.left + page.width * x, page.top + page.height * y);
    const r = placed.getBoundingClientRect();
    clickButton(dock, 'Place');
    await settled();
    return { x: (r.left - page.left) / page.width, y: (r.top - page.top) / page.height, width: r.width / page.width, height: r.height / page.height };
  };

  // Initials: saved apart from signatures, placed like one.
  const signaturesBefore = (await api.signatures()).length;
  await api.addSignature(await solid('#00a000', 60, 40), 'initials');
  clickButton(dock, 'Initials');
  await until(() => !!document.querySelector('.signature-use'), 'the saved initials');
  const titled = lastDialog().querySelector('h2')?.textContent;
  (document.querySelector('.signature-use') as HTMLElement).click();
  const initialsAt = await placeAt(0.2, 0.85);
  let px = await pixels(app.reader.data, 0);
  const green = px.at(initialsAt.x + initialsAt.width / 2, initialsAt.y + initialsAt.height / 2);
  check('Initials are kept apart from signatures and placed on the page', titled === 'Initials' && (await api.signatures()).length === signaturesBefore
    && (await api.signatures('initials')).length === 1 && green[1] > 120 && green[0] < 60 && hasButton(dock, 'Close Fill & Sign'), JSON.stringify({ titled, green }));

  // Date: today's date, editable before it is placed.
  clickButton(dock, 'Date');
  await until(() => !!document.querySelector('.dialog textarea'), 'the date');
  const dated = (document.querySelector('.dialog textarea') as HTMLTextAreaElement).value;
  clickButton(lastDialog(), 'Add');
  const dateAt = await placeAt(0.6, 0.85);
  px = await pixels(app.reader.data, 0);
  const inked = share(px, dateAt, [0, 0], [1, 1], (c) => c[0] < 120);
  check('Date places today’s date as text', dated === todayText() && inked > 0.03 && hasButton(dock, 'Date'), JSON.stringify({ dated, inked }));

  // ✓: while it is being placed, the form fields take no clicks (the tool wins); placed, it is ink on the page.
  clickButton(dock, 'Check');
  await until(() => !!document.querySelector('.placement'), 'the check mark');
  const section = pageAt(0).querySelector('.annotationLayer section') as HTMLElement;
  const fieldsWhilePlacing = getComputedStyle(section).pointerEvents;
  const markAt = await placeAt(0.5, 0.7);
  px = await pixels(app.reader.data, 0);
  const ink = share(px, markAt, [0, 0], [1, 1], (c) => c[0] < 90 && c[1] < 90 && c[2] < 110);
  const around = share(px, { ...markAt, x: markAt.x + markAt.width * 2 }, [0, 0], [1, 1], (c) => c[0] < 200);
  check('a check mark is drawn where it is placed', ink > 0.08 && around === 0 && markAt.width > 0.02, JSON.stringify({ ink, around, markAt }));
  check('while a tool is placing, form fields take no clicks', fieldsWhilePlacing === 'none' && getComputedStyle(section).pointerEvents !== 'none',
    JSON.stringify({ fieldsWhilePlacing, after: getComputedStyle(section).pointerEvents }));
  clickButton(dock, 'Close Fill & Sign');

  // A text field: typed, then Save. The file keeps it as a field with that value.
  const fieldRect = async (name: string) => (await pdf.fields(app.reader.data)).find((f) => f.name === name)!.rect;
  const input = (name: string) => pageAt(0).querySelector(`.annotationLayer input[name="${name}"]`) as HTMLInputElement;
  typeInto(input('name'), 'Ada Lovelace', true);
  await app.reader.settle();
  await app.reader.save();
  const saved = await PDFDocument.load(await dev.read(file));
  const kept = saved.getForm().getFields().map((f) => f.getName()).sort();
  check('a typed form field is saved as a field with its value', saved.getForm().getTextField('name').getText() === 'Ada Lovelace' && !app.reader.dirty
    && JSON.stringify(kept) === '["agree","arabic","name"]', JSON.stringify({ kept, dirty: app.reader.dirty }));

  // Typed in the moment after another change, while the page is still to be drawn again: saved, and shown.
  const beforeUndo = app.reader.data;
  const oldInput = input('name');
  clickButton(dock, 'Undo');
  while (app.reader.data === beforeUndo) await new Promise((r) => setTimeout(r, 0));
  const inTheGap = oldInput.isConnected;
  typeInto(oldInput, 'Grace Hopper', true);
  await app.reader.save();
  const gapSaved = (await PDFDocument.load(await dev.read(file))).getForm().getTextField('name').getText();
  await until(() => input('name') !== oldInput && input('name')?.value === 'Grace Hopper', 'the field with the new text');
  check('text typed before the page is drawn again is saved and shown', inTheGap && gapSaved === 'Grace Hopper' && !app.reader.dirty, JSON.stringify({ inTheGap, gapSaved, dirty: app.reader.dirty }));
  typeInto(input('name'), 'Ada Lovelace', true);
  await app.reader.settle();
  await app.reader.save();

  // Arabic in a field: the value is the text itself, and the field shows it (drawn by the window).
  const arabic = 'مرحبا بالعالم';
  const box = await fieldRect('arabic');
  const blankBefore = darkCount(await pixels(app.reader.data, 0), box);
  typeInto(input('arabic'), arabic, true);
  await app.reader.settle();
  const filled = (await pdf.fields(app.reader.data)).find((f) => f.name === 'arabic')?.value;
  const shown = darkCount(await pixels(app.reader.data, 0), box);
  check('an Arabic field value is kept as text and shown on the page', filled === arabic && blankBefore === 0 && shown > 60, JSON.stringify({ filled, blankBefore, shown }));

  // Undo takes back the field change, as one step.
  clickButton(dock, 'Undo');
  await until(() => !reader.classList.contains('busy'), 'the undo');
  // Undo first waits for field changes still being written, so give it time (up to 5 s) before reading the result.
  let undone: unknown;
  for (let i = 0; i < 50; i++) {
    await wait(100);
    undone = (await pdf.fields(app.reader.data)).find((f) => f.name === 'arabic')?.value;
    if (undone === '' && !reader.classList.contains('busy')) break;
  }
  // The page's fields are redrawn after Undo; on a slow machine the old inputs are still there for a moment, so wait
  // for the redrawn (emptied) field. If it never empties, the check below fails with the details.
  await until(() => input('arabic')?.value === '', 'the redrawn fields').catch(() => undefined);
  // Let the page finish drawing its new form layer, so the inputs typed into below are the ones that stay.
  await wait(300);
  check('Undo takes back a field change', undone === '' && input('arabic').value === '' && !app.reader.dirty, JSON.stringify({ undone, dirty: app.reader.dirty }));

  // Save (Ctrl+S) while still typing in a field: the field is written first.
  const fieldOnDisk = async (name: string) => (await PDFDocument.load(await dev.read(file))).getForm().getTextField(name).getText();
  typeInto(input('name'), 'Grace Hopper'); // no change event: the field still has the focus
  const typingCounts = app.reader.dirty;
  await app.reader.save();
  check('Save while typing in a field saves that field', typingCounts && (await fieldOnDisk('name')) === 'Grace Hopper' && !app.reader.dirty,
    JSON.stringify({ typingCounts, onDisk: await fieldOnDisk('name'), dirty: app.reader.dirty, windowFocused: document.hasFocus() }));

  // Closing while still typing asks first, and Save keeps what was typed.
  await until(() => !!input('name'), 'the fields');
  typeInto(input('name'), 'Katherine Johnson');
  const closing = app.reader.close();
  await until(() => /Save the changes to/.test(lastDialog()?.querySelector('h2')?.textContent ?? ''), 'the save question');
  clickButton(lastDialog(), 'Save');
  check('closing while typing in a field asks, and Save keeps it', (await closing) === true && (await fieldOnDisk('name')) === 'Katherine Johnson' && !app.reader.file);
}

/** Split PDF: bad ranges disable Split and say why; good ones write the parts beside the source, which is left alone. */
async function splitTest(check: Check, app: App): Promise<void> {
  const rail = document.querySelector('.rail')!;
  const view = app.tools.el;
  const made = await PDFDocument.create();
  for (const width of [200, 300, 400]) made.addPage([width, 500]);
  const bytes = await made.save();
  const source = await dev.create('Split source', bytes);
  const folder = source.replace(/[\\/][^\\/]+$/, '');
  clickButton(rail, 'Tools');
  clickButton(view, 'Split PDF');
  await until(() => document.querySelectorAll('.dialog.picker .picker-row').length > 1, 'the recent files');
  clickButton(document.querySelector('.dialog.picker')!, 'Split source');
  await until(() => !!document.querySelector('.dialog.split'), 'the split sheet');
  const sheet = document.querySelector('.dialog.split') as HTMLElement;
  const status = () => sheet.querySelector('.split-status')?.textContent ?? '';
  const disabled = () => findButton(sheet, 'Split')!.disabled;
  const everyPage = [disabled(), status()];
  const radio = sheet.querySelector('input[value="ranges"]') as HTMLInputElement;
  radio.checked = true;
  radio.dispatchEvent(new Event('change', { bubbles: true }));
  const field = sheet.querySelector('input[aria-label="Page ranges"]') as HTMLInputElement;
  const bad = ['', '0', '3-2', '1-11', 'a'].map((text) => {
    typeInto(field, text);
    return [text, disabled(), status()];
  });
  const expected = ['Enter page ranges, such as 1-3, 4-6.', "Page 0 doesn't exist. This PDF has 3 pages.", 'Write ranges from low to high, such as 3-5.',
    "Page 11 doesn't exist. This PDF has 3 pages.", 'Use numbers, dashes and commas, such as 1-3, 4-6.'];
  check('bad page ranges disable Split and say what is wrong', bad.every(([, off, said], i) => off === true && said === expected[i])
    && everyPage[0] === false && everyPage[1] === 'Makes 3 files.', JSON.stringify({ everyPage, bad }));

  typeInto(field, '1, 2-3');
  const ready = [disabled(), status()];
  await dev.answer({ folder });
  clickButton(sheet, 'Split');
  await until(() => !document.querySelector('.dialog.split') && /^Made/.test(toastText()), 'the parts');
  const widths = async (f: string) => (await PDFDocument.load(await dev.read(f))).getPages().map((p) => p.getWidth());
  const part = (n: number) => source.replace(/[^\\/]+$/, `Split source (part ${n}).pdf`);
  let third = true;
  await dev.read(part(3)).catch(() => (third = false));
  check('Split PDF writes the parts and leaves the source alone', ready[0] === false && ready[1] === 'Makes 2 files.'
    && JSON.stringify([await widths(part(1)), await widths(part(2))]) === '[[200],[300,400]]' && !third
    && sameBytes(await dev.read(source), bytes) && !app.reader.file, JSON.stringify({ ready, toast: toastText(), third }));

  // Many parts: the window goes on meanwhile, the sheet says how far it is, and Cancel stops it.
  const long = await PDFDocument.create();
  for (let i = 0; i < 1500; i++) long.addPage([200, 200]);
  const longSource = await dev.create('Split long', await long.save());
  clickButton(rail, 'Tools');
  clickButton(view, 'Split PDF');
  await until(() => document.querySelectorAll('.dialog.picker .picker-row').length > 1, 'the recent files');
  clickButton(document.querySelector('.dialog.picker')!, 'Split long');
  await until(() => !!document.querySelector('.dialog.split'), 'the split sheet');
  const second = document.querySelector('.dialog.split') as HTMLElement;
  await dev.answer({ folder });
  clickButton(second, 'Split');
  const progress = () => second.querySelector('.split-status')?.textContent ?? '';
  await until(() => /^Making file \d+ of 1500…$/.test(progress()), 'the first parts');
  const [said, busy] = [progress(), findButton(second, 'Split')!.disabled];
  clickButton(second, 'Cancel');
  await wait(300);
  const stoppedAt = progress();
  await wait(300);
  let written = true;
  await dev.read(longSource.replace(/[^\\/]+$/, 'Split long (part 1).pdf')).catch(() => (written = false));
  check('a long split says how far it is, and Cancel stops it', busy && progress() === stoppedAt && !written && !document.querySelector('.dialog'),
    JSON.stringify({ said, busy, stoppedAt, after: progress(), written }));
  app.show('documents');
}

/** Password-protect and editing protected files: every write keeps the password, until it is removed. */
async function passwordTest(check: Check, app: App): Promise<void> {
  const bar = document.querySelector('.reader-bar') as HTMLElement;
  const dock = document.querySelector('.reader .dock') as HTMLElement;
  const password = 'open sesame';
  const red = await solid('#ff0000');
  const blue = await solid('#0000ff');
  const isRed = (c: number[]) => c[0] > 200 && c[1] < 70 && c[2] < 70;
  const isBlue = (c: number[]) => c[2] > 200 && c[0] < 70;
  const plainOf = async (bytes: Uint8Array) => (await pdf.unlock(bytes, password))?.bytes ?? null;
  const menu = async (label: string) => {
    clickButton(bar, 'More');
    await until(() => !!document.querySelector('.menu'), 'the More menu');
    clickButton(document.querySelector('.menu')!, label);
  };
  const file = await dev.create('Protect me', await blank(300, 500, 2));
  await app.reader.open(file);
  await until(() => document.querySelectorAll('.reader .page').length === 2, 'the document');
  await app.reader.change((b) => pdf.stamp(b, 0, red, { x: 0.1, y: 0.1, width: 0.2, height: 0.1 })); // not saved yet

  // More › Protect with Password, with an unsaved change: Save and Protect, then the sheet.
  await menu('Protect with Password');
  await until(() => !!findButton(lastDialog(), 'Save and Protect'), 'the save question');
  clickButton(lastDialog(), 'Save and Protect');
  await until(() => !!document.querySelector('.dialog.protect'), 'the protect sheet');
  const sheet = document.querySelector('.dialog.protect') as HTMLElement;
  const [pw, again] = [...sheet.querySelectorAll<HTMLInputElement>('input[type="password"]')];
  const states: boolean[] = [findButton(sheet, 'Protect')!.disabled];
  typeInto(pw, password);
  states.push(findButton(sheet, 'Protect')!.disabled);
  typeInto(again, 'open sesamx');
  states.push(findButton(sheet, 'Protect')!.disabled);
  typeInto(again, password);
  states.push(findButton(sheet, 'Protect')!.disabled);
  const warned = sheet.textContent?.includes("If you forget the password, the file can't be opened, and it can't be recovered.");
  check('Protect stays disabled until both passwords match, under the warning', JSON.stringify(states) === '[true,true,true,false]' && !!warned, JSON.stringify(states));
  clickButton(sheet, 'Protect');
  await until(() => /now protected/.test(toastText()), 'the protected file');
  let disk = await dev.read(file);
  let plain = await plainOf(disk);
  check('protecting the open document saves it, changes included, with the password', await pdf.isProtected(disk) && !!plain && (await pdf.unlock(disk, 'wrong')) === null
    && isRed((await pixels(plain!, 0)).at(0.2, 0.15)) && !app.reader.dirty && !(bar.querySelector('.locked') as HTMLElement).hidden);

  // The next edit, saved: still protected with the same password (the reader took the password at once).
  await app.reader.change((b) => pdf.stamp(b, 1, blue, { x: 0.5, y: 0.5, width: 0.2, height: 0.1 }));
  await app.reader.save();
  disk = await dev.read(file);
  plain = await plainOf(disk);
  check('an edit saved after protecting keeps the password', await pdf.isProtected(disk) && !!plain && isBlue((await pixels(plain!, 1)).at(0.6, 0.55)));

  // Undo, saved: still protected, the edit gone.
  clickButton(dock, 'Undo');
  await until(() => app.reader.dirty, 'the undo');
  await app.reader.save();
  disk = await dev.read(file);
  plain = await plainOf(disk);
  check('Undo and Save keep the password', await pdf.isProtected(disk) && !!plain && !isBlue((await pixels(plain!, 1)).at(0.6, 0.55)) && isRed((await pixels(plain!, 0)).at(0.2, 0.15)));
  await app.reader.close();

  // Opening it again asks for the password (a wrong one is refused) and gives full access.
  const opening = app.reader.open(file);
  await until(() => /is protected/.test(lastDialog()?.querySelector('h2')?.textContent ?? ''), 'the password question');
  typeInto(lastDialog().querySelector('input')!, 'wrong');
  clickButton(lastDialog(), 'Unlock');
  await until(() => /didn’t work/.test(lastDialog()?.querySelector('h2')?.textContent ?? ''), 'the second try');
  typeInto(lastDialog().querySelector('input')!, password);
  clickButton(lastDialog(), 'Unlock');
  const opened = await opening;
  check('a protected file asks for its password and can be edited with it', opened && app.reader.file === file && !dock.hidden && hasButton(dock, 'Fill & Sign'),
    JSON.stringify({ opened, file: app.reader.file, dock: dock.hidden }));

  // Save As writes the copy protected too; Remove Password on it writes it plain.
  const copy = file.replace(/[^\\/]+$/, 'Protect me copy.pdf');
  await dev.answer({ save: copy });
  await app.reader.saveAs();
  const copied = await dev.read(copy);
  check('Save As keeps the password', app.reader.file === copy && await pdf.isProtected(copied) && !!(await plainOf(copied)));
  await menu('Remove Password');
  await until(() => !!findButton(lastDialog(), 'Remove Password'), 'the remove question');
  clickButton(lastDialog(), 'Remove Password');
  await until(() => /password was removed/.test(toastText()), 'the password to go');
  const freed = await dev.read(copy);
  check('Remove Password writes the file without a password', !(await pdf.isProtected(freed)) && await pdf.isEditable(freed) && await pdf.isProtected(await dev.read(file))
    && (bar.querySelector('.locked') as HTMLElement).hidden === true);
  await app.reader.close();

  // A file made elsewhere with separate passwords, opened with the owner one: editable, with a note that saving
  // makes that password the one it opens with.
  const elsewhere = await PDFDocument.load(await blank(200, 200));
  elsewhere.encrypt({ userPassword: 'reader', ownerPassword: 'owner', permissions: { modifying: false } });
  const ownerFile = await dev.create('Owner only', await elsewhere.save());
  const openingOwner = app.reader.open(ownerFile);
  await until(() => /is protected/.test(lastDialog()?.querySelector('h2')?.textContent ?? ''), 'the password question');
  typeInto(lastDialog().querySelector('input')!, 'owner');
  clickButton(lastDialog(), 'Unlock');
  await openingOwner;
  const note = document.querySelector('.reader .notice') as HTMLElement;
  check('opened with an owner password, it says saving sets the password', !note.hidden && /Saving will set this document’s password/.test(note.textContent ?? '') && !dock.hidden,
    note.textContent ?? '');
  await app.reader.close();

  // A file with restrictions only (opens without a password): Extract asks for the owner password, and without it
  // makes nothing, so no copy without the restrictions can come out.
  const restrictedDoc = await PDFDocument.load(await blank(200, 200, 2));
  restrictedDoc.encrypt({ userPassword: '', ownerPassword: 'o', permissions: { modifying: false } });
  await dev.create('Restricted', await restrictedDoc.save());
  clickButton(document.querySelector('.rail')!, 'Tools');
  clickButton(app.tools.el, 'Extract Pages');
  await until(() => document.querySelectorAll('.dialog.picker .picker-row').length > 1, 'the recent files');
  clickButton(document.querySelector('.dialog.picker')!, 'Restricted');
  await until(() => /can only be read/.test(lastDialog()?.querySelector('h2')?.textContent ?? ''), 'the owner password question');
  clickButton(lastDialog(), 'Cancel');
  await until(() => /only be read/.test(toastText()), 'the read-only message');
  check('a restrictions-only file is not extracted without its owner password', !document.querySelector('.dialog.extract') && !document.querySelector('.dialog'), toastText());

  // Tools › Password-protect on a file that is not open; a second time it says it already is.
  const other = await dev.create('Tools protect', await blank(200, 200));
  const rail = document.querySelector('.rail')!;
  clickButton(rail, 'Tools');
  const pick = async () => {
    clickButton(app.tools.el, 'Password-protect');
    await until(() => document.querySelectorAll('.dialog.picker .picker-row').length > 1, 'the recent files');
    clickButton(document.querySelector('.dialog.picker')!, 'Tools protect');
  };
  await pick();
  await until(() => !!document.querySelector('.dialog.protect'), 'the protect sheet');
  const fields = [...document.querySelectorAll<HTMLInputElement>('.dialog.protect input[type="password"]')];
  fields.forEach((f) => typeInto(f, password));
  clickButton(document.querySelector('.dialog.protect')!, 'Protect');
  await until(() => /now protected/.test(toastText()), 'the protected file');
  const toolsProtected = await pdf.isProtected(await dev.read(other)) && !!(await plainOf(await dev.read(other)));
  await pick();
  await until(() => /Already protected/.test(lastDialog()?.querySelector('h2')?.textContent ?? ''), 'the already-protected note');
  clickButton(lastDialog(), 'OK');
  check('Tools › Password-protect protects the file itself, and says when it already is', toolsProtected && !app.reader.file);
  app.show('documents');
}

// Screenshots

async function sampleDocument(heading: string, color: [number, number, number], pages: string[][], signLine = false): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const regular = await doc.embedFont(StandardFonts.Helvetica);
  pages.forEach((paragraphs, index) => {
    const page = doc.addPage([612, 792]);
    page.drawRectangle({ x: 0, y: 742, width: 612, height: 50, color: rgb(...color) });
    page.drawText(heading.toUpperCase(), { x: 56, y: 762, size: 10, font: bold, color: rgb(1, 1, 1) });
    let y = 690;
    paragraphs.forEach((text, i) => {
      if (i === 0) {
        page.drawText(text, { x: 56, y, size: 22, font: bold, color: rgb(0.09, 0.1, 0.13) });
        y -= 44;
      } else {
        page.drawText(text, { x: 56, y, size: 11.5, font: regular, color: rgb(0.2, 0.22, 0.27), maxWidth: 500, lineHeight: 17 });
        y -= 17 * Math.ceil(text.length / 88) + 16;
      }
    });
    if (signLine && index === pages.length - 1) {
      for (const [label, x] of [['Tenant', 56], ['Landlord', 330]] as const) {
        page.drawLine({ start: { x, y: 250 }, end: { x: x + 220, y: 250 }, thickness: 0.8, color: rgb(0.2, 0.22, 0.27) });
        page.drawText(label, { x, y: 234, size: 9.5, font: regular, color: rgb(0.45, 0.47, 0.52) });
      }
    }
    page.drawText(`Page ${index + 1} of ${pages.length}`, { x: 56, y: 40, size: 9, font: regular, color: rgb(0.55, 0.57, 0.62) });
  });
  return doc.save();
}

/** A handwriting-like signature, drawn as a path. */
/** A one-page application form with labelled fields, for the screenshots. */
async function applicationForm(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const regular = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([612, 792]);
  const ink = rgb(0.2, 0.22, 0.27);
  page.drawRectangle({ x: 0, y: 742, width: 612, height: 50, color: rgb(0.13, 0.33, 0.56) });
  page.drawText('MEMBERSHIP APPLICATION', { x: 56, y: 762, size: 10, font: bold, color: rgb(1, 1, 1) });
  page.drawText('Membership Application', { x: 56, y: 690, size: 22, font: bold, color: rgb(0.09, 0.1, 0.13) });
  const form = doc.getForm();
  let y = 620;
  for (const [name, label] of [['full_name', 'Full name'], ['email', 'Email'], ['city', 'City']]) {
    page.drawText(label, { x: 56, y: y + 32, size: 10, font: regular, color: ink });
    form.createTextField(name).addToPage(page, { x: 56, y, width: 360, height: 24, borderWidth: 0.6, borderColor: rgb(0.7, 0.72, 0.76) });
    y -= 64;
  }
  page.drawText('Membership', { x: 56, y: y + 32, size: 10, font: regular, color: ink });
  const plan = form.createRadioGroup('plan');
  for (const [option, x] of [['Monthly', 56], ['Yearly', 176]] as const) {
    plan.addOptionToPage(option, page, { x, y: y + 6, width: 14, height: 14 });
    page.drawText(option, { x: x + 20, y: y + 9, size: 10, font: regular, color: ink });
  }
  plan.select('Yearly');
  y -= 50;
  form.createCheckBox('terms').addToPage(page, { x: 56, y, width: 14, height: 14 });
  page.drawText('I agree to the terms of membership.', { x: 78, y: y + 3, size: 10, font: regular, color: ink });
  page.drawText('Signature', { x: 56, y: 236, size: 10, font: regular, color: ink });
  page.drawLine({ start: { x: 56, y: 200 }, end: { x: 300, y: 200 }, thickness: 0.8, color: ink });
  page.drawText('Date', { x: 340, y: 236, size: 10, font: regular, color: ink });
  page.drawLine({ start: { x: 340, y: 200 }, end: { x: 520, y: 200 }, thickness: 0.8, color: ink });
  return doc.save();
}

async function sampleSignature(): Promise<Uint8Array> {
  const canvas = document.createElement('canvas');
  canvas.width = 600;
  canvas.height = 200;
  const ctx = canvas.getContext('2d')!;
  ctx.strokeStyle = '#1a3fb0';
  ctx.lineWidth = 5;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  ctx.beginPath();
  ctx.moveTo(30, 140);
  ctx.bezierCurveTo(60, 20, 110, 30, 100, 110);
  ctx.bezierCurveTo(95, 170, 150, 60, 175, 100);
  ctx.bezierCurveTo(195, 135, 210, 70, 240, 95);
  ctx.bezierCurveTo(270, 120, 280, 60, 315, 90);
  ctx.bezierCurveTo(350, 120, 370, 40, 400, 95);
  ctx.bezierCurveTo(430, 150, 480, 80, 570, 70);
  ctx.stroke();
  ctx.beginPath();
  ctx.moveTo(60, 165);
  ctx.quadraticCurveTo(300, 140, 540, 150);
  ctx.stroke();
  return toPng(canvas);
}

async function screenshots(app: App): Promise<void> {
  const shot = async (name: string) => {
    await wait(700);
    await dev.capture(name);
  };
  // Chosen in the sidebar, as a user does, so that Settings shows the same choice.
  const look = async (label: 'Light' | 'Dark' | 'Auto') => {
    clickButton(document.querySelector('.rail [aria-label="Appearance"]')!, label);
    await wait(400);
  };
  const text = [
    'This agreement is made between the landlord and the tenant named below for the property described in section one. It begins on the first day of the month and runs for twelve months.',
    'The tenant agrees to pay the monthly rent on or before the first day of each month, to keep the property in good condition, and to give sixty days of written notice before leaving.',
    'The landlord agrees to keep the building, its plumbing, heating and electrical systems in working order, and to return the deposit within thirty days of the end of the tenancy.',
  ];
  await look('Light');
  await api.clearRecent();
  await dev.create('Invoice 2041', await sampleDocument('Invoice', [0.11, 0.42, 0.33], [['Invoice 2041', 'Design work for the spring catalogue, forty hours at the agreed rate.', 'Payment is due within thirty days of the invoice date.']]));
  await dev.create('Project Proposal', await sampleDocument('Proposal', [0.36, 0.2, 0.55], [['Project Proposal', text[0], text[1]], ['Timeline', text[2], text[0]]]));
  await dev.create('Welcome to PDFoundry', await pdf.welcomeGuide());
  const rental = await dev.create('Rental Agreement', await sampleDocument('Rental agreement', [0.13, 0.33, 0.56],
    [['Rental Agreement', text[0], text[1], text[2]], ['Terms', text[1], text[2], text[0]], ['Signatures', 'Signed by the tenant and the landlord on the dates shown.']], true));

  await app.library.refresh();
  await wait(1500);
  await shot('01-library');

  // Sign and highlight the last page.
  const signature = await sampleSignature();
  await api.addSignature(signature);
  let bytes = await api.read(rental);
  bytes = await pdf.stamp(bytes, 2, signature, { x: 0.1, y: 0.61, width: 0.3, height: (0.3 * 612) / 3 / 792 });
  bytes = await pdf.ink(bytes, 2, [{ points: [{ x: 0.1, y: 0.183 }, { x: 0.72, y: 0.183 }], color: '#ffe14d', width: 14 / 612 }], { multiply: true, opacity: 0.55 });
  await api.save(rental, bytes);
  await app.reader.open(rental);
  await wait(600);
  app.reader.zoomBy(0.6); // the whole page, so the highlight and the signature are both in view
  await wait(500);
  app.reader.scrollToPage(2);
  await shot('02-signed');

  // Markup: words selected on page 1 and highlighted, with the Markup bar showing.
  const dock = document.querySelector('.dock')!;
  app.reader.scrollToPage(0);
  app.reader.setMode('markup');
  const first = document.querySelectorAll<HTMLElement>('.page')[0];
  await until(() => !!first.querySelector('.textLayer span'), 'the text of page 1');
  const span = [...first.querySelectorAll('.textLayer span')].find((e) => e.textContent?.includes('monthly rent'));
  if (span?.firstChild) {
    const at = span.textContent!.indexOf('monthly rent');
    const range = document.createRange();
    range.setStart(span.firstChild, at);
    range.setEnd(span.firstChild, at + 'monthly rent'.length);
    window.getSelection()!.removeAllRanges();
    window.getSelection()!.addRange(range);
    const before = app.reader.data;
    clickButton(dock, 'Highlight');
    await until(() => !!document.querySelector('.menu'), 'the highlight colours');
    clickButton(document.querySelector('.menu')!, 'Yellow');
    await until(() => app.reader.data !== before && !document.querySelector('.reader.busy'), 'the highlight');
  }
  await shot('09-markup');

  // Fill & Sign on the last page, then placing a signature from it.
  app.reader.setMode('fillSign');
  app.reader.scrollToPage(2);
  await shot('10-fill-sign');
  app.reader.beginPlacement(await placedFromPng(signature), 0.3);
  await shot('03-place-signature');
  (document.querySelector('.dock .button:not(.primary)') as HTMLElement).click(); // Cancel
  app.reader.setMode('none');

  app.reader.organize();
  await wait(900);
  (document.querySelectorAll('.organizer-page')[1] as HTMLElement).click();
  await shot('04-pages');
  (document.querySelector('.dialog-actions .primary') as HTMLElement).click();

  await app.reader.undo(); // the highlight: leave the file as it is on disk
  await app.reader.close();
  await wait(500);
  (document.querySelector('.select-toggle') as HTMLElement).click();
  const cards = [...document.querySelectorAll<HTMLElement>('.card')];
  cards.filter((c) => /Rental|Invoice/.test(c.getAttribute('aria-label') ?? '')).forEach((c) => c.click());
  (document.querySelector('.selection-bar .primary') as HTMLElement).click();
  await shot('05-merge');
  (document.querySelector('.dialog-actions .button') as HTMLElement).click();
  (document.querySelector('.select-toggle') as HTMLElement).click();

  // Tools, and Extract Pages from the rental agreement.
  app.show('tools');
  await shot('11-tools');
  void app.tools.run('extract');
  await until(() => !!document.querySelector('.dialog.picker [aria-label="Rental Agreement"]'), 'the document picker');
  clickButton(document.querySelector('.dialog.picker')!, 'Rental Agreement');
  await until(() => document.querySelectorAll('.dialog.extract .organizer-page').length === 3, 'the pages to extract');
  for (const i of [0, 2]) (document.querySelectorAll('.dialog.extract .organizer-page')[i] as HTMLElement).click();
  await wait(600);
  await shot('12-extract');
  clickButton([...document.querySelectorAll('.dialog')].pop()!, 'Cancel');

  // Split PDF with custom ranges, and the Password-protect sheet.
  void app.tools.run('split');
  await until(() => !!document.querySelector('.dialog.picker [aria-label="Rental Agreement"]'), 'the document picker');
  clickButton(document.querySelector('.dialog.picker')!, 'Rental Agreement');
  await until(() => !!document.querySelector('.dialog.split'), 'the split sheet');
  const ranges = document.querySelector('.dialog.split input[value="ranges"]') as HTMLInputElement;
  ranges.checked = true;
  ranges.dispatchEvent(new Event('change', { bubbles: true }));
  typeInto(document.querySelector('.dialog.split input[aria-label="Page ranges"]') as HTMLInputElement, '1-2, 3');
  await shot('13-split');
  clickButton(lastDialog(), 'Cancel');
  void app.tools.run('protect');
  await until(() => !!document.querySelector('.dialog.picker [aria-label="Invoice 2041"]'), 'the document picker');
  clickButton(document.querySelector('.dialog.picker')!, 'Invoice 2041');
  await until(() => !!document.querySelector('.dialog.protect'), 'the protect sheet');
  document.querySelectorAll<HTMLInputElement>('.dialog.protect input[type="password"]').forEach((f) => typeInto(f, 'example'));
  await shot('14-protect');
  clickButton(lastDialog(), 'Cancel');

  // A form being filled in, with the Fill & Sign bar.
  const form = await dev.create('Application Form', await applicationForm());
  await app.reader.open(form);
  await until(() => !!document.querySelector('.annotationLayer input'), 'the form fields');
  app.reader.setMode('fillSign');
  for (const [name, value] of [['full_name', 'Ada Lovelace'], ['email', 'ada@example.com'], ['city', 'دبي']] as const) {
    const input = document.querySelector(`.annotationLayer input[name="${name}"]`) as HTMLInputElement | null;
    if (input) typeInto(input, value, true);
  }
  (document.querySelector('.annotationLayer input[type="checkbox"]') as HTMLInputElement | null)?.click();
  await app.reader.settle();
  await shot('15-form');
  await app.reader.undo();
  await app.reader.undo();
  await app.reader.undo();
  await app.reader.undo();
  await app.reader.close();

  // Markup on the rental agreement: a rectangle, an arrow and a comment on page 1.
  await app.reader.open(rental);
  const reader = document.querySelector('.reader') as HTMLElement;
  const bar = reader.querySelector('.dock')!;
  const pageOf = (i: number) => reader.querySelectorAll<HTMLElement>('.page')[i];
  const at = (i: number, fx: number, fy: number) => {
    const box = pageOf(i).getBoundingClientRect();
    return [box.left + box.width * fx, box.top + box.height * fy] as const;
  };
  const drag = (i: number, from: [number, number], to: [number, number]) => {
    pointer(pageOf(i), 'pointerdown', ...at(i, ...from));
    pointer(pageOf(i), 'pointermove', ...at(i, (from[0] + to[0]) / 2, (from[1] + to[1]) / 2));
    pointer(pageOf(i), 'pointermove', ...at(i, ...to));
    pointer(pageOf(i), 'pointerup', ...at(i, ...to));
  };
  const applied = async (before: Uint8Array) => {
    await until(() => app.reader.data !== before && !reader.classList.contains('busy') && !!bar.querySelector('.tool'), 'the change to be applied');
    await wait(300);
  };
  await until(() => reader.querySelectorAll('.page').length === 3, 'the rental agreement');
  app.reader.scrollToPage(0);
  await until(() => pageOf(0).dataset.painted !== undefined, 'page 1');
  window.getSelection()?.removeAllRanges();
  clickButton(bar, 'Markup');
  clickButton(bar, 'Shapes');
  await until(() => !!document.querySelector('.menu'), 'the shapes menu');
  clickButton(document.querySelector('.menu')!, 'Rectangle');
  let before = app.reader.data;
  drag(0, [0.07, 0.245], [0.93, 0.302]);
  await applied(before);
  clickButton(bar, 'Shapes');
  await until(() => !!document.querySelector('.menu'), 'the shapes menu');
  clickButton(document.querySelector('.menu')!, 'Pink');
  clickButton(bar, 'Shapes');
  await until(() => !!document.querySelector('.menu'), 'the shapes menu');
  clickButton(document.querySelector('.menu')!, 'Arrow');
  before = app.reader.data;
  drag(0, [0.8, 0.44], [0.68, 0.31]);
  await applied(before);
  clickButton(bar, 'Comment');
  pointer(pageOf(0), 'pointerdown', ...at(0, 0.83, 0.455));
  pointer(pageOf(0), 'pointerup', ...at(0, 0.83, 0.455));
  await until(() => !!document.querySelector('.dialog textarea.comment-text'), 'the comment sheet');
  (document.querySelector('.dialog textarea.comment-text') as HTMLTextAreaElement).value = 'Can the notice period be thirty days?';
  // The reader does not draw comment notes on an editable page yet, so the shot shows the comment being written.
  await shot('16-shapes-comment');
  before = app.reader.data;
  clickButton(lastDialog(), 'Done');
  await applied(before);
  clickButton(bar, 'Close Markup');

  // The signature on the last page, selected.
  app.reader.scrollToPage(2);
  await until(() => pageOf(2).dataset.painted !== undefined, 'page 3');
  await wait(400);
  window.getSelection()?.removeAllRanges();
  const [sx, sy] = at(2, 0.25, 0.65);
  pageOf(2).dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: sx, clientY: sy, button: 0 }));
  await until(() => !!reader.querySelector('.mark-selection'), 'the signature to be selected');
  reader.querySelector('.mark-selection')!.scrollIntoView({ block: 'center' });
  await shot('17-selected-mark');
  reader.querySelector('.mark-selection')?.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));

  // Redact on page 2: two areas waiting for Apply.
  app.reader.scrollToPage(1);
  await until(() => pageOf(1).dataset.painted !== undefined, 'page 2');
  clickButton(bar, 'Markup');
  clickButton(bar, 'Redact');
  const terms = await openPdf(app.reader.data);
  for (const words of ['sixty days', 'thirty days']) {
    const found = (await search(terms, words)).filter((m) => m.page === 1);
    for (const r of found.flatMap((m) => m.rects)) app.reader.addRedaction(1, { x: r.x - 0.004, y: r.y - 0.003, width: r.width + 0.008, height: r.height + 0.006 });
  }
  void terms.loadingTask.destroy();
  await wait(300);
  await shot('18-redact');
  clickButton(bar, 'Close Markup');
  await until(() => !!document.querySelector('.dialog'), 'the redaction question');
  clickButton(lastDialog(), 'Discard');
  await until(() => hasButton(bar, 'Markup'), 'the reading bar');

  // The Watermark sheet with its preview.
  void app.reader.watermark();
  await until(() => !!document.querySelector('.dialog.watermark .preview-watermark'), 'the Watermark sheet');
  await shot('20-watermark');
  clickButton(lastDialog(), 'Cancel');

  // Dark, with the narrow sidebar and the page panel.
  await look('Dark');
  clickButton(document.querySelector('.rail')!, 'Show only icons');
  app.reader.toggleThumbnails();
  app.reader.setMode('markup');
  await wait(900);
  await shot('21-reader-dark');
  app.reader.toggleThumbnails();
  app.reader.setMode('none');
  clickButton(document.querySelector('.rail')!, 'Show the names');
  await look('Light');
  await wait(400);
  const closing = app.reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(lastDialog(), 'Don’t Save');
  await closing;

  // Every Tools section fits in the window, so 11-tools already shows them: this one is the dark appearance.
  await look('Dark');
  app.show('tools');
  await wait(400);
  await shot('19-tools-enhance');
  await look('Light');

  app.show('settings');
  await shot('06-settings');
  app.settings.showAbout();
  await shot('07-about');

  await look('Dark');
  app.show('documents');
  await wait(400);
  await shot('08-library-dark');
  await look('Auto');
}

/**
 * Save safety and the small features of 2026-12-12: the conflict dialog after the file changed on disk (Cancel,
 * Replace, Save a Copy, Reload), Redo, Recovery, Contents, Document Info, pinned files and Crop.
 */
/** About: the shared layout, the version without a build number, and the texts readable offline. */
/** A photo of a signature: blue ink on shaded grey paper, as a phone would take it. */
function signaturePhoto(): Promise<Uint8Array> {
  const canvas = document.createElement('canvas');
  canvas.width = 900;
  canvas.height = 360;
  const ctx = canvas.getContext('2d')!;
  const paper = ctx.createLinearGradient(0, 0, 900, 360);
  paper.addColorStop(0, '#dedcd6');
  paper.addColorStop(1, '#c9c7c1');
  ctx.fillStyle = paper;
  ctx.fillRect(0, 0, 900, 360);
  ctx.strokeStyle = '#1c2c8c';
  ctx.lineWidth = 9;
  ctx.lineCap = 'round';
  ctx.beginPath();
  ctx.moveTo(140, 230);
  ctx.bezierCurveTo(220, 60, 300, 320, 380, 170);
  ctx.bezierCurveTo(450, 60, 520, 300, 610, 190);
  ctx.lineTo(760, 210);
  ctx.stroke();
  return toPng(canvas);
}

/** Signature from an image: Choose Image, the preview, Remove background, placing it, and Settings. */
async function signatureImageTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const dock = reader.querySelector('.dock')!;
  const pageAt = (i: number) => reader.querySelectorAll<HTMLElement>('.page')[i];
  const lastDialog = () => [...document.querySelectorAll<HTMLElement>('.dialog')].pop()!;
  const settled = () => until(() => !reader.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const file = await dev.create('Image signature test', await blank(612, 792));
  await app.reader.open(file);
  await until(() => !!pageAt(0), 'the reader');
  app.reader.setMode('fillSign');
  const photo = await dev.write('Signature photo', await signaturePhoto(), 'png');
  const before = (await api.signatures()).length;
  const alphaAt = (canvas: HTMLCanvasElement, x: number, y: number) => canvas.getContext('2d')!.getImageData(x, y, 1, 1).data[3];
  const preview = () => lastDialog().querySelector<HTMLCanvasElement>('.signature-preview canvas');
  const choose = async (image: string) => {
    await dev.answer({ image });
    clickButton(lastDialog(), 'Choose an image of your signature');
  };

  clickButton(dock, 'Signature');
  await until(() => hasButton(lastDialog(), 'Choose an image of your signature'), 'Choose Image in the Sign dialog');
  await choose(photo);
  await until(() => !!preview(), 'the preview');
  let canvas = preview()!;
  const pixelsOf = canvas.getContext('2d')!.getImageData(0, 0, canvas.width, canvas.height).data;
  let ink = 0, blueInk = 0;
  for (let i = 0; i < pixelsOf.length; i += 4) {
    if (pixelsOf[i + 3] === 255) {
      ink++;
      if (pixelsOf[i + 2] > pixelsOf[i] + 40) blueInk++;
    }
  }
  const corners = [alphaAt(canvas, 0, 0), alphaAt(canvas, canvas.width - 1, 0), alphaAt(canvas, 0, canvas.height - 1), alphaAt(canvas, canvas.width - 1, canvas.height - 1)];
  const remove = lastDialog().querySelector<HTMLInputElement>('#remove-background')!;
  check('Choose Image shows the picture with its paper removed: transparent corners, opaque blue ink, cropped to the ink',
    remove.checked && corners.every((a) => a === 0) && ink > 500 && blueInk > ink * 0.8 && canvas.width < 700 && canvas.height < 300
      && !!lastDialog().querySelector('#save-signature-image') && hasButton(lastDialog(), 'Use signature'),
    JSON.stringify({ corners, ink, blueInk, size: [canvas.width, canvas.height] }));

  remove.click();
  canvas = preview()!;
  const kept = [canvas.width, canvas.height, alphaAt(canvas, 0, 0)];
  remove.click();
  check('turning off Remove background keeps the picture as it is', kept[0] === 900 && kept[1] === 360 && kept[2] === 255 && alphaAt(preview()!, 0, 0) === 0, JSON.stringify(kept));

  clickButton(lastDialog(), 'Use signature');
  await until(() => !!document.querySelector('.placement'), 'the signature to place');
  const placed = document.querySelector('.placement') as HTMLElement;
  const page = pageAt(0).getBoundingClientRect();
  const at0 = placed.getBoundingClientRect();
  pointer(placed, 'pointerdown', at0.left + at0.width / 2, at0.top + at0.height / 2);
  pointer(placed, 'pointermove', page.left + page.width * 0.5, page.top + page.height * 0.6);
  pointer(placed, 'pointerup', page.left + page.width * 0.5, page.top + page.height * 0.6);
  const r = placed.getBoundingClientRect();
  const box = { x: (r.left - page.left) / page.width, y: (r.top - page.top) / page.height, width: r.width / page.width, height: r.height / page.height };
  clickButton(dock, 'Place');
  await settled();
  const px = await pixels(app.reader.data, 0);
  const blue = share(px, box, [0, 0], [1, 1], (c) => c[2] > c[0] + 40);
  const grey = share(px, box, [0, 0], [1, 1], (c) => Math.abs(c[0] - c[2]) < 12 && c[0] < 235);
  check('a signature from an image is saved and placed like a drawn one, with no paper around it',
    (await api.signatures()).length === before + 1 && Math.abs(box.width - 0.32) < 0.01 && blue > 0.02 && grey === 0,
    JSON.stringify({ box, blue, grey, saved: (await api.signatures()).length - before }));

  // A blank picture: nothing to use, and the sheet says why. A file that is not an image: an error, the sheet stays.
  const white = document.createElement('canvas');
  white.width = 400;
  white.height = 200;
  const wctx = white.getContext('2d')!;
  wctx.fillStyle = '#fff';
  wctx.fillRect(0, 0, 400, 200);
  const blankPhoto = await dev.write('Blank photo', await toPng(white), 'png');
  const broken = await dev.write('Broken photo', new TextEncoder().encode('not an image'), 'png');
  clickButton(dock, 'Signature');
  await until(() => hasButton(lastDialog(), 'Choose an image of your signature'), 'the Sign dialog');
  await choose(blankPhoto);
  await until(() => !!lastDialog().querySelector('.signature-preview'), 'the blank preview');
  const empty = [...lastDialog().querySelectorAll<HTMLElement>('.sign-error')].find((e) => !e.hidden)?.textContent ?? '';
  const useDisabled = findButton(lastDialog(), 'Use signature')?.disabled;
  clickButton(lastDialog(), 'Back');
  await choose(broken);
  await until(() => [...lastDialog().querySelectorAll<HTMLElement>('.sign-error')].some((e) => !e.hidden), 'the error');
  const error = lastDialog().querySelector<HTMLElement>('.sign-error:not([hidden])')?.textContent ?? '';
  check('a blank picture disables Use and says why; an unreadable one shows an error and stays on the sheet',
    empty.startsWith('No signature found in this image.') && useDisabled === true && error === 'This image could not be opened.' && !!lastDialog().querySelector('.signature-pad'),
    JSON.stringify({ empty, useDisabled, error }));
  clickButton(lastDialog(), 'Cancel');

  // Settings › Signatures: no "Save for next time" (saving is the point), and Save returns to the list.
  const settingsDone = signatureDialog();
  await until(() => hasButton(lastDialog(), 'Choose an image of your signature'), 'the Signatures dialog');
  await choose(photo);
  await until(() => !!preview(), 'the preview from Settings');
  const noKeep = !lastDialog().querySelector('#save-signature-image');
  clickButton(lastDialog(), 'Save signature');
  await until(() => !!lastDialog().querySelector('.signature-pad') && lastDialog().querySelectorAll('.signature-use').length === before + 2, 'the saved list');
  check('Settings › Signatures saves a signature from an image', noKeep && (await api.signatures()).length === before + 2);
  clickButton(lastDialog(), 'Done');
  await settingsDone;
  app.reader.setMode('none');
  await app.reader.save();
  await app.reader.close();
}

async function aboutTest(check: Check, app: App): Promise<void> {
  app.show('settings');
  app.settings.showAbout();
  await until(() => !!app.settings.el.querySelector('.brand-panel'), 'the About page');
  const el = app.settings.el;
  const titles = [...el.querySelectorAll('.group-title')].map((t) => t.textContent);
  check('About has Support, Project and Legal', titles.join() === 'Support,Project,Legal', titles.join());
  const version = el.querySelector('.version')?.textContent ?? '';
  check('About shows the version number only', /^Version \d+\.\d+\.\d+$/.test(version), version);
  const footer = el.querySelector('.about-footer')?.textContent ?? '';
  check('About ends with the copyright line only', footer === `© ${new Date().getFullYear()} Fahed Alhammadi`, footer);
  check('About shows no website address', !el.textContent!.includes('github.io'));
  const open = async (label: string) => {
    app.settings.showAbout();
    await until(() => !!app.settings.el.querySelector('.brand-panel'), 'the About page');
    [...app.settings.el.querySelectorAll<HTMLButtonElement>('button.row')].find((b) => b.textContent?.includes(label))?.click();
    await until(() => !!app.settings.el.querySelector('.about-text'), label);
    return app.settings.el.querySelector('.about-text')!.textContent ?? '';
  };
  check('Software license opens the bundled MIT text', (await open('Software license')).includes('MIT License'));
  const notices = await open('Third-party licenses');
  check('Third-party licenses list the shipped libraries', ['pdfjs-dist', '@cantoo/pdf-lib', 'tesseract.js', '@tauri-apps/api'].every((n) => notices.includes(n)));
  check("What's new opens the release notes", (await open("What's new")).length > 20);
  app.settings.showSettings();
}

async function saveSafetyTest(check: Check, app: App): Promise<void> {
  const reader = document.querySelector('.reader') as HTMLElement;
  const bar = reader.querySelector('.reader-bar') as HTMLElement;
  const dock = reader.querySelector('.dock') as HTMLElement;
  const red = await solid('#ff0000');
  const blue = await solid('#0000ff');
  const stampAt = (png: Uint8Array, x: number) => app.reader.change((b) => pdf.stamp(b, 0, png, { x, y: 0.1, width: 0.2, height: 0.1 }));
  const dialogTitle = () => lastDialog().querySelector('h2')?.textContent ?? '';
  const answer = async (heading: RegExp | string, label: string) => {
    await until(() => (typeof heading === 'string' ? dialogTitle() === heading : heading.test(dialogTitle())), `the question “${heading}”`);
    clickButton(lastDialog(), label);
  };
  const menu = async (label: string) => {
    clickButton(bar, 'More');
    await until(() => !!document.querySelector('.menu'), 'the More menu');
    clickButton(document.querySelector('.menu')!, label);
  };
  const leave = async () => {
    const closing = app.reader.close();
    if (app.reader.dirty) await answer(/Save the changes to/, 'Don’t Save');
    await closing;
  };

  // The conflict dialog: another app changes the file after it was opened.
  const file = await dev.create('Conflict test', await blank(300, 500, 1));
  await app.reader.open(file);
  await stampAt(red, 0.1);
  const elsewhere = await blank(400, 400, 2);
  await dev.writeOver(file, elsewhere);
  let saving = app.reader.save();
  await until(() => /was changed outside PDFoundry/.test(dialogTitle()), 'the conflict dialog');
  const buttons = [...lastDialog().querySelectorAll('.dialog-actions button')].map((b) => b.textContent);
  const text = lastDialog().querySelector('p')?.textContent ?? '';
  const titled = dialogTitle();
  clickButton(lastDialog(), 'Cancel');
  const cancelled = await saving;
  check('Save after the file changed on disk asks first and writes nothing; Cancel keeps the edits',
    titled === '“Conflict test” was changed outside PDFoundry' && text === 'Another app or device changed this file after you opened it. Your edits haven’t been saved to it.'
    && JSON.stringify(buttons) === JSON.stringify(['Cancel', 'Replace', 'Reload', 'Save a Copy…']) && !cancelled && app.reader.dirty && sameBytes(await dev.read(file), elsewhere),
    JSON.stringify({ titled, text, buttons }));

  // Replace: asks again, then writes over the other version.
  saving = app.reader.save();
  await answer(/was changed outside/, 'Replace');
  await answer('Replace the other version with yours?', 'Replace');
  const replaced = await saving;
  check('Replace writes the edits over the other version', replaced && !app.reader.dirty && sameBytes(await dev.read(file), app.reader.data));

  // A file rewritten with the same contents (a new date only) is no conflict.
  await stampAt(blue, 0.5);
  await dev.writeOver(file, await dev.read(file));
  const quiet = await app.reader.save();
  check('a file touched but not changed saves without asking', quiet && !app.reader.dirty && sameBytes(await dev.read(file), app.reader.data));

  // Save a Copy: the edits go to a new file, the original is not touched, and the reader goes on in the copy.
  await stampAt(red, 0.7);
  await dev.writeOver(file, elsewhere);
  const copy = file.replace('Conflict test.pdf', 'Conflict copy.pdf');
  await dev.answer({ save: copy });
  saving = app.reader.save();
  await answer(/was changed outside/, 'Save a Copy…');
  const copied = await saving;
  check('Save a Copy writes the edits to a new file and continues there; the changed file stays as it is',
    copied && app.reader.file === copy && !app.reader.dirty && sameBytes(await dev.read(copy), app.reader.data) && sameBytes(await dev.read(file), elsewhere),
    JSON.stringify({ copied, file: app.reader.file }));

  // Reload: asks, drops the edits and opens the file as it is now.
  await stampAt(blue, 0.1);
  await dev.writeOver(copy, elsewhere);
  saving = app.reader.save();
  await answer(/was changed outside/, 'Reload');
  await answer('Discard your edits and open the changed file?', 'Reload');
  await saving;
  await until(() => reader.querySelectorAll('.page').length === 2, 'the reloaded file');
  check('Reload drops the edits and opens the changed file', !app.reader.dirty && sameBytes(app.reader.data, elsewhere) && !app.reader.canUndo && !app.reader.canRedo);

  // Redo: after Undo, Redo puts the change back; a new change clears it.
  await stampAt(red, 0.1);
  const afterRed = app.reader.data;
  await stampAt(blue, 0.5);
  const afterBlue = app.reader.data;
  const labels = [...dock.querySelectorAll('.tool')].map((b) => b.textContent?.trim() || b.getAttribute('aria-label'));
  const redoOff = findButton(dock, 'Redo')?.disabled === true;
  clickButton(dock, 'Undo');
  await until(() => app.reader.canRedo && !reader.classList.contains('busy'), 'the undo');
  const undone = sameBytes(app.reader.data, afterRed);
  clickButton(dock, 'Redo');
  await until(() => !app.reader.canRedo, 'the redo');
  check('Redo, next to Undo, puts back what Undo took away', labels.join() === 'Markup,Fill & Sign,Pages,Undo,Redo' && redoOff && undone && sameBytes(app.reader.data, afterBlue),
    JSON.stringify(labels));
  clickButton(dock, 'Undo');
  await until(() => app.reader.canRedo, 'the undo');
  await stampAt(red, 0.7);
  check('a new change clears Redo', !app.reader.canRedo && findButton(dock, 'Redo')?.disabled === true);

  // Recovery: a couple of seconds after an edit the unsaved bytes are kept; Don't Save removes them.
  await wait(2600);
  const kept = (await api.recoveries()).find((r) => r.path === copy);
  const keptBytes = kept ? (await api.recover(kept.id)).bytes : null;
  check('unsaved changes are kept in Recovery a moment after an edit', !!keptBytes && sameBytes(keptBytes, app.reader.data), JSON.stringify(kept));
  await leave();
  check('Don’t Save removes them from Recovery', !(await api.recoveries()).length);

  // After a crash: the question on start, and Recover opens the file with the changes, unsaved.
  const unsaved = await pdf.stamp(elsewhere, 1, blue, { x: 0.4, y: 0.4, width: 0.2, height: 0.2 });
  await dev.recovery(copy, unsaved);
  const offering = app.reader.offerRecoveries();
  await until(() => /PDFoundry closed before/.test(dialogTitle()), 'the recovery question');
  const asked = dialogTitle();
  clickButton(lastDialog(), 'Recover');
  await offering;
  check('after a crash PDFoundry asks, and Recover opens the file with the unsaved changes; the file is not touched',
    asked === 'PDFoundry closed before “Conflict copy” was saved.' && app.reader.file === copy && app.reader.dirty && sameBytes(app.reader.data, unsaved) && sameBytes(await dev.read(copy), elsewhere),
    JSON.stringify({ asked, file: app.reader.file }));
  await leave();

  // Opening a file that has kept changes (a double-click after a crash) asks first; the record is still there when
  // asked. The file was changed by another app after the crash: Recover keeps the old baseline, so Save asks.
  const beforeCrash = await dev.read(copy);
  await app.reader.open(copy);
  await app.reader.close();
  await dev.recovery(copy, await pdf.stamp(beforeCrash, 0, red, { x: 0.4, y: 0.4, width: 0.2, height: 0.2 }));
  const afterCrash = await blank(500, 300, 1);
  await dev.writeOver(copy, afterCrash);
  const reopening = app.reader.open(copy);
  await until(() => /PDFoundry closed before/.test(dialogTitle()), 'the recovery question on opening');
  const stillKept = (await api.recoveries()).some((r) => r.path === copy);
  clickButton(lastDialog(), 'Recover');
  const reopened = await reopening;
  const recoveredDirty = app.reader.dirty;
  saving = app.reader.save();
  await until(() => /was changed outside PDFoundry/.test(dialogTitle()) || !app.reader.dirty, 'the save');
  const conflictAfterRecover = /was changed outside PDFoundry/.test(dialogTitle());
  if (conflictAfterRecover) clickButton(lastDialog(), 'Cancel');
  await saving;
  check('opening a file with changes kept from a crash offers Recover first, and a file changed since then is a conflict at Save',
    stillKept && reopened && recoveredDirty && conflictAfterRecover && sameBytes(await dev.read(copy), afterCrash),
    JSON.stringify({ stillKept, reopened, recoveredDirty, conflictAfterRecover }));
  await leave();
  check('Don’t Save after Recover removes the record', !(await api.recoveries()).length);

  // A document opened with a password is never kept in Recovery (its unsaved bytes are decrypted).
  const secret = await dev.create('Recovery secret', await pdf.protect(await blank(300, 500, 1), 'pw'));
  const opening = app.reader.open(secret);
  await until(() => /is protected/.test(dialogTitle()), 'the password question');
  typeInto(lastDialog().querySelector('input')!, 'pw');
  clickButton(lastDialog(), 'Unlock');
  await opening;
  await stampAt(red, 0.1);
  await wait(2600);
  check('a document opened with a password is never kept in Recovery', app.reader.dirty && !(await api.recoveries()).length);
  await leave();

  // Contents: shown only when the document has an outline; an entry goes to its page.
  const outlined = await dev.create('Outline test', await addOutline(await blank(300, 400, 3), [
    { title: 'Start', page: 0 }, { title: 'Terms', page: 1, items: [{ title: 'Payment', page: 2 }] },
  ]));
  const contents = () => findButton(bar, 'Contents')!;
  await app.reader.open(file);
  await wait(300);
  const noOutlineHidden = contents().hidden;
  await app.reader.open(outlined);
  await until(() => !contents().hidden, 'the Contents button');
  contents().click();
  await until(() => !!document.querySelector('.dialog.contents'), 'Contents');
  const entries = [...document.querySelectorAll('.dialog.contents .contents-entry')].map((b) => b.querySelector('span')?.textContent);
  const nested = !!document.querySelector('.dialog.contents .contents-list .contents-list .contents-entry');
  clickButton(document.querySelector('.dialog.contents')!, 'Payment, page 3');
  await until(() => app.reader.currentPage() === 2, 'page 3');
  check('Contents lists the outline, nested, and an entry goes to its page; hidden without an outline',
    noOutlineHidden && JSON.stringify(entries) === '["Start","Terms","Payment"]' && nested && !document.querySelector('.dialog.contents'), JSON.stringify(entries));

  // Document Info: Title changed, Author cleared, a custom key kept; one Undo step.
  const made = await PDFDocument.load(await blank(612, 792, 1));
  made.setTitle('Old title');
  made.setAuthor('Someone');
  made.setProducer('Producer X');
  const infoFile = await dev.create('Info test', await made.save({ updateFieldAppearances: false }));
  await app.reader.open(infoFile);
  await menu('Document Info…');
  await until(() => !!document.querySelector('.dialog.document-info'), 'Document Info');
  const sheet = document.querySelector('.dialog.document-info') as HTMLElement;
  const shown = sheet.textContent ?? '';
  typeInto(sheet.querySelector('input[aria-label="Title"]')!, 'New title');
  typeInto(sheet.querySelector('input[aria-label="Author"]')!, '');
  clickButton(sheet, 'Done');
  await until(() => app.reader.dirty, 'the change');
  const info = await documentInfo(app.reader.data);
  check('Document Info shows the file and page details and changes Title and Author as one edit',
    /8\.5 × 11 in/.test(shown) && /Producer X/.test(shown) && /Info test\.pdf/.test(shown) && info.title === 'New title' && info.author === '' && info.producer === 'Producer X',
    JSON.stringify({ info, shown: shown.slice(0, 300) }));
  clickButton(dock, 'Undo');
  await until(() => !app.reader.dirty, 'the undo');
  check('Undo takes the Document Info change back', (await documentInfo(app.reader.data)).title === 'Old title');
  await leave();

  // Pinned files: Pin from a file's context menu puts it first under "Pinned"; it is kept; Unpin takes it off.
  app.show('documents');
  await app.library.refresh();
  const cardOf = (name: string) => document.querySelector(`.card[aria-label^="${name}"]`) as HTMLElement | null;
  cardOf('Info test')!.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
  await until(() => !!document.querySelector('.menu'), 'the card menu');
  clickButton(document.querySelector('.menu')!, 'Pin');
  await until(() => !!document.querySelector('.library .grid-heading'), 'the Pinned heading');
  const firstCard = document.querySelector('.library .grid .card')?.getAttribute('aria-label') ?? '';
  const heading = document.querySelector('.library .grid-heading')?.textContent;
  const stored = (await api.recent()).find((f) => f.path === infoFile)?.pin;
  check('Pin puts a file first under “Pinned”, and the pin is stored', heading === 'Pinned' && firstCard === 'Info test, pinned' && stored === 0, JSON.stringify({ heading, firstCard, stored }));
  cardOf('Info test')!.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
  await until(() => !!document.querySelector('.menu'), 'the card menu');
  clickButton(document.querySelector('.menu')!, 'Unpin');
  await until(() => !document.querySelector('.library .grid-heading'), 'the heading to go');
  check('Unpin puts it back in the list', (await api.recent()).every((f) => f.pin === -1));

  // Crop in the organizer: page 2 is turned 90°. Drag the rectangle's lower-right corner, This page, Crop.
  const turned = await pdf.rotatePages(await blank(400, 600, 2), [1], 90);
  const cropFile = await dev.create('Crop test', turned);
  await app.reader.open(cropFile);
  clickButton(dock, 'Pages');
  await until(() => document.querySelectorAll('.organizer-page').length === 2, 'the organizer');
  const organizerEl = document.querySelector('.dialog.organizer') as HTMLElement;
  (document.querySelectorAll('.organizer-page')[1] as HTMLElement).click();
  clickButton(organizerEl, 'Crop');
  await until(() => !!document.querySelector('.dialog.crop'), 'the crop sheet');
  const cropSheetEl = document.querySelector('.dialog.crop') as HTMLElement;
  const note = cropSheetEl.querySelector('.hint')?.textContent;
  const corner = cropSheetEl.querySelector('.corner.se') as HTMLElement;
  const area = cropSheetEl.querySelector('.crop-preview')!.getBoundingClientRect();
  const from = corner.getBoundingClientRect();
  // From (0.95, 0.95) of the page as shown to (0.5, 0.95): the rectangle keeps x 0.05–0.5, y 0.05–0.95.
  pointer(corner, 'pointerdown', from.left + from.width / 2, from.top + from.height / 2);
  pointer(corner, 'pointermove', area.left + area.width * 0.5, from.top + from.height / 2);
  pointer(corner, 'pointerup', area.left + area.width * 0.5, from.top + from.height / 2);
  clickButton(cropSheetEl, 'Crop');
  await until(() => !document.querySelector('.dialog.crop') && !reader.classList.contains('busy') && app.reader.dirty, 'the crop');
  await becomes(async () => {
    const page = (await PDFDocument.load(app.reader.data)).getPage(1);
    return JSON.stringify(page.getCropBox()) !== JSON.stringify(page.getMediaBox());
  });
  const expected = (await PDFDocument.load(await pdf.cropPages(turned, [1], { x: 0.05, y: 0.05, width: 0.45, height: 0.9 }))).getPage(1).getCropBox();
  const cropped = await PDFDocument.load(app.reader.data);
  const box = cropped.getPage(1).getCropBox();
  const near = (a: number, b: number) => Math.abs(a - b) < 3;
  check('Crop sets the CropBox of a turned page from the rectangle, with the note, and leaves the other page alone',
    note === 'Cropping hides the edges; the content is still in the file. Use Redact to remove content.'
    && near(box.x, expected.x) && near(box.y, expected.y) && near(box.width, expected.width) && near(box.height, expected.height)
    && JSON.stringify(cropped.getPage(0).getCropBox()) === JSON.stringify(cropped.getPage(0).getMediaBox()),
    JSON.stringify({ note, box, expected }));
  clickButton(organizerEl, 'Crop'); // page 2 is still selected
  await until(() => !!document.querySelector('.dialog.crop'), 'the crop sheet');
  clickButton(document.querySelector('.dialog.crop')!, 'Reset Crop');
  await until(() => !document.querySelector('.dialog.crop') && !reader.classList.contains('busy'), 'the reset');
  check('Reset Crop shows the whole page again', await becomes(async () => {
    const reset = (await PDFDocument.load(app.reader.data)).getPage(1);
    return JSON.stringify(reset.getCropBox()) === JSON.stringify(reset.getMediaBox());
  }));
  await until(() => !reader.classList.contains('busy'), 'the reset to be shown');
  clickButton(organizerEl, 'Done');
  await leave();
}

/** What comes in between: another file during a change, menu commands and files behind a dialog, unfinished work, printing. */
async function overlapTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const dock = document.querySelector('.dock')!;
  const top = () => [...document.querySelectorAll<HTMLElement>('.dialog')].pop();
  const heading = () => top()?.querySelector('h2')?.textContent ?? '';
  const page = () => document.querySelector('.reader .page') as HTMLElement;
  const toastText = () => document.querySelector('.toast')?.textContent ?? '';
  const first = await dev.create('Overlap A', await blank(300, 400, 2));
  const bytesB = await blank(500, 200, 3); // wide pages: printed turned, on upright sheets
  const second = await dev.create('Overlap B', bytesB);

  // Another file is opened while a slow change to this one is running.
  await reader.open(first);
  const change = reader.change(async (bytes) => {
    await wait(400);
    return pdf.deletePages(bytes, [1]);
  });
  const opening = reader.open(second);
  await until(() => /Save the changes to “Overlap A”/.test(heading()), 'the question about the change that was running');
  clickButton(top()!, 'Save');
  await Promise.all([change, opening]);
  check('opening another file during a change finishes it first, asks, and never mixes the two documents',
    reader.file === second && sameBytes(reader.data, bytesB) && !reader.dirty && !reader.canUndo && sameBytes(await dev.read(second), bytesB)
    && (await PDFDocument.load(await dev.read(first))).getPageCount() === 1);

  // A file from the system and the menu's commands while a dialog is open.
  await reader.change((bytes) => pdf.rotatePages(bytes, [0], 90));
  const edited = reader.data;
  app.menu('pages');
  await until(() => !!document.querySelector('.dialog.organizer'), 'the organizer');
  app.arrived({ opened: [first], errors: [] });
  app.menu('closeDocument');
  app.menu('pages');
  await wait(300);
  const held = reader.file === second && document.querySelectorAll('.dialog').length === 1;
  app.menu('undo');
  await until(() => !reader.dirty, 'Undo in the organizer');
  app.menu('redo');
  await until(() => reader.dirty, 'Redo in the organizer');
  await until(() => !document.querySelector('.reader.busy'), 'the redo');
  const followed = sameBytes(reader.data, edited) && document.querySelectorAll('.organizer-page').length === 3;
  app.menu('save');
  await until(() => !reader.dirty, 'Save in the organizer');
  clickButton(top()!, 'Done');
  await until(() => reader.file === first, 'the file that waited');
  check('with a dialog open, a file from the system waits; the organizer follows Undo, Redo and Save', held && followed && reader.file === first);

  // Undo while typing in a dialog is the text's, not the document's.
  await reader.change((bytes) => pdf.rotatePages(bytes, [0], 90));
  const before = reader.data;
  reader.setMode('markup');
  clickButton(dock, 'Comment');
  const at = page().getBoundingClientRect();
  pointer(page(), 'pointerdown', at.left + 40, at.top + 40);
  await until(() => heading() === 'Add comment', 'the comment sheet');
  const note = top()!.querySelector('textarea')!;
  note.focus();
  document.execCommand('insertText', false, 'typed');
  const typed = note.value;
  app.menu('undo');
  await wait(200);
  check('Undo while typing a comment takes back the typing and leaves the document alone', typed === 'typed' && note.value === '' && sameBytes(reader.data, before), JSON.stringify({ typed, now: note.value }));
  clickButton(top()!, 'Cancel');

  // An unfinished drawing: closing asks, Cancel keeps it, Keep puts it on the page.
  clickButton(dock, 'Draw');
  const box = page().getBoundingClientRect();
  pointer(page(), 'pointerdown', box.left + box.width * 0.2, box.top + box.height * 0.3);
  pointer(page(), 'pointermove', box.left + box.width * 0.8, box.top + box.height * 0.3);
  pointer(page(), 'pointerup', box.left + box.width * 0.8, box.top + box.height * 0.3);
  await reader.saveAs();
  const refused = /Finish what you are/.test(toastText());
  let closing = reader.close();
  await until(() => heading() === 'Keep your drawing?', 'the question about the drawing');
  clickButton(top()!, 'Cancel');
  const stayed = !(await closing) && !!document.querySelector('canvas.ink') && reader.file === first;
  const organizing = reader.organize();
  await until(() => heading() === 'Keep your drawing?', 'the question before organizing');
  clickButton(top()!, 'Keep');
  await organizing;
  const kept = (await pdf.marks(reader.data, 0)).filter((m) => m.kind === 'ink').length === 1 && !!document.querySelector('.dialog.organizer');
  clickButton(top()!, 'Done');
  check('an unfinished drawing is never dropped without asking', refused && stayed && kept, JSON.stringify({ refused, stayed, kept }));

  // Placing: Discard drops it, and the save question is the next one.
  reader.beginPlacement(await placedFromPng(await solid('#0000ff')), 0.3);
  closing = reader.close();
  await until(() => heading() === 'Keep what you are placing?', 'the question about what is being placed');
  clickButton(top()!, 'Discard');
  await until(() => /Save the changes to/.test(heading()), 'the save question');
  clickButton(top()!, 'Don’t Save');
  check('something being placed is asked about too, then the unsaved changes', await closing);

  // Printing: the system's own dialog is replaced here. On the Mac the call returns at once and the pages are drawn later.
  await reader.open(second);
  const system = window.print;
  let pages = 0;
  const pictures = () => [...document.querySelectorAll<HTMLImageElement>('#print img')].filter((i) => i.complete && i.naturalWidth > 0).length;
  let upright = false;
  window.print = (() => {
    pages = pictures();
    upright = [...document.querySelectorAll<HTMLImageElement>('#print img')].every((i) => i.naturalHeight > i.naturalWidth);
    return Promise.resolve();
  }) as never;
  await reader.print();
  await wait(300);
  const later = pictures();
  window.print = (() => Promise.reject('webview.print not allowed')) as never;
  await reader.print();
  window.print = system;
  check('the printed pages stay until the print is done, and a print that fails says so', pages === 3 && later === 3 && pictures() === 0 && /not allowed/.test(toastText()),
    JSON.stringify({ pages, later, toast: toastText() }));
  check('wide pages are turned to fill the paper when printed', upright);
  await reader.close();

  // Cmd+P with the cursor still in a form field: nothing has told the app yet that the typing is done.
  await reader.open(await dev.create('Print a form', await formSample()));
  await until(() => !!document.querySelector('.annotationLayer input[name="name"]'), 'the form fields');
  const typeName = (value: string) => typeInto(document.querySelector('.annotationLayer input[name="name"]') as HTMLInputElement, value);
  /** How much of the field is dark on the printed page (page and field as in formSample). */
  const printedInk = async () => {
    let dark = 0;
    window.print = (() => {
      const image = document.querySelector('#print img') as HTMLImageElement;
      const canvas = document.createElement('canvas');
      [canvas.width, canvas.height] = [612, 792];
      const context = canvas.getContext('2d')!;
      context.drawImage(image, 0, 0, 612, 792);
      const { data } = context.getImageData(74, 86, 200, 24);
      for (let i = 0; i < data.length; i += 4) if (data[i] < 120) dark++;
      return Promise.resolve();
    }) as never;
    await reader.print();
    return dark;
  };
  const emptyInk = await printedInk();
  typeName('Ada Lovelace');
  const typedInk = await printedInk();
  window.print = system;
  check('a form value still being typed is on the printed page', emptyInk === 0 && typedInk > 50, JSON.stringify({ emptyInk, typedInk }));
  // Zooming while typing draws the page again with new fields: the text and the cursor go over, and Save has the text.
  const nameField = () => document.querySelector('.annotationLayer input[name="name"]') as HTMLInputElement | null;
  await until(() => !!nameField(), 'the form fields');
  typeName('Katherine Johnson');
  const typedIn = nameField()!;
  typedIn.setSelectionRange(4, 4);
  reader.zoomBy(1.2);
  await until(() => !!nameField() && nameField() !== typedIn, 'the page to be drawn again');
  const goesOn = [nameField()!.value, document.activeElement === nameField(), nameField()!.selectionStart];
  await reader.save();
  const zoomed = (await pdf.fields(await dev.read(reader.file!))).find((f) => f.name === 'name')?.value;
  check('typing in a form field goes on after a zoom, and Save has the text', JSON.stringify([...goesOn, zoomed]) === '["Katherine Johnson",true,4,"Katherine Johnson"]',
    JSON.stringify([...goesOn, zoomed]));
  const drawnBefore = nameField();
  reader.zoomBy(1 / 1.2);
  await until(() => !!nameField() && nameField() !== drawnBefore, 'the page to be drawn again');
  check('a field that was changed still shows its new text after a zoom', nameField()!.value === 'Katherine Johnson', nameField()!.value);
  await until(() => !!document.querySelector('.annotationLayer input[name="name"]'), 'the form fields');
  typeName('Grace Hopper');
  await reader.organize();
  const organized = (await pdf.fields(reader.data)).find((f) => f.name === 'name')?.value;
  check('Organize Pages starts with the form value still being typed', organized === 'Grace Hopper', JSON.stringify(organized));
  clickButton(lastDialog(), 'Done');
  await reader.save();
  await reader.close();
}

/** What once went wrong between two things done at the same time, or in an unusual order. */
async function unusualOrderTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const el = document.querySelector('.reader') as HTMLElement;
  const dock = el.querySelector('.dock')!;
  const pageAt = (i: number) => el.querySelectorAll<HTMLElement>('.page')[i];
  const field = <T extends HTMLElement = HTMLInputElement>(name: string, page = 0) => pageAt(page)?.querySelector<T>(`.annotationLayer [name="${name}"]`) ?? null;
  const value = async (name: string) => (await pdf.fields(reader.data)).find((f) => f.name === name)?.value;
  const heading = () => lastDialog()?.querySelector('h2')?.textContent ?? '';
  const settled = () => until(() => !el.classList.contains('busy') && !!dock.querySelector('.tool'), 'the change to be applied');

  // Undo in the bar while typing: only the typing is taken back, and Redo brings it back.
  await reader.open(await dev.create('Typing and Undo', await formSample()));
  await until(() => !!field('name'), 'the form fields');
  typeInto(field('name')!, 'First', true);
  await reader.settle();
  typeInto(field('arabic')!, 'Second');
  await reader.undo();
  const undone = [await value('name'), await value('arabic')];
  await reader.redo();
  check('Undo while typing in a field takes back the typing only, and Redo brings it back', JSON.stringify([undone, await value('arabic')]) === '[["First",""],"Second"]',
    JSON.stringify([undone, await value('arabic')]));

  // Typing while another change is being applied: the text and the cursor go over to the page drawn afterwards.
  await until(() => !!field('name') && !el.classList.contains('busy'), 'the form fields');
  const before = field('name')!;
  let go = () => {};
  const held = new Promise<void>((resolve) => { go = resolve; });
  const change = reader.change(async (bytes) => {
    await held;
    return pdf.stamp(bytes, 0, await solid('#0000ff', 20, 20), { x: 0.7, y: 0.7, width: 0.1, height: 0.1 });
  });
  typeInto(before, 'Meanwhile');
  go();
  await change;
  await until(() => !!field('name') && field('name') !== before, 'the page to be drawn again');
  const goesOn = [field('name')!.value, document.activeElement === field('name')];
  await reader.save();
  check('text typed while a change is being applied stays, and is saved', JSON.stringify([...goesOn, await value('name')]) === '["Meanwhile",true,"Meanwhile"]',
    JSON.stringify([...goesOn, await value('name')]));
  await reader.close();

  // One field with a box for each answer; a text field and a list that are on two pages.
  await reader.open(await dev.create('Repeated fields', await repeatedFields()));
  await until(() => pageAt(0)?.querySelectorAll('.annotationLayer input[type="checkbox"]').length === 2, 'the two boxes');
  const boxes = [...pageAt(0).querySelectorAll<HTMLInputElement>('.annotationLayer input[type="checkbox"]')];
  boxes[1].click();
  await reader.settle();
  const answer = (await PDFDocument.load(reader.data)).getForm().getCheckBox('answer').acroField;
  const states = answer.getWidgets().map((w) => w.getAppearanceState()?.decodeText());
  check('the second box of a field with two answers is the one that is saved', JSON.stringify(states) === '["Off","No"]', JSON.stringify(states));
  typeInto(field('client')!, 'Ada Lovelace', true);
  const list = field<HTMLSelectElement>('plan')!;
  list.value = 'Yearly';
  for (const type of ['input', 'change']) list.dispatchEvent(new Event(type, { bubbles: true }));
  await reader.settle();
  // A question whose choices are on two pages: A and B on the first, A again on the last.
  const choice = (page: number, n = 0) => pageAt(page).querySelectorAll<HTMLInputElement>('.annotationLayer input[name="size"]')[n];
  choice(0).click();
  await reader.settle();
  await wait(100);
  reader.scrollToPage(2);
  await until(() => !!field('client', 2) && !!field('plan', 2), 'the fields on the last page');
  const repeated = [field('client', 2)!.value, field<HTMLSelectElement>('plan', 2)!.value];
  check('a field on two pages shows its value on both', JSON.stringify(repeated) === '["Ada Lovelace","Yearly"]', JSON.stringify(repeated));
  check('a choice that is on two pages is on in both', choice(2).checked && (await value('size')) === 'A', JSON.stringify([choice(2).checked, await value('size')]));
  await reader.save();
  await reader.close();

  // Print asks about boxes that are not applied yet.
  await reader.open(await dev.create('Print redactions', await blank(612, 792, 3)));
  await until(() => !!pageAt(1), 'the pages');
  const system = window.print;
  let printed = 0;
  window.print = (() => { printed++; return Promise.resolve(); }) as never;
  reader.setMode('markup');
  clickButton(dock, 'Redact');
  const area = pageAt(0).getBoundingClientRect();
  for (const [type, x, y] of [['pointerdown', 0.1, 0.1], ['pointermove', 0.4, 0.15], ['pointerup', 0.4, 0.15]] as const) pointer(pageAt(0), type, area.left + area.width * x, area.top + area.height * y);
  const printing = reader.print();
  await until(() => /redaction/i.test(heading()), 'the question about the redactions');
  clickButton(lastDialog(), 'Cancel');
  await printing;
  window.print = system;
  check('Print asks about redactions that are not applied', printed === 0 && reader.pendingCount === 1, JSON.stringify({ printed, waiting: reader.pendingCount }));
  const leaving = reader.requestMode('fillSign');
  await until(() => /redaction/i.test(heading()), 'the question about the redactions');
  clickButton(lastDialog(), 'Discard');
  await leaving;

  // Remove last takes the strokes back in the order they were drawn, whatever page they are on.
  reader.setMode('markup');
  clickButton(dock, 'Draw');
  const stroke = async (index: number, y: number) => {
    reader.scrollToPage(index);
    await wait(150);
    const box = pageAt(index).getBoundingClientRect();
    for (const [type, x] of [['pointerdown', 0.2], ['pointermove', 0.6], ['pointerup', 0.6]] as const) pointer(pageAt(index), type, box.left + box.width * x, box.top + box.height * y);
  };
  await stroke(0, 0.2);
  await stroke(1, 0.2);
  await stroke(0, 0.3);
  const drawnOn = () => [0, 1].map((i) => (pageAt(i).querySelector('canvas.ink') ? 1 : 0)).join('');
  clickButton(dock, 'Remove last');
  const afterOne = drawnOn();
  clickButton(dock, 'Remove last');
  check('Remove last takes back the strokes in the order they were drawn', `${afterOne}|${drawnOn()}` === '11|10', `${afterOne}|${drawnOn()}`);
  clickButton(dock, 'Remove last');
  clickButton(dock, 'Cancel');

  // Delete right after a move; Enter on a comment's Delete button; no selection left after Organize Pages.
  await reader.change(async (bytes) => pdf.stamp(bytes, 0, await solid('#0000ff', 20, 20), { x: 0.4, y: 0.4, width: 0.2, height: 0.1 }));
  await settled();
  const [mark] = await pdf.marks(reader.data, 0);
  reader.select(0, mark);
  const selection = () => document.querySelector<HTMLElement>('.mark-selection');
  await reader.organize();
  const deselected = !selection();
  clickButton(lastDialog(), 'Done');
  check('Organize Pages leaves no mark selected', deselected);
  reader.select(0, (await pdf.marks(reader.data, 0))[0]);
  const key = (name: string, on: HTMLElement) => on.dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }));
  key('ArrowRight', selection()!);
  key('Delete', selection()!);
  // The move is written first: on a busy computer that takes a while, and only then does the delete start.
  const deleted = await becomes(async () => (await pdf.marks(reader.data, 0)).length === 0);
  await settled();
  check('Delete right after moving a mark deletes it', deleted && !selection());
  await reader.change((bytes) => pdf.comment(bytes, 0, { x: 0.5, y: 0.5 }, 'A note'));
  await settled();
  reader.select(0, (await pdf.marks(reader.data, 0))[0]);
  const remove = findButton(selection()!, 'Delete')!;
  check('Enter on the Delete button of a comment is left to the button', key('Enter', remove) && !document.querySelector('.dialog'));
  reader.deselect();
  const [open, bytes] = [reader.file, reader.data];
  const saved = await reader.save();
  check('the document with the comment is saved', saved && !reader.dirty,
    JSON.stringify({ saved, dirty: reader.dirty, same: bytes === reader.data, open: open === reader.file, busy: reader.el.classList.contains('busy'), toast: document.querySelector('.toast')?.textContent }));
  if (reader.dirty) return leaveUnsaved(reader);
  await reader.close();
}

/** Three pages: a field with the boxes Yes and No on the first, and a text field and a list on the first and the last. */
async function repeatedFields(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const pages = [0, 1, 2].map(() => doc.addPage([612, 792]));
  const form = doc.getForm();
  const answer = form.createCheckBox('answer');
  for (const y of [500, 460]) answer.addToPage(pages[0], { x: 72, y, width: 20, height: 20 });
  answer.acroField.getWidgets().forEach((widget, i) => {
    const normal = widget.dict.lookup(PDFName.of('AP'), PDFDict).lookup(PDFName.of('N'), PDFDict);
    const [old] = normal.keys().filter((k) => k !== PDFName.of('Off'));
    const drawing = normal.get(old)!;
    normal.delete(old);
    normal.set(PDFName.of(['Yes', 'No'][i]), drawing);
  });
  const size = form.createRadioGroup('size');
  for (const [name, page, y] of [['A', 0, 560], ['B', 0, 530], ['C', 2, 560]] as const) size.addOptionToPage(name, pages[page], { x: 72, y, width: 18, height: 18 });
  size.acroField.dict.delete(PDFName.of('Opt'));
  size.acroField.getWidgets().forEach((widget, i) => {
    const normal = widget.dict.lookup(PDFName.of('AP'), PDFDict).lookup(PDFName.of('N'), PDFDict);
    const [old] = normal.keys().filter((k) => k !== PDFName.of('Off'));
    const drawing = normal.get(old)!;
    normal.delete(old);
    normal.set(PDFName.of(['A', 'B', 'A'][i]), drawing);
  });
  const client = form.createTextField('client');
  const plan = form.createDropdown('plan');
  plan.setOptions(['Monthly', 'Yearly']);
  for (const page of [pages[0], pages[2]]) {
    client.addToPage(page, { x: 72, y: 680, width: 300, height: 28 });
    plan.addToPage(page, { x: 72, y: 620, width: 300, height: 28 });
  }
  return doc.save();
}

/** Text typed on a page: its real size whatever its length, several lines, and Edit. */
async function typedTextTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const dock = document.querySelector('.dock')!;
  const sheet = () => document.querySelector<HTMLElement>('.dialog');
  const input = () => sheet()!.querySelector('textarea')!;
  const size = () => sheet()!.querySelector('select')!;
  const settled = () => until(() => !document.querySelector('.reader.busy') && !!dock.querySelector('.tool'), 'the change to be applied');
  const file = await dev.create('Typed text test', await blank(612, 792));
  await reader.open(file);
  reader.setMode('fillSign');
  clickButton(dock, 'Text');
  const starts = [size().value, [...size().options].map((o) => o.value).join(), findButton(sheet()!, 'Black')?.getAttribute('aria-pressed')].join('|');
  const long = `${'The tenant agrees to pay the monthly rent on time. '.repeat(12).trim()}\nSecond line`;
  typeInto(input(), long);
  clickButton(sheet()!, 'Add');
  await until(() => !!document.querySelector('.placement'), 'the text to place');
  clickButton(dock, 'Place');
  await settled();
  const [mark] = await pdf.marks(reader.data, 0);
  const lines = (mark.rect.height * 792 - 4) / (12 * 1.3);
  check('a long text is placed in lines at 12 points, black, and nothing of it is lost', starts === '12|8,10,12,14,18,24,36|true'
    && mark.typed?.text === long && mark.typed.size === 12 && mark.typed.color === 'black' && mark.rect.width <= 0.9 && Math.abs(lines - Math.round(lines)) < 0.1 && lines >= 6,
    JSON.stringify({ starts, lines, rect: mark.rect }));
  // The end of the text is really drawn: the last line has ink.
  const px = await pixels(reader.data, 0);
  const lastLine = { ...mark.rect, y: mark.rect.y + mark.rect.height * (1 - 1 / lines), height: mark.rect.height / lines, width: mark.rect.width * 0.12 };
  check('its last line is on the page', darkCount(px, lastLine) > 3, String(darkCount(px, lastLine)));

  reader.select(0, mark);
  clickButton(document.querySelector('.mark-selection')!, 'Edit');
  const shown = input().value;
  typeInto(input(), 'Approved');
  size().value = '24';
  clickButton(sheet()!, 'Red');
  clickButton(sheet()!, 'Done');
  await until(() => reader.selectedMark?.mark.typed?.text === 'Approved', 'the edited text');
  const marks = await pdf.marks(reader.data, 0);
  const red = await pixels(reader.data, 0);
  let inked = 0;
  for (let x = 0; x < 1; x += 0.02) for (let y = 0; y < 1; y += 0.05) if (((c) => c[0] > 150 && c[1] < 110)(red.at(marks[0].rect.x + x * marks[0].rect.width, marks[0].rect.y + y * marks[0].rect.height))) inked++;
  check('Edit opens the sheet with the text and changes the same mark in place', shown === long && marks.length === 1 && marks[0].id === mark.id && marks[0].typed?.size === 24
    && marks[0].typed.color === 'red' && Math.abs(marks[0].rect.x - mark.rect.x) < 0.005 && Math.abs(marks[0].rect.y - mark.rect.y) < 0.005 && inked > 5, JSON.stringify({ marks, inked }));

  // Too much for one page: said in the sheet, which keeps what was typed.
  reader.deselect();
  clickButton(dock, 'Text');
  typeInto(input(), 'word '.repeat(6000));
  clickButton(sheet()!, 'Add');
  await until(() => sheet()?.querySelector<HTMLElement>('.field-error')?.hidden === false, 'the message');
  check('a text that does not fit on a page is refused and stays in the sheet', input().value.length > 20000 && !document.querySelector('.placement'));
  clickButton(sheet()!, 'Cancel');

  clickButton(dock, 'Check');
  await until(() => !!document.querySelector('.placement'), 'the check mark');
  const tall = document.querySelector('.placement')!.getBoundingClientRect().height / document.querySelector('.reader .page')!.getBoundingClientRect().height * 792;
  check('a check mark starts 14 points high', Math.abs(tall - 14) < 0.6, String(tall));
  clickButton(dock, 'Cancel');
  const closing = reader.close();
  await until(() => !!sheet(), 'the save question');
  clickButton(sheet()!, 'Don’t Save');
  await closing;
}

/** Text that reads upright on a page stored on its side, and choices in Arabic. */
async function turnedAndArabicTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const dock = document.querySelector('.dock')!;
  const leave = async () => {
    const closing = reader.close();
    await until(() => !!document.querySelector('.dialog'), 'the save question');
    clickButton(document.querySelector('.dialog')!, 'Don’t Save');
    await closing;
  };
  const isRed = (c: ArrayLike<number>) => c[0] > 150 && c[1] < 120;

  const sideways = await PDFDocument.create();
  const page = sideways.addPage([400, 600]);
  page.setRotation(degrees(90));
  page.drawText('Upright', { x: 200, y: 150, size: 40, rotate: degrees(90), font: await sideways.embedFont(StandardFonts.Helvetica) });
  await reader.open(await dev.create('Stored sideways', await sideways.save()));
  const span = () => [...document.querySelectorAll<HTMLElement>('.reader .textLayer span')].find((s) => s.textContent === 'Upright');
  await until(() => !!span(), 'the text of the turned page');
  const box = span()!.getBoundingClientRect();
  reader.setMode('markup');
  const range = document.createRange();
  range.selectNodeContents(span()!);
  window.getSelection()!.removeAllRanges();
  window.getSelection()!.addRange(range);
  let before = reader.data;
  clickButton(dock, 'Underline');
  await until(() => reader.data !== before, 'the underline');
  const px = await pixels(reader.data, 0);
  const [{ rect: word }] = await pdf.marks(reader.data, 0); // the letters' own box, a little taller than the line's
  const along = [0.1, 0.3, 0.5, 0.7, 0.9].map((fx) => isRed(px.at(word.x + word.width * fx, word.y + word.height * 0.92)));
  const above = [0.1, 0.5, 0.9].map((fx) => isRed(px.at(word.x + word.width * fx, word.y + word.height * 0.1)));
  check('text that reads upright on a turned page is underlined along its foot', box.width > box.height && along.every(Boolean) && !above.some(Boolean), JSON.stringify({ word, along, above }));
  await leave();

  const doc = await PDFDocument.create();
  const fields = doc.addPage([600, 400]);
  const [red, green] = ['أحمر', 'أخضر'];
  const drop = doc.getForm().createDropdown('colour');
  drop.addToPage(fields, { x: 50, y: 300, width: 200, height: 28 });
  drop.setOptions([red, green]);
  const list = doc.getForm().createOptionList('list');
  list.addToPage(fields, { x: 50, y: 100, width: 200, height: 80 });
  list.setOptions([red, green]);
  await reader.open(await dev.create('Arabic choices', await doc.save({ updateFieldAppearances: false })));
  const inputs = () => [...document.querySelectorAll<HTMLSelectElement>('.reader .annotationLayer select')];
  await until(() => inputs().length === 2, 'the choices');
  for (const at of [0, 1]) {
    before = reader.data;
    const input = inputs()[at];
    input.value = [...input.options].find((o) => o.text === green)!.value;
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
    await until(() => reader.data !== before, 'the choice');
    await reader.settle();
  }
  const filled = (await PDFDocument.load(reader.data)).getForm();
  const values = [filled.getDropdown('colour').getSelected(), filled.getOptionList('list').getSelected()];
  const shown = await pixels(reader.data, 0);
  const ink = [{ x: 50 / 600, y: 72 / 400, width: 200 / 600, height: 28 / 400 }, { x: 50 / 600, y: 220 / 400, width: 200 / 600, height: 80 / 400 }].map((r) => darkCount(shown, r));
  check('Arabic choices are saved and drawn', JSON.stringify(values) === JSON.stringify([[green], [green]]) && ink.every((n) => n > 3), JSON.stringify({ values, ink }));
  await leave();
}

/** Dialogs with long lists: all of the dialog stays inside the window. */
async function longListsTest(check: Check, app: App): Promise<void> {
  const inside = (el: Element | null | undefined) => {
    const r = el?.getBoundingClientRect();
    return !!r && r.height > 0 && r.top >= 0 && r.left >= 0 && r.bottom <= window.innerHeight && r.right <= window.innerWidth;
  };
  const file = await dev.create('Hundred pages', await blank(300, 400, 100));
  await app.reader.open(file);
  await app.reader.organize();
  const dialog = document.querySelector('.dialog.organizer')!;
  const pages = dialog.querySelectorAll('.organizer-page');
  pages[99].scrollIntoView({ block: 'nearest' });
  await wait(100);
  check('Organize Pages stays inside the window with 100 pages, its tools and the last page too', pages.length === 100 && inside(dialog) && inside(findButton(dialog, 'Done'))
    && inside(dialog.querySelector('.organizer-tools')) && inside(pages[99]), JSON.stringify(dialog.getBoundingClientRect()));
  clickButton(dialog, 'Done');
  await app.reader.close();

  const one = await blank(100, 100);
  for (let i = 1; i <= 30; i++) await dev.create(`Picker file ${i}`, one);
  clickButton(document.querySelector('.rail')!, 'Tools');
  clickButton(app.tools.el, 'Merge PDFs');
  await until(() => document.querySelectorAll('.picker-row').length > 30, 'the recent files');
  const picker = document.querySelector('.dialog.picker')!;
  const fits = inside(picker) && inside(findButton(picker, 'Next')) && inside(findButton(picker, 'Cancel'));
  clickButton(picker, 'Picker file 3');
  typeInto(picker.querySelector('input')!, 'file 27');
  const found = [...picker.querySelectorAll('.picker-row')].map((r) => r.getAttribute('aria-label')).join();
  check('the file picker stays inside the window with many files, and searches them', fits && found === 'Browse…,Picker file 27,Picker file 3', found);
  clickButton(picker, 'Cancel');
  for (const f of await api.recent()) if (/Picker file/.test(f.name)) await api.forget(f.path);
  app.show('documents');
}

/** A phone photo that says in its EXIF data that it is to be turned: Compress must leave it as it is stored. */
async function photoTest(check: Check): Promise<void> {
  const canvas = document.createElement('canvas');
  canvas.width = 80;
  canvas.height = 40;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = '#ff0000';
  ctx.fillRect(0, 0, 40, 40);
  ctx.fillStyle = '#0000ff';
  ctx.fillRect(40, 0, 40, 40);
  const plain = new Uint8Array(await (await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.95)))!.arrayBuffer());
  const exif = [0xff, 0xe1, 0, 34, 0x45, 0x78, 0x69, 0x66, 0, 0, 0x4d, 0x4d, 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 0];
  const jpeg = new Uint8Array([...plain.slice(0, 2), ...exif, ...plain.slice(2)]);
  const colours = async (bytes: Uint8Array, at: [number, number][]) => {
    const doc = await openPdf(bytes);
    const out = document.createElement('canvas');
    await (await renderPage(doc, 0, out, (await doc.getPage(1)).getViewport({ scale: 1 }).width, 1)).promise;
    void doc.loadingTask.destroy();
    return at.map(([x, y]) => {
      const [r, , b] = out.getContext('2d')!.getImageData(Math.round(x * out.width), Math.round(y * out.height), 1, 1).data;
      return r > 180 && b < 90 ? 'red' : b > 180 && r < 90 ? 'blue' : `${r},${b}`;
    }).join();
  };
  const small = await reencode({ jpeg, width: 80, height: 40, components: 3, maxSide: 40, quality: 0.9 } as Parameters<typeof reencode>[0]);
  const kept = small ? await colours(await pdf.imagesToPdf([{ bytes: small.jpeg, type: 'jpeg' }]), [[0.2, 0.5], [0.8, 0.5]]) : '';
  check('Compress keeps a photo with an EXIF orientation as it is stored', small?.width === 40 && small.height === 20 && kept === 'red,blue', kept);
  // 6: its first column is the top, so the red half is above the blue one.
  const made = await pdf.imagesToPdf([{ bytes: jpeg, type: 'jpeg' }]);
  const size = (await PDFDocument.load(made)).getPage(0).getSize();
  const upright = await colours(made, [[0.5, 0.2], [0.5, 0.8]]);
  check('Create from Images turns such a photo upright', size.width === 40 && size.height === 80 && upright === 'red,blue', JSON.stringify({ size, upright }));
}

/** `count` upright pages, each with its number in words to search for. */
async function numberedPages(count: number): Promise<PDFDocument> {
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  for (let i = 1; i <= count; i++) doc.addPage([612, 792]).drawText(`This is sheet ${i}`, { x: 72, y: 700, size: 24, font });
  return doc;
}

/** Finding one's way in a document: Go to Page, the page last read, links, search, zoom, the page panel, and memory. */
async function readingTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const bar = document.querySelector('.reader-bar')!;
  const pagesEl = document.querySelector('.pages') as HTMLElement;
  const pageAt = (i: number) => document.querySelectorAll<HTMLElement>('.reader .page')[i];
  const counter = () => bar.querySelector('.page-counter') as HTMLButtonElement;
  const heading = () => lastDialog().querySelector('h2')?.textContent ?? '';
  const live = () => [...document.querySelectorAll<HTMLCanvasElement>('.reader .page canvas.sheet')].filter((c) => c.width > 0 && c.closest<HTMLElement>('.page')!.dataset.painted).length;

  // Go to Page, and the page a file was last read at.
  const file = await dev.create('Sixty pages', await (await numberedPages(60)).save());
  await reader.open(file);
  counter().click();
  const says = lastDialog().textContent ?? '';
  const field = () => lastDialog().querySelector('input')!;
  typeInto(field(), '61');
  clickButton(lastDialog(), 'Go');
  const refused = lastDialog().querySelector('.field-error')?.textContent;
  typeInto(field(), '42');
  clickButton(lastDialog(), 'Go');
  await until(() => /^42 of 60$/.test(counter().textContent ?? ''), 'page 42');
  check('the page counter goes to a page, and a number out of range says so', heading() === '' && /Go to Page/.test(says) && /1 to 60/.test(says) && refused === 'Enter a page number from 1 to 60.' && reader.currentPage() === 41,
    JSON.stringify({ says, refused, at: counter().textContent }));
  await until(() => pageAt(41).dataset.painted !== undefined, 'page 42 to be drawn');
  await reader.close();
  await reader.open(file);
  const again = reader.currentPage();
  await reader.close();
  await dev.writeOver(file, await (await numberedPages(5)).save());
  await reader.open(file);
  check('a file opens at the page last read, or its last page when that one is gone', again === 41 && reader.currentPage() === 4, JSON.stringify({ again, shorter: reader.currentPage() }));
  await reader.close();
  await dev.writeOver(file, await (await numberedPages(60)).save());

  // Reading on to the end lets go of the pages behind.
  await reader.open(file);
  let most = 0;
  for (let i = 0; i < 60; i += 3) {
    reader.scrollToPage(i);
    await until(() => pageAt(i).dataset.painted !== undefined, `page ${i + 1}`);
    await wait(120);
    most = Math.max(most, live());
  }
  await wait(600);
  const left = live();
  reader.scrollToPage(0);
  await until(() => !!pageAt(0).querySelector('.textLayer span'), 'page 1 to come back');
  check('pages far from the one being read are let go, and drawn again when they are back in view', left <= 12 && live() >= 1 && (pageAt(0).querySelector('canvas.sheet') as HTMLCanvasElement).width > 0, JSON.stringify({ most, left }));

  // Ctrl and the wheel: the place under the pointer stays where it is.
  reader.scrollToPage(3);
  await wait(200);
  const view = pagesEl.getBoundingClientRect();
  const at = { clientX: view.left + view.width * 0.4, clientY: view.top + view.height * 0.6 };
  const under = () => {
    const r = pageAt(3).getBoundingClientRect();
    return [(at.clientX - r.left) / r.width, (at.clientY - r.top) / r.height];
  };
  const before = under();
  const width = pageAt(3).clientWidth;
  for (let i = 0; i < 5; i++) pagesEl.dispatchEvent(new WheelEvent('wheel', { bubbles: true, cancelable: true, ctrlKey: true, deltaY: -20, ...at }));
  await until(() => pageAt(3).clientWidth > width * 2, 'the zoom');
  const after = under();
  check('Ctrl and the wheel zoom around the pointer', Math.abs(before[0] - after[0]) < 0.01 && Math.abs(before[1] - after[1]) < 0.01, JSON.stringify({ before, after }));
  app.menu('zoomPage');
  const whole = pageAt(3).getBoundingClientRect();
  const tools = document.querySelector('.dock')!.getBoundingClientRect();
  const fits = whole.top >= pagesEl.getBoundingClientRect().top && whole.bottom < tools.top && reader.currentPage() === 3;
  app.menu('zoomActual');
  check('Fit Page shows a whole page above the tools, Actual Size is 100%', fits && bar.querySelector('.zoom-label')?.textContent === '100%', JSON.stringify({ top: whole.top, bottom: whole.bottom, tools: tools.top, label: bar.querySelector('.zoom-label')?.textContent }));
  reader.zoomFit();

  // The end of the document can be scrolled clear of the tools, also with the line above them that says what to do.
  reader.setMode('markup');
  clickButton(document.querySelector('.dock')!, 'Underline');
  await until(() => !document.querySelector<HTMLElement>('.dock-note')!.hidden, 'the note above the tools');
  await wait(200);
  pagesEl.scrollTop = pagesEl.scrollHeight;
  await wait(200);
  const lowest = pageAt(59).getBoundingClientRect().bottom;
  const note = document.querySelector('.dock-note')!.getBoundingClientRect().top;
  check('the end of the document can be scrolled clear of the tools and their note', lowest < note, JSON.stringify({ lowest, note }));
  reader.setMode('none');

  // Pages out of view that are not drawn again when the view becomes narrower: nothing of them sticks out, and their
  // words can still be selected where they are.
  for (const i of [0, 1, 2]) {
    reader.scrollToPage(i);
    await until(() => !!pageAt(i).querySelector('.textLayer span'), `the text of page ${i + 1}`);
  }
  const wide = pagesEl.clientWidth;
  clickButton(bar, 'Page thumbnails');
  await until(() => pagesEl.clientWidth < wide - 100, 'the narrower view');
  await wait(200);
  const waiting = pageAt(0);
  const kept = waiting.dataset.painted === undefined && waiting.querySelector('.textLayer span');
  const tooWide = pagesEl.scrollWidth - pagesEl.clientWidth;
  const drawnAt = waiting.getBoundingClientRect();
  const words1 = kept ? kept.getBoundingClientRect() : drawnAt;
  const layer = waiting.querySelector('.textLayer')?.getBoundingClientRect();
  const helvetica = await (await PDFDocument.create()).embedFont(StandardFonts.Helvetica);
  const point = drawnAt.width / 612;
  const beside = Math.max(Math.abs((words1.left - drawnAt.left) / point - 72), Math.abs(words1.width / point - helvetica.widthOfTextAtSize('This is sheet 1', 24)));
  check('a page out of view fits after the view became narrower, with its text over its words', !!kept && tooWide <= 0 && beside < 1 && Math.abs(layer!.width - drawnAt.width) < 2,
    JSON.stringify({ kept: !!kept, tooWide, beside, layer: layer?.width, page: drawnAt.width }));
  clickButton(bar, 'Page thumbnails');
  await wait(200);
  reader.scrollToPage(3);
  await wait(200);

  // The page panel.
  clickButton(bar, 'Page thumbnails');
  const panel = document.querySelector('.page-panel') as HTMLElement;
  const items = () => panel.querySelectorAll<HTMLElement>('.panel-page');
  await until(() => items().length === 60 && items()[3].hasAttribute('aria-current'), 'the page panel');
  items()[6].click();
  await until(() => reader.currentPage() === 6 && items()[6].hasAttribute('aria-current'), 'page 7');
  await wait(300);
  const drawn = [...panel.querySelectorAll('canvas')].filter((c) => c.width > 0).length;
  check('the page panel shows the pages, marks the one being read and goes to another', drawn > 0 && drawn < 30 && panel.querySelectorAll('[aria-current]').length === 1, String(drawn));
  clickButton(bar, 'Page thumbnails');
  await reader.close();

  // Links: inside the document at once, a web address only after it was shown; anything else is no link.
  const linked = await numberedPages(6);
  const link = (y: number, entries: Record<string, unknown>) => linked.context.register(linked.context.obj({ Type: 'Annot', Subtype: 'Link', Rect: [72, y, 300, y + 30], Border: [0, 0, 0], ...entries } as never));
  linked.getPage(0).node.set(PDFName.of('Annots'), linked.context.obj([
    link(600, { Dest: [linked.getPage(4).ref, 'XYZ', 0, 400, null] }),
    link(550, { A: { S: 'URI', URI: PDFString.of('https://example.com/a?b=c') } }),
    link(500, { A: { S: 'URI', URI: PDFString.of('file:///etc/hosts') } }),
    link(450, { A: { S: 'JavaScript', JS: PDFString.of('app.alert(1)') } }),
  ]));
  await reader.open(await dev.create('Links test', await linked.save()));
  const links = () => pageAt(0).querySelectorAll<HTMLElement>('.page-link');
  await until(() => links().length > 0, 'the links');
  const count = links().length;
  const opened: string[] = [];
  const openLink = api.openLink;
  api.openLink = (address) => Promise.resolve(void opened.push(address));
  links()[1].click();
  await until(() => !!document.querySelector('.link-address'), 'the question about the address');
  const shown = document.querySelector('.link-address')!.textContent;
  clickButton(lastDialog(), 'Cancel');
  const none = opened.length;
  links()[1].click();
  await until(() => !!document.querySelector('.link-address'), 'the question about the address');
  clickButton(lastDialog(), 'Open');
  api.openLink = openLink;
  check('a web address in a document is shown in full and opened only after Open; other addresses are no links', count === 2 && shown === 'https://example.com/a?b=c' && none === 0 && opened.join() === shown, JSON.stringify({ count, shown, opened }));
  reader.setMode('markup');
  clickButton(document.querySelector('.dock')!, 'Comment');
  const dead = getComputedStyle(links()[0]).pointerEvents === 'none';
  links()[0].click();
  await wait(200);
  const stayed = reader.currentPage() === 0;
  reader.setMode('none');
  links()[0].click();
  await until(() => reader.currentPage() === 4, 'the page the link leads to');
  const top = (pagesEl.scrollTop - pageAt(4).offsetTop) / pageAt(4).offsetHeight;
  check('a link inside the document goes to its place there, but not while a tool is in use', dead && stayed && Math.abs(top - 392 / 792) < 0.04, JSON.stringify({ dead, stayed, top }));
  await reader.close();

  // Search: across a line's end, match by match, kept up to date, and gone when it is closed.
  const words = await PDFDocument.create();
  const font = await words.embedFont(StandardFonts.Helvetica);
  for (let i = 0; i < 3; i++) {
    const page = words.addPage([612, 792]);
    page.drawText('The tenant agrees to keep the', { x: 72, y: 700, size: 14, font });
    page.drawText('property in good condition', { x: 72, y: 680, size: 14, font });
    page.drawText('keep the property', { x: 72, y: 60, size: 14, font });
  }
  await reader.open(await dev.create('Find test', await words.save()));
  const status = () => document.querySelector('.find-status')!.textContent ?? '';
  const input = document.querySelector('.find-bar input') as HTMLInputElement;
  const visible = () => {
    const box = document.querySelector('.match.current')?.getBoundingClientRect();
    return !!box && box.top >= view.top && box.bottom <= view.bottom;
  };
  const key = (el: Element, name: string) => el.dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }));
  reader.toggleFind(true);
  typeInto(input, 'keep the property');
  await until(() => /of 6$/.test(status()), 'the search');
  const steps = [[status(), document.querySelectorAll('.match.current').length, visible()].join()];
  for (let i = 0; i < 2; i++) {
    key(input, 'Enter');
    steps.push([status(), document.querySelectorAll('.match.current').length, visible()].join());
  }
  check('search finds a phrase over two lines and goes from match to match', steps.join(' ') === '1 of 6,2,true 2 of 6,1,true 3 of 6,2,true', steps.join(' '));
  const place = pagesEl.scrollTop;
  await reader.change((bytes) => pdf.deletePages(bytes, [2]));
  await until(() => status() === '3 of 4', 'the matches after the change');
  const still = Math.abs(pagesEl.scrollTop - place) < 2;
  key(input, 'Enter');
  const goesOn = status() === '4 of 4' && visible();
  typeInto(input, 'tenant');
  key(input, 'Enter'); // searches at once
  reader.toggleFind(false);
  await wait(400);
  check('after a change the matches are found again; closing the search leaves none', still && goesOn && !document.querySelector('.match'), JSON.stringify({ still, goesOn }));
  const closing = reader.close();
  await until(() => !!document.querySelector('.dialog'), 'the save question');
  clickButton(lastDialog(), 'Don’t Save');
  await closing;
}

/** Fit Page with pages of different sizes, and while the bar below changes its mode and with it its height. */
async function fitPageTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const made = await PDFDocument.create();
  const font = await made.embedFont(StandardFonts.Helvetica);
  for (const size of [[792, 612], [612, 792], [792, 612]] as [number, number][]) made.addPage(size).drawText('Water the plants', { x: 72, y: 500, size: 24, font });
  await reader.open(await dev.create('Two sizes', await made.save()));
  const pagesEl = document.querySelector('.pages') as HTMLElement;
  const dock = document.querySelector('.dock') as HTMLElement;
  const bar = document.querySelector('.reader-bar')!;
  const page = document.querySelectorAll<HTMLElement>('.reader .page')[1];

  // The last strip of the wide page is still at the top; the tall page is the one being read.
  pagesEl.scrollTop = page.offsetTop - 40;
  await wait(200);
  reader.zoomPage();
  await wait(300);
  const [whole, view, tools] = [page, pagesEl, dock].map((el) => el.getBoundingClientRect());
  check('Fit Page fits the page being read, also below one of another size', whole.top >= view.top && whole.bottom < tools.top && reader.currentPage() === 1,
    JSON.stringify({ top: whole.top - view.top, bottom: whole.bottom, tools: tools.top, page: reader.currentPage() }));

  // In a narrow window with the page panel open the Markup tools lose their names, so the bar becomes lower.
  const shell = document.getElementById('app')!;
  shell.style.width = '900px';
  clickButton(bar, 'Page thumbnails');
  await wait(300);
  reader.zoomPage();
  await until(() => page.dataset.painted !== undefined && !!page.querySelector('.textLayer span'), 'the text of page 2');
  await wait(500);
  const zoom = () => bar.querySelector('.zoom-label')?.textContent;
  const before = { zoom: zoom(), bar: dock.offsetHeight };
  const range = document.createRange();
  range.selectNodeContents(page.querySelector('.textLayer span')!);
  window.getSelection()!.removeAllRanges();
  window.getSelection()!.addRange(range);
  clickButton(dock, 'Markup');
  await wait(500);
  const after = { zoom: zoom(), bar: dock.offsetHeight, selected: window.getSelection()!.toString() };
  const bytes = reader.data;
  clickButton(dock, 'Underline');
  await until(() => reader.data !== bytes, 'the underline').catch(() => {});
  const marks = (await pdf.marks(reader.data, 1)).length;
  check('in Fit Page selected text stays selected when Markup opens, and Underline marks it', before.bar !== after.bar && before.zoom === after.zoom && after.selected === 'Water the plants' && marks === 1,
    JSON.stringify({ before, after, marks }));
  reader.setMode('none');
  shell.style.width = '';
  clickButton(bar, 'Page thumbnails');
  const closing = reader.close();
  if (reader.dirty) {
    await until(() => !!document.querySelector('.dialog'), 'the save question');
    clickButton(lastDialog(), 'Don’t Save');
  }
  await closing;
}

/** Search marks lie over the words as they are drawn. Where that is comes from the fonts' own letter widths. */
async function searchPlaceTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const LINE = 'If something is broken, tell the caretaker the same day. Small repairs are done urgently';
  const made = await PDFDocument.create();
  const fonts = [StandardFonts.Helvetica, StandardFonts.HelveticaBold, StandardFonts.TimesRoman, StandardFonts.Courier];
  const lines = await Promise.all(fonts.map(async (name, i) => ({ name: String(name), font: await made.embedFont(name), y: 700 - i * 60 })));
  // Page 1 upright, 2 to 4 turned, 5 with lines that run up the page.
  for (const turn of [0, 90, 180, 270, 0]) {
    const page = made.addPage([612, 792]);
    page.setRotation(degrees(turn));
    const up = made.getPageCount() === 5;
    for (const { font, y } of lines) page.drawText(LINE, { ...(up ? { x: y - 200, y: 60, rotate: degrees(90) } : { x: 40, y }), size: 10, font });
  }
  await reader.open(await dev.create('Search places', await made.save()));
  const input = document.querySelector('.find-bar input') as HTMLInputElement;
  const pageAt = (i: number) => document.querySelectorAll<HTMLElement>('.reader .page')[i];
  /** The width of a text as drawn: letter by letter, for `widthOfTextAtSize` counts kerning that `drawText` does not use. */
  const widthOf = (font: (typeof lines)[number]['font'], text: string) => [...text].reduce((sum, c) => sum + font.widthOfTextAtSize(c, 10), 0);
  /** How far the marks' ends are from the drawn words' ends, in points: the worst of a page, for each font. */
  const off = (word: string): Record<string, number> => {
    const worst: Record<string, number> = {};
    for (let p = 0; p < 5; p++) {
      const page = pageAt(p).getBoundingClientRect();
      const [wide, tall] = p === 1 || p === 3 ? [792, 612] : [612, 792];
      const marks = [...pageAt(p).querySelectorAll('.match')].map((m) => m.getBoundingClientRect())
        .map((m) => ({ left: ((m.left - page.left) / page.width) * wide, right: ((m.right - page.left) / page.width) * wide, top: ((m.top - page.top) / page.height) * tall, bottom: ((m.bottom - page.top) / page.height) * tall }));
      if (marks.length !== lines.length) return { [`marks on page ${p + 1}`]: marks.length };
      lines.forEach(({ name, font, y }, i) => {
        const from = (p === 4 ? 60 : 40) + widthOf(font, LINE.slice(0, LINE.indexOf(word)));
        const to = from + widthOf(font, word);
        const m = marks[i];
        // Along the line, and its middle across it (the letters are around 3 points above the line they stand on).
        const [a, b, across, mid] = p === 0 ? [m.left - from, m.right - to, (m.top + m.bottom) / 2, 792 - y - 3]
          : p === 1 ? [m.top - from, m.bottom - to, (m.left + m.right) / 2, y + 3]
          : p === 2 ? [612 - m.right - from, 612 - m.left - to, (m.top + m.bottom) / 2, y + 3]
          : p === 3 ? [612 - m.bottom - from, 612 - m.top - to, (m.left + m.right) / 2, 792 - y - 3]
          : [792 - m.bottom - from, 792 - m.top - to, (m.left + m.right) / 2, y - 200 - 3];
        worst[name] = Math.max(worst[name] ?? 0, Math.abs(a), Math.abs(b), Math.abs(across - mid) - 1.5);
      });
    }
    return worst;
  };
  reader.toggleFind(true);
  const all: Record<string, Record<string, number>> = {};
  for (const word of ['caretaker the same day', 'something', 'If', 'repairs', 'urgent']) {
    typeInto(input, '');
    await until(() => !document.querySelector('.match'), 'the last marks to go');
    typeInto(input, word);
    await until(() => /of \d+$/.test(document.querySelector('.find-status')!.textContent ?? '') && document.querySelectorAll('.match').length === 20, `the marks on “${word}”`);
    all[word] = off(word);
  }
  for (const zoom of [0.6, 3]) {
    reader.zoomBy(zoom);
    all[`urgent, zoom ${zoom}`] = off('urgent');
  }
  check('search marks lie over the drawn words, on turned pages and at every zoom', Object.values(all).every((fonts) => Object.values(fonts).every((o) => o < 1)), JSON.stringify(all));
  reader.toggleFind(false);
  await reader.close();

  // A page drawn while a long search is still running (after every change, Undo and Redo): the search measured it before
  // its font was there, and must not put those places over the exact ones.
  const WORDS = 'Illicit little lilies fill it, MAMMOTH WOMEN urgent, WWW MMM';
  const long = await PDFDocument.create();
  const bold = { name: 'bold', font: await long.embedFont(StandardFonts.HelveticaBold), y: 700 };
  long.addPage([612, 792]).drawText(WORDS, { x: 40, y: bold.y, size: 10, font: bold.font });
  for (let i = 0; i < 400; i++) long.addPage([612, 792]).drawText('Nothing here', { x: 40, y: 700, size: 10, font: bold.font });
  await reader.open(await dev.create('Long search', await long.save()));
  reader.toggleFind(true);
  typeInto(input, 'urgent');
  await until(() => document.querySelectorAll('.match').length === 1, 'the mark in the long document', 30);
  const old = pageAt(0).querySelector('.textLayer');
  const shown = reader as unknown as { show(bytes: Uint8Array): Promise<boolean>; matches: unknown[] };
  const matches = shown.matches;
  await shown.show(reader.data); // the same bytes, as after an Undo: nothing to save
  await until(() => shown.matches !== matches && pageAt(0).querySelector('.textLayer') !== old, 'the search after the change', 30);
  await wait(500);
  const mark = document.querySelector('.match')!.getBoundingClientRect();
  const sheet = pageAt(0).getBoundingClientRect();
  const from = 40 + widthOf(bold.font, WORDS.slice(0, WORDS.indexOf('urgent')));
  const ends = [((mark.left - sheet.left) / sheet.width) * 612 - from, ((mark.right - sheet.left) / sheet.width) * 612 - from - widthOf(bold.font, 'urgent')];
  check('search marks stay exact when a page is drawn while the search still runs', ends.every((o) => Math.abs(o) < 0.5), JSON.stringify(ends));
  reader.toggleFind(false);
  await reader.close();

  // Arabic, on one line: the first word is on the right, the last on the left, and neither covers the other.
  const arabic = 'فاتورة الكهرباء الشهرية';
  const paper = await made.copy();
  while (paper.getPageCount() > 1) paper.removePage(1);
  await reader.open(await dev.create('Search Arabic', await addInvisibleText(await paper.save(), 0, [{ text: arabic, box: { x: 0.2, y: 0.8, width: 0.4, height: 0.03 } }])));
  reader.toggleFind(true);
  const spans: number[][] = [];
  for (const word of arabic.split(' ')) {
    typeInto(input, '');
    await until(() => !document.querySelector('.match'), 'the last mark to go');
    typeInto(input, word);
    await until(() => document.querySelectorAll('.match').length === 1, 'the Arabic word');
    const page = pageAt(0).getBoundingClientRect();
    const mark = document.querySelector('.match')!.getBoundingClientRect();
    spans.push([(mark.left - page.left) / page.width, (mark.right - page.left) / page.width]);
  }
  const [first, second, third] = spans;
  check('search marks an Arabic word at its place from the right', Math.abs(first[1] - 0.6) < 0.01 && Math.abs(third[0] - 0.2) < 0.01 && first[0] > second[1] && second[0] > third[1], JSON.stringify(spans));
  reader.toggleFind(false);
  await reader.close();
}

/** Opening: one at a time, passwords, and the open document from the other views. */
async function openingTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const rail = document.querySelector('.rail')!;
  const heading = () => lastDialog().querySelector('h2')?.textContent ?? '';
  const spaces = '   ';
  const secret = await dev.create('Spaces only', await pdf.protect(await blank(300, 400), spaces));
  const long = await dev.create('Sixty more', await (await numberedPages(60)).save());
  app.show('documents');
  await app.library.refresh();
  const card = document.querySelector('.card[aria-label="Spaces only"]') as HTMLElement;
  card.click();
  card.click();
  const busy = card.getAttribute('aria-busy');
  await until(() => !!document.querySelector('.dialog'), 'the password question');
  const asked = heading();
  const field = lastDialog().querySelector('input')!;
  clickButton(lastDialog(), 'Show password');
  const readable = field.type === 'text' && hasButton(lastDialog(), 'Hide password');
  typeInto(field, spaces);
  clickButton(lastDialog(), 'Unlock');
  await until(() => reader.file === secret, 'the document');
  await wait(500);
  check('two quick clicks open a protected file once, naming it, with its password as typed', !document.querySelector('.dialog') && busy === 'true' && asked === '“Spaces only” is protected' && readable && !document.querySelector('.card[aria-busy="true"]'),
    JSON.stringify({ busy, asked, readable }));
  const [older, newer] = [reader.open(long), reader.open(secret)];
  check('going back to the open file gives up the one on its way', (await older) === false && (await newer) && reader.file === secret);
  await reader.close();

  // The open document has a row of its own; Recent shows the list and closes nothing.
  await reader.open(long);
  reader.scrollToPage(20);
  await wait(300);
  const row = rail.querySelector('.open-document') as HTMLElement;
  clickButton(rail, 'Recent');
  const listed = !app.library.el.hidden && reader.el.hidden && reader.file === long && !row.hidden && row.textContent === 'Sixty more';
  clickButton(rail, 'Tools');
  clickButton(app.tools.el, 'Extract Pages');
  await until(() => document.querySelectorAll('.picker-row').length > 1, 'the recent files');
  const first = document.querySelectorAll('.picker-row')[1].textContent ?? '';
  clickButton(lastDialog(), 'Cancel');
  row.click();
  await wait(300);
  check('the open document stays open behind Recent and Tools, is first in the tool’s list, and keeps its page', listed && /^Sixty more.*Open now$/.test(first) && !reader.el.hidden && reader.currentPage() === 20,
    JSON.stringify({ listed, first, page: reader.currentPage() }));
  await reader.close();
  check('its row goes when it is closed', row.hidden === true);
}

/** Dialogs and menus: the keyboard, clicks beside them, Cancel while something runs, and what they leave out. */
async function dialogsTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const dock = document.querySelector('.dock')!;
  const dialogs = () => [...document.querySelectorAll<HTMLElement>('.dialog')].map((d) => d.getAttribute('aria-label')).join('|');
  const press = (name: string) => (document.activeElement ?? document.body).dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }));
  const beside = () => lastDialog().parentElement!.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
  const focused = () => document.activeElement?.getAttribute('aria-label') ?? document.activeElement?.textContent ?? '';
  const file = await dev.create('Dialogs test', await (await numberedPages(100)).save());
  await reader.open(file);

  // Organize Pages: a selection keeps the pages, their pictures and the keyboard's place.
  await reader.organize();
  const organizer = document.querySelector('.dialog.organizer') as HTMLElement;
  const items = () => organizer.querySelectorAll<HTMLButtonElement>('.organizer-page');
  const pictures = () => [...organizer.querySelectorAll('canvas')].filter((c) => c.width > 0).length;
  await until(() => pictures() > 0, 'the pictures');
  await wait(300);
  const [some, second] = [pictures(), items()[1]];
  second.focus();
  second.click();
  items()[2].click();
  check('selecting pages draws nothing again and keeps the keyboard on the page; only pages in view are drawn', items()[1] === second && document.activeElement === second && second.getAttribute('aria-pressed') === 'true' && some < 60 && pictures() === some, JSON.stringify({ some, now: pictures() }));

  // Crop is for the whole selection, like the other actions.
  clickButton(organizer, 'Crop');
  await until(() => !!document.querySelector('.dialog.crop'), 'the crop sheet');
  const ticked = (lastDialog().querySelector('input[name="crop-scope"]:checked') as HTMLInputElement).getAttribute('aria-label');
  clickButton(lastDialog(), 'Crop');
  await until(() => reader.dirty && !document.querySelector('.reader.busy'), 'the crop');
  await wait(100);
  const boxes = (await PDFDocument.load(reader.data)).getPages().slice(0, 4).map((p) => Math.round(p.getCropBox().width));
  check('Crop with several pages selected crops them all and keeps the selection', ticked === 'Selected pages (2)' && boxes.join() === '612,551,551,612' && organizer.querySelectorAll('.organizer-page.selected').length === 2, JSON.stringify({ ticked, boxes }));

  // A question over it: the keyboard starts on Cancel, one Escape closes one dialog, and what is under it is out of reach.
  const remove = [...organizer.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.title === 'Delete')!;
  remove.focus();
  remove.click();
  const start = focused();
  const held = organizer.parentElement!.inert && document.getElementById('app')!.inert;
  press('Escape');
  const one = dialogs();
  const back = document.activeElement === remove && !organizer.parentElement!.inert;
  press('Escape');
  check('a question starts on Cancel, Escape closes only it, and the keyboard goes back to where it was', start === 'Cancel' && held && one === 'Organize pages' && back && dialogs() === '' && !document.getElementById('app')!.inert,
    JSON.stringify({ start, held, one, back }));

  // A click beside a dialog closes a question, never something being typed.
  reader.setMode('markup');
  clickButton(dock, 'Text');
  typeInto(lastDialog().querySelector('textarea')!, 'half a sentence');
  beside();
  const kept = lastDialog().querySelector('textarea')?.value === 'half a sentence';
  clickButton(lastDialog(), 'Cancel');
  const closing = reader.close();
  await until(() => /Save the changes/.test(dialogs()), 'the save question');
  beside();
  check('a click beside a dialog closes a question, but never one in which something is typed', kept && (await closing) === false && dialogs() === '');

  // Menus with the arrow keys, and Escape for the tools, step by step.
  const highlight = findButton(dock, 'Highlight')!;
  highlight.click();
  await wait(20);
  press('End');
  const end = focused();
  press('ArrowDown');
  const round = focused();
  press('ArrowUp');
  press('ArrowUp');
  const up = focused();
  press('Escape');
  const returned = !document.querySelector('.menu') && document.activeElement === highlight;
  check('a menu goes with the arrow keys, Home and End, and gives the keyboard back', end === 'Blue' && round === 'Yellow' && up === 'Pink' && returned, JSON.stringify({ end, round, up, returned }));
  highlight.click();
  clickButton(document.querySelector('.menu')!, 'Green');
  const armed = findButton(dock, 'Highlight')!.getAttribute('aria-pressed') === 'true';
  findButton(dock, 'Highlight')!.click();
  clickButton(document.querySelector('.menu')!, 'Stop highlighting');
  const stopped = findButton(dock, 'Highlight')!.getAttribute('aria-pressed') === 'false';
  clickButton(dock, 'Underline');
  press('Escape');
  const away = findButton(dock, 'Underline')?.getAttribute('aria-pressed') === 'false';
  press('Escape');
  check('Highlight can be stopped, and Escape puts the tool away, then closes Markup', armed && stopped && away && hasButton(dock, 'Markup'), JSON.stringify({ armed, stopped, away }));

  // A narrow window: every tool is inside the bar and the bar inside the reader.
  reader.setMode('markup');
  reader.addRedaction(0, { x: 0.1, y: 0.1, width: 0.2, height: 0.1 });
  reader.el.style.maxWidth = '552px';
  await wait(100);
  const edge = reader.el.getBoundingClientRect();
  const cut = [...dock.querySelectorAll('button')].filter((b) => {
    const r = b.getBoundingClientRect();
    return r.left < edge.left || r.right > edge.right || r.bottom > edge.bottom || r.width < 20;
  }).length;
  reader.el.style.maxWidth = '';
  check('in the smallest window every tool, Undo and Apply are in view', cut === 0 && hasButton(dock, 'Apply 1 redaction') && dock.scrollWidth <= dock.clientWidth + 1, String(cut));
  reader.dropRedactions();
  reader.setMode('none');
  const leaving = reader.close();
  await until(() => /Save the changes/.test(dialogs()), 'the save question');
  clickButton(lastDialog(), 'Don’t Save');
  await leaving;

  // Cancel stops an export; what was written is said.
  const folder = file.replace(/[\\/][^\\/]+$/, '');
  await dev.answer({ folder });
  const exporting = exportImages({ name: 'Stopped export', path: file, bytes: await dev.read(file) });
  await until(() => !!document.querySelector('.dialog.export'), 'the Export sheet');
  clickButton(lastDialog(), 'Export');
  await until(() => /Exporting page (8|12|16) /.test(lastDialog().textContent ?? ''), 'the second pictures', 30);
  clickButton(lastDialog(), 'Cancel');
  await exporting;
  await until(() => /^Export stopped/.test(toastText()), 'the message');
  const said = Number(/\d+/.exec(toastText())?.[0]);
  await wait(700);
  const names = Array.from({ length: 100 }, (_, i) => `Stopped export page ${String(i + 1).padStart(3, '0')}`);
  const written = (await api.partsExisting(folder, names, 'png')).length;
  check('Cancel stops Export as Images and says how many pictures were saved', written === said && written >= 4 && written < 40, JSON.stringify({ said, written }));

  // Merge takes every selected file, also one the search hides, in the order they were selected.
  const [a, b] = [await dev.create('Merge alpha', await blank(200, 200)), await dev.create('Merge beta', await blank(300, 300))];
  app.show('documents');
  await app.library.refresh();
  const search = app.library.el.querySelector('input.search') as HTMLInputElement;
  clickButton(app.library.el, 'Select');
  for (const name of ['beta', 'alpha']) {
    typeInto(search, `merge ${name}`);
    (app.library.el.querySelector('.card') as HTMLElement).click();
  }
  const count = app.library.el.querySelector('.selection-bar')?.textContent ?? '';
  clickButton(app.library.el.querySelector('.selection-bar')!, 'Merge');
  const order = [...document.querySelectorAll('.merge-name')].map((n) => n.textContent).join();
  clickButton(lastDialog(), 'Cancel');
  clickButton(app.library.el, 'Cancel');
  typeInto(search, '');
  check('Merge takes files the search hides, in the order they were selected', /2 selected, including 1 hidden by the search/.test(count) && order === 'Merge beta,Merge alpha', JSON.stringify({ count, order, a, b }));

  // Settings counts a signature that was saved from there.
  app.show('settings');
  const row = () => [...app.settings.el.querySelectorAll<HTMLElement>('button.row')].find((r) => /^Signatures/.test(r.textContent ?? ''));
  await until(() => !!row(), 'the settings');
  const now = (await api.signatures()).length;
  row()!.click();
  await until(() => !!document.querySelector('.signature-pad'), 'the signature pad');
  const pad = document.querySelector('.signature-pad')!;
  const r = pad.getBoundingClientRect();
  pointer(pad, 'pointerdown', r.left + 60, r.top + 60);
  pointer(pad, 'pointermove', r.left + 160, r.top + 90);
  pointer(pad, 'pointerup', r.left + 160, r.top + 90);
  clickButton(lastDialog(), 'Save signature');
  await until(() => document.querySelectorAll('.signature-item').length === now + 1, 'the saved signature');
  clickButton(lastDialog(), 'Done');
  await until(() => row()?.textContent === `Signatures${now + 1} saved`, 'the new number').catch(() => undefined);
  check('Settings shows the number of signatures after one is saved', row()?.textContent === `Signatures${now + 1} saved`, row()?.textContent ?? '');
  app.show('documents');
}

/** A drag with the mouse. `held`: the button does not go up. */
function dragAcross(el: Element, from: readonly [number, number], to: readonly [number, number], held = false): void {
  pointer(el, 'pointerdown', ...from);
  pointer(el, 'pointermove', (from[0] + to[0]) / 2, (from[1] + to[1]) / 2);
  pointer(el, 'pointermove', ...to);
  if (!held) pointer(el, 'pointerup', ...to);
}

const pressEscape = () => document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));

/** Leaves the open document without saving, whatever is asked on the way. */
async function leaveUnsaved(reader: Reader): Promise<void> {
  reader.dropRedactions();
  reader.setMode('none');
  const closing = reader.close();
  await until(() => !reader.file || /Save the changes/.test(lastDialog().textContent ?? ''), 'the save question');
  if (reader.file) clickButton(lastDialog(), 'Don’t Save');
  await closing;
}

/** Tools that work on the page itself: the form's fields are out of the way, and Escape stops a drag. */
async function toolOnPageTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const el = reader.el;
  const dock = el.querySelector('.dock')!;
  const page = () => el.querySelector<HTMLElement>('.page')!;
  const made = await PDFDocument.load(await formSample());
  const signature = made.getForm().createTextField('signature'); // pdf-lib can't make a signature field: a text field becomes one
  signature.addToPage(made.getPage(0), { x: 72, y: 400, width: 200, height: 60 });
  signature.acroField.dict.set(PDFName.of('FT'), PDFName.of('Sig'));
  await reader.open(await dev.create('Tools over fields', await made.save({ updateFieldAppearances: false })));
  const sign = () => page()?.querySelector<HTMLButtonElement>('.sign-field');
  await until(() => !!sign() && !!page().querySelector('.annotationLayer input'), 'the form fields');
  const at = (fx: number, fy: number) => {
    const box = page().getBoundingClientRect();
    return [box.left + box.width * fx, box.top + box.height * fy] as const;
  };
  const choose = async (tool: string) => {
    if (!hasButton(dock, 'Close Markup')) clickButton(dock, 'Markup');
    if (findButton(dock, tool)!.getAttribute('aria-pressed') !== 'true') clickButton(dock, tool);
    if (tool !== 'Shapes') return;
    await until(() => !!document.querySelector('.menu'), 'the shapes menu');
    clickButton(document.querySelector('.menu')!, 'Rectangle');
  };
  /** What a click, and Tab and Enter, would do to the fields now. */
  const fields = async () => {
    const taken = [page().querySelector('.annotationLayer section:has(input)')!, sign()!].map((field) => getComputedStyle(field).pointerEvents !== 'none');
    const reached = !sign()!.inert;
    sign()!.click(); // Enter on it
    await wait(100);
    const signing = !!document.querySelector('.signature-pad, .signature-list');
    if (signing) clickButton(lastDialog(), 'Cancel');
    return JSON.stringify([...taken, reached, signing]);
  };
  const seen: Record<string, string> = {};
  for (const tool of ['Shapes', 'Comment', 'Redact']) {
    await choose(tool);
    seen[tool] = await fields();
    reader.setMode('none');
    seen[`after ${tool}`] = await fields();
  }
  check('while Shapes, Comment or Redact is chosen the form fields take no clicks and can’t be signed with the keyboard',
    ['Shapes', 'Comment', 'Redact'].every((tool) => seen[tool] === '[false,false,false,false]' && seen[`after ${tool}`] === '[true,true,true,true]'), JSON.stringify(seen));

  // Escape while the button is still down: nothing is added when it goes up.
  const before = reader.data;
  const cancelled: Record<string, unknown> = {};
  for (const tool of ['Shapes', 'Redact']) {
    await choose(tool);
    dragAcross(page(), at(0.5, 0.6), at(0.8, 0.8), true);
    const drawn = !!page().querySelector('.shape-preview, .redact-box.drawing');
    pressEscape();
    const cleared = !page().querySelector('.shape-preview, .redact-box.drawing');
    pointer(page(), 'pointermove', ...at(0.85, 0.85));
    pointer(page(), 'pointerup', ...at(0.85, 0.85));
    await wait(300);
    await until(() => !el.classList.contains('busy'), 'the change to be applied');
    cancelled[tool] = [drawn, cleared, reader.data === before, reader.pendingCount];
    reader.dropRedactions();
    reader.setMode('none');
  }
  check('Escape during a drag of a shape or a redaction area cancels it', JSON.stringify(cancelled) === '{"Shapes":[true,true,true,0],"Redact":[true,true,true,0]}', JSON.stringify(cancelled));
  await leaveUnsaved(reader);
}

/** Resizing what is being placed, and selected marks: by either direction, and never past the page's edge. */
async function resizeTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const page = () => reader.el.querySelector<HTMLElement>('.page')!;
  await reader.open(await dev.create('Resize test', await blank(500, 200)));
  await until(() => !!page(), 'the page');
  const box = () => reader.el.querySelector<HTMLElement>('.placement')!.getBoundingClientRect();
  const grab = (el: Element, dx: number, dy: number) => {
    const r = el.getBoundingClientRect();
    const [x, y] = [r.left + r.width / 2, r.top + r.height / 2];
    dragAcross(el, [x, y], [x + dx, y + dy]);
  };
  const tall = await placedFromPng(await solid('#0000ff', 40, 160));
  reader.beginPlacement(tall, 0.9); // on this page 1800 points high, if nothing stopped it
  const sheet = page().getBoundingClientRect();
  const start = box();
  const fits = start.height <= sheet.height + 1 && Math.abs(start.height / start.width - 4) < 0.05;
  const handle = () => reader.el.querySelector('.placement .handle')!;
  grab(handle(), 0, -sheet.height / 2); // up only
  const smaller = box();
  grab(handle(), 0, sheet.height / 4); // down only
  const larger = box();
  grab(handle(), sheet.width / 2, 0); // to the right, as far as it goes
  const most = box();
  check('something being placed never gets higher than the page, and its corner follows the pointer up and down too',
    fits && Math.abs(smaller.height - (start.height - sheet.height / 2)) < 3 && Math.abs(larger.height - (smaller.height + sheet.height / 4)) < 3
    && most.bottom <= sheet.bottom + 1 && most.bottom > sheet.bottom - 3 && Math.abs(most.height / most.width - 4) < 0.05,
    JSON.stringify({ page: sheet.height, start: start.height, smaller: smaller.height, larger: larger.height, most: [most.width, most.height], over: most.bottom - sheet.bottom }));
  clickButton(reader.el.querySelector('.dock')!, 'Cancel');

  await reader.change(async (b) => pdf.stamp(b, 0, await solid('#0000ff', 40, 40), { x: 0.2, y: 0.25, width: 0.1, height: 0.25 }));
  const [mark] = await pdf.marks(reader.data, 0);
  const rects: number[][] = [];
  for (const [corner, dx, dy] of [['se', 0, 0.25], ['nw', 0, 0.125], ['se', 1, 0]] as const) {
    reader.select(0, (await pdf.marks(reader.data, 0))[0]);
    const was = reader.data;
    const area = page().getBoundingClientRect();
    grab(reader.el.querySelector(`.mark-selection .corner.${corner}`)!, dx * area.width, dy * area.height);
    await until(() => reader.data !== was, 'the resize').catch(() => undefined);
    await until(() => !reader.el.classList.contains('busy'), 'the change to be applied');
    await wait(100);
    const { x, y, width, height } = (await pdf.marks(reader.data, 0)).find((m) => m.id === mark.id)!.rect;
    rects.push([x, y, width, height].map((v) => Math.round(v * 1000) / 1000));
  }
  const close = rects.every((r, i) => r.every((v, k) => Math.abs(v - [[0.2, 0.25, 0.2, 0.5], [0.25, 0.375, 0.15, 0.375], [0.25, 0.375, 0.25, 0.625]][i][k]) < 0.01));
  check('a corner of a selected mark follows the larger movement, sideways or up and down, and stays on the page', close, JSON.stringify(rects));
  await leaveUnsaved(reader);
}

/** Two colours' contrast, as WCAG counts it. `over`: what shows through a see-through one. */
function contrast(a: string, b: string, over = b): number {
  const parts = (colour: string) => [...colour.matchAll(/[\d.]+/g)].map(Number);
  const behind = parts(over);
  const light = (colour: string) => {
    const [r, g, bl, alpha = 1] = parts(colour);
    const [x, y, z] = [r, g, bl].map((v, i) => {
      const c = (v * alpha + behind[i] * (1 - alpha)) / 255;
      return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
    });
    return 0.2126 * x + 0.7152 * y + 0.0722 * z;
  };
  const [p, q] = [light(a), light(b)];
  return (Math.max(p, q) + 0.05) / (Math.min(p, q) + 0.05);
}

/** Menus that close with their button, the dark appearance, the pressed look, and the names of the tools. */
async function windowLookTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const bar = reader.el.querySelector('.reader-bar')!;
  const dock = reader.el.querySelector<HTMLElement>('.dock')!;
  await reader.open(await dev.create('Look test', await blank(612, 792)));
  app.show('reader');
  const zoom = bar.querySelector<HTMLElement>('.zoom-label')!;
  const click = async (el: HTMLElement) => {
    pointer(el, 'pointerdown', 0, 0);
    pointer(el, 'pointerup', 0, 0);
    el.click();
    await wait(50);
  };
  const seen: unknown[] = [];
  const state = () => seen.push([document.querySelectorAll('.menu').length, zoom.getAttribute('aria-expanded')].join());
  await click(zoom);
  state();
  await click(zoom);
  state();
  await click(zoom);
  state();
  pointer(document.body, 'pointerdown', 5, 5);
  state();
  await click(zoom);
  document.activeElement?.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  state();
  await click(zoom);
  await click(findButton(bar, 'More')!); // another button's menu takes its place
  state();
  await click(findButton(bar, 'More')!);
  check('a second click on the button of an open menu closes it, and the button says whether it is open',
    JSON.stringify(seen) === '["1,true","0,false","1,true","0,false","0,false","1,false"]' && !document.querySelector('.menu'), JSON.stringify(seen));
  document.querySelector('.menu')?.remove();

  // The dark appearance: black on dark needs an edge.
  const root = document.documentElement;
  const theme = root.dataset.theme;
  root.dataset.theme = 'dark';
  const edgeOf = (el: Element) => /rgba?\([^)]*\)/.exec(getComputedStyle(el).boxShadow)?.[0] ?? 'rgba(0, 0, 0, 0)';
  const surface = (el: Element) => getComputedStyle(el).backgroundColor;
  clickButton(dock, 'Markup');
  clickButton(dock, 'Shapes');
  await until(() => !!document.querySelector('.menu'), 'the shapes menu');
  const graphite = document.querySelector('.menu .menu-swatch')!;
  const edges: Record<string, number> = { menu: contrast(edgeOf(graphite), surface(document.querySelector('.menu')!), surface(graphite)) };
  document.querySelector('.menu')!.remove();
  clickButton(dock, 'Draw');
  const black = dock.querySelector('.colour-black')!;
  edges.pen = contrast(edgeOf(black), surface(dock), surface(black));
  clickButton(dock, 'Cancel');
  app.menu('goToPage');
  await until(() => !!document.querySelector('.dialog'), 'a dialog');
  const line = document.createElement('i');
  line.style.color = 'var(--line)';
  document.body.append(line);
  const lined = getComputedStyle(lastDialog()).boxShadow.includes(`${getComputedStyle(line).color} 0px 0px 0px 1px`);
  line.remove();
  clickButton(lastDialog(), 'Cancel');
  root.dataset.theme = theme;
  check('in the dark appearance black swatches and dialogs have an edge that can be seen', edges.menu >= 3 && edges.pen >= 3 && lined, JSON.stringify({ edges, lined }));

  // Pressed: every kind of button and card has a look of its own.
  const pressed = [...document.styleSheets].flatMap((s) => [...s.cssRules]).flatMap((r) => (r instanceof CSSStyleRule && /:active/.test(r.selectorText) ? [r.selectorText] : []));
  const kinds = ['button.button', 'button.button.primary', 'button.icon-button', 'button.tool', 'button.nav', 'button.tool-tile', 'button.row', 'button.panel-page', 'button.picker-row', 'article.card'];
  const without = kinds.filter((kind) => {
    const [tag, ...classes] = kind.split('.');
    const el = document.createElement(tag);
    el.className = classes.join(' ');
    return !pressed.some((selector) => el.matches(selector.replace(/:not\(:has\([^)]*\)\)/g, '').replace(/:active/g, '')));
  });
  check('buttons and cards look pressed while they are', !without.length, without.join());

  // As wide as the window is on the first start (window.rs, SIZE), and as it was before version 3.1.3, whatever this
  // computer's screen has room for: the bar shows the names of its tools.
  const shell = document.getElementById('app')!;
  const widths: Record<string, unknown> = {};
  /** Does the bar show the names? Notes the room it has, and how much it needs for them. */
  const named = async (what: string) => {
    await wait(150);
    const icons = dock.classList.contains('icons');
    dock.classList.remove('icons');
    Object.assign(dock.style, { flexWrap: 'nowrap', width: 'max-content', maxWidth: 'none' });
    const needed = Math.ceil(dock.getBoundingClientRect().width);
    Object.assign(dock.style, { flexWrap: '', width: '', maxWidth: '' });
    dock.classList.toggle('icons', icons);
    widths[what] = { room: dock.parentElement!.clientWidth, needed, icons };
    return !icons;
  };
  const all: boolean[] = [];
  shell.style.width = '1100px';
  reader.setMode('fillSign');
  all.push(await named('Fill & Sign, 1100'));
  reader.setMode('markup');
  all.push(await named('Markup, 1100'));
  shell.style.width = '1180px';
  reader.addRedaction(0, { x: 0.1, y: 0.1, width: 0.2, height: 0.1 });
  all.push(await named('Markup with Apply, 1180'));
  reader.dropRedactions();
  shell.style.width = '';
  check('in a window of the first size the Markup bar shows the names of its tools', all.every(Boolean), JSON.stringify(widths));
  await leaveUnsaved(reader);
}

/** The sidebar with only its icons, and the appearance chosen there and in Settings. */
async function sidebarTest(check: Check, app: App): Promise<void> {
  const rail = document.querySelector<HTMLElement>('.rail')!;
  const main = document.querySelector<HTMLElement>('main')!;
  const settings = async () => (await api.info()).settings;
  await app.reader.open(await dev.create('Sidebar test', await blank(612, 792)));
  app.show('reader');
  await wait(100);
  const shown = () => [...rail.querySelectorAll<HTMLElement>('.nav-label, .open-name')].filter((el) => el.getClientRects().length).length;
  const wide = { room: main.clientWidth, names: shown() };
  clickButton(rail, 'Show only icons');
  await wait(100);
  const kept = (await settings()).narrowSidebar;
  const buttons = [...rail.querySelectorAll<HTMLElement>('button:not([hidden])')];
  const box = rail.getBoundingClientRect();
  const narrow = {
    room: main.clientWidth, names: shown(), kept,
    unnamed: buttons.filter((b) => !b.getAttribute('aria-label') || !b.title).length,
    outside: buttons.filter((b) => { const r = b.getBoundingClientRect(); return r.left < box.left || r.right > box.right || r.bottom > box.bottom; }).length,
  };
  clickButton(rail, 'Settings');
  const switched = !app.reader.el.getClientRects().length;
  clickButton(rail, 'Show the names');
  await wait(100);
  const again = { room: main.clientWidth, names: shown(), kept: (await settings()).narrowSidebar };
  check('the sidebar shows only its icons when asked to, which leaves more room, and remembers it',
    wide.names >= 5 && narrow.names === 0 && narrow.room >= wide.room + 140 && narrow.kept && !narrow.unnamed && !narrow.outside && switched
      && again.room === wide.room && again.names === wide.names && !again.kept, JSON.stringify({ wide, narrow, switched, again }));

  const root = document.documentElement;
  const view = document.querySelector('.view.settings')!;
  const chosen = () => [rail, view].map((el) => el.querySelector('[aria-label="Appearance"] [aria-checked="true"]')?.textContent).join();
  const was = (await settings()).appearance;
  const seen: string[] = [];
  const choose = async (scope: ParentNode, label: string) => {
    clickButton(scope.querySelector('[aria-label="Appearance"]')!, label);
    await wait(400);
    seen.push(`${chosen()},${(await settings()).appearance},${label === 'Auto' || label === 'System' ? '' : root.dataset.theme}`);
  };
  await until(() => !!view.querySelector('[aria-label="Appearance"]'), 'the settings');
  await choose(rail, 'Dark');
  await choose(view, 'Light');
  await choose(rail, 'Auto');
  await choose(view, 'Dark');
  await choose(view, 'System');
  check('the appearance can be chosen in the sidebar and in Settings, and both show the same',
    seen.join(' ') === 'Dark,Dark,dark,dark Light,Light,light,light Auto,System,system, Dark,Dark,dark,dark Auto,System,system,', seen.join(' '));
  await api.setAppearance(was);
  await leaveUnsaved(app.reader);
}

/** Files without pages, the memory of canvases, and an update that could not be installed. */
async function endsTest(check: Check, app: App): Promise<void> {
  const { reader } = app;
  const page = () => reader.el.querySelector<HTMLElement>('.page')!;
  const empty = await (await PDFDocument.create()).save({ addDefaultPage: false });
  document.querySelector('.toast')?.remove();
  const opened = await reader.open(await dev.create('No pages', empty));
  check('a PDF without pages is refused, and the message says why', !opened && !reader.file && /has no pages/.test(toastText()), toastText());
  if (reader.file) await reader.close();

  const file = await dev.create('Canvas test', await blank(612, 792));
  await reader.open(file);
  await until(() => (page()?.querySelector<HTMLCanvasElement>('canvas.sheet')?.width ?? 0) > 400, 'the page');
  // Every canvas made meanwhile that is large, not on the page any more and still holds its memory.
  const create = document.createElement;
  const holding = async (work: () => Promise<unknown>) => {
    const made: HTMLCanvasElement[] = [...document.querySelectorAll('canvas')];
    document.createElement = function (this: Document, ...args: [string]) {
      const el = create.apply(this, args);
      if (el instanceof HTMLCanvasElement) made.push(el);
      return el;
    } as never;
    try {
      await work();
      await wait(600);
    } finally {
      document.createElement = create;
    }
    return made.filter((c) => !c.isConnected && c.width * c.height > 100_000).map((c) => `${c.width}x${c.height}`);
  };
  const busy = () => until(() => !reader.el.classList.contains('busy'), 'the change to be applied', 60);
  const system = window.print;
  window.print = (() => Promise.resolve()) as never;
  const left = {
    redraw: await holding(async () => {
      for (const factor of [1.2, 1.1, 1.1]) { // the second comes while the first is being drawn
        reader.zoomBy(factor);
        await wait(factor === 1.2 ? 400 : 10);
      }
    }),
    print: await holding(() => reader.print()),
    ocr: await holding(async () => {
      const reading = reader.makeSearchable();
      await until(() => !!document.querySelector('.dialog.ocr'), 'the Make Searchable sheet');
      clickButton(lastDialog(), 'Make Searchable');
      await until(() => /No text was found/.test(lastDialog().textContent ?? ''), 'the empty page to be read', 60);
      clickButton(lastDialog(), 'OK');
      await reading;
    }),
    redaction: await holding(async () => {
      reader.addRedaction(0, { x: 0.1, y: 0.1, width: 0.2, height: 0.1 });
      await reader.applyRedactions(false);
      await busy();
    }),
  };
  window.print = system;
  check('canvases that are replaced or no longer needed give their memory back', Object.values(left).every((l) => !l.length), JSON.stringify(left));

  // Restart to update, Don't Save, and the update can't be installed: the window stays with its changes.
  await wait(2600); // the time after which unsaved changes are kept for a crash
  const kept = async () => (await api.recoveries()).some((r) => r.path === file);
  const before = [await kept(), await bridge.call('devEdited')];
  await bridge.call('devStay');
  await wait(300);
  const asks = await bridge.call('devEdited');
  await wait(2600);
  check('when an update can’t be installed after Don’t Save, closing asks again and the changes are kept for a crash',
    before.every(Boolean) && reader.dirty && asks === true && (await kept()), JSON.stringify({ before, asks, kept: await kept() }));
  await leaveUnsaved(reader);
}
