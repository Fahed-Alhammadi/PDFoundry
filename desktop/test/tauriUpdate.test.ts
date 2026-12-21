// The Windows/Linux update files (scripts/tauri-update.mjs): minisign signatures made with the project's Ed25519
// update key, the feed latest.json, and the refusals that keep a release the apps would reject from shipping.
// Every key here is a throwaway one made by the test. (The Rust side checks the same files with Tauri's verifier:
// src-tauri/src/updater.rs.)
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { generateKeyPairSync } from 'node:crypto';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const SCRIPT = join(import.meta.dirname, '../scripts/tauri-update.mjs');
const CONFIG = join(import.meta.dirname, '../src-tauri/tauri.conf.json');
const PROJECT_PUBLIC_KEY = join(import.meta.dirname, '../../Keys/UPDATE_SIGNING_PUBLIC_KEY.pem');
const TARGETS = { 'darwin-aarch64': 'macos.app.tar.gz', 'darwin-x86_64': 'macos.app.tar.gz', 'windows-x86_64': 'windows-x64.exe', 'windows-aarch64': 'windows-arm64.exe', 'linux-x86_64': 'linux-x64.AppImage', 'linux-aarch64': 'linux-arm64.AppImage' };

function run(args: string[], key?: string) {
  const env = { ...process.env };
  delete env.UPDATE_SIGNING_KEY;
  if (key) env.UPDATE_SIGNING_KEY = key;
  const r = spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8', env });
  return { code: r.status, out: r.stdout.trim(), err: r.stderr };
}

/** A throwaway key, and a tauri.conf.json whose updater pubkey is derived from it. */
function setup() {
  const dir = mkdtempSync(join(tmpdir(), 'pdfoundry-tauri-update-'));
  const pair = generateKeyPairSync('ed25519');
  const privatePem = pair.privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
  writeFileSync(join(dir, 'public.pem'), pair.publicKey.export({ type: 'spki', format: 'pem' }));
  const pubkey = run(['pubkey', join(dir, 'public.pem')]).out;
  const config = join(dir, 'tauri.conf.json');
  writeFileSync(config, JSON.stringify({ plugins: { updater: { pubkey } } }));
  return { dir, privatePem, pubkey, config };
}

test('the pubkey is a minisign Ed25519 public key with a fixed key id, base64 like Tauri wants it', () => {
  const t = setup();
  try {
    const text = Buffer.from(t.pubkey, 'base64').toString('utf8');
    const [comment, line] = text.split('\n');
    assert.match(comment!, /^untrusted comment: minisign public key: [0-9A-F]{16}$/);
    const bin = Buffer.from(line!, 'base64');
    assert.equal(bin.length, 42);
    assert.equal(bin.subarray(0, 2).toString(), 'Ed');
    assert.equal(run(['pubkey', join(t.dir, 'public.pem')]).out, t.pubkey, 'the same key gives the same value');
  } finally {
    rmSync(t.dir, { recursive: true, force: true });
  }
});

test("tauri.conf.json's updater pubkey is the project's update key", () => {
  // The public half only (the private key is never read here).
  const config = JSON.parse(readFileSync(CONFIG, 'utf8'));
  if (existsSync(PROJECT_PUBLIC_KEY)) assert.equal(config.plugins.updater.pubkey, run(['pubkey', PROJECT_PUBLIC_KEY]).out);
  const raw = Buffer.from(Buffer.from(config.plugins.updater.pubkey, 'base64').toString('utf8').split('\n')[1]!, 'base64').subarray(10);
  assert.equal(raw.toString('base64'), 'orsNL/e99n2fJRLpsCiYOP05T28I/pAJxw0if9Vgrr0=', 'the project\'s update key, never replaced');
  assert.deepEqual(config.plugins.updater.endpoints, ['https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/latest.json']);
  assert.equal(config.plugins.updater.requireSignedVersion, true);
});

