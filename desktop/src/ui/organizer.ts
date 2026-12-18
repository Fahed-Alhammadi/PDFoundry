// Organize Pages: reorder (drag, or the arrows), rotate, crop, duplicate, extract, add a blank page and delete.
// Like every other edit, these change the open document in memory; the file changes when the user saves.
import { api, title } from './api.ts';
import { button, confirm, dialog, h, icon, message, pages, showMenu, toast } from './dom.ts';
import { renderPage } from './pdfview.ts';
import { cropSheet } from './crop.ts';
import { dragStarted, moveTarget, pageAt } from './reorder.ts';
import type { Reader } from './reader.ts';
import * as pdf from '../core/pdf.ts';

export function organizer(reader: Reader): void {
  let selected = new Set<number>();
  const grid = h('div.organizer-grid');
  const status = h('span.organizer-status', { role: 'status' });
  const tools = h('div.organizer-tools', { role: 'toolbar', 'aria-label': 'Page actions' });

  const chosen = () => [...selected].filter((i) => i < reader.pageSizes.length).sort((a, b) => a - b);

  /** Runs a page change, then redraws with `next` selected. */
  const run = async (action: (bytes: Uint8Array) => Promise<Uint8Array>, next: number[] = []) => {
    if (await reader.change(action)) selected = new Set(next);
    draw();
  };

  /**
   * Dragging a page with the mouse or a pen (reorder.ts says why not HTML drag and drop): the page under the pointer
   * is marked, and dropping moves the dragged page to its place. Touch scrolls the grid as before; the arrows move
   * pages too.
   */
  let suppressClick = false;
  const startDrag = (down: PointerEvent, from: number) => {
    if (down.button !== 0 || down.pointerType === 'touch') return;
    const items = () => [...grid.querySelectorAll<HTMLElement>('.organizer-page')];
    let dragging = false;
    let over: number | null = null;
    const mark = (index: number | null) => {
      items().forEach((el, i) => el.classList.toggle('drop-target', i === index && i !== from));
    };
    const finish = () => {
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', up);
      window.removeEventListener('pointercancel', cancel);
      items().forEach((el) => el.classList.remove('drop-target', 'dragging'));
    };
    const move = (e: PointerEvent) => {
      if (e.pointerId !== down.pointerId) return;
      if (!dragging) {
        if (!dragStarted(e.clientX - down.clientX, e.clientY - down.clientY)) return;
        dragging = true;
        items()[from]?.classList.add('dragging');
      }
      e.preventDefault();
      over = pageAt(items().map((el) => el.getBoundingClientRect()), e.clientX, e.clientY);
      mark(over);
    };
    const up = (e: PointerEvent) => {
      if (e.pointerId !== down.pointerId) return;
      finish();
      if (!dragging) return; // a click: the button's own click handler selects
      // The click that follows a drag is not a selection.
      suppressClick = true;
      setTimeout(() => (suppressClick = false), 0);
      const to = moveTarget(from, pageAt(items().map((el) => el.getBoundingClientRect()), e.clientX, e.clientY));
      if (to !== null) void run((b) => pdf.movePage(b, from, to), [to]);
    };
    const cancel = (e: PointerEvent) => {
      if (e.pointerId === down.pointerId) finish();
    };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
    window.addEventListener('pointercancel', cancel);
  };

  const tool = (name: string, label: string, onclick: () => void, disabled: boolean, danger = false) =>
    h('button.tool.compact', { type: 'button', disabled, onclick, title: label, class: danger ? 'danger' : '' }, icon(name, 20), h('span', label));
  /** Actions used less often: in the bar when it is wide enough, otherwise under More (same names, same keys). */
  const secondary = (name: string, label: string, onclick: () => void, disabled: boolean) => {
    const b = tool(name, label, onclick, disabled);
    b.classList.add('secondary');
    return { button: b, item: { label, icon: name, action: onclick, disabled } };
  };

  const draw = () => {
    const count = reader.pageSizes.length;
    const picked = chosen();
    const single = picked.length === 1 ? picked[0] : null;
    undo.disabled = !reader.canUndo;
    redo.disabled = !reader.canRedo;
    status.textContent = picked.length ? `${picked.length} of ${pages(count)} selected` : `${pages(count)}. Select pages to change them, or drag a page to move it.`;
    const less = [
      secondary('crop', 'Crop', () => void crop(picked[0]), !picked.length),
      secondary('copy', 'Duplicate', () => void run((b) => pdf.duplicatePages(b, picked)), !picked.length),
      secondary('extract', 'Extract', () => void extract(picked), !picked.length),
      secondary('blank', 'Blank page', () => void run((b) => pdf.addBlankPage(b, picked.length ? picked[picked.length - 1] : count - 1)), false),
    ];
    const more: HTMLButtonElement = h('button.tool.compact.more-tools', {
      type: 'button', 'aria-haspopup': 'menu', title: 'More page actions',
      onclick: () => showMenu(more, less.map((l) => l.item)),
    }, icon('more', 20), h('span', 'More'));
    tools.replaceChildren(
      h('div.tool-group', { role: 'group', 'aria-label': 'Rotate and move' },
        tool('rotateLeft', 'Rotate left', () => void run((b) => pdf.rotatePages(b, picked, -90), picked), !picked.length),
        tool('rotateRight', 'Rotate right', () => void run((b) => pdf.rotatePages(b, picked, 90), picked), !picked.length),
        tool('back', 'Move earlier', () => void run((b) => pdf.movePage(b, single!, single! - 1), [single! - 1]), single === null || single === 0),
        tool('forward', 'Move later', () => void run((b) => pdf.movePage(b, single!, single! + 1), [single! + 1]), single === null || single === count - 1)),
      h('div.tool-group', { role: 'group', 'aria-label': 'More page actions' }, ...less.map((l) => l.button), more),
      tool('trash', 'Delete', () => void remove(picked), !picked.length || picked.length >= count, true),
    );
    grid.replaceChildren(
      ...reader.pageSizes.map((size, index) => {
        const canvas = h('canvas');
        void renderPage(reader.pdf, index, canvas, 170, 1.5).then((t) => t.promise).catch(() => {});
        const isSelected = selected.has(index);
        const item = h('button.organizer-page', {
          type: 'button', class: isSelected ? 'selected' : '', 'aria-pressed': String(isSelected), 'aria-label': `Page ${index + 1}`,
          onclick: (e: MouseEvent) => {
            if (suppressClick) return;
            if (e.shiftKey && selected.size) {
              const from = Math.max(...selected);
              for (let i = Math.min(from, index); i <= Math.max(from, index); i++) selected.add(i);
            } else if (selected.has(index)) selected.delete(index);
            else selected.add(index);
            draw();
          },
        }, h('span.organizer-sheet', { class: size.width > size.height ? 'wide' : '' }, canvas, h('span.tick', icon('check', 14))), h('span.organizer-number', String(index + 1)));
        item.addEventListener('pointerdown', (e) => startDrag(e, index));
        return item;
      }),
    );
  };

  const undo = button('Undo', async () => {
    await reader.undo();
    selected.clear();
    draw();
  });
  const redo = button('Redo', async () => {
    await reader.redo();
    selected.clear();
    draw();
  });

  const extract = async (picked: number[]) => {
    try {
      // A protected document's pages stay protected, with the same password.
      const password = reader.passwordFor(reader.file);
      const bytes = await pdf.extract(reader.data, picked);
      const saved = await api.saveAs(`${title(reader.file)} pages`, password ? await pdf.protect(bytes, password) : bytes, reader.file, [reader.file]);
      if (saved) toast(`Saved ${pages(picked.length)} as “${title(saved)}”.`);
    } catch (e) {
      toast(message(e), true);
    }
  };

  /** Crop: the sheet for the first selected page, then one change (Undo takes it back). */
  const crop = async (index: number) => {
    const choice = await cropSheet(reader.pdf, index, reader.pageSizes);
    if (!choice) return;
    if ('reset' in choice) await run((b) => pdf.resetCrop(b, choice.pages), [index]);
    else await run((b) => pdf.cropPages(b, choice.pages, choice.rect), [index]);
  };

  const remove = async (picked: number[]) => {
    const question = picked.length === 1 ? 'Delete this page?' : `Delete ${picked.length} pages?`;
    if (await confirm(question, 'You can bring it back with Undo. The file itself changes only when you save.', 'Delete')) await run((b) => pdf.deletePages(b, picked));
  };

  const d = dialog('Organize pages', [tools, status, grid], [
    undo,
    redo,
    button('Done', () => d.close(), 'primary'),
  ], { wide: true });
  d.el.classList.add('organizer');
  draw();
}
