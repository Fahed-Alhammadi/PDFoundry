// Pages as whole pages: copying some of them into another document (Extract, Split, Merge, Delete), putting a copy
// of one beside it (Duplicate), and moving one. pdf-lib's own copyPages follows every reference, so a page with a
// link brought the page it points to along, and the form and the outline stayed behind.
//
// Here a page that is not wanted is never followed, whatever points to it: a link, the outline, a named destination,
// an annotation's /P, a form field with boxes on several pages. What pointed only there is left out too (a link, an
// outline entry with its title, a field with its value), and so are pictures and drawings that a resource list
// shared by several pages names for the pages left out. The tagged structure is left out whole:
// its texts (/ActualText, /Alt) repeat what is on the pages, and it cannot be cut apart safely.
//
// Redaction uses the same: a page to be emptied stays, with its boxes and everything that points to it, but what was
// on it is left out like a page that is not wanted.
import { PDFArray, PDFBool, PDFDict, PDFDocument, PDFHexString, PDFName, PDFNumber, PDFPage, PDFPageLeaf, PDFRawStream, PDFRef, PDFStream, PDFString, decodePDFRawStream } from '@cantoo/pdf-lib';
import type { PDFObject } from '@cantoo/pdf-lib';

const N = (name: string) => PDFName.of(name);

/** What a page may take from the page tree above it. */
const INHERITED = ['Resources', 'MediaBox', 'CropBox', 'Rotate'].map(N);
/** Left out of pages, annotations and drawings: ties to the tagged structure, and other apps' private copies. */
const NEVER = new Set(['StructParent', 'StructParents', 'PieceInfo'].map(N));
/** The kinds of resources that can show something of a page. */
const DRAWINGS = ['XObject', 'Pattern', 'Properties'].map(N);

/**
 * Do the keys of this dictionary have the meaning PDF gives them? In a list of a button's states, of fonts or of
 * drawings they are names the file chose: a radio button for South Dakota has the state /SD.
 */
function hasOwnKeys(dict: PDFDict, ofStream = false): boolean {
  return ofStream || ['Type', 'Subtype'].some((key) => dict.lookup(N(key)) instanceof PDFName);
}

/** Is this entry never copied? */
function leftOut(dict: PDFDict, key: PDFName, ofStream = false): boolean {
  // Where a "go to" action leads in the tagged structure.
  if (key === N('SD')) return dict.lookup(N('S')) === N('GoTo');
  return NEVER.has(key) && hasOwnKeys(dict, ofStream);
}

function text(value: PDFObject | undefined): string | null {
  return value instanceof PDFString || value instanceof PDFHexString ? value.decodeText() : null;
}

/** An outline entry as it stands in the source: `dest` is where it goes, when it goes somewhere in the document. */
type Entry = { dict: PDFDict; dest: PDFObject | undefined; items: Entry[] };
/** `emptied`: the place of the page it goes to when that page's content is left out, else -1. */
type KeptEntry = { dict: PDFDict; dest: PDFArray | null; items: KeptEntry[]; emptied: number };

/** A document pages are copied from, read once however many copies are made (Split makes one per part). */
export class Source {
  readonly doc: PDFDocument;
  /** Every page object in the file, also those no longer in the page tree. */
  readonly leaves: [PDFRef, PDFPageLeaf][] = [];
  /** Every other object that says which page it is on (/P): annotations and form widgets. */
  readonly placed: [PDFRef, PDFRef][] = [];
  /** Named destinations, in the order of the file. */
  readonly named: [PDFObject, PDFObject][] = [];
  /** Named destinations in the way of PDF 1.1: a dictionary of the catalog. */
  readonly oldNamed: PDFDict | undefined;
  readonly outline: Entry[];
  private readonly byName = new Map<string, PDFObject>();

  constructor(doc: PDFDocument) {
    this.doc = doc;
    adoptFields(doc);
    for (const [ref, object] of doc.context.enumerateIndirectObjects()) {
      if (object instanceof PDFPageLeaf) this.leaves.push([ref, object]);
      else if (object instanceof PDFDict) {
        const page = object.get(N('P'));
        if (page instanceof PDFRef) this.placed.push([ref, page]);
      }
    }
    this.oldNamed = this.dict(doc.catalog.get(N('Dests')));
    this.readNames(this.dict(this.dict(doc.catalog.get(N('Names')))?.get(N('Dests'))), new Set());
    for (const [key, value] of this.named) this.byName.set(text(key)!, value);
    this.outline = this.readEntries(this.dict(doc.catalog.get(N('Outlines')))?.get(N('First')), new Set());
  }

  lookup(value: PDFObject | undefined): PDFObject | undefined {
    return this.doc.context.lookup(value);
  }

  dict(value: PDFObject | undefined): PDFDict | undefined {
    const found = this.lookup(value);
    return found instanceof PDFDict ? found : undefined;
  }

  list(value: PDFObject | undefined): PDFObject[] {
    const found = this.lookup(value);
    return found instanceof PDFArray ? found.asArray() : [];
  }

  /** Where a dictionary leads inside the document: its /Dest, or its action when that is "go to". */
  destinationOf(dict: PDFDict): PDFObject | undefined {
    const action = this.dict(dict.get(N('A')));
    return dict.get(N('Dest')) ?? (action?.lookup(N('S')) === N('GoTo') ? action.get(N('D')) : undefined);
  }

