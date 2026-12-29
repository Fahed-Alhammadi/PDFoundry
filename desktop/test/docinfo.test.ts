// Outline (Contents), document info and crop (spec 2026-12-12 §4, §5, §7): read the outline the way the window does
// (pdf.js), edit Title/Author/Subject/Keywords keeping every other key, and set the CropBox rotation-aware.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PDFDict, PDFDocument, PDFHexString, PDFName, PDFString, decodePDFRawStream, degrees } from '@cantoo/pdf-lib';
import type { PDFRawStream } from '@cantoo/pdf-lib';
import { addOutline, readOutline } from '../src/core/outline.ts';
import { documentInfo, setDocumentInfo } from '../src/core/info.ts';
import * as pdf from '../src/core/pdf.ts';

async function pagesOf(sizes: [number, number][], rotations: number[] = []): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  sizes.forEach((size, i) => doc.addPage(size).setRotation(degrees(rotations[i] ?? 0)));
  return doc.save();
}

/** The document's XMP metadata as text. */
function xmpOf(doc: PDFDocument): string {
  return new TextDecoder().decode(decodePDFRawStream(doc.catalog.lookup(PDFName.of('Metadata')) as PDFRawStream).decode());
}

const DC = 'http://purl.org/dc/elements/1.1/';
const PDF_NS = 'http://ns.adobe.com/pdf/1.3/';
const packet = (rdf: string) => `<?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>\n<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">${rdf}</rdf:RDF></x:xmpmeta>\n<?xpacket end="w"?>`;

/** A page with this XMP, and the same four facts in its Info dictionary. */
async function withXmp(xmp: string, info = { Title: 'Old title', Author: 'Old author', Subject: 'Old subject', Keywords: 'old, words' }): Promise<Uint8Array> {
  const doc = await PDFDocument.create({ updateMetadata: false });
  doc.addPage([300, 400]);
  doc.context.trailerInfo.Info = doc.context.register(doc.context.obj(Object.fromEntries(Object.entries(info).map(([key, value]) => [key, PDFHexString.fromText(value)]))));
  doc.catalog.set(PDFName.of('Metadata'), doc.context.register(doc.context.flateStream(new TextEncoder().encode(xmp), { Type: 'Metadata', Subtype: 'XML' })));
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
  assert.equal(xmpOf(doc), '<x:xmpmeta>kept</x:xmpmeta>', 'XMP without any facts stays as it is');
  assert.equal(await setDocumentInfo(edited, { title: 'عقد الإيجار', author: '', subject: 'Lease', keywords: 'rent, flat' }), edited, 'no change, same bytes');
});

