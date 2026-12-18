// The window's only door to the app side (Rust, src-tauri/src/commands.rs): `call(name, ...args)`, `on(fn)` for
// events pushed to the window, `ready()` once it can take them, and the platform. api.ts is the typed view of it.
//
// Calls without bytes go through one `call` command as JSON. PDF bytes never travel as JSON (a 50 MB PDF would be
// 200 MB of numbers): the calls that carry them have their own commands with a raw binary body or answer. Uploads send
// the bytes as the body and their other arguments in a header (percent-encoded: header values must be ASCII); answers
// with bytes in them come packed (see `unpack`). A call carrying bytes that has no such command yet is refused rather
// than sent as JSON.
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';

export type Tauri = { invoke: typeof invoke; listen: typeof listen };

export type Bridge = {
  call(name: string, ...args: unknown[]): Promise<any>;
  on(fn: (event: string, data: unknown) => void): void;
  ready(): void;
  platform: 'win32' | 'linux' | 'darwin';
};

type Route = {
  command: string;
  payload: Record<string, unknown> | Uint8Array;
  options?: { headers: Record<string, string> };
  /** The answer is packed: bytes and JSON in one binary body. */
  packed?: boolean;
};

/** Header values must be plain ASCII: a path is sent percent-encoded. */
const encoded = (value: unknown): string => encodeURIComponent(String(value));

/** An upload's other arguments, as JSON in one header. */
const argsHeader = (args: Record<string, unknown>) => ({ headers: { 'x-pdfoundry-args': encodeURIComponent(JSON.stringify(args)) } });

/** The bytes an upload sends. A PDF is never empty: anything else is refused here, never sent as an empty body. */
function body(bytes: unknown, refusal = 'There is nothing to save.'): Uint8Array {
  if (bytes instanceof Uint8Array && bytes.length > 0) return bytes;
  throw new Error(refusal);
}

/** Split's parts: one body, cut again by the sizes sent with the names. */
function partsRoute([folder, parts, keepBoth, keep, extension]: unknown[]): Route {
  const valid = Array.isArray(parts) && parts.every((p) => p && typeof p.name === 'string' && p.bytes instanceof Uint8Array);
  if (!valid) throw new Error('There is nothing to save.');
  const list = parts as { name: string; bytes: Uint8Array }[];
  const all = new Uint8Array(list.reduce((n, p) => n + p.bytes.length, 0));
  let at = 0;
  for (const part of list) {
    all.set(part.bytes, at);
    at += part.bytes.length;
  }
  const sizes = list.map((p) => ({ name: p.name, size: p.bytes.length }));
  return { command: 'save_parts_bytes', payload: body(all), options: argsHeader({ folder, parts: sizes, keepBoth, keep, extension }) };
}

/**
 * The calls that show a system dialog: the Rust side shows it (the window has no dialog permission) and answers
 * packed, since most answers carry the bytes of what was picked.
 */
const pick = (name: string) => (args: unknown[]): Route => ({ command: 'pick', payload: { name, args }, packed: true });

