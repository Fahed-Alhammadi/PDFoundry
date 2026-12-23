// Typed text as a mark (src/core/annotations.ts, pdf.ts stamp): it keeps what was typed, its size and its colour, so
// it can be edited later, here and in the phone apps.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PDFDocument, PDFHexString, PDFName, PDFNumber } from '@cantoo/pdf-lib';
import * as pdf from '../src/core/pdf.ts';
import { annotations, png } from './helpers.ts';

const RECT = { x: 0.1, y: 0.1, width: 0.4, height: 0.1 };
const TYPED: pdf.TypedText = { text: 'First line\nالسطر الثاني', size: 18, color: 'blue' };

async function page(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  doc.addPage([300, 400]);
  return doc.save();
}

test('typed text is kept with the mark, under the names all three apps use', async () => {
  const bytes = await pdf.stamp(await page(), 0, png(), RECT, { typed: TYPED });
  assert.deepEqual((await pdf.marks(bytes, 0))[0].typed, TYPED);
  const [dict] = annotations(await PDFDocument.load(bytes));
  assert.equal((dict.lookup(PDFName.of('Contents')) as PDFHexString).decodeText(), TYPED.text);
  assert.equal((dict.lookup(PDFName.of('PDFoundryTextSize')) as PDFNumber).asNumber(), 18);
  assert.equal(dict.lookup(PDFName.of('PDFoundryTextColor')), PDFName.of('blue'));
  assert.equal((await pdf.marks(await pdf.stamp(await page(), 0, png(), RECT), 0))[0].typed, undefined, 'a signature is not text');
});

test('edited text takes the place of the old mark and keeps its id', async () => {
  const before = await pdf.stamp(await page(), 0, png(3, 3), RECT, { typed: TYPED });
  const [{ id }] = await pdf.marks(before, 0);
  const after = await pdf.stamp(before, 0, png(), { ...RECT, x: 0.2 }, { typed: { text: 'Other', size: 12, color: 'red' }, replaces: id });
  const marks = await pdf.marks(after, 0);
  assert.deepEqual(marks.map((m) => [m.id, m.typed?.text, m.movable]), [[id, 'Other', true]]);
  assert.equal(Math.round(marks[0].rect.x * 100), 20);
  await assert.rejects(pdf.stamp(after, 0, png(), RECT, { replaces: 'gone' }), /no longer there/);
});

test('text made larger by its corner has the larger size when it is edited', async () => {
  let bytes = await pdf.stamp(await page(), 0, png(), RECT, { typed: TYPED });
  const [{ id }] = await pdf.marks(bytes, 0);
  bytes = await pdf.moveMark(bytes, 0, id, { ...RECT, x: 0.3 });
  assert.equal((await pdf.marks(bytes, 0))[0].typed!.size, 18, 'moving changes nothing');
  bytes = await pdf.moveMark(bytes, 0, id, { x: 0.1, y: 0.1, width: 0.6, height: 0.15 });
  assert.equal((await pdf.marks(bytes, 0))[0].typed!.size, 27);
});

test('a text mark without a size and colour, or typed on the iPhone, can be edited too', async () => {
  for (const subtype of ['Stamp', 'FreeText']) {
    const doc = await PDFDocument.load(await pdf.stamp(await page(), 0, png(), RECT, { typed: { ...TYPED, text: 'One line' } }));
    const [dict] = annotations(doc);
    dict.set(PDFName.of('Subtype'), PDFName.of(subtype));
    dict.delete(PDFName.of('PDFoundryTextSize'));
    dict.delete(PDFName.of('PDFoundryTextColor'));
    const [mark] = await pdf.marks(await doc.save(), 0);
    assert.deepEqual([mark.movable, mark.typed], [true, { text: 'One line', size: 31, color: 'black' }]); // 40 points tall
  }
});
