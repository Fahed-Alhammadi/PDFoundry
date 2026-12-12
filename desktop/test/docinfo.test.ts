// Outline (Contents), document info and crop (spec 2026-12-12 §4, §5, §7): read the outline the way the window does
// (pdf.js), edit Title/Author/Subject/Keywords keeping every other key, and set the CropBox rotation-aware.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PDFDict, PDFDocument, PDFHexString, PDFName, PDFString, degrees } from '@cantoo/pdf-lib';
import { addOutline, readOutline } from '../src/core/outline.ts';
import { documentInfo, setDocumentInfo } from '../src/core/info.ts';
import * as pdf from '../src/core/pdf.ts';

async function pagesOf(sizes: [number, number][], rotations: number[] = []): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  sizes.forEach((size, i) => doc.addPage(size).setRotation(degrees(rotations[i] ?? 0)));
  return doc.save();
}

async function pdfjsDoc(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  return pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise;
}

test('the outline is read with its nesting and the page each entry goes to', async () => {
  const bytes = await addOutline(await pagesOf([[300, 400], [300, 400], [300, 400]]), [
    { title: 'Introduction', page: 0 },
    { title: 'Terms', page: 1, items: [{ title: 'Payment', page: 2 }, { title: 'نهاية', page: 2 }] },
  ]);
  const doc = await pdfjsDoc(bytes);
  const outline = await readOutline(doc);
  assert.deepEqual(outline, [
    { title: 'Introduction', page: 0, items: [] },
    { title: 'Terms', page: 1, items: [{ title: 'Payment', page: 2, items: [] }, { title: 'نهاية', page: 2, items: [] }] },
  ]);
  await doc.loadingTask.destroy();
});

test('a document without an outline has no Contents', async () => {
  const doc = await pdfjsDoc(await pagesOf([[300, 400]]));
  assert.deepEqual(await readOutline(doc), []);
  await doc.loadingTask.destroy();
});

test('Title, Author, Subject and Keywords round-trip; empty removes the key; other keys are kept', async () => {
  const made = await PDFDocument.create();
  made.addPage([300, 400]);
  made.setTitle('Old title');
  made.setAuthor('Someone');
  made.setProducer('Producer X');
  made.setCreator('Creator Y');
  made.setCreationDate(new Date('2024-01-02T03:04:05Z'));
  const info = made.context.lookup(made.context.trailerInfo.Info, PDFDict);
  info.set(PDFName.of('Custom'), PDFString.of('kept'));
  const xmp = made.context.stream('<x:xmpmeta>kept</x:xmpmeta>', { Type: 'Metadata', Subtype: 'XML' });
  made.catalog.set(PDFName.of('Metadata'), made.context.register(xmp));
  const bytes = await made.save();

  const before = await documentInfo(bytes);
  assert.equal(before.title, 'Old title');
  assert.equal(before.author, 'Someone');
  assert.equal(before.producer, 'Producer X');
  assert.equal(before.creator, 'Creator Y');
  assert.equal(before.created?.toISOString(), '2024-01-02T03:04:05.000Z');

  const edited = await setDocumentInfo(bytes, { title: 'عقد الإيجار', author: '', subject: 'Lease', keywords: 'rent, flat' });
  const after = await documentInfo(edited);
  assert.deepEqual([after.title, after.author, after.subject, after.keywords], ['عقد الإيجار', '', 'Lease', 'rent, flat']);
  assert.equal(after.producer, 'Producer X');
  const doc = await PDFDocument.load(edited, { updateMetadata: false });
  const dict = doc.context.lookup(doc.context.trailerInfo.Info, PDFDict);
  assert.equal(dict.has(PDFName.of('Author')), false, 'an empty field removes its key');
  assert.equal((dict.get(PDFName.of('Custom')) as PDFString | PDFHexString).decodeText(), 'kept');
  assert.ok(doc.catalog.get(PDFName.of('Metadata')), 'the XMP stream is kept');
  assert.equal(await setDocumentInfo(edited, { title: 'عقد الإيجار', author: '', subject: 'Lease', keywords: 'rent, flat' }), edited, 'no change, same bytes');
});

test('crop sets the CropBox in the page’s own coordinates on a rotated page, clamped to the MediaBox, and Reset puts it back', async () => {
  const bytes = await pagesOf([[400, 600], [400, 600]], [0, 90]);
  // The left half of the page as displayed. On the page turned 90° (shown 600 wide, 400 high) the displayed left
  // half is the bottom half of the unrotated page (y from 0 to 300).
  const cropped = await pdf.cropPages(bytes, [0, 1], { x: 0, y: 0, width: 0.5, height: 1 });
  const doc = await PDFDocument.load(cropped);
  assert.deepEqual(doc.getPage(0).getCropBox(), { x: 0, y: 0, width: 200, height: 600 });
  assert.deepEqual(doc.getPage(1).getCropBox(), { x: 0, y: 0, width: 400, height: 300 });
  // Cropping again works within what is shown now, and never past the MediaBox.
  const again = await PDFDocument.load(await pdf.cropPages(cropped, [0], { x: 0.5, y: 0.5, width: 0.6, height: 0.6 }));
  assert.deepEqual(again.getPage(0).getCropBox(), { x: 100, y: 0, width: 100, height: 300 });
  const reset = await PDFDocument.load(await pdf.resetCrop(cropped, [0, 1]));
  for (const i of [0, 1]) assert.deepEqual(reset.getPage(i).getCropBox(), reset.getPage(i).getMediaBox());
  await assert.rejects(pdf.cropPages(bytes, [0], { x: 0, y: 0, width: 0.001, height: 0.001 }), /too small/);
  await assert.rejects(pdf.cropPages(bytes, [5], { x: 0, y: 0, width: 0.5, height: 0.5 }), /no page 6/);
});