  /** The page a destination names (by itself or by its name) and how it is shown there. */
  resolve(dest: PDFObject): { page: PDFRef; view: PDFObject[] } | null {
    let found = this.lookup(dest);
    if (found instanceof PDFName) found = this.lookup(this.oldNamed?.get(found));
    else if (text(found) !== null) found = this.lookup(this.byName.get(text(found)!));
    if (found instanceof PDFDict) found = this.lookup(found.get(N('D')));
    if (!(found instanceof PDFArray) || !found.size()) return null;
    const [first, ...view] = found.asArray();
    // Some files give the page's number instead of the page.
    const page = first instanceof PDFNumber ? this.doc.getPages()[first.asNumber()]?.ref : first;
    return page instanceof PDFRef ? { page, view } : null;
  }

  private readNames(node: PDFDict | undefined, seen: Set<PDFDict>): void {
    if (!node || seen.has(node)) return;
    seen.add(node);
    const names = this.list(node.get(N('Names')));
    for (let i = 0; i + 1 < names.length; i += 2) {
      const key = this.lookup(names[i]);
      if (key && text(key) !== null) this.named.push([key, names[i + 1]]);
    }
    for (const kid of this.list(node.get(N('Kids')))) this.readNames(this.dict(kid), seen);
  }

  private readEntries(first: PDFObject | undefined, seen: Set<PDFDict>): Entry[] {
    const out: Entry[] = [];
    for (let dict = this.dict(first); dict && !seen.has(dict); dict = this.dict(dict.get(N('Next')))) {
      seen.add(dict);
      out.push({ dict, dest: this.destinationOf(dict), items: this.readEntries(dict.get(N('First')), seen) });
    }
    return out;
  }
}

/**
 * `part`: a new document of some pages (Extract, Split). `merge`: all pages, after what is already in the target.
 * `delete`: the same document without some pages, so everything else that belongs to the document comes along.
 */
export type CopyMode = 'part' | 'merge' | 'delete';

/**
 * Copies `pages` (0-based, in this order) of `source` to the end of `out`, with their form fields and outline. Those
 * also in `emptied` come as blank pages of the same size and rotation (see `redact`).
 */
export function copyPages(source: Source, out: PDFDocument, pages: number[], mode: CopyMode, emptied: number[] = []): void {
  new Copier(source, out, pages, mode, emptied).run();
}

/** What an emptied page keeps of its own dictionary: its boxes and its rotation. */
const FRAME = new Set(['Type', 'MediaBox', 'CropBox', 'BleedBox', 'TrimBox', 'ArtBox', 'Rotate', 'UserUnit'].map(N));

class Copier {
  private readonly source: Source;
  private readonly out: PDFDocument;
  private readonly mode: CopyMode;
  private readonly pages: PDFPage[];
  /** Pages of `pages` whose content is left out. */
  private readonly emptied: Set<PDFObject>;
  /** Pages, annotations and fields that must not be followed. */
  private readonly gone = new Set<PDFObject>();
  /** Drawings the pages left out name in their resources. */
  private readonly goneDrawings = new Set<PDFObject>();
  private readonly keptAnnots = new Set<PDFObject>();
  private readonly pageRefs = new Map<PDFRef, PDFRef>();
  private readonly refs = new Map<PDFRef, PDFRef>();
  private readonly queue: [PDFRef, PDFObject][] = [];
  /** Signed signature fields that keep their picture but are no longer a signature. */
  private readonly unsigned = new Set<PDFDict>();

  constructor(source: Source, out: PDFDocument, pages: number[], mode: CopyMode, emptied: number[]) {
    this.source = source;
    this.out = out;
    this.mode = mode;
    this.pages = pages.map((i) => source.doc.getPages()[i]);
    this.emptied = new Set(emptied.map((i) => source.doc.getPages()[i].ref));
  }

  run(): void {
    const { source, out } = this;
    this.markGone();
    const fields = this.liveFields();
    const tree = out.catalog.Pages();
    const parent = out.catalog.get(N('Pages'))!;
    for (const page of this.pages) this.pageRefs.set(page.ref, out.context.nextRef());
    const annots = this.pages.map((page) => {
      const ref = this.pageRefs.get(page.ref)!;
      const { leaf, annots: list } = this.page(page);
      leaf.set(N('Parent'), parent);
      out.context.assign(ref, leaf);
      tree.Kids().push(ref);
      return { ref, list };
    });
    tree.set(N('Count'), PDFNumber.of(tree.Kids().size()));
    const copied = fields.map((field) => ({ field, ref: this.asRef(this.copy(field)) }));
    if (this.mode === 'delete') this.catalog();
    else if (this.mode === 'part') {
      for (const key of ['Lang', 'ViewerPreferences'].map(N)) this.put(out.catalog, key, source.doc.catalog.get(key));
    }
    if (this.mode === 'merge') this.layers();
    this.drain();
    for (const { ref, list } of annots) {
      for (const annot of list) (out.context.lookup(annot) as PDFDict).set(N('P'), ref);
    }
    this.form(copied);
    this.outline(this.keptEntries(source.outline));
    this.drain();
    if (this.mode !== 'merge') this.keptLayers();
  }

