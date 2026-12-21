// scripts/sparkle-feed.mjs: the Sparkle feed that moves 2.0.x Macs to the Tauri app. Sparkle accepts the zip only
// with a valid Ed25519 signature from the key in the installed app, and only when sparkle:version is higher.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { generateKeyPairSync, createPublicKey, verify } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

const SCRIPT = join(import.meta.dirname, '../scripts/sparkle-feed.mjs');

function setup() {
  const dir = mkdtempSync(join(tmpdir(), 'sparkle-feed-'));
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const raw = publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
  const plist = join(dir, 'Info.plist');
  writeFileSync(plist, `<plist><dict><key>SUPublicEDKey</key>\n  <string>${raw}</string></dict></plist>`);
  const zip = join(dir, 'PDFoundry-3.0.0.zip');
  writeFileSync(zip, 'the app, zipped');
  return { dir, plist, zip, pem: privateKey.export({ type: 'pkcs8', format: 'pem' }).toString() };
}

const run = (args: string[], key?: string) => {
  const r = spawnSync(process.execPath, [SCRIPT, ...args], { env: { ...process.env, UPDATE_SIGNING_KEY: key ?? '' }, encoding: 'utf8' });
  return { code: r.status, out: r.stdout, err: r.stderr };
};

test('writes one signed item that Sparkle can check with the key in the app', () => {
  const t = setup();
  try {
    const out = join(t.dir, 'appcast.xml');
    const r = run([t.zip, '3.0.0', '120', out, '--info-plist', t.plist], t.pem);
    assert.equal(r.code, 0, r.err);
    assert.ok(!r.out.includes('PRIVATE') && !r.err.includes('PRIVATE'), 'the key is never printed');
    const feed = readFileSync(out, 'utf8');
    assert.equal(feed.match(/<item>/g)?.length, 1);
    assert.match(feed, /<sparkle:version>120<\/sparkle:version>/);
    assert.match(feed, /<sparkle:shortVersionString>3\.0\.0<\/sparkle:shortVersionString>/);
    assert.match(feed, /<sparkle:minimumSystemVersion>13\.0<\/sparkle:minimumSystemVersion>/);
    assert.match(feed, /url="https:\/\/github\.com\/Fahed-Alhammadi\/PDFoundry\/releases\/download\/desktop-3\.0\.0\/PDFoundry-3\.0\.0\.zip"/);
    assert.match(feed, new RegExp(`length="${'the app, zipped'.length}"`));
    const signature = Buffer.from(feed.match(/sparkle:edSignature="([^"]+)"/)![1]!, 'base64');
    const publicKey = createPublicKey(t.pem);
    assert.ok(verify(null, readFileSync(t.zip), publicKey, signature), 'Ed25519 over the whole zip');
  } finally {
    rmSync(t.dir, { recursive: true, force: true });
  }
});

test('refuses another key, no key, and bad arguments', () => {
  const t = setup();
  try {
    const out = join(t.dir, 'appcast.xml');
    const other = generateKeyPairSync('ed25519').privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
    let r = run([t.zip, '3.0.0', '120', out, '--info-plist', t.plist], other);
    assert.notEqual(r.code, 0);
    assert.match(r.err, /does not match SUPublicEDKey/);
    r = run([t.zip, '3.0.0', '120', out, '--info-plist', t.plist]);
    assert.notEqual(r.code, 0);
    r = run([t.zip, '3.0', '120', out, '--info-plist', t.plist], t.pem);
    assert.equal(r.code, 2);
    r = run([t.zip, '3.0.0', 'x', out, '--info-plist', t.plist], t.pem);
    assert.equal(r.code, 2);
    assert.equal(existsSync(out), false);
  } finally {
    rmSync(t.dir, { recursive: true, force: true });
  }
});

test('the app carries the same key as the Tauri updater (one update key)', () => {
  const plist = readFileSync(join(import.meta.dirname, '../src-tauri/Info.plist'), 'utf8');
  const sparkle = Buffer.from(plist.match(/<key>SUPublicEDKey<\/key>\s*<string>([^<]+)<\/string>/)![1]!, 'base64');
  const config = JSON.parse(readFileSync(join(import.meta.dirname, '../src-tauri/tauri.conf.json'), 'utf8'));
  const line = Buffer.from(config.plugins.updater.pubkey, 'base64').toString('utf8').split('\n')[1]!;
  assert.deepEqual(Buffer.from(line, 'base64').subarray(10), sparkle);
});
