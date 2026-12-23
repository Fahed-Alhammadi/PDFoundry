// Crop (the page organizer): a preview of the page with a rectangle to drag (inside to move it, a corner to resize
// it), applied to this page, every page or a range. The CropBox is set in each page's own coordinates (crop works on
// the page as it is shown, turned or not); Reset Crop shows the whole page again. Nothing is removed from the file.
import { button, dialog, h } from './dom.ts';
import { renderPage } from './pdfview.ts';
import type { PDFDocumentProxy, Size } from './pdfview.ts';
import { parseRanges } from '../core/ranges.ts';
import type { PageRect } from '../core/geometry.ts';

export const CROP_NOTE = 'Cropping hides the edges; the content is still in the file. Use Redact to remove content.';

/** The rectangle can't be made smaller than this share of the page, either way. */
const MIN = 0.05;

export type CropChoice = { rect: PageRect; pages: number[] } | { reset: true; pages: number[] };

/** `rect` with one corner (nw, ne, sw, se) moved by (dx, dy), kept on the page and at least MIN big. */
export function dragCorner(rect: PageRect, corner: string, dx: number, dy: number): PageRect {
  let left = rect.x, top = rect.y, right = rect.x + rect.width, bottom = rect.y + rect.height;
  if (corner.includes('w')) left = Math.min(right - MIN, Math.max(0, left + dx));
  else right = Math.max(left + MIN, Math.min(1, right + dx));
  if (corner.includes('n')) top = Math.min(bottom - MIN, Math.max(0, top + dy));
  else bottom = Math.max(top + MIN, Math.min(1, bottom + dy));
  return { x: left, y: top, width: right - left, height: bottom - top };
}

/** `rect` moved by (dx, dy), kept on the page. */
export function dragRect(rect: PageRect, dx: number, dy: number): PageRect {
  return { ...rect, x: Math.min(1 - rect.width, Math.max(0, rect.x + dx)), y: Math.min(1 - rect.height, Math.max(0, rect.y + dy)) };
}

/** The crop sheet for the selected pages of `doc` (the first one is shown). Resolves what to do, or null when cancelled. */
export function cropSheet(doc: PDFDocumentProxy, selected: number[], sizes: Size[]): Promise<CropChoice | null> {
  const [index] = selected;
  const several = selected.length > 1;
  return new Promise((resolve) => {
    let answer: CropChoice | null = null;
    let rect: PageRect = { x: 0.05, y: 0.05, width: 0.9, height: 0.9 };
    const size = sizes[index];
    const width = Math.min(300, (360 * size.width) / size.height);
    const canvas = h('canvas.crop-sheet');
    void renderPage(doc, index, canvas, width, 2).then((t) => t.promise).catch(() => {});
    const box = h('div.crop-box', { 'aria-label': 'Crop rectangle' },
      ...['nw', 'ne', 'sw', 'se'].map((corner) => h('span.corner', { class: corner, dataset: { corner } })));
    const preview = h('div.crop-preview', canvas, box);
    preview.style.width = `${Math.round(width)}px`;
    preview.style.height = `${Math.round((width * size.height) / size.width)}px`;
    const place = () => {
      box.style.left = `${rect.x * 100}%`;
      box.style.top = `${rect.y * 100}%`;
      box.style.width = `${rect.width * 100}%`;
      box.style.height = `${rect.height * 100}%`;
    };
    place();
    box.addEventListener('pointerdown', (e) => {
      e.preventDefault();
      const corner = (e.target as HTMLElement).dataset.corner ?? '';
      const start = { x: e.clientX, y: e.clientY, rect };
      const area = preview.getBoundingClientRect();
      try {
        box.setPointerCapture(e.pointerId);
      } catch {
        // a pointer the system doesn't know (the self-test's)
      }
      const move = (m: PointerEvent) => {
        const dx = (m.clientX - start.x) / area.width;
        const dy = (m.clientY - start.y) / area.height;
        rect = corner ? dragCorner(start.rect, corner, dx, dy) : dragRect(start.rect, dx, dy);
        place();
      };
      const up = () => {
        box.removeEventListener('pointermove', move);
        box.removeEventListener('pointerup', up);
        box.removeEventListener('pointercancel', up);
      };
      box.addEventListener('pointermove', move);
      box.addEventListener('pointerup', up);
      box.addEventListener('pointercancel', up);
    });

    // Which pages: the selected ones, this one, all, or a range typed like Split's.
    const scope = (value: string, label: string, checked = false) =>
      h('input', { type: 'radio', name: 'crop-scope', value, checked, 'aria-label': label });
    const selectedPages = scope('selected', `Selected pages (${selected.length})`, several);
    const thisPage = scope('this', 'This page', !several);
    const allPages = scope('all', 'All pages');
    const someRange = scope('range', 'Pages');
    const range = h('input', { type: 'text', placeholder: 'e.g. 1-3, 5', 'aria-label': 'Page range', value: `${index + 1}` });
    const status = h('p.split-status', { role: 'status' });
    const chosen = (): number[] | string => {
      if (allPages.checked) return sizes.map((_, i) => i);
      if (selectedPages.checked) return selected;
      if (!someRange.checked) return [index];
      const parsed = parseRanges(range.value, sizes.length);
      return 'error' in parsed ? parsed.error : [...new Set(parsed.parts.flat())].sort((a, b) => a - b);
    };
    const crop = button('Crop', () => finish(false), 'primary');
    const reset = button('Reset Crop', () => finish(true));
    const update = () => {
      range.disabled = !someRange.checked;
      const pages = chosen();
      status.textContent = typeof pages === 'string' ? pages : '';
      status.classList.toggle('error', typeof pages === 'string');
      crop.disabled = reset.disabled = typeof pages === 'string';
    };
    const finish = (isReset: boolean) => {
      const pages = chosen();
      if (typeof pages === 'string') return;
      answer = isReset ? { reset: true, pages } : { rect, pages };
      d.close();
    };
    for (const input of [selectedPages, thisPage, allPages, someRange]) input.addEventListener('change', update);
    range.addEventListener('input', update);
    const option = (input: HTMLInputElement, label: string, extra?: HTMLElement) => h('label.split-option', input, h('span', label), extra ?? h('span'));
    const d = dialog(several ? `Crop ${selected.length} pages` : `Crop page ${index + 1}`, [
      h('div.crop-layout',
        preview,
        h('div.crop-fields',
          h('div.split-options', several ? option(selectedPages, `Selected pages (${selected.length})`) : null, option(thisPage, several ? `Only page ${index + 1}` : 'This page'), option(allPages, 'All pages'), option(someRange, 'Pages', range)),
          status,
          h('p.hint', CROP_NOTE))),
    ], [reset, h('span.spacer'), button('Cancel', () => d.close()), crop], { wide: true, onClose: () => resolve(answer) });
    d.el.classList.add('crop');
    update();
  });
}
