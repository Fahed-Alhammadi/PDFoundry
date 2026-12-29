// Small helpers for building the window without a framework.

type Child = Node | string | null | undefined | false;
type Props = Record<string, unknown>;

/** Creates an element: h('button.primary', { onclick, title }, 'Save'). Props starting with "on" are listeners. */
export function h<K extends keyof HTMLElementTagNameMap>(spec: K | `${K}.${string}`, props?: Props | Child, ...children: Child[]): HTMLElementTagNameMap[K] {
  const [tag, ...classes] = spec.split('.');
  const el = document.createElement(tag) as HTMLElementTagNameMap[K];
  if (classes.length) el.className = classes.join(' ');
  let rest = children;
  if (props && typeof props === 'object' && !(props instanceof Node)) {
    for (const [key, value] of Object.entries(props)) {
      if (value === undefined || value === null || value === false) continue;
      if (key.startsWith('on') && typeof value === 'function') el.addEventListener(key.slice(2), value as EventListener);
      else if (key === 'class') el.className += ` ${value}`;
      else if (key === 'dataset') Object.assign(el.dataset, value);
      else if (key in el && key !== 'list') (el as any)[key] = value;
      else el.setAttribute(key, String(value));
    }
  } else {
    rest = [props as Child, ...children];
  }
  for (const child of rest) if (child || child === '') el.append(child);
  return el;
}