  /**
   * The layers the copied pages use, and which of them are off. The others are left out: their names, and the headings
   * they are listed under, can tell what was on the pages that are gone. After everything else is copied: only the
   * layers something led to have a copy by then.
   */
  private keptLayers(): void {
    const { source, out } = this;
    const theirs = source.dict(source.doc.catalog.get(N('OCProperties')));
    const groups = new Set(source.list(theirs?.get(N('OCGs'))));
    const isKept = (entry: PDFObject) => entry instanceof PDFRef && groups.has(entry) && this.refs.has(entry);
    const kept = [...groups].filter(isKept);
    if (!kept.length) return;
    /** A list without the other layers, also inside its lists; one with no layer left is dropped with its heading. */
    const only = (list: PDFObject[], depth = 0): PDFObject[] => {
      const found = list.flatMap((entry): PDFObject[] => {
        if (isKept(entry)) return [this.copy(entry)!];
        const value = source.lookup(entry);
        if (value instanceof PDFArray && depth < 50) {
          const inner = only(value.asArray(), depth + 1);
          return inner.length ? [out.context.obj(inner)] : [];
        }
        return depth && text(value) !== null ? [this.copy(value!)!] : [];
      });
      return found.some((entry) => text(entry) === null) ? found : [];
    };
    const shown = source.dict(theirs?.get(N('D')));
    const config = PDFDict.withContext(out.context);
    for (const key of ['BaseState', 'ListMode', 'Intent'].map(N)) this.put(config, key, shown?.get(key));
    for (const key of ['ON', 'OFF', 'Order', 'Locked', 'RBGroups'].map(N)) {
      const list = only(source.list(shown?.get(key)));
      if (list.length) config.set(key, out.context.obj(list));
    }
    const uses = source.list(shown?.get(N('AS'))).flatMap((entry) => {
      const use = source.dict(entry);
      const list = only(source.list(use?.get(N('OCGs'))));
      if (!use || !list.length) return [];
      const dict = PDFDict.withContext(out.context);
      for (const key of ['Event', 'Category'].map(N)) this.put(dict, key, use.get(key));
      dict.set(N('OCGs'), out.context.obj(list));
      return [dict];
    });
    if (uses.length) config.set(N('AS'), out.context.obj(uses));
    out.catalog.set(N('OCProperties'), out.context.obj({ OCGs: only(kept), D: config }));
  }

  /** The layers of a merged document are those of all its sources, so what was switched off stays off. */
  private layers(): void {
    const { source, out } = this;
    const theirs = source.dict(source.doc.catalog.get(N('OCProperties')));
    const groups = source.list(theirs?.get(N('OCGs')));
    if (!groups.length) return;
    const inside = (dict: PDFDict, key: string, create: () => PDFObject): PDFObject => {
      const there = dict.lookup(N(key));
      if (there) return there;
      const made = create();
      dict.set(N(key), made);
      return made;
    };
    const ours = inside(out.catalog, 'OCProperties', () => out.context.obj({})) as PDFDict;
    const config = inside(ours, 'D', () => out.context.obj({})) as PDFDict;
    const add = (dict: PDFDict, key: string, entries: PDFObject[]): void => {
      if (!entries.length) return;
      const list = inside(dict, key, () => out.context.obj([])) as PDFArray;
      for (const entry of entries) {
        const copy = this.copy(entry);
        if (copy) list.push(copy);
      }
    };
    const shown = source.dict(theirs?.get(N('D')));
    const on = new Set(source.list(shown?.get(N('ON'))));
    add(ours, 'OCGs', groups);
    // "All off but these" would count for the other sources too, so it becomes a list of those that are off.
    add(config, 'OFF', shown?.lookup(N('BaseState')) === N('OFF') ? groups.filter((g) => !on.has(g)) : source.list(shown?.get(N('OFF'))));
    for (const key of ['Order', 'Locked', 'AS', 'RBGroups']) add(config, key, source.list(shown?.get(N(key))));
  }

  // What is left out

  private markGone(): void {
    const { source, gone, emptied } = this;
    const whole = this.pages.filter((p) => !emptied.has(p.ref));
    const kept = new Set<PDFObject>(whole.map((p) => p.ref));
    for (const page of whole) for (const annot of source.list(page.node.get(N('Annots')))) this.keptAnnots.add(annot);
    const lists = new Set<PDFDict>(); // many files have one for all pages: each is read once
    for (const [ref, leaf] of source.leaves) {
      if (kept.has(ref)) continue;
      if (!emptied.has(ref)) gone.add(ref); // what points to an emptied page still does
      for (const annot of source.list(leaf.get(N('Annots')))) if (!this.keptAnnots.has(annot)) gone.add(annot);
      const resources = source.dict(leaf.getInheritableAttribute(N('Resources')));
      for (const kind of DRAWINGS) {
        const list = source.dict(resources?.get(kind));
        if (!list || lists.has(list)) continue;
        lists.add(list);
        for (const value of list.values()) this.goneDrawings.add(value);
      }
    }
    for (const [ref, page] of source.placed) if ((gone.has(page) || emptied.has(page)) && !this.keptAnnots.has(ref)) gone.add(ref);
  }

