// The window: a side rail (Recent, the open document, Tools, Settings) and the view beside it. The open document stays
// open behind the other views until the user closes it.
import { api, title } from './api.ts';
import type { MenuState, Opened, UpdateState } from './api.ts';
import type { Settings } from './types.ts';
import { DIALOGS, h, icon, message, toast, topDialog, whenNoDialog } from './dom.ts';
import { Library } from './library.ts';
import { Reader } from './reader.ts';
import { SettingsView } from './settings.ts';
import { ToolsView } from './tools.ts';
import { answerClose } from './closing.ts';
import { shortcutOf } from './shortcuts.ts';

/** Set by the build (scripts/window.mjs): is the self-test in this window? */
declare const SELF_TEST: boolean;

/** 'documents': the recent files. 'reader': the open document. */
export type Route = 'documents' | 'reader' | 'tools' | 'settings';

/** Is the user in a text field outside the document (a dialog, the search bar)? */
function typingText(): boolean {
  const field = document.activeElement;
  return !!field?.matches('textarea, input:not([type="checkbox"]):not([type="radio"]):not([type="range"])') && !field.closest('.annotationLayer');
}

async function start(): Promise<void> {
  const info = await api.info();
  const root = document.documentElement;
  root.dataset.platform = info.platform;
  root.dataset.theme = info.dark ? 'dark' : 'light';

  let route: Route = 'documents';
  let slowOpening: ReturnType<typeof setTimeout> | undefined;
  /** Opens a file, or goes back to it when it is the open one. */
  const openDocument = async (file: string) => {
    if (await reader.open(file)) show('reader');
  };
  const reader = new Reader({
    back: () => {
      show('documents');
      void library.refresh();
    },
    opened: () => show('reader'),
    opening: (file) => {
      library.setOpening(file);
      clearTimeout(slowOpening);
      // The card says so when it can be seen; otherwise a file that takes a moment is named here.
      if (file && route !== 'documents') slowOpening = setTimeout(() => !topDialog() && toast(`Opening “${title(file)}”…`), 400);
    },
    changed: () => {
      showOpenDocument();
      showMenu();
    },
  });
  const library = new Library({
    openDocument: (file) => void openDocument(file),
    openFile: () => reader.file,
    contents: async (file) => {
      if (file === reader.file && !(await reader.settleRedactions())) throw new Error('The redactions were neither applied nor discarded.');
      // The open document's unsaved edits of a protected file are decrypted: refuse them as merge refuses the file.
      if (reader.passwordFor(file)) throw new Error('A PDF protected with a password can’t be merged. Use More › Remove Password first.');
      return reader.unsaved(file) ?? (await api.read(file));
    },
  });
  const settings = new SettingsView(info, () => library.refresh(), setAppearance);
  const tools = new ToolsView({
    library,
    openWith: async (file, tool) => {
      if (!(await reader.open(file))) return;
      show('reader');
      if (tool === 'numbers') await reader.pageNumbers();
      else if (tool === 'watermark') await reader.watermark();
      else if (tool === 'ocr') await reader.makeSearchable();
      else reader.startRedact();
    },
    openFile: () => reader.file,
    unsaved: (file) => reader.unsaved(file),
    passwordFor: (file) => reader.passwordFor(file),
    protectOpen: () => reader.protectWithPassword(),
    settleRedactions: () => reader.settleRedactions(),
  });

  const nav = (target: Route, symbol: string, label: string) =>
    h('button.nav', { type: 'button', 'aria-label': label, dataset: { route: target }, onclick: () => show(target) }, icon(symbol, 20), h('span.nav-label', label));
  const openName = h('span.open-name');
  const openDot = h('span.open-dot', { title: 'Not saved yet' });
  const openRow = h('button.nav.open-document', { type: 'button', hidden: true, dataset: { route: 'reader' }, onclick: () => show('reader') }, icon('license', 20), openName, openDot);
  const showOpenDocument = () => {
    const name = title(reader.file);
    openRow.hidden = !reader.file;
    openRow.title = reader.file;
    openRow.setAttribute('aria-label', `${name}, open${reader.dirty ? ', not saved yet' : ''}`);
    openName.textContent = name;
    openDot.hidden = !reader.dirty;
  };
  const updatePill = h('button.update-pill', { type: 'button', hidden: true, onclick: () => void api.installUpdate() });

  // The appearance, as in Settings: one choice, shown in both places.
  const looks = ([['light', 'sun', 'Light'], ['system', 'appearance', 'Auto'], ['dark', 'moon', 'Dark']] as const).map(([value, symbol, label]) =>
    h('button', { type: 'button', role: 'radio', title: value === 'system' ? 'As the computer is set' : label, 'aria-label': label, dataset: { look: value }, onclick: () => void setAppearance(value) },
      icon(symbol, 14), h('span.nav-label', label)));
  const showAppearance = () => looks.forEach((b) => b.setAttribute('aria-checked', String(b.dataset.look === info.settings.appearance)));
  async function setAppearance(value: Settings['appearance']): Promise<void> {
    try {
      info.settings = await api.setAppearance(value);
    } catch (e) {
      toast(message(e), true);
    }
    showAppearance();
    if (!settings.el.hidden) await settings.render();
  }

  // Only the icons, for more room beside them. The names stay as tooltips and for screen readers.
  const narrowButton = h('button.icon-button.rail-toggle', { type: 'button', onclick: () => void setNarrow(!info.settings.narrowSidebar) });
  const showNarrow = () => {
    const narrow = info.settings.narrowSidebar;
    rail.classList.toggle('narrow', narrow);
    narrowButton.title = narrow ? 'Show the names' : 'Show only icons';
    narrowButton.setAttribute('aria-label', narrowButton.title);
    narrowButton.replaceChildren(icon(narrow ? 'widen' : 'narrow', 16));
    for (const b of rail.querySelectorAll<HTMLElement>('.nav:not(.open-document)')) b.title = narrow ? b.getAttribute('aria-label')! : '';
  };
  async function setNarrow(narrow: boolean): Promise<void> {
    info.settings.narrowSidebar = narrow; // at once; it is only not remembered when it can't be written
    showNarrow();
    try {
      info.settings = await api.setNarrowSidebar(narrow);
    } catch (e) {
      toast(message(e), true);
    }
  }

  const rail = h('nav.rail', { 'aria-label': 'PDFoundry' },
    h('div.rail-brand', h('img', { src: 'logo.png', alt: '', width: 30, height: 30 }), h('span.nav-label', 'PDFoundry'), narrowButton),
    nav('documents', 'documents', 'Recent'),
    openRow,
    nav('tools', 'grid', 'Tools'),
    nav('settings', 'settings', 'Settings'),
    h('span.spacer'),
    updatePill,
    h('div.rail-looks', { role: 'radiogroup', 'aria-label': 'Appearance' }, ...looks),
  );
  showNarrow();
  showAppearance();
  const main = h('main', library.el, reader.el, tools.el, settings.el);
  document.getElementById('app')!.append(rail, main);

  function show(target: Route): void {
    route = target;
    library.el.hidden = target !== 'documents';
    reader.setShown(target === 'reader');
    tools.el.hidden = target !== 'tools';
    settings.el.hidden = target !== 'settings';
    for (const b of rail.querySelectorAll<HTMLElement>('.nav')) b.setAttribute('aria-current', String(b.dataset.route === target));
    if (target === 'settings') settings.showSettings();
  }

  function setUpdate(state: UpdateState): void {
    settings.setUpdate(state);
    updatePill.hidden = state.state !== 'ready';
    if (state.state !== 'ready') return;
    updatePill.title = `Version ${state.version} is ready. Restart to update`;
    updatePill.replaceChildren(icon('update', 18), h('span', h('strong', `Version ${state.version} is ready`), h('small', 'Restart to update')));
  }

  const menuActions: Record<string, () => void> = {
    about: () => {
      show('settings');
      settings.showAbout();
    },
    settings: () => show('settings'),
    updates: () => {
      show('settings');
      void api.checkForUpdates();
    },
    open: () => {
      if (route !== 'reader') show('documents');
      void library.openDialog();
    },
    images: () => {
      if (route !== 'reader') show('documents');
      void library.createFromImages();
    },
    save: () => void reader.save(),
    saveAs: () => void reader.saveAs(),
    closeDocument: () => {
      if (reader.file) void reader.close();
    },
    print: () => void reader.print(),
    undo: () => void reader.undo(),
    redo: () => void reader.redo(),
    contents: () => reader.showContents(),
    info: () => {
      if (reader.file) void reader.documentInfo();
    },
    find: () => reader.toggleFind(true),
    zoomIn: () => reader.zoomBy(1.2),
    zoomOut: () => reader.zoomBy(1 / 1.2),
    zoomFit: () => reader.zoomFit(),
    zoomPage: () => reader.zoomPage(),
    zoomActual: () => reader.zoomActual(),
    previousPage: () => reader.turnPage(-1),
    nextPage: () => reader.turnPage(1),
    goToPage: () => reader.goToPage(),
    thumbnails: () => reader.toggleThumbnails(),
    pages: () => reader.organize(),
  };

  /** Commands about what the reader shows: they bring the open document back into view first. */
  const inReader = new Set(['print', 'undo', 'redo', 'contents', 'info', 'find', 'zoomIn', 'zoomOut', 'zoomFit', 'zoomPage', 'zoomActual', 'previousPage', 'nextPage', 'goToPage', 'thumbnails', 'pages']);

  /** Tells the menu bar which commands would do something now: those `runMenu` passes on. */
  let shownMenu = '';
  const showMenu = () => {
    const dialog = topDialog();
    const none: MenuState = { document: false, save: false, undo: false, redo: false, contents: false };
    const available = { ...(dialog && !dialog.menu ? none : reader.available) };
    if (dialog) available.document = available.contents = false;
    if (reader.typingInField || typingText()) available.undo = available.redo = true;
    const state = JSON.stringify(available);
    if (state === shownMenu) return;
    shownMenu = state;
    void api.setMenu(available);
  };
  // After the event, when the field that gets the keyboard has it and the dialog is there or gone.
  for (const event of ['focusin', 'focusout', DIALOGS]) document.addEventListener(event, () => setTimeout(showMenu));

  /** A command of the menu bar or its shortcut. Undo in a text field is the field's own; a dialog keeps the rest. */
  const runMenu = (command: string) => {
    if ((command === 'undo' || command === 'redo') && (reader.typingInField || typingText())) return void document.execCommand(command);
    const dialog = topDialog();
    if (dialog) return dialog.menu?.(command);
    if (reader.file && inReader.has(command)) show('reader');
    menuActions[command]?.();
  };

  /** Files handed over by the system (Open with, a drop) wait while a dialog is open: its answer is for this document. */
  let arrivals = Promise.resolve();
  const arrived = (files: Opened) => {
    if (topDialog()) toast('Close this dialog first. Then your file opens.');
    arrivals = arrivals.then(whenNoDialog).then(async () => {
      if (route !== 'reader') show('documents');
      await library.refresh();
      library.opened(files);
    }).catch((e) => toast(message(e), true));
  };

  api.on((event, data) => {
    if (event === 'update') setUpdate(data as UpdateState);
    else if (event === 'theme') root.dataset.theme = data ? 'dark' : 'light';
    else if (event === 'menu') runMenu(data as string);
    else if (event === 'dragging') library.dragging(data === true);
    else if (event === 'opened') arrived(data as Opened);
    else if (event === 'stayed') reader.report(); // let go without saving, but the update could not be installed
    else if (event === 'redactionsOnClose' || event === 'saveAndClose') {
      // Closing the window: the user chose Apply or Discard (waiting redactions), or Save (unsaved changes).
      void answerClose(event, data, {
        save: async () => (await reader.finishUnfinished()) && reader.save(),
        applyRedactions: () => reader.applyRedactions(false),
        dropRedactions: () => reader.dropRedactions(),
        closeWindow: api.closeWindow,
        closeNow: api.closeNow,
        closeCancelled: api.closeCancelled,
      });
    }
  });

  // Redo's second shortcut on Windows and Linux (the Edit menu has Ctrl+Y). Not while typing in a field.
  window.addEventListener('keydown', (e) => {
    if (info.platform === 'darwin' || !e.ctrlKey || !e.shiftKey || e.altKey || e.key.toLowerCase() !== 'z') return;
    const target = e.target as HTMLElement | null;
    if (target?.closest?.('input, textarea, select, [contenteditable="true"]') || !reader.file) return;
    e.preventDefault();
    runMenu('redo');
  });

  // Windows: the menu bar's shortcuts (shortcuts.ts). Undo and Redo while typing are the text field's own.
  window.addEventListener('keydown', (e) => {
    const id = e.defaultPrevented ? null : shortcutOf(info.shortcuts, e);
    if (!id || ((id === 'undo' || id === 'redo') && (reader.typingInField || typingText()))) return;
    e.preventDefault();
    void api.shortcut(id);
  });

  setUpdate(info.update);
  show('documents');
  await library.refresh();
  // Unsaved changes left by a run that ended before they were saved (never during the self-test's own run): asked
  // about before any file the system asked us to open is handed over (`ready`), so opening never races the question.
  if (!info.selfTest && !info.shots) await reader.offerRecoveries();
  api.ready();

  if (SELF_TEST && (info.selfTest || info.shots)) {
    const { runDemo } = await import('./demo.ts');
    void runDemo(info, { library, reader, settings, tools, show, menu: runMenu, arrived });
  }
}

window.addEventListener('unhandledrejection', (e) => toast(message(e.reason), true));
void start().catch((e) => {
  document.getElementById('app')!.textContent = `PDFoundry could not start: ${message(e)}`;
});
