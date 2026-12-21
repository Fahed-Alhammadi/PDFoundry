#!/usr/bin/env node
// appcast.xml: the Sparkle feed that the native Mac app of desktop 2.0.x reads
// (releases/latest/download/appcast.xml). From 3.0.0 on its one item is the zip of the Tauri Mac app, so Sparkle in a
// 2.0.x app installs the Tauri app as its update; after that the app updates with Tauri's updater (latest.json).
// Every release keeps shipping this file, so a 2.0.x Mac that was offline for a long time still finds the way.
//
//   UPDATE_SIGNING_KEY=<Ed25519 private key, PEM> node scripts/sparkle-feed.mjs <zip> <version> <build> <appcast.xml>
//
// The zip carries an EdDSA signature (Ed25519 over the whole file, base64), as Sparkle's sign_update makes it. The
// script refuses a key whose public half is not SUPublicEDKey in src-tauri/Info.plist (the key the 2.0.x apps trust)
// and checks the signature it wrote. <build> is the app's CFBundleVersion: Sparkle installs the item only when it is
// higher than the installed app's (2.0.1 is 97). The private key is never printed. `--info-plist <file>` reads
// another Info.plist (tests).
import { createPrivateKey, createPublicKey, sign, verify } from 'node:crypto';
import { readFileSync, statSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = 'Fahed-Alhammadi/PDFoundry';
const SITE = 'https://fahed-alhammadi.github.io/PDFoundry/';
const MIN_MACOS = JSON.parse(readFileSync(join(HERE, '../src-tauri/tauri.conf.json'), 'utf8')).bundle.macOS.minimumSystemVersion;

const fail = (message) => {
  console.error(`::error::${message}`);
  process.exit(1);
};

const args = process.argv.slice(2);
const at = args.indexOf('--info-plist');
const INFO_PLIST = at >= 0 ? args.splice(at, 2)[1] : join(HERE, '../src-tauri/Info.plist');

/** SUPublicEDKey from the app's Info.plist (raw 32-byte key, base64). */
function sparklePublicKey() {
  const plist = readFileSync(INFO_PLIST, 'utf8');
  const key = plist.match(/<key>SUPublicEDKey<\/key>\s*<string>([^<]+)<\/string>/)?.[1];
  if (!key) fail('src-tauri/Info.plist has no SUPublicEDKey');
  return key;
}

const xml = (text) => String(text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

const [zip, version, build, out] = args;
if (!zip || !/^\d+\.\d+\.\d+$/.test(version ?? '') || !/^\d+$/.test(build ?? '') || !out) {
  console.error('usage: sparkle-feed.mjs <zip> <X.Y.Z> <build number> <appcast.xml>');
  process.exit(2);
}
if (!process.env.UPDATE_SIGNING_KEY) fail('UPDATE_SIGNING_KEY is not set (a secret of the desktop-release environment)');
let key;
try {
  key = createPrivateKey(process.env.UPDATE_SIGNING_KEY);
} catch {
  fail('UPDATE_SIGNING_KEY is not a private key in PEM form');
}
const publicKey = createPublicKey(key);
const raw = publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
if (raw !== sparklePublicKey()) fail(`UPDATE_SIGNING_KEY does not match SUPublicEDKey in ${basename(INFO_PLIST)}`);

const bytes = readFileSync(zip);
const signature = sign(null, bytes, key);
if (!verify(null, bytes, publicKey, signature)) fail('the signature does not verify');
const tag = `desktop-${version}`;
const url = `https://github.com/${REPO}/releases/download/${tag}/${encodeURIComponent(basename(zip))}`;
const feed = `<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
    <channel>
        <title>PDFoundry</title>
        <item>
            <title>${xml(version)}</title>
            <pubDate>${new Date().toUTCString()}</pubDate>
            <link>${xml(SITE)}</link>
            <sparkle:fullReleaseNotesLink>https://github.com/${REPO}/releases/tag/${tag}</sparkle:fullReleaseNotesLink>
            <sparkle:version>${build}</sparkle:version>
            <sparkle:shortVersionString>${xml(version)}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${xml(MIN_MACOS)}</sparkle:minimumSystemVersion>
            <enclosure url="${xml(url)}" length="${statSync(zip).size}" type="application/octet-stream" sparkle:edSignature="${signature.toString('base64')}"/>
        </item>
    </channel>
</rss>
`;
writeFileSync(out, feed);
console.log(`Wrote ${basename(out)} for ${tag} (build ${build}): ${basename(zip)}`);