test('sign writes a prehashed minisign signature that names the version; latest lists every target', () => {
  const t = setup();
  try {
    for (const [i, suffix] of Object.values(TARGETS).entries()) {
      const file = join(t.dir, `PDFoundry-2.0.1-${suffix}`);
      writeFileSync(file, `package ${i}`);
      const r = run(['sign', file, '2.0.1', '--config', t.config], t.privatePem);
      assert.equal(r.code, 0, r.err);
      assert.ok(!r.out.includes('PRIVATE') && !r.err.includes('PRIVATE'), 'the key is never printed');
    }
    const sig = readFileSync(join(t.dir, 'PDFoundry-2.0.1-linux-x64.AppImage.sig'), 'utf8');
    const lines = Buffer.from(sig, 'base64').toString('utf8').split('\n');
    assert.equal(lines.length, 5, 'four lines and a final newline');
    assert.equal(Buffer.from(lines[1]!, 'base64').subarray(0, 2).toString(), 'ED', 'prehashed (BLAKE2b-512)');
    assert.deepEqual(
      Buffer.from(lines[1]!, 'base64').subarray(2, 10),
      Buffer.from(Buffer.from(t.pubkey, 'base64').toString('utf8').split('\n')[1]!, 'base64').subarray(2, 10),
      'the same key id as the pubkey',
    );
    assert.match(lines[2]!, /^trusted comment: timestamp:\d+\tfile:PDFoundry-2\.0\.1-linux-x64\.AppImage\tversion:2\.0\.1$/);

    const r = run(['latest', '2.0.1', t.dir, '--config', t.config]);
    assert.equal(r.code, 0, r.err);
    const latest = JSON.parse(readFileSync(join(t.dir, 'latest.json'), 'utf8'));
    assert.equal(latest.version, '2.0.1');
    assert.ok(!Number.isNaN(Date.parse(latest.pub_date)));
    assert.deepEqual(Object.keys(latest.platforms).sort(), Object.keys(TARGETS).sort());
    for (const [target, suffix] of Object.entries(TARGETS)) {
      assert.equal(latest.platforms[target].url, `https://github.com/Fahed-Alhammadi/PDFoundry/releases/download/desktop-2.0.1/PDFoundry-2.0.1-${suffix}`);
      assert.equal(latest.platforms[target].signature, readFileSync(join(t.dir, `PDFoundry-2.0.1-${suffix}.sig`), 'utf8'));
    }
  } finally {
    rmSync(t.dir, { recursive: true, force: true });
  }
});

test('a key that is not the one in tauri.conf.json is refused, and nothing is signed', () => {
  const t = setup();
  try {
    const file = join(t.dir, 'PDFoundry-2.0.1-windows-x64.exe');
    writeFileSync(file, 'package');
    const other = generateKeyPairSync('ed25519').privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
    const r = run(['sign', file, '2.0.1', '--config', t.config], other);
    assert.equal(r.code, 1);
    assert.match(r.err, /does not match the updater public key/);
    assert.ok(!r.err.includes('PRIVATE'), 'the key is never printed');
    assert.equal(existsSync(`${file}.sig`), false);
    // No key at all, or not a key.
    assert.match(run(['sign', file, '2.0.1', '--config', t.config]).err, /UPDATE_SIGNING_KEY is not set/);
    assert.match(run(['sign', file, '2.0.1', '--config', t.config], 'nonsense').err, /not a private key/);
    // Not an Ed25519 key.
    const rsa = generateKeyPairSync('rsa', { modulusLength: 2048 }).privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
    assert.equal(run(['sign', file, '2.0.1', '--config', t.config], rsa).code, 1);
    assert.equal(existsSync(`${file}.sig`), false);
  } finally {
    rmSync(t.dir, { recursive: true, force: true });
  }
});

test('latest refuses a changed package, a missing one, or one signed for another version', () => {
  const t = setup();
  try {
    const sign = (version: string) => {
      for (const suffix of Object.values(TARGETS)) {
        const file = join(t.dir, `PDFoundry-2.0.1-${suffix}`);
        writeFileSync(file, `package ${suffix}`);
        assert.equal(run(['sign', file, version, '--config', t.config], t.privatePem).code, 0);
      }
    };
    sign('2.0.1');
    writeFileSync(join(t.dir, 'PDFoundry-2.0.1-windows-arm64.exe'), 'package windows-arm64.exe, changed');
    let r = run(['latest', '2.0.1', t.dir, '--config', t.config]);
    assert.equal(r.code, 1);
    assert.match(r.err, /windows-arm64\.exe: the signature does not match the file/);
    assert.equal(existsSync(join(t.dir, 'latest.json')), false);

    sign('2.0.0');
    r = run(['latest', '2.0.1', t.dir, '--config', t.config]);
    assert.match(r.err, /signed for another version/);

    sign('2.0.1');
    rmSync(join(t.dir, 'PDFoundry-2.0.1-linux-arm64.AppImage.sig'));
    r = run(['latest', '2.0.1', t.dir, '--config', t.config]);
    assert.match(r.err, /linux-arm64\.AppImage or its \.sig is missing/);
    assert.equal(existsSync(join(t.dir, 'latest.json')), false);

    // Signed with another key (a config for that key): refused against the right config.
    const other = setup();
    try {
      const file = join(t.dir, 'PDFoundry-2.0.1-linux-arm64.AppImage');
      assert.equal(run(['sign', file, '2.0.1', '--config', other.config], other.privatePem).code, 0);
      r = run(['latest', '2.0.1', t.dir, '--config', t.config]);
      assert.match(r.err, /not made with the update key/);
    } finally {
      rmSync(other.dir, { recursive: true, force: true });
    }
  } finally {
    rmSync(t.dir, { recursive: true, force: true });
  }
});
