// The window's door to the Rust side (src/ui/bridge.ts): JSON calls go through one `call` command, PDF bytes travel
// as raw binary bodies (never JSON arrays), and events arrive on `pdfoundry:event`.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createBridge, platformOf } from '../src/ui/bridge.ts';
import type { Tauri } from '../src/ui/bridge.ts';

type Invoked = { command: string; payload: unknown; options: unknown };

function fake(answer: (command: string, payload: unknown) => unknown = () => null) {
  const invoked: Invoked[] = [];
  const listeners = new Map<string, (event: { payload: unknown }) => void>();
  const tauri: Tauri = {
    invoke: (async (command: string, payload?: unknown, options?: unknown) => {
      invoked.push({ command, payload, options });
      return answer(command, payload);
    }) as Tauri['invoke'],
    listen: (async (name: string, handler: (event: { payload: unknown }) => void) => {
      listeners.set(name, handler);
      return () => listeners.delete(name);
    }) as unknown as Tauri['listen'],
  };
  return { tauri, invoked, listeners };
}

test('call maps to invoke("call", { name, args })', async () => {
  const { tauri, invoked } = fake(() => ({ version: '2.0.0' }));
  const bridge = createBridge(tauri, 'Mozilla/5.0 (X11; Linux x86_64)');
  assert.deepEqual(await bridge.call('info'), { version: '2.0.0' });
  await bridge.call('open', 'website');
  await bridge.call('copyText', '2.0.0');
  assert.deepEqual(invoked, [
    { command: 'call', payload: { name: 'info', args: [] }, options: undefined },
    { command: 'call', payload: { name: 'open', args: ['website'] }, options: undefined },
    { command: 'call', payload: { name: 'copyText', args: ['2.0.0'] }, options: undefined },
  ]);
});

test('reading a file goes to the binary commands and comes back as bytes', async () => {
  const { tauri, invoked } = fake(() => new Uint8Array([37, 80, 68, 70]).buffer);
  const bridge = createBridge(tauri, '');
  const read = await bridge.call('read', '/a/b.pdf');
  const opened = await bridge.call('openDocument', '/a/b.pdf');
  assert.deepEqual([...new Uint8Array(read)], [37, 80, 68, 70]);
  assert.deepEqual([...new Uint8Array(opened)], [37, 80, 68, 70]);
  assert.deepEqual(invoked.map((i) => [i.command, i.payload]), [['read_bytes', { path: '/a/b.pdf' }], ['open_document', { path: '/a/b.pdf' }]]);
});

test('save sends the bytes as a raw body, the path and flag in headers', async () => {
  const { tauri, invoked } = fake(() => ({ saved: true }));
  const bridge = createBridge(tauri, '');
  const bytes = new Uint8Array([1, 2, 3]);
  assert.deepEqual(await bridge.call('save', 'C:\\Docs\\Lease é.pdf', bytes, true), { saved: true });
  await bridge.call('save', '/x.pdf', bytes);
  assert.equal(invoked[0].command, 'save_bytes');
  assert.equal(invoked[0].payload, bytes); // the same Uint8Array: sent as raw binary, not as JSON
  assert.deepEqual(invoked[0].options, { headers: { 'x-pdfoundry-path': encodeURIComponent('C:\\Docs\\Lease é.pdf'), 'x-pdfoundry-replace': '1' } });
  assert.deepEqual(invoked[1].options, { headers: { 'x-pdfoundry-path': encodeURIComponent('/x.pdf'), 'x-pdfoundry-replace': '0' } });
});

test('bytes are never sent as JSON: a call carrying bytes without a binary route is refused', async () => {
  const { tauri, invoked } = fake();
  const bridge = createBridge(tauri, '');
  await assert.rejects(bridge.call('makeThumbnail', 'x', new Uint8Array(4)), { message: 'Not available yet: makeThumbnail' });
  await assert.rejects(bridge.call('setDocument', { bytes: new Uint8Array(4) }), { message: 'Not available yet: setDocument' });
  assert.equal(invoked.length, 0);
});

