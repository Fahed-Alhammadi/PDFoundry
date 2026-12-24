// About › Third-party licenses lists every Rust crate linked into the app on any system (scripts/crates.mjs),
// and nothing that only runs while building or testing.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
// @ts-expect-error: a plain JavaScript build script, without type declarations.
import { cargoMetadata, crateLicenseTexts, releaseTargets, rustLicenses, shippedCrates } from '../scripts/crates.mjs';

type Kind = { kind: string | null; target: string | null };

/** A small `cargo metadata` result: the app, a library, a dev and a build dependency, a proc-macro and its helper. */
function metadata(dir: string) {
  const pkg = (name: string, license: string | null, kind = 'lib', authors: string[] = []) => {
    mkdirSync(path.join(dir, name), { recursive: true });
    return { id: `${name} 1.0.0`, name, version: '1.0.0', license, license_file: null, authors,
      manifest_path: path.join(dir, name, 'Cargo.toml'), targets: [{ kind: [kind] }] };
  };
  const normal: Kind[] = [{ kind: null, target: null }];
  const packages = [
    pkg('app', 'MIT', 'bin'), pkg('linked', 'MIT', 'lib', ['Ada <ada@example.com>']), pkg('deeper', 'Apache-2.0 OR MIT'),
    pkg('only-tests', 'MIT'), pkg('only-build', 'MIT'), pkg('derive', 'MIT', 'proc-macro'), pkg('syntax', 'MIT'),
  ];
  const nodes = [
    { id: 'app 1.0.0', deps: [
      { pkg: 'linked 1.0.0', dep_kinds: normal },
      { pkg: 'only-tests 1.0.0', dep_kinds: [{ kind: 'dev', target: null }] },
      { pkg: 'only-build 1.0.0', dep_kinds: [{ kind: 'build', target: null }] },
      { pkg: 'derive 1.0.0', dep_kinds: normal },
    ] },
    { id: 'linked 1.0.0', deps: [{ pkg: 'deeper 1.0.0', dep_kinds: normal }] },
    { id: 'deeper 1.0.0', deps: [] },
    { id: 'only-tests 1.0.0', deps: [] },
    { id: 'only-build 1.0.0', deps: [] },
    { id: 'derive 1.0.0', deps: [{ pkg: 'syntax 1.0.0', dep_kinds: normal }] },
    { id: 'syntax 1.0.0', deps: [] },
  ];
  return { packages, resolve: { root: 'app 1.0.0', nodes } };
}

test('only crates linked into the app are listed: no dev or build dependencies, no proc-macros', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'crates-'));
  try {
    const names = shippedCrates(metadata(dir)).map((p: { name: string }) => p.name);
    assert.deepEqual(names, ['deeper', 'linked']);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("a crate's own license files are used, and a standard text with its authors when it has none", () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'crates-'));
  try {
    const meta = metadata(dir);
    const deeper = meta.packages.find((p) => p.name === 'deeper')!;
    writeFileSync(path.join(path.dirname(deeper.manifest_path), 'LICENSE-APACHE'), 'Apache text of deeper');
    writeFileSync(path.join(path.dirname(deeper.manifest_path), 'license.rs'), 'not a license');
    assert.deepEqual(crateLicenseTexts(deeper), ['Apache text of deeper']);
    const linked = meta.packages.find((p) => p.name === 'linked')!;
    const [mit] = crateLicenseTexts(linked);
    assert.match(mit, /^MIT License\n\nCopyright \(c\) Ada <ada@example.com>\n/);
    assert.throws(() => crateLicenseTexts({ ...linked, license: 'Weird-1.0' }), /No license text for the crate linked/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('license texts come out with LF line endings, also from a Windows (CRLF) checkout', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'crates-'));
  try {
    const deeper = metadata(dir).packages.find((p) => p.name === 'deeper')!;
    writeFileSync(path.join(path.dirname(deeper.manifest_path), 'LICENSE'), 'Line one\r\nLine two\r\n');
    assert.deepEqual(crateLicenseTexts(deeper), ['Line one\nLine two']);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the license list covers every system the release is built for', () => {
  const workflow = readFileSync('../.github/workflows/desktop.yml', 'utf8');
  const triples: Record<string, string> = {
    'windows-x64': 'x86_64-pc-windows-msvc', 'windows-arm64': 'aarch64-pc-windows-msvc',
    'linux-x64': 'x86_64-unknown-linux-gnu', 'linux-arm64': 'aarch64-unknown-linux-gnu',
  };
  const packages = [...workflow.matchAll(/^ +- name: ((?:windows|linux)-\S+)\s*$/gm)].map((m) => m[1]);
  const built = packages.map((name) => triples[name] ?? `unknown: ${name}`);
  if (/^TARGET=universal-apple-darwin\s*$/m.test(readFileSync('../scripts/mac-package.sh', 'utf8'))) built.push('aarch64-apple-darwin', 'x86_64-apple-darwin');
  assert.deepEqual([...releaseTargets].sort(), built.sort());
});

test('every Rust crate the release links is in About › Third-party licenses', () => {
  const built = 'out/ui/about/third-party-licenses.txt';
  assert.ok(existsSync(built), 'run npm run build first');
  const text = readFileSync(built, 'utf8');
  const { crates } = rustLicenses(cargoMetadata());
  // The crates the app is made of, and the ones the request names, must be there.
  const names = crates.map((p: { name: string }) => p.name);
  for (const expected of ['tauri', 'tauri-plugin-updater', 'tauri-plugin-dialog', 'reqwest', 'rustls', 'minisign-verify', 'wry', 'webview2-com', 'webkit2gtk', 'objc2-web-kit', 'security-framework']) {
    assert.ok(names.includes(expected), `${expected} is not among the shipped crates`);
  }
  // Nothing used only for tests or while compiling.
  for (const unexpected of ['tauri-build', 'tauri-codegen', 'serde_derive', 'tauri-macros']) {
    assert.ok(!names.includes(unexpected), `${unexpected} should not be listed`);
  }
  const missing = crates.filter((p: { name: string; version: string }) => !text.includes(`\n${p.name} ${p.version} (`));
  assert.deepEqual(missing.map((p: { name: string }) => p.name), [], 'crates missing from the built list: run npm run build');
});
