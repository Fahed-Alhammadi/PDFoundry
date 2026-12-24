// A PDF's outline (its table of contents), for the reader's Contents. Read-only: PDFoundry never edits it.
// `readOutline` takes a pdf.js document (the window's, or pdf.js in the tests), so the entries and their pages are
// exactly what the reader shows. `addOutline` writes one; only the tests and the self-test use it.
import { PDFDocument, PDFHexString, PDFName, PDFNumber } from '@cantoo/pdf-lib';
import type { PDFDict, PDFRef } from '@cantoo/pdf-lib';

/** An outline entry: its title, the page it goes to (0-based; null when it goes nowhere in this file) and its children. */
export type OutlineEntry = { title: string; page: number | null; items: OutlineEntry[] };

type RawEntry = { title: string; dest: string | unknown[] | null; items: RawEntry[] };
/** What finding a destination's page needs of a pdf.js document. */
export type DestinationSource = {
  getDestination(id: string): Promise<unknown[] | null>;
  getPageIndex(ref: { num: number; gen: number }): Promise<number>;
};
/** What `readOutline` needs of it. */
export type OutlineSource = DestinationSource & { getOutline(): Promise<RawEntry[] | null> };

/** The page (0-based) a destination goes to, with the destination itself (a named one looked up). Null when it goes nowhere in this file. */
export async function findDestination(doc: DestinationSource, dest: string | unknown[] | null): Promise<{ page: number; dest: unknown[] } | null> {
  try {
    const explicit = typeof dest === 'string' ? await doc.getDestination(dest) : dest;
    if (!Array.isArray(explicit)) return null;
    const target = explicit[0];
    if (Number.isInteger(target)) return { page: target as number, dest: explicit }; // some files give the page number itself
    if (target && typeof target === 'object' && 'num' in target) return { page: await doc.getPageIndex(target as { num: number; gen: number }), dest: explicit };
  } catch {
    // a destination that does not resolve
  }
  return null;
}

/** Deeper than this is not shown (a broken file could nest forever). */
const MAX_DEPTH = 12;

export async function readOutline(doc: OutlineSource): Promise<OutlineEntry[]> {
  let raw: RawEntry[] | null = null;
  try {
    raw = await doc.getOutline();
  } catch {
    return [];
  }
  const walk = async (entries: RawEntry[], depth: number): Promise<OutlineEntry[]> =>
    Promise.all(entries.map(async (e) => ({
      title: (e.title ?? '').replace(/\s+/g, ' ').trim() || 'Untitled',
      page: (await findDestination(doc, e.dest))?.page ?? null,
      items: depth < MAX_DEPTH && Array.isArray(e.items) ? await walk(e.items, depth + 1) : [],
    })));
  return Array.isArray(raw) ? walk(raw, 0) : [];
}

/** For the tests and the self-test: writes an outline whose entries go to the given pages (0-based). */
export type NewEntry = { title: string; page: number; items?: NewEntry[] };

export async function addOutline(bytes: Uint8Array, entries: NewEntry[]): Promise<Uint8Array> {
  const doc = await PDFDocument.load(bytes, { updateMetadata: false });
  const context = doc.context;
  const root = context.obj({ Type: 'Outlines' }) as PDFDict;
  const rootRef = context.register(root);
  const build = (list: NewEntry[], parentRef: PDFRef, parent: PDFDict): number => {
    const refs = list.map(() => context.nextRef());
    let total = 0;
    list.forEach((entry, i) => {
      const dict = context.obj({}) as PDFDict;
      dict.set(PDFName.of('Title'), PDFHexString.fromText(entry.title));
      dict.set(PDFName.of('Parent'), parentRef);
      dict.set(PDFName.of('Dest'), context.obj([doc.getPage(entry.page).ref, PDFName.of('Fit')]));
      if (i > 0) dict.set(PDFName.of('Prev'), refs[i - 1]);
      if (i < list.length - 1) dict.set(PDFName.of('Next'), refs[i + 1]);
      if (entry.items?.length) {
        const count = build(entry.items, refs[i], dict);
        dict.set(PDFName.of('Count'), PDFNumber.of(count));
        total += count;
      }
      context.assign(refs[i], dict);
      total += 1;
    });
    if (refs.length) {
      parent.set(PDFName.of('First'), refs[0]);
      parent.set(PDFName.of('Last'), refs[refs.length - 1]);
    }
    return total;
  };
  root.set(PDFName.of('Count'), PDFNumber.of(build(entries, rootRef, root)));
  doc.catalog.set(PDFName.of('Outlines'), rootRef);
  return doc.save({ useObjectStreams: true, updateFieldAppearances: false });
}
