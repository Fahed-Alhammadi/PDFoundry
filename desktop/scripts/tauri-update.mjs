#!/usr/bin/env node
// Update files for the desktop apps (Tauri's updater, src-tauri/src/updater.rs). The project has one update key, an
// Ed25519 key (the Sparkle feed for 2.0.x Macs, scripts/sparkle-feed.mjs, uses it too); Tauri checks minisign
// signatures, so this script makes minisign signatures with that key itself (Tauri's own signing, TAURI_SIGNING_PRIVATE_KEY, is not used).
//
//   node scripts/tauri-update.mjs pubkey <public.pem>
//       Prints the `plugins.updater.pubkey` value for tauri.conf.json, derived from the public key.
//   UPDATE_SIGNING_KEY=<Ed25519 private key, PEM> node scripts/tauri-update.mjs sign <file> [version]
//       Writes <file>.sig. The version (default: package.json's) goes into the signed trusted comment, so the app
//       refuses a file passed off as another version (`requireSignedVersion`).
//   node scripts/tauri-update.mjs latest <version> <dir>
//       Writes <dir>/latest.json (the feed the apps read) from the signed packages in <dir> (names in PACKAGES).
//
// `sign` refuses a key whose public half is not the one in tauri.conf.json, and `latest` checks every signature
// against it, so a release can't ship that the installed apps would refuse. `--config <file>` reads another
// tauri.conf.json (tests). The private key is never printed.
//
// Formats (minisign, https://jedisct1.github.io/minisign/): public key = "Ed" + key id (8 bytes) + key (32 bytes);
// signature = "ED" + key id + Ed25519 signature of the file's BLAKE2b-512 hash ("prehashed": the file is hashed as
// a stream, never held in memory), then a trusted comment and a global signature over signature + comment. Tauri
// stores both texts base64-encoded (the config value, the .sig files and latest.json's `signature`).
import { createHash, createPrivateKey, createPublicKey, sign, verify } from 'node:crypto';
import { createReadStream, existsSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const RELEASES = 'https://github.com/Fahed-Alhammadi/PDFoundry/releases/download';

/** The package each updater target downloads (`PDFoundry-<v>-<os>-<arch>.<ext>`, the names the release job uses).
 *  The Mac app is universal: both Mac targets download the one .app.tar.gz. */
const PACKAGES = {
  'darwin-aarch64': (v) => `PDFoundry-${v}-macos.app.tar.gz`,
  'darwin-x86_64': (v) => `PDFoundry-${v}-macos.app.tar.gz`,
  'windows-x86_64': (v) => `PDFoundry-${v}-windows-x64.exe`,
  'windows-aarch64': (v) => `PDFoundry-${v}-windows-arm64.exe`,
  'linux-x86_64': (v) => `PDFoundry-${v}-linux-x64.AppImage`,
  'linux-aarch64': (v) => `PDFoundry-${v}-linux-arm64.AppImage`,
};

const b64 = (bytes) => Buffer.from(bytes).toString('base64');
const fail = (message) => {
  console.error(`::error::${message}`);
  process.exit(1);
};

/** The raw 32-byte Ed25519 key of a public (or private) key object. */
function rawKey(key) {
  const der = createPublicKey(key).export({ type: 'spki', format: 'der' });
  if (der.length !== 44) throw new Error('The update key is not an Ed25519 key.');
  return der.subarray(12);
}

/** The minisign key id: the first 8 bytes of the key's SHA-256, so it is fixed for this key and differs for any other. */
const keyId = (raw) => createHash('sha256').update(raw).digest().subarray(0, 8);

/** The minisign public key text for a public key. */
function minisignPublicKey(key) {
  const raw = rawKey(key);
  const id = keyId(raw);
  const hex = Buffer.from(id).reverse().toString('hex').toUpperCase();
  return `untrusted comment: minisign public key: ${hex}\n${b64(Buffer.concat([Buffer.from('Ed'), id, raw]))}\n`;
}

/** tauri.conf.json's updater public key: { id, raw } (key id and key bytes). */
function configKey(configFile) {
  const config = JSON.parse(readFileSync(configFile, 'utf8'));
  const value = config?.plugins?.updater?.pubkey;
  if (typeof value !== 'string' || !value) throw new Error(`${configFile} has no plugins.updater.pubkey`);
  const line = Buffer.from(value, 'base64').toString('utf8').split('\n')[1] ?? '';
  const bin = Buffer.from(line, 'base64');
  if (bin.length !== 42 || bin.subarray(0, 2).toString() !== 'Ed') throw new Error(`${configFile}: the updater pubkey is not a minisign Ed25519 key`);
  return { id: bin.subarray(2, 10), raw: bin.subarray(10) };
}

function blake2b(file) {
  return new Promise((resolve, reject) => {
    const hash = createHash('blake2b512');
    createReadStream(file)
      .on('data', (chunk) => hash.update(chunk))
      .on('error', reject)
      .on('end', () => resolve(hash.digest()));
  });
}

/** The Ed25519 public key object for raw key bytes. */
const publicKeyOf = (raw) =>
  createPublicKey({ key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), raw]), format: 'der', type: 'spki' });