  /** The form's top fields that still have a box on a page. The others, at any depth, are marked as gone. */
  private liveFields(): PDFObject[] {
    const { source, gone } = this;
    const seen = new Set<PDFObject>();
    const alive = (entry: PDFObject): boolean => {
      if (gone.has(entry)) return false;
      const dict = source.dict(entry);
      if (!dict || seen.has(dict)) return false;
      seen.add(dict);
      const kids = source.list(dict.get(N('Kids')));
      // Every kid is looked at: the dead ones among them must be marked.
      const lives = kids.length ? kids.map(alive).some(Boolean) : this.mode !== 'part' || this.keptAnnots.has(entry);
      if (!lives) gone.add(entry);
      return lives;
    };
    const fields = source.list(source.dict(source.doc.catalog.get(N('AcroForm')))?.get(N('Fields'))).filter(alive);
    // Fields the form does not list can still be reached from a box on a page.
    for (const annot of this.keptAnnots) {
      const root = topField(source.doc, annot);
      if (root && root !== annot && !seen.has(source.dict(root)!)) alive(root);
    }
    if (this.mode === 'delete') return fields;
    return fields.filter((field) => {
      const dict = source.dict(field)!;
      const signed = dict.lookup(N('FT')) === N('Sig') && dict.has(N('V'));
      if (signed) this.unsigned.add(dict);
      return !signed;
    });
  }

  // Copying

  /** Undefined: it is gone, or there is nothing there. */
  private copy(value: PDFObject): PDFObject | undefined {
    if (this.gone.has(value)) return undefined;
    if (value instanceof PDFRef) {
      const known = this.pageRefs.get(value) ?? this.refs.get(value);
      if (known) return known;
      const target = this.source.lookup(value);
      if (!target || this.goesToGone(target)) return undefined;
      const ref = this.out.context.nextRef();
      this.refs.set(value, ref);
      this.queue.push([ref, target]); // not at once: long chains of references would nest too deep
      return ref;
    }
    if (value instanceof PDFDict) return this.goesToGone(value) ? undefined : this.copyDict(value);
    if (value instanceof PDFArray) {
      const array = PDFArray.withContext(this.out.context);
      for (const item of value.asArray()) {
        const copied = this.copy(item);
        if (copied) array.push(copied);
      }
      return array;
    }
    if (value instanceof PDFRawStream) return PDFRawStream.of(this.copyDict(value.dict, () => streamText(value)), value.contents);
    return value;
  }

  private copyDict(value: PDFDict, content?: () => string | null): PDFDict {
    const dict = PDFDict.withContext(this.out.context);
    const goTo = value.lookup(N('S')) === N('GoTo');
    for (const [key, entry] of value.entries()) {
      if (leftOut(value, key, !!content) || (key === N('V') && this.unsigned.has(value))) continue;
      if ((key === N('Dest') && hasOwnKeys(value)) || (goTo && key === N('D'))) {
        const dest = this.destination(entry);
        if (dest) dict.set(key, dest);
      } else if (content && key === N('Resources')) this.put(dict, key, this.resources(entry, content), false);
      else if (key === N('Opt')) this.put(dict, key, this.options(value, entry));
      else this.put(dict, key, entry);
    }
    return dict;
  }

  /** Radio buttons and checkboxes: the list of options goes button by button, so it is cut with them. */
  private options(field: PDFDict, value: PDFObject): PDFObject {
    const options = this.source.list(value);
    const kids = this.source.list(field.get(N('Kids')));
    if (!kids.length || kids.length !== options.length || !kids.some((kid) => this.gone.has(kid))) return value;
    if (field.lookup(N('FT')) !== N('Btn')) return value;
    return this.source.doc.context.obj(options.filter((_, i) => !this.gone.has(kids[i])));
  }

  private put(dict: PDFDict, key: PDFName, value: PDFObject | undefined, copy = true): void {
    const copied = value && copy ? this.copy(value) : value;
    if (copied) dict.set(key, copied);
  }

  private asRef(value: PDFObject | undefined): PDFRef | undefined {
    return !value || value instanceof PDFRef ? value : this.out.context.register(value);
  }

  private drain(): void {
    for (let next = this.queue.pop(); next; next = this.queue.pop()) {
      const copied = this.copy(next[1]);
      if (copied) this.out.context.assign(next[0], copied);
    }
  }

  private page(page: PDFPage): { leaf: PDFPageLeaf; annots: PDFObject[] } {
    const { source } = this;
    const leaf = PDFPageLeaf.fromMapWithContext(new Map(), this.out.context);
    const entries = new Map<PDFName, PDFObject>();
    for (const key of INHERITED) {
      const value = page.node.getInheritableAttribute(key);
      if (value) entries.set(key, value);
    }
    for (const [key, value] of page.node.entries()) entries.set(key, value);
    const annots: PDFObject[] = [];
    const emptied = this.emptied.has(page.ref);
    for (const [key, value] of entries) {
      if (emptied && !FRAME.has(key)) continue;
      // /B are article threads: chains through other pages.
      if (key === N('Parent') || key === N('B') || NEVER.has(key)) continue;
      if (key === N('Annots')) {
        for (const annot of source.list(value)) {
          const dict = source.dict(annot);
          const dest = dict && source.destinationOf(dict);
          if (!dict || (dest && dict.lookup(N('Subtype')) === N('Link') && !this.destination(dest))) continue;
          const copied = this.copy(annot);
          if (copied) annots.push(copied);
        }
        leaf.set(key, this.out.context.obj(annots));
      } else if (key === N('Resources')) this.put(leaf, key, this.resources(value, () => pageText(source, page)), false);
      else this.put(leaf, key, value);
    }
    return { leaf, annots };
  }

