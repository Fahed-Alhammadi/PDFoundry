// Bundles the main process, the preload and the window with esbuild into out/, and copies what pdf.js loads at run
// time (its worker, character maps, standard fonts and image decoders), so the window never needs the network.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { build } from 'esbuild';
import { copyOcrData } from './ocrdata.mjs';

const production = process.env.NODE_ENV !== 'development';
rmSync('out', { recursive: true, force: true });
mkdirSync('out/ui', { recursive: true });

const node = {
  bundle: true,
  platform: 'node',
  format: 'cjs',
  target: 'node22',
  sourcemap: !production,
  minify: production,
  logLevel: 'warning',
  // tesseract.js runs its own worker thread from its files on disk, so it ships as a package, not bundled.
  external: ['electron', 'electron-updater', 'tesseract.js'],
  // import('electron-updater') (loaded only when an update is found) becomes a plain require(): Node's ESM loader
  // would not see the CommonJS getter exports of electron-updater.
  supported: { 'dynamic-import': false },
};
const bundled = new Set();
const note = (result) => Object.keys(result.metafile.inputs).forEach((input) => bundled.add(input));
note(await build({ ...node, metafile: true, entryPoints: ['src/main/main.ts'], outfile: 'out/main.cjs' }));
note(await build({ ...node, metafile: true, entryPoints: ['src/preload/preload.ts'], outfile: 'out/preload.cjs' }));
note(await build({
  metafile: true,
  bundle: true,
  platform: 'browser',
  format: 'esm',
  target: 'chrome140',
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
// Make Searchable's English and Arabic data (resources/ocr in the packaged app).
copyOcrData('out/ocr');
console.log('Built to out/');

/**
 * The packages bundled into out/ (from esbuild's metafiles), the packages shipped as they are (electron-updater,
 * tesseract.js and their dependencies) and the OCR data, each with its license text.
 */
function thirdPartyLicenses() {
  const names = new Set();
  for (const input of bundled) {
    const match = input.match(/node_modules\/((?:@[^/]+\/)?[^/]+)/);
    if (match) names.add(match[1]);
  }
  const shipped = (name) => {
    if (names.has(name) && !['electron-updater', 'tesseract.js'].includes(name)) return;
    names.add(name);
    const pkg = JSON.parse(readFileSync(`node_modules/${name}/package.json`, 'utf8'));
    for (const dep of Object.keys(pkg.dependencies ?? {})) if (existsSync(`node_modules/${dep}/package.json`)) shipped(dep);
  };
  shipped('electron-updater');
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
  const electron = JSON.parse(readFileSync('node_modules/electron/package.json', 'utf8')).version;
  return [
    'PDFoundry for desktop includes the following open-source software. Thank you to everyone who made it.',
    `Electron ${electron} (MIT), with Chromium and Node.js. The licenses of Chromium and its components are listed in ` +
      'LICENSES.chromium.html, published with each Electron release on github.com/electron/electron.\n\n' + readFileSync('node_modules/electron/LICENSE', 'utf8').trim(),
    ...parts,
  ].join('\n\n' + '-'.repeat(78) + '\n\n') + '\n';
}