/** The calls that carry bytes (either way), and the binary command each one uses. */
const BINARY: Record<string, (args: unknown[]) => Route> = {
  read: ([file]) => ({ command: 'read_bytes', payload: { path: file } }),
  openDocument: ([file]) => ({ command: 'open_document', payload: { path: file } }),
  save: ([file, bytes, replace]) => ({
    command: 'save_bytes',
    payload: body(bytes),
    options: { headers: { 'x-pdfoundry-path': encoded(file), 'x-pdfoundry-replace': replace === true ? '1' : '0' } },
  }),
  saveAs: ([suggested, bytes, beside, keep]) => ({ command: 'save_as_bytes', payload: body(bytes), options: argsHeader({ suggested, beside, keep }) }),
  writeRecovery: ([file, bytes]) => ({ command: 'write_recovery_bytes', payload: body(bytes), options: argsHeader({ path: file }) }),
  addSignature: ([png, kind]) => ({ command: 'add_signature_bytes', payload: body(png, 'That signature could not be saved.'), options: argsHeader({ kind }) }),
  saveParts: partsRoute,
  signatures: ([kind]) => ({ command: 'signatures_bytes', payload: { kind: kind ?? null }, packed: true }),
  recover: ([id]) => ({ command: 'recover_bytes', payload: { id }, packed: true }),
  // Development builds only (src-tauri/src/dev.rs): the self-test's own files.
  devCreate: ([name, bytes]) => ({ command: 'dev_bytes', payload: body(bytes), options: argsHeader({ op: 'create', name }) }),
  devWrite: ([name, bytes, extension]) => ({ command: 'dev_bytes', payload: body(bytes), options: argsHeader({ op: 'write', name, extension }) }),
  devWriteOver: ([file, bytes]) => ({ command: 'dev_bytes', payload: body(bytes), options: argsHeader({ op: 'writeOver', path: file }) }),
  devRecovery: ([file, bytes]) => ({ command: 'dev_bytes', payload: body(bytes), options: argsHeader({ op: 'recovery', path: file }) }),
  devRead: ([file]) => ({ command: 'dev_read', payload: { path: file } }),
  openDialog: pick('openDialog'),
  pickPdf: pick('pickPdf'),
  pickFolder: pick('pickFolder'),
  pickImages: pick('pickImages'),
  pickSignatureImage: pick('pickSignatureImage'),
};

/**
 * A packed answer (commands.rs `pack`): a 4-byte little-endian length, that much JSON `{ value, sizes }`, then the
 * bytes. Each `{ $bytes: i }` in `value` becomes the i-th run of bytes.
 */
export function unpack(answer: ArrayBuffer): unknown {
  const length = new DataView(answer).getUint32(0, true);
  const { value, sizes } = JSON.parse(new TextDecoder().decode(new Uint8Array(answer, 4, length))) as { value: unknown; sizes: number[] };
  let at = 4 + length;
  const blobs = sizes.map((size) => {
    const blob = new Uint8Array(answer, at, size);
    at += size;
    return blob;
  });
  const fill = (v: unknown): unknown => {
    if (Array.isArray(v)) return v.map(fill);
    if (!v || typeof v !== 'object') return v;
    const entries = Object.entries(v);
    if (entries.length === 1 && entries[0][0] === '$bytes') return blobs[entries[0][1] as number];
    return Object.fromEntries(entries.map(([k, x]) => [k, fill(x)]));
  };
  return fill(value);
}

function carriesBytes(value: unknown): boolean {
  if (value instanceof Uint8Array || value instanceof ArrayBuffer) return true;
  if (Array.isArray(value)) return value.some(carriesBytes);
  if (value && typeof value === 'object') return Object.values(value).some(carriesBytes);
  return false;
}

/** Rust answers errors with their message as a plain string: the window expects Error objects. */
function asError(e: unknown): Error {
  return e instanceof Error ? e : new Error(typeof e === 'string' ? e : JSON.stringify(e));
}

/** The platform as Node names it, from the web view's user agent. */
export function platformOf(userAgent: string): Bridge['platform'] {
  if (/Windows/i.test(userAgent)) return 'win32';
  if (/Macintosh|Mac OS X/i.test(userAgent)) return 'darwin';
  return 'linux';
}

export function createBridge(tauri: Tauri, userAgent: string): Bridge {
  const call = async (name: string, ...args: unknown[]): Promise<any> => {
    const binary = BINARY[name];
    if (!binary && carriesBytes(args)) throw new Error(`Not available yet: ${name}`);
    const route: Route = binary ? binary(args) : { command: 'call', payload: { name, args } };
    try {
      const answer = await tauri.invoke(route.command, route.payload, route.options);
      return route.packed ? unpack(answer as ArrayBuffer) : answer;
    } catch (e) {
      throw asError(e);
    }
  };
  return {
    call,
    on: (fn) => {
      void tauri.listen<{ event: string; data: unknown }>('pdfoundry:event', (e) => fn(e.payload.event, e.payload.data));
    },
    ready: () => {
      void call('ready').catch(() => undefined);
    },
    platform: platformOf(userAgent),
  };
}

export const bridge: Bridge = createBridge({ invoke, listen }, globalThis.navigator?.userAgent ?? '');