  /**
   * A resource list, without the drawings that only pages left out use: many files have one list for all pages.
   * `content` is what is drawn with it; null when it can't be read, and then the list stays whole.
   */
  private resources(value: PDFObject, content: () => string | null): PDFObject | undefined {
    const { source } = this;
    const list = source.dict(value);
    const kinds = list ? DRAWINGS.map((kind) => source.dict(list.get(kind))) : [];
    if (!kinds.some((kind) => kind?.values().some((v) => this.goneDrawings.has(v)))) return this.copy(value);
    const drawn = content();
    if (!list || drawn === null) return this.copy(value);
    const used = this.usedNames(drawn, kinds[0]);
    const out = PDFDict.withContext(this.out.context);
    for (const [key, entry] of list.entries()) {
      const drawings = DRAWINGS.includes(key) ? source.dict(entry) : undefined;
      if (!drawings) {
        this.put(out, key, entry);
        continue;
      }
      const kept = PDFDict.withContext(this.out.context);
      for (const [name, drawing] of drawings.entries()) if (used.has(name) || !this.goneDrawings.has(drawing)) this.put(kept, name, drawing);
      out.set(key, kept);
    }
    return out;
  }

  /** Every name drawing instructions use, also inside the forms they draw that have no resources of their own. */
  private usedNames(content: string, xobjects: PDFDict | undefined): Set<PDFName> {
    const used = new Set<PDFName>();
    const scan = (drawing: string) => {
      for (const [, name] of drawing.matchAll(/\/([^\s()<>[\]{}/%]+)/g)) {
        const key = PDFName.of(name);
        if (used.has(key)) continue;
        used.add(key);
        const form = this.source.lookup(xobjects?.get(key));
        if (form instanceof PDFRawStream && form.dict.lookup(N('Subtype')) === N('Form') && !form.dict.has(N('Resources'))) scan(streamText(form) ?? '');
      }
    };
    scan(content);
    return used;
  }

  // Destinations

  /** The destination in the new document, always with the page itself (never by name); null when its page is gone. */
  private destination(dest: PDFObject): PDFArray | null {
    const found = this.source.resolve(dest);
    const page = found && this.pageRefs.get(found.page);
    if (!page) return null;
    const array = PDFArray.withContext(this.out.context);
    array.push(page);
    for (const value of found.view) array.push(this.source.lookup(value) ?? value);
    return array;
  }

  /** A "go to" action whose page is gone. */
  private goesToGone(value: PDFObject): boolean {
    if (!(value instanceof PDFDict) || value.lookup(N('S')) !== N('GoTo')) return false;
    const dest = value.get(N('D'));
    return !dest || !this.destination(dest);
  }

  // The document's own things

  private catalog(): void {
    const { source, out } = this;
    const from = source.doc.catalog;
    const apart = new Set(['Type', 'Pages', 'AcroForm', 'Outlines', 'Dests', 'Names', 'OpenAction', 'StructTreeRoot', 'MarkInfo', 'Threads', 'OCProperties'].map(N));
    for (const [key, value] of from.entries()) if (!apart.has(key) && !NEVER.has(key)) this.put(out.catalog, key, value);
    const open = from.get(N('OpenAction'));
    if (open) this.put(out.catalog, N('OpenAction'), source.lookup(open) instanceof PDFArray ? this.destination(open) ?? undefined : this.copy(open), false);
    // Names other files or a web address may use to get to a place in this one.
    if (source.oldNamed) {
      const dests = PDFDict.withContext(out.context);
      for (const [name] of source.oldNamed.entries()) this.put(dests, name, this.destination(name) ?? undefined, false);
      out.catalog.set(N('Dests'), dests);
    }
    const names = PDFDict.withContext(out.context);
    for (const [key, value] of source.dict(from.get(N('Names')))?.entries() ?? []) if (key !== N('Dests')) this.put(names, key, value);
    const list = source.named.flatMap(([key, value]) => {
      const dest = this.destination(value);
      return dest ? [key, dest] : [];
    });
    if (list.length) names.set(N('Dests'), out.context.obj({ Names: list }));
    if (names.keys().length) out.catalog.set(N('Names'), names);
    const { Info, ID } = source.doc.context.trailerInfo;
    out.context.trailerInfo.Info = Info && this.copy(Info);
    out.context.trailerInfo.ID = ID && this.copy(ID);
    out.context.header = source.doc.context.header;
  }

