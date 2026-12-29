// Make Searchable (OCR): the engine (src/ui/ocr.ts, tesseract.js in a web worker of the window, with the bundled
// English and Arabic data) finds words and where they are, with no network at all; the invisible text
// (src/core/ocrtext.ts) makes them findable without changing how the page looks; Stop changes nothing; a protected
// file keeps its password. Here the same module runs tesseract.js's node build (worker threads) on the data folder the
// build makes; in the window it gets the files the build copies to out/ui/ocr (checked below and by the self-test).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { PDFDocument, StandardFonts } from '@cantoo/pdf-lib';
import { addInvisibleText, pagesWithoutText } from '../src/core/ocrtext.ts';
import * as pdf from '../src/core/pdf.ts';
import { pageContent, pageTexts } from './helpers.ts';

// Every thread OCR starts gets the network blocked too (tesseract.js reads its data in a worker thread).
const require = createRequire(import.meta.url);
const blocker = path.resolve('test/fixtures/no-network.cjs');
require(blocker);
const threads = require('node:worker_threads');
const Original = threads.Worker;
threads.Worker = class extends Original {
  constructor(file: string, options: { execArgv?: string[] } = {}) {
    super(file, { ...options, execArgv: [...(options.execArgv ?? []), '--require', blocker] });
  }
};
const { Recognizer, appFiles, wordsFrom, MIN_CONFIDENCE } = await import('../src/ui/ocr.ts');

const english = new Uint8Array(readFileSync('test/fixtures/ocr-english.png'));
const arabic = new Uint8Array(readFileSync('test/fixtures/ocr-arabic.png'));

/** Three pages the size of the pictures: a scan of English, a page with real text, a scan of Arabic. */
async function mixed(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  for (const [i, picture] of [english, null, arabic].entries()) {
    const page = doc.addPage([900, 160]);
    if (picture) page.drawImage(await doc.embedPng(picture), { x: 0, y: 0, width: 900, height: 160 });
    else page.drawText(`Real text on page ${i + 1}`, { x: 40, y: 70, size: 30, font: await doc.embedFont(StandardFonts.Helvetica) });
  }
  return doc.save();
}

async function pdfjsDoc(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  return pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise;
}

// The bundled data, copied the way the build copies it (to out/ocr), here into a folder of the test's own.
const { copyOcrData } = await import('../scripts/ocrdata.mjs' as string);
const data = mkdtempSync(path.join(tmpdir(), 'pdfoundry-ocr-'));
copyOcrData(path.join(data, 'out', 'ocr'));
const engine = new Recognizer({ langPath: path.join(data, 'out', 'ocr') });
/** Reads the pictures one by one, as the window does page by page. */
const read = async (pages: { index: number; png: Uint8Array }[]) => Promise.all(pages.map(async (p) => ({ index: p.index, words: await engine.read(p.png) })));

test('the network really is blocked in OCR’s threads, and the engine refuses anything but files of the app', async () => {
  const error = await new Promise<Error>((resolve) => {
    const probe = new threads.Worker('fetch("https://example.com/eng.traineddata.gz")', { eval: true });
    probe.on('error', resolve);
    probe.on('exit', () => resolve(new Error('no error')));
  });
  assert.match(error.message, /tried to use the network/);
  assert.throws(() => new Recognizer({ langPath: '' }), /come with the app/);
  assert.throws(() => new Recognizer({ langPath: 'relative/ocr' }), /come with the app/);
  assert.throws(() => new Recognizer({ langPath: 'https://cdn.jsdelivr.net/npm/@tesseract.js-data/eng' }), /come with the app/);
  // In the window: every file under the app's own address, nothing else.
  const page = 'tauri://localhost/index.html';
  assert.throws(() => new Recognizer({ ...appFiles(page), corePath: 'https://cdn.jsdelivr.net/npm/tesseract.js-core' }, page), /come with the app/);
  assert.throws(() => new Recognizer({ ...appFiles(page), workerPath: 'http://tauri.localhost/ocr/worker.min.js' }, page), /come with the app/);
  assert.throws(() => new Recognizer({ ...appFiles(page), workerPath: undefined }, page), /come with the app/);
  assert.doesNotThrow(() => new Recognizer(appFiles(page), page));
});

test('the window gives tesseract.js only its own files, never a web address, and nothing is cached', async () => {
  for (const page of ['tauri://localhost/index.html', 'http://tauri.localhost/index.html', 'tauri://localhost/']) {
    const base = new URL('ocr/', page).href;
    const files = appFiles(page);
    assert.deepEqual(files, { workerPath: `${base}worker.min.js`, corePath: base, langPath: `${base}lang` });
  }
  let given: unknown[] = [];
  const fake = new Recognizer(appFiles('tauri://localhost/index.html'), 'tauri://localhost/index.html', async () => ({
    OEM: { LSTM_ONLY: 1 },
    createWorker: async (...args: unknown[]) => {
      given = args;
      return { recognize: async () => ({ data: { blocks: [] } }), terminate: async () => {} };
    },
  }) as never);
  assert.deepEqual(await fake.read(english), []);
  assert.deepEqual(given, [['eng', 'ara'], 1, {
    workerPath: 'tauri://localhost/ocr/worker.min.js',
    corePath: 'tauri://localhost/ocr/',
    langPath: 'tauri://localhost/ocr/lang',
    workerBlobURL: false,
    cacheMethod: 'none',
    gzip: true,
  }]);
});

