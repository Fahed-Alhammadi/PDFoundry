// The start screen: files opened recently, each shown where it really lives. Nothing is copied into the app;
// a card is a shortcut to the file. From here the user opens a PDF, builds one from images, or merges several.
import { api, revealLabel, title } from './api.ts';
import type { Opened, RecentFile } from './api.ts';
import { button, dialog, formatSize, h, icon, iconButton, message, pages, showMenu, toast } from './dom.ts';
import { PasswordNeeded, thumbnail } from './pdfview.ts';
import * as pdf from '../core/pdf.ts';

type Sort = 'recent' | 'name' | 'size';
type Thumb = { url: string; pages: number } | 'locked' | 'broken';

/** First-page pictures, kept while the app is open. The key changes when the file does. */
const thumbs = new Map<string, Promise<Thumb>>();

function thumbFor(file: RecentFile): Promise<Thumb> {
  const key = `${file.path}|${file.modified}|${file.size}`;
  let made = thumbs.get(key);
  if (!made) {
    made = api.read(file.path).then((bytes) => thumbnail(bytes)).catch((e): Thumb => (e instanceof PasswordNeeded ? 'locked' : 'broken'));
    thumbs.set(key, made);
  }
  return made;
}

export type LibraryHost = {
  openDocument: (file: string) => void;
  /** The file open in the reader ('' when none): a new file may never be saved over it. */
  openFile: () => string;
  /** A file's contents as the user sees them: the reader's unsaved edits when it is the open document. */
  contents: (file: string) => Promise<Uint8Array>;
};

export class Library {
  readonly el = h('section.view.library', { 'aria-label': 'Recent files' });
  private files: RecentFile[] = [];
  private query = '';
  private sort: Sort = 'recent';
  /** The files selected, in the order they were. */
  private selected = new Set<string>();
  /** The file being opened in the reader ('' when none). */
  private openingFile = '';
  private selecting = false;
  private readonly grid = h('div.grid');
  private readonly bar = h('div.selection-bar');
  private readonly count = h('span.count');
  private readonly host: LibraryHost;

  constructor(host: LibraryHost) {
    this.host = host;
    const search = h('input.search', { type: 'search', placeholder: 'Search recent files', 'aria-label': 'Search recent files' });
    search.addEventListener('input', () => {
      this.query = search.value.trim().toLowerCase();
      this.render();
    });
    const sort = h('select', { 'aria-label': 'Sort files' },
      h('option', { value: 'recent' }, 'Last opened'), h('option', { value: 'name' }, 'Name'), h('option', { value: 'size' }, 'Largest first'));
    sort.addEventListener('change', () => {
      this.sort = sort.value as Sort;
      this.render();
    });
    const more = iconButton('more', 'More', () =>
      showMenu(more, [{ label: 'Create from images…', icon: 'image', action: () => void this.createFromImages() }]));
    // With nothing opened yet, the page's own Open button is the only one: search, sort and select come with files.
    const open = h('button.button.primary.with-files', { type: 'button', onclick: () => void this.openDialog() }, icon('folder', 18), 'Open');
    for (const control of [search, sort]) control.classList.add('with-files');
    const select = button('Select', () => this.setSelecting(!this.selecting));
    select.classList.add('select-toggle', 'with-files');

    this.el.append(
      h('header.view-header', h('div', h('h1', 'Recent'), this.count), h('div.header-tools', search, sort, select, more, open)),
      this.bar,
      this.grid,
    );
  }

  // Loading and drawing

  async refresh(): Promise<void> {
    this.files = await api.recent();
    for (const file of [...this.selected]) if (!this.files.some((f) => f.path === file)) this.selected.delete(file);
    this.render();
  }

  /** Marks the card of a file that is being opened ('': none is). */
  setOpening(file: string): void {
    this.openingFile = file;
    for (const card of this.grid.querySelectorAll<HTMLElement>('.card')) this.markOpening(card);
  }

  private markOpening(card: HTMLElement): void {
    card.setAttribute('aria-busy', String(!!this.openingFile && card.dataset.path === this.openingFile));
  }