/** Line icons, 24 x 24, drawn with the text colour. */
const ICONS: Record<string, string> = {
  documents: 'M7 3h7l5 5v12a1 1 0 0 1-1 1H7a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z M14 3v5h5 M9 13h6 M9 17h6',
  settings: 'M12 15.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7z M19.4 13a7.6 7.6 0 0 0 0-2l2-1.5-2-3.4-2.3 1a7.6 7.6 0 0 0-1.7-1L15 3.5h-4l-.4 2.6a7.6 7.6 0 0 0-1.7 1l-2.3-1-2 3.4L6.6 11a7.6 7.6 0 0 0 0 2l-2 1.5 2 3.4 2.3-1a7.6 7.6 0 0 0 1.7 1l.4 2.6h4l.4-2.6a7.6 7.6 0 0 0 1.7-1l2.3 1 2-3.4z',
  search: 'M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14z M20 20l-3.8-3.8',
  back: 'M15 5l-7 7 7 7',
  forward: 'M9 5l7 7-7 7',
  more: 'M5 12h.01 M12 12h.01 M19 12h.01',
  close: 'M6 6l12 12 M18 6L6 18',
  check: 'M5 12.5l4.5 4.5L19 7.5',
  highlight: 'M4 20h7 M14.5 4.5l5 5L11 18l-5 1 1-5z',
  text: 'M5 6V4h14v2 M12 4v16 M9 20h6',
  draw: 'M3 17c3-6 5 4 8-2s4-8 6-3 2 5 4 3',
  sign: 'M3 17c2-7 4-9 5-6 1 2-3 7-1 7s3-5 5-5 0 4 2 4 3-3 7-3 M3 21h18',
  undo: 'M9 7L4 12l5 5 M4 12h10a6 6 0 0 1 0 12h-2',
  redo: 'M15 7l5 5-5 5 M20 12H10a6 6 0 0 0 0 12h2',
  contents: 'M4 6h.01 M8 6h12 M4 12h.01 M8 12h12 M8 18h.01 M12 18h8',
  pin: 'M9 4h6l-1 6 3 3v1H7v-1l3-3z M12 14v6',
  crop: 'M7 3v14h14 M3 7h14v14',
  merge: 'M6 4v5a6 6 0 0 0 6 6v5 M18 4v5a6 6 0 0 1-6 6 M9 17l3 3 3-3',
  trash: 'M4 7h16 M9 7V4h6v3 M6.5 7l1 13h9l1-13 M10 11v6 M14 11v6',
  rotateLeft: 'M4 5v5h5 M4.6 10A8 8 0 1 1 6 17.5',
  rotateRight: 'M20 5v5h-5 M19.4 10A8 8 0 1 0 18 17.5',
  copy: 'M9 9h10v11H9z M5 15V4h10',
  extract: 'M12 15V4 M8 8l4-4 4 4 M5 14v5h14v-5',
  blank: 'M7 3h7l5 5v13H7z M12 12v6 M9 15h6',
  zoomIn: 'M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14z M20 20l-3.8-3.8 M11 8v6 M8 11h6',
  zoomOut: 'M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14z M20 20l-3.8-3.8 M8 11h6',
  lock: 'M7 11V8a5 5 0 0 1 10 0v3 M5 11h14v10H5z',
  unlock: 'M7 11V8a5 5 0 0 1 9.6-2 M5 11h14v10H5z',
  split: 'M7 3h10v7H7z M7 14h10v7H7z M3 12h3 M18 12h3',
  initials: 'M3 18l4-12 4 12 M4.5 14h5 M14 18c1-4 2-8 4-8s-1 6 3 6 M13 21h8',
  date: 'M4 6h16v14H4z M4 10h16 M8 3v5 M16 3v5 M8 14h3',
  cross: 'M6.5 6.5l11 11 M17.5 6.5l-11 11',
  up: 'M6 15l6-6 6 6',
  down: 'M6 9l6 6 6-6',
  external: 'M14 5h5v5 M19 5l-8 8 M18 14v5H5V6h5',
  help: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.4-1 .9-1 1.7 M12 17h.01',
  feedback: 'M4 5h16v11H9l-5 4z',
  globe: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M3 12h18 M12 3c3 3 3 15 0 18 M12 3c-3 3-3 15 0 18',
  shield: 'M12 3l7 3v5c0 5-3 8-7 10-4-2-7-5-7-10V6z M9 12l2 2 4-4',
  appearance: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 3v18 M12 7a5 5 0 0 1 0 10',
  folder: 'M3 6h6l2 2h10v11H3z',
  sun: 'M12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M12 2.5v2.2 M12 19.3v2.2 M4.9 4.9l1.6 1.6 M17.5 17.5l1.6 1.6 M2.5 12h2.2 M19.3 12h2.2 M4.9 19.1l1.6-1.6 M17.5 6.5l1.6-1.6',
  moon: 'M20 14.8A8.5 8.5 0 0 1 9.2 4a8.5 8.5 0 1 0 10.8 10.8z',
  narrow: 'M11 7l-5 5 5 5 M18 7l-5 5 5 5',
  widen: 'M13 7l5 5-5 5 M6 7l5 5-5 5',
  update: 'M4 12a8 8 0 0 1 14-5.3L20 9 M20 4v5h-5 M20 12a8 8 0 0 1-14 5.3L4 15 M4 20v-5h5',
  code: 'M8 7l-5 5 5 5 M16 7l5 5-5 5 M14 4l-4 16',
  sparkle: 'M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z M19 16l.8 2.2L22 19l-2.2.8L19 22l-.8-2.2L16 19l2.2-.8z',
  license: 'M7 3h7l5 5v13H7z M14 3v5h5 M10 13h6 M10 17h4',
  info: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 11v6 M12 7.5h.01',
  image: 'M4 5h16v14H4z M4 16l4.5-4.5 4 4 3-3L20 17 M15.5 9.5h.01',
  import: 'M12 4v11 M8 11l4 4 4-4 M5 15v4h14v-4',
  print: 'M7 9V4h10v5 M7 17H4v-7h16v7h-3 M7 14h10v6H7z',
  rename: 'M4 20h4L19 9l-4-4L4 16z M13 7l4 4',
  eye: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z',
  eyeOff: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M4 4l16 16',
  panel: 'M4 5h16v14H4z M10 5v14 M6.5 9h1 M6.5 12.5h1',
  save: 'M12 4v11 M8 11l4 4 4-4 M5 20h14',
  pages: 'M4 4h7v7H4z M13 4h7v7h-7z M4 13h7v7H4z M13 13h7v7h-7z',
  markup: 'M4 20h4L19 9l-4-4L4 16z M13 7l4 4 M14 20h6',
  underline: 'M7 4v7a5 5 0 0 0 10 0V4 M5 20h14',
  strike: 'M4 12h16 M16.5 7C15.6 5.4 14 4.5 12 4.5c-2.6 0-4.3 1.4-4.3 3.2 0 1 .5 1.8 1.4 2.4 M8 16.3c.9 1.9 2.5 3.2 4.4 3.2 2.6 0 4.3-1.4 4.3-3.3 0-.7-.2-1.3-.6-1.8',
  caret: 'M7 10l5 5 5-5',
  grid: 'M4 4h7v7H4z M13 4h7v7h-7z M4 13h7v7H4z M15 14v6 M12 17h6',
  shapes: 'M3.5 3.5h9v9h-9z M16.5 11a4 4 0 1 1 0 8 4 4 0 0 1 0-8z M3 20l7-5',
  comment: 'M4 4.5h16v11h-8l-5 4v-4H4z M8 8.5h8 M8 11.5h5',
  rectangle: 'M4 6h16v12H4z',
  ellipse: 'M12 18c4.4 0 8-2.7 8-6s-3.6-6-8-6-8 2.7-8 6 3.6 6 8 6z',
  line: 'M5 19L19 5',
  arrow: 'M5 19L19 5 M11 5h8v8',
  redact: 'M3 6h18v5H3z M3 15h8 M14 15h7 M3 19h12',
  numbers: 'M6 3h12v18H6z M10 17h4 M11 15.5l1-1v4',
  watermark: 'M6 3h12v18H6z M8.5 15.5l7-7',
  compress: 'M7 3h7l5 5v13H7z M10 10l2 2 2-2 M10 16l2-2 2 2',
  exportImages: 'M4 5h11v10H4z M4 12l3-3 3 3 2-2 3 3 M18 9v10H8',
  searchable: 'M5 4h9l5 5v11H5z M9 13h6 M9 16h4 M17.5 17.5l3 3 M15.5 18.5a3 3 0 1 0 0-6 3 3 0 0 0 0 6z',
};

