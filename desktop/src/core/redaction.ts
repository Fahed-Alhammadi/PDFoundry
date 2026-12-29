// Redaction (Markup › Redact): what is under the boxes is removed for good. The window draws each redacted page as it
// is shown (its content, marks and form fields) at 300 dpi with the boxes painted solid black, as a PNG; here that
// picture becomes the page's only content.
//
// The document is written anew from what the other pages need (pagecopy.ts), and a redacted page comes along empty.
// So nothing of it is left: not its drawing, not the pictures it named in a resource list shared with other pages, no
// annotation, form field, layer or tagged text. What points to the page (links, bookmarks) still does, but a
// bookmark to it is called "Page 5" now, because titles repeat what is on the page. The hidden XMP metadata goes too;
// the title and author in Document Info stay, where the user can see and change them.
import { PDFDocument, PDFName, degrees, drawImage, popGraphicsState, pushGraphicsState } from '@cantoo/pdf-lib';
import type { PDFPage } from '@cantoo/pdf-lib';
import { placement } from './geometry.ts';
import { Source, copyPages } from './pagecopy.ts';
import { PdfError, check, open, save } from './pdf.ts';

/**
 * Replaces each page in `pages` (index → PNG of the page as displayed, boxes painted black) with its picture.
 * Page size, rotation and position stay. Returns the whole file written again.
 */
export async function redact(bytes: Uint8Array, pages: Map<number, Uint8Array>): Promise<Uint8Array> {
  if (!pages.size) throw new PdfError('There is nothing to redact.');
  const doc = await open(bytes);
  check(doc, [...pages.keys()]);
  doc.catalog.delete(PDFName.of('Metadata'));
  const out = await PDFDocument.create({ updateMetadata: false });
  copyPages(new Source(doc), out, doc.getPageIndices(), 'delete', [...pages.keys()]);
  for (const [index, png] of pages) await fill(out, out.getPage(index), png);
  return save(out);
}

/** Makes the picture the only thing on the empty page. */
async function fill(doc: PDFDocument, page: PDFPage, png: Uint8Array): Promise<void> {
  const image = await doc.embedPng(png);
  const at = placement(page, { x: 0, y: 0, width: 1, height: 1 });
  const content = doc.context.contentStream([
    pushGraphicsState(),
    ...drawImage('Page', { x: at.x, y: at.y, width: at.width, height: at.height, rotate: degrees(at.angle), xSkew: degrees(0), ySkew: degrees(0) }),
    popGraphicsState(),
  ]);
  page.node.set(PDFName.of('Contents'), doc.context.register(content));
  page.node.set(PDFName.of('Resources'), doc.context.obj({ XObject: { Page: image.ref } }));
}