test('the same facts in the XMP metadata follow, as elements or as attributes, and the rest of it stays', async () => {
  const elements = packet(`
<rdf:Description rdf:about="" xmlns:dc="${DC}" xmlns:pdf="${PDF_NS}" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/">
<dc:title><rdf:Alt><rdf:li xml:lang="x-default">Old title</rdf:li><rdf:li xml:lang="de">Alter Titel</rdf:li></rdf:Alt></dc:title>
<dc:creator><rdf:Seq><rdf:li>Old author</rdf:li></rdf:Seq></dc:creator>
<dc:description><rdf:Alt><rdf:li xml:lang="x-default">Old subject</rdf:li></rdf:Alt></dc:description>
<dc:subject><rdf:Bag><rdf:li>old</rdf:li><rdf:li>words</rdf:li></rdf:Bag></dc:subject>
<pdf:Keywords>old, words</pdf:Keywords><pdf:Producer>Someone’s writer</pdf:Producer>
<!-- <dc:title>a comment</dc:title> --><xmp:CreatorTool>A > writer</xmp:CreatorTool>
<xmpMM:Ingredients><rdf:Bag><rdf:li rdf:parseType="Resource"><dc:title>A part of it</dc:title></rdf:li></rdf:Bag></xmpMM:Ingredients>
</rdf:Description>`);
  const attributes = packet(`<rdf:Description rdf:about='' xmlns:d='${DC}' xmlns:p="${PDF_NS}" xmlns:xmp="http://ns.adobe.com/xap/1.0/" d:title='Old title' d:creator="Old author"
 d:description="Old subject" d:subject="old" p:Keywords="old, words" p:Producer="Someone’s writer" xmp:CreatorTool="A > writer"/>`);
  for (const [form, xmp] of Object.entries({ elements, attributes })) {
    const edited = await setDocumentInfo(await withXmp(xmp), { title: 'Tom & <Jerry>', author: '', subject: 'عقد', keywords: 'rent, flat' });
    const doc = await PDFDocument.load(edited, { updateMetadata: false });
    const now = xmpOf(doc);
    assert.doesNotMatch(now.replace(/<!--.*?-->/g, ''), /Old|Alter|[>"']old|>words/, form);
    assert.match(now, /<(dc|d):title><rdf:Alt><rdf:li xml:lang="x-default">Tom &amp; &lt;Jerry&gt;<\/rdf:li><\/rdf:Alt><\/\1:title>/, form);
    assert.match(now, /:description><rdf:Alt><rdf:li xml:lang="x-default">عقد<\/rdf:li><\/rdf:Alt></, form);
    assert.match(now, /:Keywords>rent, flat</, form);
    assert.match(now, /:subject><rdf:Bag><rdf:li>rent<\/rdf:li><rdf:li>flat<\/rdf:li><\/rdf:Bag></, form);
    assert.doesNotMatch(now, /creator/, form);
    assert.match(now, /Someone’s writer/, form);
    assert.match(now, /A > writer/, form);
    assert.match(now, /^<\?xpacket begin="\uFEFF"/, form);
    if (form === 'elements') assert.match(now, /<!-- <dc:title>a comment<\/dc:title> -->[\s\S]*<dc:title>A part of it<\/dc:title>/);
    // pdf.js reads it as the same facts (it is still well-formed).
    const read = await pdfjsDoc(edited);
    const { metadata } = (await read.getMetadata()) as unknown as { metadata: { get(name: string): unknown } };
    assert.equal(metadata.get('dc:title') ?? metadata.get('d:title'), 'Tom & <Jerry>', form);
    await read.loadingTask.destroy();
  }
});

test('a fact the XMP did not have is added, one that is not changed is not touched, and XMP that can’t be read stays', async () => {
  const change = { title: 'New', author: 'Old author', subject: '', keywords: 'old, words' };
  const facts = async (xmp: string) => xmpOf(await PDFDocument.load(await setDocumentInfo(await withXmp(xmp), change), { updateMetadata: false }));
  const added = await facts(packet(`<rdf:Description rdf:about="" xmlns:dc="urn:other"><dc:creator>kept</dc:creator></rdf:Description>`));
  assert.match(added, /<dc:creator>kept<\/dc:creator>/, 'another vocabulary under the same prefix');
  assert.match(added, new RegExp(`<dc:title xmlns:dc="${DC}"><rdf:Alt>`));
  assert.doesNotMatch(added, /Keywords|description/);
  assert.match(await facts(packet('')), /<rdf:Description rdf:about=""><dc:title xmlns:dc=[^>]+><rdf:Alt>.*New.*<\/rdf:Description><\/rdf:RDF>/);
  const authors = `<dc:creator><rdf:Seq><rdf:li>Old</rdf:li><rdf:li>author</rdf:li></rdf:Seq></dc:creator>`;
  assert.ok((await facts(packet(`<rdf:Description rdf:about="" xmlns:dc="${DC}">${authors}</rdf:Description>`))).includes(authors));
  for (const broken of [`<x:xmpmeta><rdf:RDF><rdf:Description>`, `<!DOCTYPE x [<!ENTITY a "b">]>${packet('')}`, 'not XML at all <']) assert.equal(await facts(broken), broken);
});

test('a PDF/A document is still one after its info changed, written without object streams where they are forbidden', async () => {
  for (const [part, forbidden] of [['1', true], ['2', false]] as const) {
    const claim = `<rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/" pdfaid:part="${part}" pdfaid:conformance="B"/>`;
    const edited = await setDocumentInfo(await withXmp(packet(claim)), { title: 'New', author: '', subject: '', keywords: '' });
    assert.equal(/\/ObjStm/.test(Buffer.from(edited).toString('latin1')), !forbidden, `PDF/A-${part}`);
    const doc = await PDFDocument.load(edited, { updateMetadata: false });
    const now = xmpOf(doc);
    assert.match(now, new RegExp(`pdfaid:part="${part}" pdfaid:conformance="B"`));
    assert.match(now, />New</);
    assert.equal((doc.catalog.lookup(PDFName.of('Metadata')) as PDFRawStream).dict.has(PDFName.of('Filter')), false, 'PDF/A wants it readable as it is');
  }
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
