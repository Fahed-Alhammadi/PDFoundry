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
  await assert.rejects(bridge.call('writeRecovery', '/x.pdf', new Uint8Array(4)), { message: 'Not available yet: writeRecovery' });
  await assert.rejects(bridge.call('saveParts', '/f', [{ name: 'a', bytes: new Uint8Array(1) }]), { message: 'Not available yet: saveParts' });
  assert.equal(invoked.length, 0);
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

test('a dropped file has no path in a web view (drops come from the Rust side)', () => {
  const bridge = createBridge(fake().tauri, '');
  assert.equal(bridge.pathOf({} as File), '');
});