/** Checks a .sig text (base64, as Tauri stores it) for `file` against the config key; returns the trusted comment. */
async function check(file, sigBase64, key) {
  const lines = Buffer.from(sigBase64.trim(), 'base64').toString('utf8').split('\n');
  const bin = Buffer.from(lines[1] ?? '', 'base64');
  const comment = (lines[2] ?? '').replace(/^trusted comment: /, '');
  const global = Buffer.from(lines[3] ?? '', 'base64');
  if (bin.length !== 74 || bin.subarray(0, 2).toString() !== 'ED' || !bin.subarray(2, 10).equals(key.id)) {
    throw new Error(`${basename(file)}: the signature is not made with the update key`);
  }
  const signature = bin.subarray(10);
  const pub = publicKeyOf(key.raw);
  const ok =
    verify(null, await blake2b(file), pub, signature) &&
    verify(null, Buffer.concat([signature, Buffer.from(comment)]), pub, global);
  if (!ok) throw new Error(`${basename(file)}: the signature does not match the file`);
  return comment;
}

async function signFile(file, version, configFile) {
  if (!process.env.UPDATE_SIGNING_KEY) fail('UPDATE_SIGNING_KEY is not set (a secret of the desktop-release environment)');
  let key;
  try {
    key = createPrivateKey(process.env.UPDATE_SIGNING_KEY);
  } catch {
    fail('UPDATE_SIGNING_KEY is not a private key in PEM form');
  }
  const expected = configKey(configFile);
  const raw = rawKey(key);
  if (!raw.equals(expected.raw) || !keyId(raw).equals(expected.id)) {
    fail(`UPDATE_SIGNING_KEY does not match the updater public key in ${configFile}`);
  }
  const id = keyId(raw);
  const signature = sign(null, await blake2b(file), key);
  const comment = `timestamp:${Math.floor(Date.now() / 1000)}\tfile:${basename(file)}\tversion:${version}`;
  const global = sign(null, Buffer.concat([signature, Buffer.from(comment)]), key);
  const text =
    'untrusted comment: signature from the PDFoundry update key\n' +
    `${b64(Buffer.concat([Buffer.from('ED'), id, signature]))}\n` +
    `trusted comment: ${comment}\n${b64(global)}\n`;
  const sig = b64(Buffer.from(text));
  await check(file, sig, expected);
  writeFileSync(`${file}.sig`, sig);
  console.log(`Signed ${basename(file)} (version ${version})`);
}

async function writeLatest(version, dir, configFile) {
  const key = configKey(configFile);
  const platforms = {};
  for (const [target, name] of Object.entries(PACKAGES)) {
    const file = join(dir, name(version));
    if (!existsSync(file) || !existsSync(`${file}.sig`)) fail(`${basename(file)} or its .sig is missing in ${dir}`);
    const signature = readFileSync(`${file}.sig`, 'utf8').trim();
    const comment = await check(file, signature, key).catch((e) => fail(e.message));
    if (!comment.split('\t').includes(`version:${version}`)) fail(`${basename(file)} is signed for another version`);
    platforms[target] = { signature, url: `${RELEASES}/desktop-${version}/${encodeURIComponent(name(version))}` };
  }
  const latest = { version, pub_date: new Date().toISOString(), platforms };
  writeFileSync(join(dir, 'latest.json'), JSON.stringify(latest, null, 2) + '\n');
  console.log(`Wrote latest.json for ${version}: ${Object.keys(platforms).join(', ')}`);
}

const args = process.argv.slice(2);
const at = args.indexOf('--config');
const configFile = at >= 0 ? args.splice(at, 2)[1] : join(HERE, '../src-tauri/tauri.conf.json');
const [command, ...rest] = args;
const VERSION = /^\d+\.\d+\.\d+$/;

if (command === 'pubkey' && rest.length === 1) {
  const pem = readFileSync(rest[0], 'utf8').match(/-----BEGIN PUBLIC KEY-----[\s\S]+?-----END PUBLIC KEY-----/)?.[0];
  if (!pem) fail(`no public key in ${rest[0]}`);
  console.log(b64(Buffer.from(minisignPublicKey(pem))));
} else if (command === 'sign' && rest.length >= 1 && rest.length <= 2) {
  const version = rest[1] ?? JSON.parse(readFileSync(join(HERE, '../package.json'), 'utf8')).version;
  if (!VERSION.test(version)) fail(`not a version: ${version}`);
  await signFile(rest[0], version, configFile);
} else if (command === 'latest' && rest.length === 2 && VERSION.test(rest[0])) {
  await writeLatest(rest[0], rest[1], configFile);
} else {
  console.error('usage: tauri-update.mjs pubkey <public.pem> | sign <file> [X.Y.Z] | latest <X.Y.Z> <dir>  [--config tauri.conf.json]');
  process.exit(2);
}
