// The Rust crates the app ships on macOS, Windows and Linux, with their license texts, for About › Third-party
// licenses. Read from `cargo metadata` for the release targets. Only crates linked into the app count: normal
// dependencies, without dev or build dependencies and without proc-macros (they run only while compiling).
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

/** Reads a license text with LF line endings, whatever the checkout used (Windows checks out CRLF). */
const readText = (file) => readFileSync(file, 'utf8').replace(/\r\n?/g, '\n');

/** The targets the release builds (desktop.yml `package`, and the universal Mac app of scripts/mac-package.sh). */
export const releaseTargets = [
  'aarch64-apple-darwin',
  'x86_64-apple-darwin',
  'x86_64-pc-windows-msvc',
  'aarch64-pc-windows-msvc',
  'x86_64-unknown-linux-gnu',
  'aarch64-unknown-linux-gnu',
];

const here = path.dirname(fileURLToPath(import.meta.url));
const standardTexts = path.join(here, 'licenses');

/** `cargo metadata` of src-tauri, resolved for the release targets only, from the lock file. */
export function cargoMetadata(manifestDir = path.join(here, '..', 'src-tauri')) {
  const args = ['metadata', '--format-version', '1', '--locked'];
  for (const target of releaseTargets) args.push('--filter-platform', target);
  const out = execFileSync('cargo', args, { cwd: manifestDir, encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
  return JSON.parse(out);
}

/** The packages linked into the app: reached from the root by normal dependencies, proc-macros left out. */
export function shippedCrates(metadata) {
  const packages = new Map(metadata.packages.map((p) => [p.id, p]));
  const nodes = new Map(metadata.resolve.nodes.map((n) => [n.id, n]));
  const isProcMacro = (p) => p.targets.length > 0 && p.targets.every((t) => t.kind.includes('proc-macro'));
  const found = new Map();
  const queue = [metadata.resolve.root];
  while (queue.length) {
    for (const dep of nodes.get(queue.pop())?.deps ?? []) {
      if (found.has(dep.pkg) || !dep.dep_kinds.some((k) => k.kind === null)) continue;
      const pkg = packages.get(dep.pkg);
      if (isProcMacro(pkg)) continue;
      found.set(dep.pkg, pkg);
      queue.push(dep.pkg);
    }
  }
  return [...found.values()].sort((a, b) => a.name.localeCompare(b.name) || a.version.localeCompare(b.version, 'en', { numeric: true }));
}

const licenseFile = /^(licen[cs]e|copying|copyright|notice|unlicense)([-._].*)?$/i;

/** A standard text for a crate that ships no license file: the first license of its expression we have, MIT first. */
function standardText(pkg) {
  const ids = (pkg.license ?? '').split(/\s+OR\s+|\s+AND\s+|\/|\(|\)|\s+WITH\s+\S+/).map((s) => s.trim()).filter(Boolean);
  const order = ['MIT', ...ids.filter((id) => id !== 'MIT')];
  for (const id of order) {
    if (!ids.includes(id)) continue;
    const file = path.join(standardTexts, `${id}.txt`);
    if (!existsSync(file)) continue;
    const holders = pkg.authors?.length ? pkg.authors.join(', ') : `the ${pkg.name} developers`;
    return readText(file).replace('{copyright}', `Copyright (c) ${holders}`).trim();
  }
  throw new Error(`No license text for the crate ${pkg.name} ${pkg.version} (${pkg.license ?? 'no license field'}): ` +
    `add desktop/scripts/licenses/<SPDX id>.txt.`);
}

/** The license texts of one crate: its own license files, or a standard text when it ships none. */
export function crateLicenseTexts(pkg) {
  const dir = path.dirname(pkg.manifest_path);
  if (!existsSync(dir)) throw new Error(`The source of ${pkg.name} ${pkg.version} is missing (${dir}); run cargo fetch.`);
  const files = readdirSync(dir).filter((f) => licenseFile.test(f) && !/\.(rs|toml)$/i.test(f) && statSync(path.join(dir, f)).isFile()).sort();
  if (pkg.license_file) files.push(path.relative(dir, path.join(dir, pkg.license_file)));
  const texts = [...new Set(files)].map((f) => readText(path.join(dir, f)).trim()).filter(Boolean);
  return texts.length ? texts : [standardText(pkg)];
}

/**
 * The Rust part of About › Third-party licenses. Crates that ship the same text share one copy of it, listed under
 * the names of every crate it covers.
 */
export function rustLicenses(metadata = cargoMetadata()) {
  const crates = shippedCrates(metadata);
  const groups = new Map();
  const add = (label, text) => {
    const key = text.replace(/\s+/g, ' ');
    if (!groups.has(key)) groups.set(key, { text, labels: [] });
    groups.get(key).labels.push(label);
  };
  for (const pkg of crates) {
    for (const text of crateLicenseTexts(pkg)) add(`${pkg.name} ${pkg.version} (${pkg.license ?? 'see the text'})`, text);
  }
  // webview2-com-sys links Microsoft's WebView2 loader from the WebView2 SDK into the Windows app.
  if (crates.some((p) => p.name === 'webview2-com-sys')) {
    const bsd = readText(path.join(standardTexts, 'BSD-3-Clause.txt'));
    add('Microsoft Edge WebView2 loader, from the WebView2 SDK (BSD-3-Clause)',
      bsd.replace('{copyright}', 'Copyright (C) Microsoft Corporation. All rights reserved.').trim());
  }
  const parts = [...groups.values()].map(({ text, labels }) => `${[...new Set(labels)].join('\n')}\n\n${text}`);
  return {
    crates,
    text: ['PDFoundry is built with Tauri and includes the following Rust crates. Some are only in the app for one system.', ...parts]
      .join('\n\n' + '-'.repeat(78) + '\n\n'),
  };
}