  private form(fields: { field: PDFObject; ref: PDFRef | undefined }[]): void {
    const { source, out } = this;
    const from = source.dict(source.doc.catalog.get(N('AcroForm')));
    if (!from || (!fields.length && this.mode !== 'delete')) return;
    const form = out.catalog.getOrCreateAcroForm().dict;
    if (!form.has(N('Fields'))) form.set(N('Fields'), out.context.obj([]));
    const list = form.lookup(N('Fields'), PDFArray);
    const first = !list.size();
    const nameOf = (ref: PDFObject) => text(out.context.lookup(ref, PDFDict).lookup(N('T')));
    const before = new Set(list.asArray().map(nameOf));
    // A new name must not be one of this document's own fields either.
    const taken = new Set([...before, ...fields.flatMap(({ ref }) => (ref ? [nameOf(ref)] : []))]);
    for (const { ref } of fields) {
      if (!ref) continue;
      const field = out.context.lookup(ref, PDFDict);
      const name = text(field.lookup(N('T')));
      // Another document's field with the same name would become the same field, with one value for both.
      if (name !== null && before.has(name)) field.set(N('T'), PDFHexString.fromText(freeName(name, taken)));
      // The font and alignment a form gives its fields go to the fields, because another form may give others.
      for (const key of [N('DA'), N('Q')]) if (!first && !field.has(key)) this.put(field, key, from.get(key));
      list.push(ref);
    }
    for (const [key, value] of from.entries()) {
      // XFA repeats every field's value, also those of pages left out.
      if (['Fields', 'XFA', 'CO', 'DR'].map(N).includes(key) || (key === N('SigFlags') && this.mode !== 'delete')) continue;
      if (!form.has(key) || value === PDFBool.True) this.put(form, key, value);
    }
    const order = source.list(from.get(N('CO'))).flatMap((field) => this.copy(field) ?? []);
    if (order.length) form.set(N('CO'), out.context.obj([...(form.lookupMaybe(N('CO'), PDFArray)?.asArray() ?? []), ...order]));
    const defaults = source.dict(from.get(N('DR')));
    if (!defaults) return;
    if (!form.has(N('DR'))) form.set(N('DR'), out.context.obj({}));
    const resources = form.lookup(N('DR'), PDFDict);
    for (const [kind, value] of defaults.entries()) {
      const entries = source.dict(value);
      if (!entries) {
        if (!resources.has(kind)) this.put(resources, kind, value);
        continue;
      }
      if (!resources.has(kind)) resources.set(kind, out.context.obj({}));
      const target = resources.lookup(kind, PDFDict);
      for (const [name, entry] of entries.entries()) if (!target.has(name)) this.put(target, name, entry);
    }
  }

  /** The outline entries whose page is here. The entries under one that goes take its place. */
  private keptEntries(entries: Entry[]): KeptEntry[] {
    const { source } = this;
    return entries.flatMap(({ dict, dest, items }) => {
      const kept = this.keptEntries(items);
      const at = dest ? this.destination(dest) : null;
      if (!at && (dest || (this.mode === 'part' && !kept.length))) return kept;
      const page = dest && at ? source.resolve(dest)!.page : undefined;
      return [{ dict, dest: at, items: kept, emptied: page && this.emptied.has(page) ? this.pages.findIndex((p) => p.ref === page) : -1 }];
    });
  }

  /** Adds entries to the end of the new document's outline. */
  private outline(entries: KeptEntry[]): void {
    if (!entries.length) return;
    const { context, catalog } = this.out;
    if (!catalog.has(N('Outlines'))) catalog.set(N('Outlines'), context.register(context.obj({ Type: 'Outlines' })));
    const count = (dict: PDFDict) => dict.lookupMaybe(N('Count'), PDFNumber)?.asNumber() ?? 0;
    /** Returns how many entries show when `parent` is open. */
    const add = (list: KeptEntry[], parentRef: PDFRef): number => {
      const parent = context.lookup(parentRef, PDFDict);
      let shown = 0;
      let before = parent.get(N('Last')) as PDFRef | undefined;
      for (const { dict, dest, items, emptied } of list) {
        const entry = PDFDict.withContext(context);
        const ref = context.register(entry);
        for (const key of ['Title', 'C', 'F'].map(N)) this.put(entry, key, dict.get(key));
        // A title usually repeats a heading of the page it goes to.
        if (emptied >= 0) entry.set(N('Title'), PDFHexString.fromText(`Page ${emptied + 1}`));
        if (dest) entry.set(N('Dest'), dest);
        else this.put(entry, N('A'), dict.get(N('A')));
        entry.set(N('Parent'), parentRef);
        if (before) {
          entry.set(N('Prev'), before);
          context.lookup(before, PDFDict).set(N('Next'), ref);
        } else parent.set(N('First'), ref);
        parent.set(N('Last'), ref);
        before = ref;
        shown++;
        if (!items.length) continue;
        const below = add(items, ref);
        const open = count(dict) > 0;
        entry.set(N('Count'), PDFNumber.of(open ? below : -below));
        if (open) shown += below;
      }
      return shown;
    };
    const rootRef = catalog.get(N('Outlines')) as PDFRef;
    const root = context.lookup(rootRef, PDFDict);
    root.set(N('Count'), PDFNumber.of(count(root) + add(entries, rootRef)));
  }
}

function streamText(stream: PDFObject | undefined): string | null {
  try {
    return new TextDecoder('latin1').decode(decodePDFRawStream(stream as PDFRawStream).decode());
  } catch {
    return null;
  }
}

function pageText(source: Source, page: PDFPage): string | null {
  const contents = source.lookup(page.node.get(N('Contents')));
  if (!contents) return '';
  const parts = (contents instanceof PDFArray ? contents.asArray() : [contents]).map((part) => streamText(source.lookup(part)));
  return parts.includes(null) ? null : parts.join('\n');
}

/** "name (2)", or the next number that is free. Marked as taken. */
function freeName(name: string, taken: Set<string | null>): string {
  let n = 2;
  while (taken.has(`${name} (${n})`)) n++;
  taken.add(`${name} (${n})`);
  return `${name} (${n})`;
}

// Form fields and the boxes that show them (widgets). A field with one box is often one object with it.