test('words: confident ones only, trimmed, right to left marked, boxes as fractions of the picture', () => {
  const word = (text: string, confidence: number, bbox: { x0: number; y0: number; x1: number; y1: number }) => ({ text, confidence, bbox });
  const blocks = [{ paragraphs: [{ lines: [{ words: [
    word(' Invoice ', 91, { x0: 40, y0: 50, x1: 200, y1: 110 }),
    word('noise', MIN_CONFIDENCE - 1, { x0: 0, y0: 0, x1: 5, y1: 5 }),
    word('  ', 99, { x0: 0, y0: 0, x1: 5, y1: 5 }),
    word('فاتورة', MIN_CONFIDENCE, { x0: 450, y0: 0, x1: 900, y1: 80 }),
  ] }] }] }];
  assert.deepEqual(wordsFrom(blocks as never, 900, 160), [
    { text: 'Invoice', rtl: false, box: { x: 40 / 900, y: 50 / 160, width: 160 / 900, height: 60 / 160 } },
    { text: 'فاتورة', rtl: true, box: { x: 0.5, y: 0, width: 0.5, height: 0.5 } },
  ]);
  assert.deepEqual(wordsFrom(null, 10, 10), []);
});

test('a picture that is not a PNG is refused before anything starts', async () => {
  await assert.rejects(engine.read(new Uint8Array(10)), /no page to read/);
});

test('the build copies the worker, the engine and both languages into the window’s folder', { skip: !existsSync('out/ui/index.html') && 'run npm run build first' }, () => {
  const ocr = 'out/ui/ocr';
  for (const file of ['worker.min.js', 'tesseract-core-lstm.wasm.js', 'tesseract-core-simd-lstm.wasm.js', 'tesseract-core-relaxedsimd-lstm.wasm.js', 'lang/eng.traineddata.gz', 'lang/ara.traineddata.gz']) {
    assert.ok(existsSync(path.join(ocr, file)), file);
  }
});

test('only pages with no text need OCR', async () => {
  const doc = await pdfjsDoc(await mixed());
  assert.deepEqual(await pagesWithoutText(doc), [0, 2]);
  await doc.loadingTask.destroy();
});

test('English and Arabic words are found with where they are, using only the bundled files', { timeout: 120_000 }, async () => {
  const found = await read([{ index: 0, png: english }, { index: 2, png: arabic }]);
    const [first, third] = found;
  const words = first.words.map((w) => w.text);
  assert.ok(words.includes('Invoice') && words.includes('total'), JSON.stringify(words));
  const invoice = first.words.find((w) => w.text === 'Invoice')!;
  // Drawn from x 40 of 900, in the middle of a 160-high picture.
  assert.ok(Math.abs(invoice.box.x - 40 / 900) < 0.02 && invoice.box.y < 0.5 && invoice.box.y + invoice.box.height > 0.5, JSON.stringify(invoice.box));
  assert.ok(third.words.some((w) => w.text === 'فاتورة' && w.rtl), JSON.stringify(third.words));
});

test('invisible text makes scanned words findable without drawing anything', { timeout: 120_000 }, async () => {
  const source = await mixed();
  const found = await read([{ index: 0, png: english }, { index: 2, png: arabic }]);
  let out = source;
  for (const page of found) out = await addInvisibleText(out, page.index, page.words);
  const texts = await pageTexts(out);
  assert.match(texts[0], /Invoice/);
  assert.match(texts[0], /total/);
  assert.ok(texts[2].includes('فاتورة'), `Arabic in reading order: ${texts[2]}`);
  assert.equal(texts[1], (await pageTexts(source))[1], 'the page with text is not touched');
  // Invisible: text render mode 3, and nothing else is painted.
  const content = pageContent(await PDFDocument.load(out), 0);
  assert.match(content, /\b3 Tr\b/);
  assert.doesNotMatch(content.slice(content.indexOf('BT')), /\b(re|f|S|Do)\b/);
});

test('Stop ends the page being read: it fails, nothing comes back, and the next page starts the engine again', { timeout: 120_000 }, async () => {
  const reading = engine.read(english);
  void engine.stop(); // while the page is being read
  await assert.rejects(reading, /stopped/i);
  assert.ok((await engine.read(english)).some((w) => w.text === 'Invoice'));
});

test('a protected file made searchable keeps its password', { timeout: 120_000 }, async () => {
  const locked = await pdf.protect(await mixed(), 'pw');
  const open = (await pdf.unlock(locked, 'pw'))!;
  const words = await engine.read(english);
  const saved = await pdf.protect(await addInvisibleText(open.bytes, 0, words), 'pw');
  assert.ok(await pdf.isProtected(saved));
  assert.equal(await pdf.unlock(saved, 'nope'), null);
  assert.match((await pageTexts(saved, 'pw'))[0], /Invoice/);
});

test('nothing found adds nothing', async () => {
  const source = await mixed();
  await assert.rejects(addInvisibleText(source, 0, []), /No text was found/);
});

test.after(async () => {
  await engine.stop();
  rmSync(data, { recursive: true, force: true });
});

test('numbers in Arabic text keep their order when it is read back', async () => {
  const blank = await PDFDocument.create();
  blank.addPage([600, 200]);
  const source = await blank.save();
  for (const word of ['٢٠٢٦', '2026م', '١٢/١٢/٢٠٢٦', '12/05/2026م', 'رقم123', '١٬٢٥٠٫٥٠', 'فاتورة', 'مَرْحَبًا', 'مُحَمَّد', '٥٠%', '(فاتورة)', 'Invoice', 'PDFملف']) {
    const out = await addInvisibleText(source, 0, [{ text: word, box: { x: 0.1, y: 0.2, width: 0.5, height: 0.3 } }]);
    assert.equal((await pageTexts(out))[0].trim(), word);
  }
});
