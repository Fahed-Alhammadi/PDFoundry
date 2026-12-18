// The window: a side rail (Recent, Tools, Settings) and the view beside it. Opening a document replaces the library
// with the reader until the user goes back.
import { api } from './api.ts';
import type { Opened, UpdateState } from './api.ts';
import { h, icon, message, toast } from './dom.ts';
import { Library } from './library.ts';
import { Reader } from './reader.ts';
import { SettingsView } from './settings.ts';
import { ToolsView } from './tools.ts';
import { runDemo } from './demo.ts';
import { answerClose } from './closing.ts';

export type Route = 'documents' | 'tools' | 'settings';

async function start(): Promise<void> {
  const info = await api.info();
  const root = document.documentElement;
  root.dataset.platform = info.platform;
  root.dataset.theme = info.dark ? 'dark' : 'light';

  let route: Route = 'documents';
  const reader = new Reader({
    back: () => {
      show('documents');
      void library.refresh();
    },
    opened: () => show('documents'),
  });
  const library = new Library({
    openDocument: (file) => void reader.open(file),
    openFile: () => reader.file,
    contents: async (file) => {
      if (file === reader.file && !(await reader.settleRedactions())) throw new Error('The redactions were neither applied nor discarded.');
      // The open document's unsaved edits of a protected file are decrypted: refuse them as merge refuses the file.
      if (reader.passwordFor(file)) throw new Error('A PDF protected with a password can’t be merged. Use More › Remove Password first.');
      return reader.unsaved(file) ?? (await api.read(file));
    },
  });
  const settings = new SettingsView(info);
  const tools = new ToolsView({
    library,
    openWith: async (file, tool) => {
      if (!(await reader.open(file))) return;
      show('documents');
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
    h('button.nav', { type: 'button', dataset: { route: target }, onclick: () => (target === 'documents' && route === 'documents' && reader.file ? void reader.close() : show(target)) }, icon(symbol, 20), label);
  const updatePill = h('button.update-pill', { type: 'button', hidden: true, onclick: () => void api.installUpdate() });
  const rail = h('nav.rail', { 'aria-label': 'PDFoundry' },
    h('div.rail-brand', h('img', { src: 'logo.png', alt: '', width: 30, height: 30 }), h('span', 'PDFoundry')),
    nav('documents', 'documents', 'Recent'),
    nav('tools', 'grid', 'Tools'),
    nav('settings', 'settings', 'Settings'),
    h('span.spacer'),
    updatePill,
  );
  const main = h('main', library.el, reader.el, tools.el, settings.el);
  document.getElementById('app')!.append(rail, main);

  function show(target: Route): void {
    route = target;
    const reading = target === 'documents' && !!reader.file;
    library.el.hidden = target !== 'documents' || reading;
    reader.el.hidden = !reading;
    tools.el.hidden = target !== 'tools';
    settings.el.hidden = target !== 'settings';
    for (const b of rail.querySelectorAll<HTMLElement>('.nav')) b.setAttribute('aria-current', String(b.dataset.route === target));
    if (target === 'settings') settings.showSettings();
  }

  function setUpdate(state: UpdateState): void {
    settings.setUpdate(state);
    updatePill.hidden = state.state !== 'ready';
    if (state.state === 'ready') updatePill.replaceChildren(icon('update', 18), h('span', h('strong', `Version ${state.version} is ready`), h('small', 'Restart to update')));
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
      show('documents');
      void library.openDialog();
    },
    images: () => {
      show('documents');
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
    pages: () => reader.organize(),
  };

  api.on((event, data) => {
    if (event === 'update') setUpdate(data as UpdateState);
    else if (event === 'theme') root.dataset.theme = data ? 'dark' : 'light';
    else if (event === 'menu') menuActions[data as string]?.();
    else if (event === 'dragging') library.dragging(data === true);
    else if (event === 'opened') {
      show('documents');
      void library.refresh().then(() => library.opened(data as Opened));
    } else if (event === 'redactionsOnClose' || event === 'saveAndClose') {
      // Closing the window: the user chose Apply or Discard (waiting redactions), or Save (unsaved changes).
      void answerClose(event, data, {
        save: () => reader.save(),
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
    void reader.redo();
  });

  setUpdate(info.update);
  show('documents');
  await library.refresh();
  // Unsaved changes left by a run that ended before they were saved (never during the self-test's own run): asked
  // about before any file the system asked us to open is handed over (`ready`), so opening never races the question.
  if (!info.selfTest && !info.shots) await reader.offerRecoveries();
  api.ready();

  if (info.selfTest || info.shots) void runDemo(info, { library, reader, settings, tools, show });
}

window.addEventListener('unhandledrejection', (e) => toast(message(e.reason), true));
void start().catch((e) => {
  document.getElementById('app')!.textContent = `PDFoundry could not start: ${message(e)}`;
});
