// Extract Pages and Merge from the Tools view: the sources are only read. (The file side, never writing over a source,
// never listing it as recent and never replacing a file when ".pdf" was added, is tested in Rust:
// src-tauri/src/store_tests.rs.)
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { PDFDocument } from '@cantoo/pdf-lib';
import * as pdf from '../src/core/pdf.ts';

const md5 = (bytes: Uint8Array) => createHash('md5').update(bytes).digest('hex');

async function sample(pages: number): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  for (let i = 0; i < pages; i++) doc.addPage([100 * (i + 1), 500]);
  return doc.save();
}

test('extractLeavesTheSourceUnchanged', async () => {
  const source = await sample(4);
  const before = md5(source);
  const out = await pdf.extract(source, [0, 2]);
  assert.equal(md5(source), before, 'the source is byte for byte the same');
  assert.deepEqual((await PDFDocument.load(out)).getPages().map((p) => p.getWidth()), [100, 300]);
});

test('merging leaves the files it is made from unchanged', async () => {
  const [a, b] = [await sample(1), await sample(2)];
  const [ha, hb] = [md5(a), md5(b)];
  const merged = await pdf.merge([a, b]);
  assert.deepEqual([md5(a), md5(b)], [ha, hb]);
  assert.equal(await pdf.pageCount(merged), 3);
});