test("the self-test's file calls send their bytes raw to dev_bytes and read raw from dev_read", async () => {
  const { tauri, invoked } = fake((command) => (command === 'dev_read' ? new Uint8Array([7]).buffer : '/data/Test files/x.pdf'));
  const bridge = createBridge(tauri, '');
  const bytes = new Uint8Array([1, 2]);
  assert.equal(await bridge.call('devCreate', 'Interface test', bytes), '/data/Test files/x.pdf');
  await bridge.call('devWrite', 'Photo', bytes, 'png');
  await bridge.call('devWriteOver', '/a.pdf', bytes);
  await bridge.call('devRecovery', '/a.pdf', bytes);
  assert.deepEqual([...new Uint8Array(await bridge.call('devRead', '/a.pdf'))], [7]);
  assert.deepEqual(invoked.map((i) => i.command), ['dev_bytes', 'dev_bytes', 'dev_bytes', 'dev_bytes', 'dev_read']);
  assert.ok(invoked.slice(0, 4).every((i) => i.payload === bytes));
  assert.deepEqual(invoked.slice(0, 4).map(sentArgs), [
    { op: 'create', name: 'Interface test' },
    { op: 'write', name: 'Photo', extension: 'png' },
    { op: 'writeOver', path: '/a.pdf' },
    { op: 'recovery', path: '/a.pdf' },
  ]);
  assert.deepEqual(invoked[4].payload, { path: '/a.pdf' });
});

test('save refuses anything but bytes instead of sending an empty body', async () => {
  const { tauri, invoked } = fake(() => ({ saved: true }));
  const bridge = createBridge(tauri, '');
  await assert.rejects(bridge.call('save', '/x.pdf', [1, 2, 3]), { message: 'There is nothing to save.' });
  await assert.rejects(bridge.call('save', '/x.pdf', undefined), { message: 'There is nothing to save.' });
  await assert.rejects(bridge.call('save', '/x.pdf', new Uint8Array(0)), { message: 'There is nothing to save.' });
  await assert.rejects(bridge.call('saveAs', 'Copy', 'not bytes'), { message: 'There is nothing to save.' });
  assert.equal(invoked.length, 0);
});

/** The JSON arguments an upload sent in its header. */
const sentArgs = (i: Invoked) => JSON.parse(decodeURIComponent((i.options as { headers: Record<string, string> }).headers['x-pdfoundry-args']));

test('uploads send their bytes as the raw body and the other arguments as JSON in a header', async () => {
  const { tauri, invoked } = fake(() => null);
  const bridge = createBridge(tauri, '');
  const pdf = new Uint8Array([37, 80, 68, 70]);
  await bridge.call('saveAs', 'Lease é', pdf, '/Docs/Lease é.pdf', ['/Docs/Lease é.pdf']);
  await bridge.call('writeRecovery', '/Docs/Lease é.pdf', pdf);
  await bridge.call('addSignature', pdf, 'initials');
  assert.deepEqual(invoked.map((i) => i.command), ['save_as_bytes', 'write_recovery_bytes', 'add_signature_bytes']);
  for (const i of invoked) assert.equal(i.payload, pdf);
  assert.deepEqual(sentArgs(invoked[0]), { suggested: 'Lease é', beside: '/Docs/Lease é.pdf', keep: ['/Docs/Lease é.pdf'] });
  assert.deepEqual(sentArgs(invoked[1]), { path: '/Docs/Lease é.pdf' });
  assert.deepEqual(sentArgs(invoked[2]), { kind: 'initials' });
  for (const i of invoked) assert.match((i.options as { headers: Record<string, string> }).headers['x-pdfoundry-args'], /^[\x21-\x7e]+$/, 'header values stay ASCII');
});

test('parts travel as one body, cut by the sizes sent with their names', async () => {
  const { tauri, invoked } = fake(() => ['/f/a.pdf', '/f/b.pdf']);
  const bridge = createBridge(tauri, '');
  const parts = [{ name: 'a', bytes: new Uint8Array([1, 2]) }, { name: 'b', bytes: new Uint8Array([3]) }];
  assert.deepEqual(await bridge.call('saveParts', '/f', parts, true, ['/src.pdf'], 'png'), ['/f/a.pdf', '/f/b.pdf']);
  assert.equal(invoked[0].command, 'save_parts_bytes');
  assert.deepEqual([...(invoked[0].payload as Uint8Array)], [1, 2, 3]);
  assert.deepEqual(sentArgs(invoked[0]), { folder: '/f', parts: [{ name: 'a', size: 2 }, { name: 'b', size: 1 }], keepBoth: true, keep: ['/src.pdf'], extension: 'png' });
  await assert.rejects(bridge.call('saveParts', '/f', [{ name: 'a', bytes: [1] }], false), { message: 'There is nothing to save.' });
  assert.equal(invoked.length, 1);
});

