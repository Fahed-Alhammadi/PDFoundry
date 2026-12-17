// The window's only door to the app side (Rust, src-tauri/src/commands.rs): `call(name, ...args)`, `on(fn)` for
// events pushed to the window, `ready()` once it can take them, and the platform. api.ts is the typed view of it.
//
// Calls without bytes go through one `call` command as JSON. PDF bytes never travel as JSON (a 50 MB PDF would be
// 200 MB of numbers): the calls that carry them have their own commands with a raw binary body or answer, the file
// and flags in headers. A call carrying bytes that has no such command yet is refused rather than sent as JSON.
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';

export type Tauri = { invoke: typeof invoke; listen: typeof listen };

export type Bridge = {
  call(name: string, ...args: unknown[]): Promise<any>;
  on(fn: (event: string, data: unknown) => void): void;
  ready(): void;
  /** The path of a file dropped onto the window. A web view never knows it: drops reach the window as `opened`. */
  pathOf(file: File): string;
  platform: 'win32' | 'linux' | 'darwin';
};

type Route = { command: string; payload: Record<string, unknown> | Uint8Array; options?: { headers: Record<string, string> } };

/** Header values must be plain ASCII: a path is sent percent-encoded. */
const encoded = (value: unknown): string => encodeURIComponent(String(value));

/** The calls that carry PDF bytes, and the binary command each one uses. */
const BINARY: Record<string, (args: unknown[]) => Route> = {
  read: ([file]) => ({ command: 'read_bytes', payload: { path: file } }),
  openDocument: ([file]) => ({ command: 'open_document', payload: { path: file } }),
  save: ([file, bytes, replace]) => ({
    command: 'save_bytes',
    payload: bytes instanceof Uint8Array ? bytes : new Uint8Array(0),
    options: { headers: { 'x-pdfoundry-path': encoded(file), 'x-pdfoundry-replace': replace === true ? '1' : '0' } },
  }),
};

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
      return await tauri.invoke(route.command, route.payload, route.options);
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
    pathOf: () => '',
    platform: platformOf(userAgent),
  };
}

export const bridge: Bridge = createBridge({ invoke, listen }, globalThis.navigator?.userAgent ?? '');