  private visible(): RecentFile[] {
    const shown = this.files.filter((f) => title(f.name).toLowerCase().includes(this.query));
    if (this.sort === 'name') shown.sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }));
    else if (this.sort === 'size') shown.sort((a, b) => b.size - a.size);
    else shown.sort((a, b) => b.opened - a.opened);
    return shown;
  }

  private render(): void {
    const shown = this.visible();
    // Pinned files first, in the order they were pinned; the rest as sorted.
    const pinned = shown.filter((f) => f.pin >= 0).sort((a, b) => a.pin - b.pin);
    const others = shown.filter((f) => f.pin < 0);
    this.count.textContent = this.files.length === 0 ? '' : this.files.length === 1 ? '1 file' : `${this.files.length} files`;
    this.el.classList.toggle('no-files', this.files.length === 0);
    this.el.classList.toggle('selecting', this.selecting);
    (this.el.querySelector('.select-toggle') as HTMLElement).textContent = this.selecting ? 'Cancel' : 'Select';
    this.renderBar();
    if (!shown.length) {
      this.grid.replaceChildren(
        h('div.empty',
          icon('documents', 40),
          h('h2', this.files.length ? 'No files match your search' : 'Open a PDF to get started'),
          h('p', this.files.length ? 'Try a different name.' : 'Choose Open, or drop a PDF anywhere on this window. Files stay where you keep them.'),
          this.files.length ? null : button('Open…', () => void this.openDialog(), 'primary')),
      );
      return;
    }
    this.grid.replaceChildren(...(pinned.length
      ? [h('h2.grid-heading', 'Pinned'), ...pinned.map((file) => this.card(file)), ...(others.length ? [h('h2.grid-heading', 'Recent files')] : []), ...others.map((file) => this.card(file))]
      : shown.map((file) => this.card(file))));
  }

  private card(file: RecentFile): HTMLElement {
    const picture = h('div.thumb');
    const detail = h('span.detail', formatSize(file.size));
    void thumbFor(file).then((thumb) => {
      if (thumb === 'locked') picture.append(h('div.thumb-note', icon('lock', 28), 'Protected'));
      else if (thumb === 'broken') picture.append(h('div.thumb-note', icon('info', 28), 'Cannot be shown'));
      else {
        picture.append(h('img', { src: thumb.url, alt: '', draggable: false }));
        detail.textContent = `${pages(thumb.pages)}, ${formatSize(file.size)}`;
      }
    });
    const chosen = this.selected.has(file.path);
    const more = iconButton('more', `More actions for ${title(file.name)}`, (e) => {
      e.stopPropagation();
      showMenu(more, this.menu(file));
    }, 'more');
    const card = h('article.card', { class: chosen ? 'selected' : '', tabIndex: 0, role: 'button', title: file.path, dataset: { path: file.path }, 'aria-label': `${title(file.name)}${file.pin >= 0 ? ', pinned' : ''}${chosen ? ', selected' : ''}` },
      picture,
      h('span.opening-note', 'Opening…'),
      h('span.tick', icon('check', 16)),
      h('div.card-text', h('span.name', file.pin >= 0 ? h('span.pin-mark', { title: 'Pinned', 'aria-hidden': 'true' }, icon('pin', 13)) : null, title(file.name)), detail, h('span.detail.folder', folderName(file.folder))),
      more,
    );
    this.markOpening(card);
    const activate = (e: MouseEvent | KeyboardEvent) => {
      if (this.selecting || e.metaKey || e.ctrlKey) {
        if (!this.selecting) this.selecting = true;
        if (this.selected.has(file.path)) this.selected.delete(file.path);
        else this.selected.add(file.path);
        this.render();
      } else this.host.openDocument(file.path);
    };
    card.addEventListener('click', activate);
    card.addEventListener('keydown', (e) => {
      if (e.target === card && (e.key === 'Enter' || e.key === ' ')) {
        e.preventDefault();
        activate(e);
      }
    });
    card.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      showMenu(more, this.menu(file));
    });
    return card;
  }

  private menu(file: RecentFile) {
    return [
      { label: 'Open', icon: 'documents', action: () => this.host.openDocument(file.path) },
      { label: revealLabel(), icon: 'folder', action: () => void api.reveal(file.path) },
      file.pin >= 0
        ? { label: 'Unpin', icon: 'pin', action: () => void this.run(() => api.unpin(file.path)) }
        : { label: 'Pin', icon: 'pin', action: () => void this.run(() => api.pin(file.path)) },
      'separator' as const,
      { label: 'Remove from this list', icon: 'close', action: () => void this.run(() => api.forget(file.path)) },
    ];
  }

  // Selection

  private setSelecting(on: boolean): void {
    this.selecting = on;
    if (!on) this.selected.clear();
    this.render();
  }

  private renderBar(): void {
    const n = this.selected.size;
    this.bar.hidden = !this.selecting;
    if (!this.selecting) return;
    const merge = h('button.button.primary', { type: 'button', disabled: n < 2, onclick: () => this.mergeFiles([...this.selected]) }, icon('merge', 18), 'Merge');
    const remove = h('button.button', {
      type: 'button', disabled: n < 1,
      onclick: () => void this.run(async () => {
        for (const file of this.selected) await api.forget(file);
        this.selecting = false;
        this.selected.clear();
      }),
    }, icon('close', 18), 'Remove from list');
    const shown = new Set(this.visible().map((f) => f.path));
    const hidden = [...this.selected].filter((file) => !shown.has(file)).length;
    const also = hidden ? `, including ${hidden} hidden by the search` : '';
    this.bar.replaceChildren(
      h('span', { role: 'status' }, n === 0 ? 'Select two or more files to merge them' : n === 1 ? `1 selected${also}. Select another to merge.` : `${n} selected${also}`),
      h('span.spacer'), merge, remove,
    );
  }

  // Actions

  /** Runs something that changes the list, shows its error if it fails, and redraws. */
  private async run(action: () => Promise<void>): Promise<void> {
    try {
      await action();
    } catch (e) {
      toast(message(e), true);
    }
    await this.refresh();
  }

  async openDialog(): Promise<void> {
    await this.run(async () => this.opened(await api.openDialog()));
  }

  /** Shows what was opened: the document itself when it is a single one, otherwise the list with the new files on top. */
  opened(result: Opened): void {
    for (const error of result.errors) toast(error, true);
    if (result.opened.length === 1) this.host.openDocument(result.opened[0]);
    else if (result.opened.length) toast(`${result.opened.length} files are at the top of the list.`);
  }

  async createFromImages(): Promise<void> {
    await this.run(async () => {
      const { images, failed } = await api.pickImages();
      const picked = images.length + failed.length;
      const made = images.length ? await pdf.imagesToPdf(images, (image) => failed.push(image.file)) : null;
      const saved = made && failed.length < picked && (await api.saveAs(images.length === 1 ? images[0].name : 'Images', made, undefined, [this.host.openFile()]));
      if (failed.length) toast(notOpened(failed), true);
      if (saved) this.host.openDocument(saved);
    });
  }

  /** The merge sheet for recent files, in the order given (the user can change it), then where to save. */
  mergeFiles(files: string[]): void {
    let order = [...files];
    const list = h('ol.merge-list');
    const draw = () => {
      list.replaceChildren(
        ...order.map((file, i) =>
          h('li',
            h('span.merge-name', title(file)),
            iconButton('up', `Move ${title(file)} earlier`, () => move(i, -1)),
            iconButton('down', `Move ${title(file)} later`, () => move(i, 1)),
          ),
        ),
      );
      (list.querySelectorAll('li:first-child button')[0] as HTMLButtonElement).disabled = true;
      (list.querySelectorAll('li:last-child button')[1] as HTMLButtonElement).disabled = true;
    };
    const move = (i: number, by: number) => {
      const next = [...order];
      [next[i], next[i + by]] = [next[i + by], next[i]];
      order = next;
      draw();
    };
    draw();
    let cancelled = false;
    const merge = button('Merge and save…', async () => {
      merge.disabled = true;
      try {
        const files = [...order];
        const sources = [];
        for (const file of files) {
          sources.push(await this.host.contents(file)); // unsaved edits included
          if (cancelled) return;
        }
        const merged = await pdf.merge(sources);
        if (cancelled) return;
        const saved = await api.saveAs('Merged document', merged, files[0], [...files, this.host.openFile()]);
        merge.disabled = false;
        if (!saved) return; // cancelled in the save dialog: stay here
        d.close();
        this.selecting = false;
        this.selected.clear();
        await this.refresh();
        this.host.openDocument(saved);
      } catch (e) {
        merge.disabled = false;
        if (!cancelled) toast(message(e), true);
      }
    }, 'primary');
    const d = dialog(`Merge ${order.length} files`, [
      h('p.hint', 'Pages are joined in this order. The files you merge are not changed.'),
      list,
    ], [button('Cancel', () => d.close()), merge], { onClose: () => (cancelled = true) });
  }

  private readonly veil = h('div.drop-veil', h('div', icon('import', 36), h('p', 'Drop PDFs to open them')));

  /**
   * PDFs dropped anywhere on the window are opened. The system hands the drop to the app side, which lists the
   * files and sends them as `opened` (the window never sees their paths); while files are dragged over the window
   * it sends `dragging`, which shows this veil.
   */
  dragging(on: boolean): void {
    if (on) document.body.append(this.veil);
    else this.veil.remove();
  }
}

/** Says which images were left out. */
function notOpened(names: string[]): string {
  const [first, ...others] = names.map((name) => `“${name}”`);
  const rest = others.length > 1 ? `${others.length} others` : others[0];
  return `${rest ? `${first} and ${rest}` : first} could not be opened.`;
}

/** The last two parts of a folder path: enough to tell where a file is without filling the card. */
function folderName(folder: string): string {
  const parts = folder.split(/[\\/]/).filter(Boolean);
  return parts.slice(-2).join(' › ');
}