/** What belongs to a field, not to its box, when the two are one object. */
const FIELD_KEYS = ['FT', 'T', 'TU', 'TM', 'Ff', 'V', 'DV', 'DA', 'Q', 'DS', 'RV', 'Opt', 'MaxLen', 'TI', 'I', 'Parent'].map(N);

function isWidget(dict: PDFDict | undefined): dict is PDFDict {
  return dict?.lookup(N('Subtype')) === N('Widget');
}

/** The field at the top of the tree a box belongs to: the box itself when the two are one. */
function topField(doc: PDFDocument, widget: PDFObject): PDFObject | null {
  let at = widget;
  for (let depth = 0; depth < 32; depth++) {
    const dict = doc.context.lookup(at);
    if (!(dict instanceof PDFDict)) return null;
    const parent = dict.get(N('Parent'));
    if (!(parent instanceof PDFRef) || !(doc.context.lookup(parent) instanceof PDFDict)) return at;
    at = parent;
  }
  return null;
}

/**
 * Puts fields that are on a page but not in the form back into it. Files changed by the desktop app up to version
 * 3.0.2 can have them: moving a page left the form with the box of the old page (what was typed later went there and was lost), and
 * merged or extracted files had no form at all. A name used by several such fields is left alone: they were separate
 * fields, and one form can't have both.
 */
export function adoptFields(doc: PDFDocument): void {
  const { context, catalog } = doc;
  const roots = new Set<PDFObject>();
  for (const page of doc.getPages()) {
    const annots = context.lookup(page.node.get(N('Annots')));
    for (const annot of annots instanceof PDFArray ? annots.asArray() : []) {
      const dict = context.lookup(annot);
      if (!(annot instanceof PDFRef) || !(dict instanceof PDFDict) || !isWidget(dict)) continue;
      const root = topField(doc, annot);
      if (root) roots.add(root);
    }
  }
  const nameOf = (field: PDFObject): string | null => {
    const dict = context.lookup(field);
    return dict instanceof PDFDict ? text(dict.lookup(N('T'))) : null;
  };
  const form = context.lookup(catalog.get(N('AcroForm')));
  const listed = form instanceof PDFDict ? context.lookup(form.get(N('Fields'))) : undefined;
  const fields = listed instanceof PDFArray ? listed.asArray() : [];
  const known = new Set(fields);
  const lost = new Map<string, PDFObject[]>();
  for (const root of roots) {
    const name = nameOf(root);
    if (name && !known.has(root)) lost.set(name, [...(lost.get(name) ?? []), root]);
  }
  for (const [name, found] of lost) {
    if (found.length > 1) continue;
    const at = fields.findIndex((field) => nameOf(field) === name);
    if (at >= 0 && roots.has(fields[at])) continue;
    const list = catalog.getOrCreateAcroForm().normalizedEntries().Fields;
    if (at >= 0) list.set(at, found[0]);
    else list.push(found[0]);
  }
}

// Within one document

/** Takes over what the page gets from the page tree, so it stays the same page wherever it is put. */
function settle(node: PDFPageLeaf): void {
  for (const key of INHERITED) {
    const value = node.getInheritableAttribute(key);
    if (value) node.set(key, value);
  }
  // Not given anywhere: said, so that nothing is taken from the new place.
  if (!node.has(N('Rotate'))) node.set(N('Rotate'), PDFNumber.of(0));
  if (!node.has(N('CropBox'))) node.set(N('CropBox'), node.get(N('MediaBox'))!);
  if (!node.has(N('Resources'))) node.set(N('Resources'), node.context.obj({}));
}

/** Moves the page itself, not a copy of it: links, the outline and form fields keep pointing to it. */
export function movePageWithin(doc: PDFDocument, from: number, to: number): void {
  const page = doc.getPage(from);
  settle(page.node);
  doc.removePage(from); // also deletes the page's object
  doc.context.assign(page.ref, page.node);
  doc.insertPage(to, page);
}

/** What a copied annotation shares with the original instead of getting its own. */
const SHARED = new Set(['Font', 'FontDescriptor', 'Page', 'Pages', 'OCG'].map(N));

/**
 * Puts a copy of a page right after it. Drawing and fonts are shared; annotations are copied whole, because each can
 * be changed or deleted by itself. A form field on it gets a second box: one field with one value, shown on both.
 */
export function duplicatePageWithin(doc: PDFDocument, index: number): void {
  const { context } = doc;
  const node = doc.getPage(index).node;
  settle(node);
  const leaf = node.clone(context);
  for (const key of [...NEVER, N('B')]) leaf.delete(key);
  // Lists that adding to a page changes in place are the copy's own.
  const contents = context.lookup(node.get(N('Contents')));
  if (contents instanceof PDFArray) leaf.set(N('Contents'), contents.clone(context));
  const resources = node.lookup(N('Resources'), PDFDict).clone(context);
  for (const [key, value] of resources.entries()) {
    const kind = context.lookup(value);
    if (kind instanceof PDFDict) resources.set(key, kind.clone(context));
  }
  leaf.set(N('Resources'), resources);
  const ref = context.register(leaf);

  const annots = context.lookup(node.get(N('Annots')));
  const originals = annots instanceof PDFArray ? annots.asArray() : [];
  const copies = new Map<PDFRef, PDFRef>();
  // The field a box belongs to is not copied with it.
  for (const annot of originals) {
    const dict = context.lookup(annot);
    const parent = dict instanceof PDFDict && isWidget(dict) ? dict.get(N('Parent')) : undefined;
    if (parent instanceof PDFRef) copies.set(parent, parent);
  }
  const copied = originals.map((annot) => copyWithin(doc, annot, copies));
  leaf.set(N('Annots'), context.obj(copied));
  originals.forEach((annot, i) => {
    const [from, to] = [context.lookup(annot), context.lookup(copied[i])];
    if (!(from instanceof PDFDict) || !(to instanceof PDFDict)) return;
    to.set(N('P'), ref);
    if (isWidget(from) && annot instanceof PDFRef) addBox(doc, annot, from, copied[i] as PDFRef, to);
  });
  doc.insertPage(index + 1, PDFPage.of(leaf, ref, doc));
}