export function icon(name: string, size = 20): SVGSVGElement {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('width', String(size));
  svg.setAttribute('height', String(size));
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.7');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', ICONS[name] ?? '');
  svg.append(path);
  return svg;
}

/** A button that shows only an icon; `label` is its name for screen readers and its tooltip. */
export function iconButton(name: string, label: string, onclick: (e: MouseEvent) => void, extra = ''): HTMLButtonElement {
  return h(`button.icon-button${extra ? `.${extra}` : ''}` as 'button', { type: 'button', title: label, 'aria-label': label, onclick }, icon(name));
}

export function formatSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

export function pages(n: number): string {
  return n === 1 ? '1 page' : `${n} pages`;
}

// Dialogs, menus and messages

let toastTimer: ReturnType<typeof setTimeout> | undefined;

/** A short message at the bottom of the window. */
export function toast(message: string, error = false): void {
  document.querySelector('.toast')?.remove();
  const el = h('div.toast', { role: error ? 'alert' : 'status', class: error ? 'error' : '' }, message);
  document.body.append(el);
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.remove(), error ? 6000 : 3200);
}

export type MenuItem = { label: string; icon?: string; swatch?: string; danger?: boolean; disabled?: boolean; action: () => void } | 'separator';

/** The button the open menu belongs to: it gets the keyboard back. */
let menuAnchor: HTMLElement | null = null;

/**
 * A pop-up menu anchored under (or above) a button. Up, Down, Home and End move in it; Escape, Tab and a second click
 * on the button close it.
 */
export function showMenu(anchor: HTMLElement, items: MenuItem[]): void {
  const open = !!document.querySelector('.menu') && menuAnchor === anchor;
  closeMenu(open);
  if (open) return;
  menuAnchor = anchor;
  anchor.setAttribute('aria-expanded', 'true');
  const menu = h('div.menu', { role: 'menu' });
  for (const item of items) {
    if (item === 'separator') {
      menu.append(h('div.menu-separator'));
      continue;
    }
    menu.append(
      h('button', {
        type: 'button', role: 'menuitem', disabled: item.disabled, class: item.danger ? 'danger' : '',
        onclick: () => { closeMenu(true); item.action(); },
      }, item.icon ? icon(item.icon, 18) : null, item.swatch ? swatchDot(item.swatch) : null, item.label),
    );
  }
  document.body.append(menu);
  const a = anchor.getBoundingClientRect();
  const m = menu.getBoundingClientRect();
  const top = a.bottom + m.height + 12 > window.innerHeight ? Math.max(8, a.top - m.height - 6) : a.bottom + 6;
  menu.style.top = `${top}px`;
  menu.style.left = `${Math.max(8, Math.min(a.right - m.width, window.innerWidth - m.width - 8))}px`;
  (menu.querySelector('button:not(:disabled)') as HTMLElement | null)?.focus();
  setTimeout(() => {
    if (!menu.isConnected) return; // closed already
    document.addEventListener('pointerdown', outside, true);
    document.addEventListener('keydown', menuKey, true);
  });
}

