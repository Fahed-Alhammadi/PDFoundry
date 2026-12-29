// The menu's shortcuts on Windows. The keyboard is with the web view there, which runs apart from the window that has
// the menu: the menu never hears of a key pressed in the page, so the page passes its shortcuts on (`api.shortcut`).
// macOS and Linux do this themselves, and `info` lists no shortcuts there.

/** A menu item's id and its keys as the menu has them, "CmdOrCtrl+Shift+S". */
export type Shortcut = [id: string, keys: string];

/** Keys by their Windows code, like the menu's own: the same place on the keyboard with an Arabic layout too. */
const CODES: Record<string, number> = { ',': 188, '-': 189, '=': 187, PageUp: 33, PageDown: 34, F11: 122 };
/** The same keys on the number pad. */
const NUMBER_PAD: Record<string, number> = { '=': 107, '-': 109, '0': 96 };

type Pressed = Pick<KeyboardEvent, 'keyCode' | 'ctrlKey' | 'shiftKey' | 'altKey' | 'metaKey'>;

/** The menu item a key press is the shortcut of. */
export function shortcutOf(shortcuts: Shortcut[], pressed: Pressed): string | null {
  const found = shortcuts.find(([, keys]) => {
    const parts = keys.split('+');
    const key = parts.pop()!;
    const has = (name: string) => parts.includes(name);
    // "+" needs Shift on many keyboards, and is what the hand looks for to make things larger.
    const shifted = key === '=' && pressed.shiftKey;
    return [CODES[key] ?? key.charCodeAt(0), NUMBER_PAD[key]].includes(pressed.keyCode) && pressed.ctrlKey === (has('Ctrl') || has('CmdOrCtrl'))
      && (shifted || pressed.shiftKey === has('Shift')) && pressed.altKey === has('Alt') && !pressed.metaKey;
  });
  return found ? found[0] : null;
}