function copyWithin(doc: PDFDocument, value: PDFObject, copies: Map<PDFRef, PDFRef>): PDFObject {
  const { context } = doc;
  if (value instanceof PDFRef) {
    const known = copies.get(value);
    if (known) return known;
    const target = context.lookup(value);
    const dict = target instanceof PDFStream ? target.dict : target;
    if (!target || (dict instanceof PDFDict && SHARED.has(dict.lookup(N('Type')) as PDFName))) return value;
    const ref = context.nextRef();
    copies.set(value, ref);
    context.assign(ref, copyWithin(doc, target, copies));
    return ref;
  }
  if (value instanceof PDFDict) return copyDictWithin(doc, value, copies);
  if (value instanceof PDFArray) return context.obj(value.asArray().map((item) => copyWithin(doc, item, copies)));
  if (value instanceof PDFRawStream) return PDFRawStream.of(copyDictWithin(doc, value.dict, copies, true), value.contents);
  return value;
}

function copyDictWithin(doc: PDFDocument, value: PDFDict, copies: Map<PDFRef, PDFRef>, ofStream = false): PDFDict {
  const dict = PDFDict.withContext(doc.context);
  for (const [key, entry] of value.entries()) if (!leftOut(value, key, ofStream)) dict.set(key, copyWithin(doc, entry, copies));
  return dict;
}

/** Checkboxes and radio buttons with a list of answers, one for each of their `boxes`: one more box stands for the same as box `at`. */
function addAnswer(field: PDFDict, at: number, boxes: number): void {
  const list = field.lookup(N('Opt'));
  const answers = list instanceof PDFArray ? list.asArray() : list ? [list] : [];
  if (at >= 0 && answers.length === boxes) field.set(N('Opt'), field.context.obj([...answers, answers[at]]));
}

/** Makes `copy` (the copied box) a second box of the field that `widget` shows. */
function addBox(doc: PDFDocument, widgetRef: PDFRef, widget: PDFDict, copyRef: PDFRef, copy: PDFDict): void {
  const { context, catalog } = doc;
  const form = context.lookup(catalog.get(N('AcroForm')));
  const fields = form instanceof PDFDict ? context.lookup(form.get(N('Fields'))) : undefined;
  if (!(form instanceof PDFDict) || !(fields instanceof PDFArray)) return;
  const parentRef = widget.get(N('Parent'));
  const parent = context.lookup(parentRef);
  const own = widget.has(N('T')); // the box and its field are one object
  if (!own && !(parent instanceof PDFDict)) return;

  const type = widget.lookup(N('FT')) ?? (parent instanceof PDFDict ? parent.lookup(N('FT')) : undefined);
  if (type === N('Sig')) {
    // A signature belongs to one place: the copy is a field of its own, not signed.
    const taken = new Set(fields.asArray().map((f) => text((context.lookup(f) as PDFDict | undefined)?.lookup(N('T')))));
    const name = text((own ? widget : (parent as PDFDict)).lookup(N('T'))) ?? 'Signature';
    copy.delete(N('V'));
    copy.delete(N('Parent'));
    copy.set(N('FT'), type);
    copy.set(N('T'), PDFHexString.fromText(freeName(name, taken)));
    fields.push(copyRef);
    return;
  }

  if (!own) {
    const kids = (parent as PDFDict).lookup(N('Kids'));
    if (!(kids instanceof PDFArray)) return;
    if (type === N('Btn')) addAnswer(parent as PDFDict, kids.asArray().indexOf(widgetRef), kids.size());
    kids.push(copyRef);
    return;
  }
  const siblings = parent instanceof PDFDict ? parent.lookup(N('Kids')) : fields;
  const at = siblings instanceof PDFArray ? siblings.asArray().indexOf(widgetRef) : -1;
  if (at < 0) return;
  const field = PDFDict.withContext(context);
  const fieldRef = context.register(field);
  for (const key of FIELD_KEYS) {
    const value = widget.get(key);
    if (value) field.set(key, value);
    widget.delete(key);
    copy.delete(key);
  }
  if (type === N('Btn')) addAnswer(field, 0, 1);
  field.set(N('Kids'), context.obj([widgetRef, copyRef]));
  widget.set(N('Parent'), fieldRef);
  copy.set(N('Parent'), fieldRef);
  (siblings as PDFArray).set(at, fieldRef);
  const order = form.lookup(N('CO'));
  if (order instanceof PDFArray) order.asArray().forEach((entry, i) => entry === widgetRef && order.set(i, fieldRef));
}
