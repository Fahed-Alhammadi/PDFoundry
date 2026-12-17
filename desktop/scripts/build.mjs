// Bundles the window with esbuild into out/ui (the folder the Tauri app serves), and copies what pdf.js loads at run
// time (its worker, character maps, standard fonts and image decoders) and what Make Searchable loads (tesseract.js's
// worker, engine and language data), so the window never needs the network.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { build } from 'esbuild';
import { copyOcrFiles } from './ocrdata.mjs';
import { rustLicenses } from './crates.mjs';
import { welcomeGuide } from '../src/core/pdf.ts';

const production = process.env.NODE_ENV !== 'development';
rmSync('out', { recursive: true, force: true });
mkdirSync('out/ui', { recursive: true });

const bundled = new Set();
const note = (result) => Object.keys(result.metafile.inputs).forEach((input) => bundled.add(input));
note(await build({
  metafile: true,
  bundle: true,
  platform: 'browser',
  format: 'esm',
  // The system web views: WebView2 (Chromium) on Windows, WebKitGTK on Linux.
  target: ['chrome120', 'safari17'],
  sourcemap: !production,
  minify: production,
  logLevel: 'warning',
  entryPoints: ['src/ui/app.ts'],
  outfile: 'out/ui/app.js',
}));
cpSync('src/ui/index.html', 'out/ui/index.html');
cpSync('src/ui/app.css', 'out/ui/app.css');
cpSync('assets/logo.png', 'out/ui/logo.png');
const pdfjs = 'node_modules/pdfjs-dist';
cpSync(`${pdfjs}/build/pdf.worker.min.mjs`, 'out/ui/pdf.worker.min.mjs');
for (const dir of ['cmaps', 'standard_fonts', 'wasm']) cpSync(`${pdfjs}/${dir}`, `out/ui/pdfjs/${dir}`, { recursive: true });
// The note icons pdf.js's annotation layer asks for while it lays out comments (the reader shows their appearance).
cpSync(`${pdfjs}/web/images`, 'out/ui/pdfjs/images', { recursive: true, filter: (f) => f.endsWith('images') || /annotation-[a-z]+\.svg$/.test(f) });
// About: the license, the release notes and the licenses of the third-party code the app ships, readable offline.
mkdirSync('out/ui/about', { recursive: true });
cpSync('../LICENSE', 'out/ui/about/LICENSE.txt');
cpSync('whatsnew.txt', 'out/ui/about/whatsnew.txt');
writeFileSync('out/ui/about/third-party-licenses.txt', thirdPartyLicenses());
// The welcome guide the app writes on its first start (src-tauri/src/window.rs `welcome`).
writeFileSync('out/ui/welcome.pdf', await welcomeGuide());
// Make Searchable: tesseract.js's worker, its engine and the English and Arabic data (src/ui/ocr.ts loads only these).
copyOcrFiles('out/ui/ocr');
console.log('Built to out/');

/**
 * The packages bundled into out/ (from esbuild's metafiles), tesseract.js with its dependencies and the OCR data,
 * each with its license text, then the Rust crates linked into the app (scripts/crates.mjs, from cargo metadata).
 */
function thirdPartyLicenses() {
  const names = new Set();
  for (const input of bundled) {
    const match = input.match(/node_modules\/((?:@[^/]+\/)?[^/]+)/);
    if (match) names.add(match[1]);
  }
  const shipped = (name) => {
    if (names.has(name) && name !== 'tesseract.js') return;
    names.add(name);
    const pkg = JSON.parse(readFileSync(`node_modules/${name}/package.json`, 'utf8'));
    for (const dep of Object.keys(pkg.dependencies ?? {})) if (existsSync(`node_modules/${dep}/package.json`)) shipped(dep);
  };
  shipped('tesseract.js');
  if (existsSync('node_modules/tesseract.js-core/package.json')) shipped('tesseract.js-core');
  for (const data of ['@tesseract.js-data/eng', '@tesseract.js-data/ara']) names.add(data);
  const parts = [...names].sort().map((name) => {
    const dir = `node_modules/${name}`;
    const pkg = JSON.parse(readFileSync(`${dir}/package.json`, 'utf8'));
    const license = typeof pkg.license === 'string' ? pkg.license : (pkg.license?.type ?? 'see the package');
    const file = readdirSync(dir).find((f) => /^(licen[cs]e|copying)(\.(md|txt))?$/i.test(f));
    const text = file ? readFileSync(path.join(dir, file), 'utf8').trim() : `Licensed under ${license}.`;
    return `${name} ${pkg.version} (${license})\n\n${text}`;
  });
  return [
    'PDFoundry for desktop includes the following open-source software. Thank you to everyone who made it.',
    ...parts,
    rustLicenses().text,
  ].join('\n\n' + '-'.repeat(78) + '\n\n') + '\n';
}
