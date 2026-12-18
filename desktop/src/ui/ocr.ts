// Make Searchable (OCR), the recognising half: tesseract.js in a web worker of the window, with the English and Arabic
// data that ship with the app. Every file it loads (its worker script, the engine and the language data) comes from
// the app's own folder `ocr/` (copied there by scripts/build.mjs), it is never given a web address and never caches
// anything, so it never goes online. The window draws each page (300 dpi) and hands over the PNG; the words come back
// with their boxes as fractions of the page as displayed, and the window writes them into the document
// (core/ocrtext.ts). The node tests run the same module with tesseract.js's node build and a data folder.
import type { OcrWord } from './types.ts';

export type { OcrWord };

export const LANGUAGES = ['eng', 'ara'];
const RTL = /[֐-ࣿﭐ-﷿ﹰ-﻾]/;
/** Words recognised with less confidence than this are left out: noise in pictures, not text. */
export const MIN_CONFIDENCE = 40;

/** Where tesseract.js finds its files. In node only `langPath` (a folder) is needed. */
export type OcrFiles = { langPath: string; workerPath?: string; corePath?: string };

/**
 * The files the window gives tesseract.js, beside the page (`location.href`): `ocr/worker.min.js`, the engine in
 * `ocr/` (a folder: tesseract.js picks the fastest build this web view can run, each with its wasm inside, so no
 * separate .wasm file is fetched) and the data in `ocr/lang`.
 */
export function appFiles(page: string): Required<OcrFiles> {
  const base = new URL('ocr/', page).href;
  return { workerPath: `${base}worker.min.js`, corePath: base, langPath: `${base}lang` };
}

type Word = { text: string; confidence: number; bbox: { x0: number; y0: number; x1: number; y1: number } };
type Block = { paragraphs: { lines: { words: Word[] }[] }[] };

/** The confident words of tesseract.js's blocks, with boxes as fractions of a `width` x `height` picture. */
export function wordsFrom(blocks: Block[] | null | undefined, width: number, height: number): OcrWord[] {
  const words: OcrWord[] = [];
  for (const block of blocks ?? []) {
    for (const paragraph of block.paragraphs) {
      for (const line of paragraph.lines) {
        for (const word of line.words) {
          const text = word.text.trim();
          if (!text || word.confidence < MIN_CONFIDENCE) continue;
          const { x0, y0, x1, y1 } = word.bbox;
          words.push({ text, rtl: RTL.test(text), box: { x: x0 / width, y: y0 / height, width: (x1 - x0) / width, height: (y1 - y0) / height } });
        }
      }
    }
  }
  return words;
}

/** A PNG's width and height, from its header; null when it is not a PNG. */
function pngSize(png: Uint8Array): { width: number; height: number } | null {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (!(png instanceof Uint8Array) || png.length < 24 || signature.some((b, i) => png[i] !== b)) return null;
  const view = new DataView(png.buffer, png.byteOffset, png.byteLength);
  return { width: view.getUint32(16), height: view.getUint32(20) };
}

type Engine = {
  recognize(image: Uint8Array, options: object, output: object): Promise<{ data: { blocks?: Block[] | null } }>;
  terminate(): Promise<unknown>;
};
type Tesseract = { createWorker(langs: string[], oem: number, options: object): Promise<Engine>; OEM: { LSTM_ONLY: number } };

/** True when `file` is one of the app's own: under the page's folder in the window, an absolute folder in node. */
function own(file: string | undefined, page: string | null): boolean {
  if (typeof file !== 'string' || !file) return false;
  if (page) return file.startsWith(new URL('./', page).href);
  return !/^[a-z][a-z0-9+.-]*:\/\//i.test(file) && (file.startsWith('/') || /^[a-z]:[\\/]/i.test(file) || file.startsWith('\\\\'));
}

export class Recognizer {
  private worker: Promise<Engine> | null = null;
  /** The reads waiting now: Stop makes each fail. */
  private readonly waiting = new Set<(error: Error) => void>();
  private readonly files: OcrFiles;
  private readonly page: string | null;
  private readonly load: () => Promise<Tesseract>;

  /**
   * `page`: the window's address (`location.href`); then every file must be under its folder, all three given.
   * Without it (node) `langPath` must be a folder on this computer. tesseract.js downloads whatever it is not given
   * or is given as a web address: never let it.
   */
  constructor(files: OcrFiles, page: string | null = null, load: () => Promise<Tesseract> = () => import('tesseract.js') as Promise<never>) {
    const paths = page ? [files.langPath, files.workerPath, files.corePath] : [files.langPath];
    if (!paths.every((file) => own(file, page))) throw new Error('OCR files must come with the app.');
    this.files = files;
    this.page = page;
    this.load = load;
  }

  private start(): Promise<Engine> {
    // Loaded the first time OCR is used, not when the app starts.
    const worker = (this.worker ??= this.load().then(({ createWorker, OEM }) => createWorker(LANGUAGES, OEM.LSTM_ONLY, {
      ...(this.page ? { workerPath: this.files.workerPath, corePath: this.files.corePath } : {}),
      langPath: this.files.langPath, // the app's own files, never a web address
      ...(this.page ? { workerBlobURL: false } : {}), // the worker is the app's file itself, not a blob that imports it
      cacheMethod: 'none', // never IndexedDB: the data is always read from the app
      gzip: true,
    })));
    worker.catch(() => {
      if (this.worker === worker) this.worker = null;
    });
    return worker;
  }

  /** The words on one page drawn as a PNG. Fails when the page is not a PNG, or when `stop` is called meanwhile. */
  async read(png: Uint8Array): Promise<OcrWord[]> {
    const size = pngSize(png);
    if (!size) throw new Error('There is no page to read.');
    let fail!: (error: Error) => void;
    const stopped = new Promise<never>((_, reject) => (fail = reject));
    this.waiting.add(fail);
    try {
      const job = this.start().then((worker) => worker.recognize(png, {}, { blocks: true, text: false }));
      job.catch(() => {}); // when stopped, the job's own failure (if any) is not wanted
      const { data } = await Promise.race([job, stopped]);
      return wordsFrom(data.blocks, size.width, size.height);
    } finally {
      this.waiting.delete(fail);
    }
  }

  /** Stops the page being read (its `read` fails) and frees the engine's memory; the next `read` starts it again. */
  async stop(): Promise<void> {
    for (const fail of this.waiting) fail(new Error('Make Searchable was stopped.'));
    this.waiting.clear();
    const worker = this.worker;
    this.worker = null;
    if (worker) await (await worker.catch(() => null))?.terminate();
  }
}