/** An answer as Rust packs it (commands.rs `pack`). */
function packed(value: unknown, blobs: number[][]): ArrayBuffer {
  const header = new TextEncoder().encode(JSON.stringify({ value, sizes: blobs.map((b) => b.length) }));
  const out = new Uint8Array(4 + header.length + blobs.flat().length);
  new DataView(out.buffer).setUint32(0, header.length, true);
  out.set(header, 4);
  out.set(blobs.flat(), 4 + header.length);
  return out.buffer;
}

test('answers that carry bytes are unpacked into Uint8Arrays', async () => {
  const { tauri, invoked } = fake((command) =>
    command === 'signatures_bytes'
      ? packed([{ id: 'a', png: { $bytes: 0 } }, { id: 'b', png: { $bytes: 1 } }], [[1, 2], [3]])
      : packed({ path: '/x.pdf', bytes: { $bytes: 0 }, missing: false }, [[9, 9, 9]]),
  );
  const bridge = createBridge(tauri, '');
  const signatures = await bridge.call('signatures', 'initials');
  assert.deepEqual(signatures.map((s: { id: string; png: Uint8Array }) => [s.id, [...s.png]]), [['a', [1, 2]], ['b', [3]]]);
  assert.ok(signatures[0].png instanceof Uint8Array);
  const recovered = await bridge.call('recover', 'f00d');
  assert.deepEqual({ ...recovered, bytes: [...recovered.bytes] }, { path: '/x.pdf', bytes: [9, 9, 9], missing: false });
  assert.deepEqual(invoked.map((i) => [i.command, i.payload]), [['signatures_bytes', { kind: 'initials' }], ['recover_bytes', { id: 'f00d' }]]);
});

test('errors from Rust become Error objects with the plain message', async () => {
  const { tauri } = fake(() => {
    throw 'Not available yet: recent';
  });
  const bridge = createBridge(tauri, '');
  await assert.rejects(bridge.call('recent'), (e: unknown) => e instanceof Error && e.message === 'Not available yet: recent');
});

test('events arrive as (event, data); ready tells the Rust side', async () => {
  const { tauri, invoked, listeners } = fake();
  const bridge = createBridge(tauri, '');
  const seen: unknown[] = [];
  bridge.on((event, data) => seen.push([event, data]));
  await new Promise((resolve) => setTimeout(resolve, 0));
  listeners.get('pdfoundry:event')!({ payload: { event: 'theme', data: true } });
  assert.deepEqual(seen, [['theme', true]]);
  bridge.ready();
  assert.deepEqual(invoked.at(-1), { command: 'call', payload: { name: 'ready', args: [] }, options: undefined });
});

test('platform as Node names it', () => {
  assert.equal(platformOf('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Edg/140'), 'win32');
  assert.equal(platformOf('Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15'), 'linux');
  assert.equal(platformOf('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15'), 'darwin');
  assert.equal(createBridge(fake().tauri, 'Mozilla/5.0 (Windows NT 10.0)').platform, 'win32');
});

test('dialog calls go to the pick command and their answers (with the picked bytes) are unpacked', async () => {
  const { tauri, invoked } = fake((_command, payload) => {
    const name = (payload as { name: string }).name;
    if (name === 'pickPdf') return packed({ path: '/x.pdf', name: 'x.pdf', bytes: { $bytes: 0 } }, [[37, 80]]);
    if (name === 'openDialog') return packed({ opened: ['/a.pdf'], errors: [] }, []);
    return packed(null, []);
  });
  const bridge = createBridge(tauri, '');
  const picked = await bridge.call('pickPdf', 'Split PDF');
  assert.deepEqual([picked.path, picked.name, [...picked.bytes]], ['/x.pdf', 'x.pdf', [37, 80]]);
  assert.ok(picked.bytes instanceof Uint8Array);
  assert.deepEqual(await bridge.call('openDialog'), { opened: ['/a.pdf'], errors: [] });
  assert.equal(await bridge.call('pickFolder'), null);
  await bridge.call('pickImages');
  await bridge.call('pickSignatureImage');
  assert.deepEqual(invoked.map((i) => [i.command, i.payload]), [
    ['pick', { name: 'pickPdf', args: ['Split PDF'] }],
    ['pick', { name: 'openDialog', args: [] }],
    ['pick', { name: 'pickFolder', args: [] }],
    ['pick', { name: 'pickImages', args: [] }],
    ['pick', { name: 'pickSignatureImage', args: [] }],
  ]);
});

test('the window has no way to name a path for the app to open: drops come from the Rust side', () => {
  const bridge = createBridge(fake().tauri, '');
  assert.equal('pathOf' in bridge, false);
});