/** A round colour sample for a menu item. Set through CSSOM, which the window's content policy allows. */
function swatchDot(colour: string): HTMLElement {
  const dot = h('span.menu-swatch');
  dot.style.background = colour;
  return dot;
}

function outside(e: Event): void {
  // (The menu's own button closes it with the click that follows, or that click would open it again.)
  if (!(e.target as HTMLElement).closest('.menu') && !menuAnchor?.contains(e.target as Node)) closeMenu();
}
function menuKey(e: KeyboardEvent): void {
  if (e.key === 'Tab' || !document.querySelector('.menu')) return closeMenu(e.key === 'Tab');
  const items = [...document.querySelectorAll<HTMLElement>('.menu button:not(:disabled)')];
  const at = items.indexOf(document.activeElement as HTMLElement);
  const next = { ArrowDown: at + 1, ArrowUp: at < 0 ? -1 : at - 1, Home: 0, End: -1 }[e.key];
  if (next === undefined && e.key !== 'Escape') return;
  e.preventDefault();
  e.stopPropagation();
  if (next === undefined) closeMenu(true);
  else items.at(next % items.length)?.focus();
}
/** `keyboard`: the button the menu belongs to gets the keyboard back (not after a click somewhere else). */
export function closeMenu(keyboard = false): void {
  document.querySelector('.menu')?.remove();
  if (menuAnchor?.hasAttribute('aria-expanded')) menuAnchor.setAttribute('aria-expanded', 'false');
  document.removeEventListener('pointerdown', outside, true);
  document.removeEventListener('keydown', menuKey, true);
  if (keyboard) menuAnchor?.focus({ preventScroll: true });
}

/** `menu`: what the dialog does with a command of the menu bar (undo, redo, …). Without it they do nothing while it is open. */
export type Dialog = { el: HTMLElement; body: HTMLElement; close: () => void; menu?: (command: string) => void };

/** The dialogs on screen, the one on top last. */
const openDialogs: Dialog[] = [];
const waiting: (() => void)[] = [];

export function topDialog(): Dialog | undefined {
  return openDialogs[openDialogs.length - 1];
}

/** Resolves once no dialog is open (a question that leads to the next one counts as one). */
export async function whenNoDialog(): Promise<void> {
  while (openDialogs.length) {
    await new Promise<void>((resolve) => waiting.push(resolve));
    await new Promise((resolve) => setTimeout(resolve));
  }
}

/** Sent to the document when a dialog opens or closes. */
export const DIALOGS = 'pdfoundry:dialogs';

/** Only the dialog on top can be used: the window and the dialogs under it are out of reach, for the keyboard too. */
function holdBackground(): void {
  document.dispatchEvent(new Event(DIALOGS));
  document.getElementById('app')!.inert = openDialogs.length > 0;
  openDialogs.forEach((d, i) => (d.el.parentElement!.inert = i < openDialogs.length - 1));
}

/** What Tab can reach in a dialog. */
const REACHABLE = 'button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex="0"]';

/**
 * A modal dialog. `actions` are its buttons, right-aligned; Escape closes it. `light`: a click beside it does too, for
 * dialogs in which nothing is typed, drawn, chosen or running.
 */
