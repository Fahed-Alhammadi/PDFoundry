// The menu's shortcuts, as the window passes them on in Windows (src/ui/shortcuts.ts).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { shortcutOf } from '../src/ui/shortcuts.ts';
import type { Shortcut } from '../src/ui/shortcuts.ts';

const press = (keyCode: number, held = '') => ({ keyCode, ctrlKey: held.includes('C'), shiftKey: held.includes('S'), altKey: held.includes('A'), metaKey: held.includes('M') });

test('a key press finds its menu item, with exactly the keys held', () => {
  const menu: Shortcut[] = [['save', 'CmdOrCtrl+S'], ['saveAs', 'CmdOrCtrl+Shift+S'], ['settings', 'Ctrl+,'], ['zoomIn', 'CmdOrCtrl+='], ['zoomFit', 'CmdOrCtrl+0'], ['nextPage', 'CmdOrCtrl+PageDown'], ['fullscreen', 'F11']];
  const S = 83;
  assert.equal(shortcutOf(menu, press(S, 'C')), 'save');
  assert.equal(shortcutOf(menu, press(S, 'CS')), 'saveAs');
  for (const held of ['', 'S', 'CA', 'CM']) assert.equal(shortcutOf(menu, press(S, held)), null, `S with ${held}`);
  assert.deepEqual([188, 187, 48, 34].map((code) => shortcutOf(menu, press(code, 'C'))), ['settings', 'zoomIn', 'zoomFit', 'nextPage']);
  assert.equal(shortcutOf(menu, press(122)), 'fullscreen');
});

test('every key the menu uses on Windows is known', () => {
  const menu = readFileSync(new URL('../src-tauri/src/menu.rs', import.meta.url), 'utf8').split('#[cfg(test)]\nmod tests')[0].replace(/\r/g, '');
  const keys = [...menu.matchAll(/"((?:(?:CmdOrCtrl|Ctrl|Shift|Alt)\+)+[^"+]+|F\d+)"/g)].map(([, found]) => found);
  assert.ok(keys.length >= 20, String(keys.length));
  for (const name of keys) {
    const key = name.split('+').pop()!;
    assert.ok(/^[A-Z0-9]$/.test(key) || shortcutOf([['it', key]], press({ ',': 188, '-': 189, '=': 187, PageUp: 33, PageDown: 34, F11: 122 }[key] ?? -1)), name);
  }
});

test('zooming also works with Shift, as "+" is typed on many keyboards, and on the number pad', () => {
  const menu: Shortcut[] = [['zoomIn', 'CmdOrCtrl+='], ['zoomOut', 'CmdOrCtrl+-'], ['zoomFit', 'CmdOrCtrl+0']];
  assert.equal(shortcutOf(menu, press(187, 'CS')), 'zoomIn');
  assert.deepEqual([107, 109, 96].map((code) => shortcutOf(menu, press(code, 'C'))), ['zoomIn', 'zoomOut', 'zoomFit']);
  for (const [code, held] of [[187, ''], [187, 'S'], [187, 'CA'], [189, 'CS'], [107, '']] as const) assert.equal(shortcutOf(menu, press(code, held)), null, `${code} ${held}`);
});
