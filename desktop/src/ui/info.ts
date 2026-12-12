// Document Info (the reader's More menu): the file's name, place, size and dates, the page count and the size of page
// 1, the app that made it, and the document's Title, Author, Subject and Keywords, which can be changed when the
// document can be. Done applies the change as one edit (saved with Save, taken back with Undo).
import { button, dialog, formatSize, h } from './dom.ts';
import type { DocumentInfo, EditableInfo } from '../core/info.ts';

export type InfoDetails = {
  file: string;
  size: number;
  modifiedOnDisk: number | null;
  pages: number;
  firstPage: { width: number; height: number } | undefined;
  info: DocumentInfo;
};

const round = (n: number, places: number) => String(Number(n.toFixed(places)));

/** "8.5 × 11 in (216 × 279 mm)" for a page measured in points. */
export function pageSizeText(size: { width: number; height: number }): string {
  const inch = `${round(size.width / 72, 2)} × ${round(size.height / 72, 2)} in`;
  const mm = `${Math.round((size.width / 72) * 25.4)} × ${Math.round((size.height / 72) * 25.4)} mm`;
  return `${inch} (${mm})`;
}

function dateText(date: Date | number | null): string {
  if (date === null) return '—';
  return new Date(date).toLocaleString(undefined, { year: 'numeric', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
}

/** Resolves the four editable fields when Done is chosen (whether or not they changed), or null. */
export function infoSheet(details: InfoDetails, editable: boolean): Promise<EditableInfo | null> {
  return new Promise((resolve) => {
    let answer: EditableInfo | null = null;
    const { info } = details;
    const row = (label: string, value: string) => h('div.info-row', h('span', label), h('span.info-value', { title: value }, value || '—'));
    const field = (label: string, value: string) =>
      h('input', { type: 'text', value, 'aria-label': label, placeholder: editable ? 'None' : '', disabled: !editable, autocomplete: 'off', spellcheck: false });
    const inputs = { title: field('Title', info.title), author: field('Author', info.author), subject: field('Subject', info.subject), keywords: field('Keywords', info.keywords) };
    const edit = (label: string, input: HTMLInputElement) => h('label.info-row.editable', h('span', label), input);
    const name = details.file.replace(/^.*[\\/]/, '');
    const folder = details.file.slice(0, details.file.length - name.length).replace(/[\\/]$/, '');
    const done = () => {
      if (editable) answer = { title: inputs.title.value, author: inputs.author.value, subject: inputs.subject.value, keywords: inputs.keywords.value };
      d.close();
    };
    for (const input of Object.values(inputs)) {
      input.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') done();
      });
    }
    const d = dialog('Document Info', [
      h('div.info-group',
        edit('Title', inputs.title), edit('Author', inputs.author), edit('Subject', inputs.subject), edit('Keywords', inputs.keywords)),
      editable ? null : h('p.hint', 'This document can’t be changed, so its details can only be read.'),
      h('div.info-group',
        row('File name', name),
        row('Location', folder),
        row('File size', formatSize(details.size)),
        row('Pages', String(details.pages)),
        row('Page size', details.firstPage ? pageSizeText(details.firstPage) : ''),
        row('Created', dateText(info.created)),
        row('Modified', dateText(info.modified ?? details.modifiedOnDisk)),
        row('Creator', info.creator),
        row('Producer', info.producer)),
    ], editable ? [button('Cancel', () => d.close()), button('Done', done, 'primary')] : [button('Done', () => d.close(), 'primary')],
    { onClose: () => resolve(answer) });
    d.el.classList.add('document-info');
  });
}