export function dialog(title: string, body: Child[], actions: Child[], options: { wide?: boolean; light?: boolean; onClose?: () => void } = {}): Dialog {
  const bodyEl = h('div.dialog-body', ...body);
  const panel = h('div.dialog', { role: 'dialog', tabIndex: -1, 'aria-modal': 'true', 'aria-label': title, class: options.wide ? 'wide' : '' },
    h('h2', title), bodyEl, actions.length ? h('div.dialog-actions', ...actions) : null);
  const backdrop = h('div.backdrop', panel);
  const opener = document.activeElement as HTMLElement | null;
  const close = () => {
    const at = openDialogs.indexOf(made);
    if (at < 0) return; // closed already
    openDialogs.splice(at, 1);
    backdrop.remove();
    document.removeEventListener('keydown', onKey, true);
    holdBackground();
    if (opener?.isConnected && opener !== document.body) opener.focus({ preventScroll: true });
    else topDialog()?.el.focus({ preventScroll: true });
    options.onClose?.();
    if (openDialogs.length) return;
    for (const go of waiting.splice(0)) go();
  };
  const made: Dialog = { el: panel, body: bodyEl, close };
  const onKey = (e: KeyboardEvent) => {
    if (topDialog() !== made || document.querySelector('.menu')) return;
    if (e.key === 'Escape') {
      e.stopPropagation();
      e.preventDefault();
      close();
    } else if (e.key === 'Tab') {
      // From the last control on to the first, and back.
      const all = [...panel.querySelectorAll<HTMLElement>(REACHABLE)].filter((el) => el.offsetParent);
      const [first, last] = [all[0], all[all.length - 1]];
      const at = document.activeElement;
      if (first && (e.shiftKey ? at === first || at === panel : at === last)) {
        e.preventDefault();
        (e.shiftKey ? last : first).focus();
      }
    }
  };
  backdrop.addEventListener('pointerdown', (e) => {
    if (e.target === backdrop && options.light) close();
  });
  document.addEventListener('keydown', onKey, true);
  document.body.append(backdrop);
  openDialogs.push(made);
  // The keyboard goes into the dialog: its first field, its main button, or (before something is deleted) Cancel. A
  // field left behind reports what was typed in it, so this comes before the background is put out of reach.
  const start = panel.querySelector<HTMLElement>('input:not(:disabled, [hidden]), textarea, button.primary:not(:disabled)') ?? panel.querySelector<HTMLElement>('.dialog-actions button:not(.danger, :disabled)');
  (start ?? panel).focus();
  holdBackground();
  return made;
}

export function button(label: string, onclick: () => void, kind: '' | 'primary' | 'danger' = ''): HTMLButtonElement {
  return h('button', { type: 'button', class: `button ${kind}`, onclick }, label);
}

/** Asks before something that cannot simply be taken back. Resolves true when confirmed. */
export function confirm(title: string, message: string, action: string, danger = true): Promise<boolean> {
  return new Promise((resolve) => {
    let answer = false;
    const d = dialog(title, [h('p', message)], [
      button('Cancel', () => d.close()),
      button(action, () => { answer = true; d.close(); }, danger ? 'danger' : 'primary'),
    ], { light: true, onClose: () => resolve(answer) });
  });
}

/** A question with several answers. Resolves the chosen value, or `fallback` when dismissed (Escape, backdrop). */
export function choose<T extends string>(title: string, message: string, answers: { label: string; value: T; kind?: '' | 'primary' | 'danger' }[], fallback: T = answers[0].value): Promise<T> {
  return new Promise((resolve) => {
    let answer = fallback;
    const d = dialog(title, [h('p', message)], answers.map((a) => button(a.label, () => { answer = a.value; d.close(); }, a.kind ?? '')), { light: true, onClose: () => resolve(answer) });
  });
}

/** A field for a password, with a button that shows what is typed. */
export function passwordField(label: string, autocomplete: 'off' | 'new-password' = 'off'): { el: HTMLElement; input: HTMLInputElement } {
  const input = h('input', { type: 'password', placeholder: label, 'aria-label': label, autocomplete });
  const show = iconButton('eye', 'Show password', () => {
    const shown = input.type === 'password';
    input.type = shown ? 'text' : 'password';
    show.title = shown ? 'Hide password' : 'Show password';
    show.setAttribute('aria-label', show.title);
    show.replaceChildren(icon(shown ? 'eyeOff' : 'eye'));
    input.focus();
  });
  return { el: h('div.password-field', input, show), input };
}

/** Asks for a password. Resolves it exactly as typed (spaces count), or null when cancelled. */
export function promptPassword(title: string, label: string): Promise<string | null> {
  return new Promise((resolve) => {
    let answer: string | null = null;
    const { el, input } = passwordField(label);
    const submit = () => {
      if (!input.value) return;
      answer = input.value;
      d.close();
    };
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') submit();
    });
    const d = dialog(title, [el], [button('Cancel', () => d.close()), button('Unlock', submit, 'primary')], { onClose: () => resolve(answer) });
  });
}

export function message(e: unknown): string {
  const text = e instanceof Error ? e.message : String(e);
  // Errors from the main process arrive wrapped: "Error invoking remote method 'pdfoundry': Error: <message>".
  return text.replace(/^Error invoking remote method '[^']+': (Error: )?/, '');
}
