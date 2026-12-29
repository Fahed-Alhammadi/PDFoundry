// Document Info: what the document says about itself (its Info dictionary). Title, Author, Subject and Keywords can
// be changed; an empty one is removed. The same facts in the XMP metadata follow (xmp.ts). Every other key, and the rest
// of the metadata, is kept as it is.
import { PDFDict, PDFHexString, PDFName, PDFString } from '@cantoo/pdf-lib';
import type { PDFDocument } from '@cantoo/pdf-lib';
import { changeMetadata, open, save } from './pdf.ts';
import { updateXmp } from './xmp.ts';

export type EditableInfo = { title: string; author: string; subject: string; keywords: string };
export type DocumentInfo = EditableInfo & { creator: string; producer: string; created: Date | null; modified: Date | null };

const KEYS: Record<keyof EditableInfo, string> = { title: 'Title', author: 'Author', subject: 'Subject', keywords: 'Keywords' };

/** The Info dictionary, or null when the document has none. */
function infoDict(doc: PDFDocument): PDFDict | null {
  const ref = doc.context.trailerInfo.Info;
  const dict = ref ? doc.context.lookup(ref) : undefined;
  return dict instanceof PDFDict ? dict : null;
}

function text(dict: PDFDict | null, key: string): string {
  const value = dict?.lookup(PDFName.of(key));
  return value instanceof PDFString || value instanceof PDFHexString ? value.decodeText().trim() : '';
}

function date(dict: PDFDict | null, key: string): Date | null {
  const value = dict?.lookup(PDFName.of(key));
  if (!(value instanceof PDFString || value instanceof PDFHexString)) return null;
  try {
    const parsed = value instanceof PDFString ? value.decodeDate() : PDFString.of(value.decodeText()).decodeDate();
    return Number.isNaN(parsed.getTime()) ? null : parsed;
  } catch {
    return null;
  }
}

export async function documentInfo(bytes: Uint8Array): Promise<DocumentInfo> {
  const dict = infoDict(await open(bytes));
  return {
    title: text(dict, 'Title'), author: text(dict, 'Author'), subject: text(dict, 'Subject'), keywords: text(dict, 'Keywords'),
    creator: text(dict, 'Creator'), producer: text(dict, 'Producer'), created: date(dict, 'CreationDate'), modified: date(dict, 'ModDate'),
  };
}

/** Writes the four editable fields. Returns the same bytes when nothing changes (so it is no edit). */
export async function setDocumentInfo(bytes: Uint8Array, change: EditableInfo): Promise<Uint8Array> {
  const doc = await open(bytes);
  let dict = infoDict(doc);
  const wanted = (Object.keys(KEYS) as (keyof EditableInfo)[]).map((k) => [KEYS[k], (change[k] ?? '').replace(/[\r\n]+/g, ' ').trim()] as const);
  const before = Object.fromEntries(wanted.map(([key]) => [key, text(dict, key)]));
  if (wanted.every(([key, value]) => before[key] === value)) return bytes;
  if (!dict) {
    dict = doc.context.obj({}) as PDFDict;
    doc.context.trailerInfo.Info = doc.context.register(dict);
  }
  for (const [key, value] of wanted) {
    if (value) dict.set(PDFName.of(key), PDFHexString.fromText(value));
    else dict.delete(PDFName.of(key));
  }
  // Only what was changed: the metadata may say more than the Info dictionary (several authors, other languages).
  const changed = Object.fromEntries(wanted.flatMap(([key, value], i) => (before[key] === value ? [] : [[Object.keys(KEYS)[i], value]])));
  changeMetadata(doc, (xmp) => updateXmp(xmp, changed));
  return save(doc);
}
