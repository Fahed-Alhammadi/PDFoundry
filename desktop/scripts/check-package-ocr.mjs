// After `npm run build` (which `tauri build` runs first): Make Searchable must work offline in the app. The Tauri app
// builds the window's folder (out/ui, `frontendDist`) into its binary, so this checks that folder:
// - tesseract.js's worker, its LSTM cores and the English and Arabic data are there, the same bytes as the packages';
// - the bundled window passes them as its own files (no blob worker, no cache), and nothing in the folder names a
//   CDN, except tesseract.js's own defaults, which src/ui/ocr.ts always replaces (test/ocr.test.ts);
// - the window's security policy (tauri.conf.json and index.html) lets it reach no other computer.
// Recognising real pictures in the window is the self-test's job (src/ui/demo.ts, "Make Searchable" checks).
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { OCR_ENGINE, OCR_LANGUAGES } from './ocrdata.mjs';

const require = createRequire(import.meta.url);
const root = (name) => path.dirname(require.resolve(`${name}/package.json`));
const ui = 'out/ui';
const failures = [];
const check = (ok, what) => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`);
  if (!ok) failures.push(what);
};
if (!existsSync(path.join(ui, 'index.html'))) {
  console.error('No out/ui. Run npm run build first.');
  process.exit(1);
}

const config = JSON.parse(readFileSync('src-tauri/tauri.conf.json', 'utf8'));
check(path.resolve('src-tauri', config.build.frontendDist) === path.resolve(ui), `the app is built from ${ui} (frontendDist)`);

// The files, byte for byte.
const same = (copy, source) => existsSync(copy) && statSync(copy).size > 0 && readFileSync(copy).equals(readFileSync(source));
check(same(path.join(ui, 'ocr', 'worker.min.js'), path.join(root('tesseract.js'), 'dist', 'worker.min.js')), 'ocr/worker.min.js');
for (const core of OCR_ENGINE.slice(1)) check(same(path.join(ui, 'ocr', core), path.join(root('tesseract.js-core'), core)), `ocr/${core}`);
for (const lang of OCR_LANGUAGES) {
  check(same(path.join(ui, 'ocr', 'lang', `${lang}.traineddata.gz`), path.join(root(`@tesseract.js-data/${lang}`), '4.0.0_best_int', `${lang}.traineddata.gz`)), `ocr/lang/${lang}.traineddata.gz`);
}

// The bundled window gives tesseract.js the app's files and keeps nothing.
const app = readFileSync(path.join(ui, 'app.js'), 'utf8');
check(/cacheMethod:\s*"none"/.test(app) && /workerBlobURL:\s*(!1|false)/.test(app), 'the window starts OCR with its own worker file and no cache');

// No CDN anywhere in the window's code, but tesseract.js's defaults (never used: every path is given).
const DEFAULTS = ['https://cdn.jsdelivr.net/npm/tesseract.js@v', 'https://cdn.jsdelivr.net/npm/tesseract.js-core@v', 'https://cdn.jsdelivr.net/npm/@tesseract.js-data/'];
const CDN = /https?:\/\/(?:[a-z0-9-]+\.)*(?:jsdelivr\.net|unpkg\.com|cdnjs\.cloudflare\.com|googleapis\.com|gstatic\.com|githubusercontent\.com|tessdata[a-z0-9.-]*)[^\s"'`)]*/gi;
const files = (dir) => readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(path.join(dir, e.name)) : [path.join(dir, e.name)]));
const remote = [];
for (const file of files(ui).filter((f) => /\.(m?js|html|css)$/.test(f))) {
  for (const url of readFileSync(file, 'utf8').match(CDN) ?? []) if (!DEFAULTS.some((d) => url.startsWith(d))) remote.push(`${path.relative(ui, file)}: ${url}`);
}
check(!remote.length, `no CDN address in the window's files${remote.length ? `:\n  ${remote.join('\n  ')}` : ''}`);

// The policy: nothing from another computer, wasm allowed (OCR and pdf.js), no eval.
const meta = readFileSync(path.join(ui, 'index.html'), 'utf8').match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)?.[1];
for (const [where, csp] of [['tauri.conf.json', config.app.security.csp], ['index.html', meta]]) {
  const directives = Object.fromEntries(String(csp ?? '').split(';').map((d) => d.trim().split(/\s+/)).filter((d) => d[0]).map(([name, ...values]) => [name, values]));
  const remoteSources = Object.values(directives).flat().filter((v) => /^(https?:|wss?:|\*)/.test(v) && v !== 'http://ipc.localhost');
  check(!!csp && directives['default-src']?.join() === "'none'" && !remoteSources.length, `${where}: the window reaches no other computer`);
  check(directives['script-src']?.includes("'wasm-unsafe-eval'") && !directives['script-src']?.includes("'unsafe-eval'"), `${where}: wasm may run, eval may not`);
  check(directives['worker-src']?.includes("'self'"), `${where}: workers from the app's own files`);
}

process.exit(failures.length ? 1 : 0);
