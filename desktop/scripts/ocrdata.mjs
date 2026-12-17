// Make Searchable's files, bundled with the app so tesseract.js never looks for them online:
// - the language data: English and Arabic, the LSTM "best_int" models tesseract.js uses by default (from the
//   @tesseract.js-data packages; Tesseract's tessdata, Apache 2.0);
// - the engine for the window: tesseract.js's worker script and its LSTM-only cores (plain, SIMD and relaxed SIMD:
//   tesseract.js picks the fastest the web view runs). The `.wasm.js` builds carry their wasm inside, so the web view
//   never fetches a .wasm file on its own.
import { copyFileSync, mkdirSync } from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';

export const OCR_LANGUAGES = ['eng', 'ara'];
export const OCR_ENGINE = ['worker.min.js', 'tesseract-core-lstm.wasm.js', 'tesseract-core-simd-lstm.wasm.js', 'tesseract-core-relaxedsimd-lstm.wasm.js'];

const require = createRequire(import.meta.url);
const root = (name) => path.dirname(require.resolve(`${name}/package.json`));

/** Copies `<lang>.traineddata.gz` for every bundled language into `folder`. */
export function copyOcrData(folder) {
  mkdirSync(folder, { recursive: true });
  for (const lang of OCR_LANGUAGES) {
    copyFileSync(path.join(root(`@tesseract.js-data/${lang}`), '4.0.0_best_int', `${lang}.traineddata.gz`), path.join(folder, `${lang}.traineddata.gz`));
  }
}

/** Copies the worker script and the cores into `folder` (the window's `ocr/`), and the data into `folder/lang`. */
export function copyOcrFiles(folder) {
  mkdirSync(folder, { recursive: true });
  copyFileSync(path.join(root('tesseract.js'), 'dist', 'worker.min.js'), path.join(folder, 'worker.min.js'));
  for (const core of OCR_ENGINE.slice(1)) copyFileSync(path.join(root('tesseract.js-core'), core), path.join(folder, core));
  copyOcrData(path.join(folder, 'lang'));
}
