// Photos say in their EXIF data which way is up (src/core/exif.ts). Create from Images must show them upright.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PDFDocument } from '@cantoo/pdf-lib';
import { jpegOrientation, withoutOrientation } from '../src/core/exif.ts';
import * as pdf from '../src/core/pdf.ts';
import { pageContent } from './helpers.ts';

/** The start of a 40 x 30 JPEG with this orientation: enough for the engine, which never decodes it. */
function jpeg(orientation: number, little = false): Uint8Array {
  const tiff = Buffer.alloc(26);
  tiff.write(little ? 'II' : 'MM', 0, 'latin1');
  const [u16, u32] = little ? [tiff.writeUInt16LE.bind(tiff), tiff.writeUInt32LE.bind(tiff)] : [tiff.writeUInt16BE.bind(tiff), tiff.writeUInt32BE.bind(tiff)];
  u16(42, 2); u32(8, 4); u16(1, 8);
  u16(0x0112, 10); u16(3, 12); u32(1, 14); u16(orientation, 18);
  const exif = Buffer.concat([Buffer.from('Exif\0\0', 'latin1'), tiff]);
  const segment = (marker: number, body: Buffer) => {
    const head = Buffer.alloc(4);
    head.writeUInt16BE(marker, 0);
    head.writeUInt16BE(body.length + 2, 2);
    return Buffer.concat([head, body]);
  };
  const frame = Buffer.from([8, 0, 30, 0, 40, 3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0]);
  return new Uint8Array(Buffer.concat([Buffer.from([0xff, 0xd8]), segment(0xffe0, Buffer.from('JFIF\0')), segment(0xffe1, exif), segment(0xffc0, frame), Buffer.from([0xff, 0xda, 0, 2, 0xff, 0xd9])]));
}

test('the orientation is read in both byte orders, and a file without one is upright', () => {
  for (const little of [false, true]) for (let o = 1; o <= 8; o++) assert.equal(jpegOrientation(jpeg(o, little)), o);
  assert.equal(jpegOrientation(jpeg(0)), 1);
  assert.equal(jpegOrientation(new Uint8Array([0xff, 0xd8, 0xff])), 1);
  assert.equal(jpegOrientation(new Uint8Array()), 1);
  assert.equal(jpegOrientation(jpeg(6).slice(0, 30)), 1, 'cut short');
});

test('an orientation is used only when it lies inside its own segment, and never read from beyond the file', () => {
  // A picture that is a part of a larger buffer, cut in the middle of the entry: the value is there, but not in the file.
  const whole = jpeg(6);
  const at = whole.findIndex((v, i) => v === 1 && whole[i + 1] === 0x12); // the entry's tag, 0x0112
  for (const end of [at + 8, at + 9]) {
    assert.equal(jpegOrientation(whole.subarray(0, end)), 1, `cut at ${end}`);
    assert.deepEqual(withoutOrientation(whole.subarray(0, end)), whole.subarray(0, end));
  }
  // A directory said to start in the segment after this one: what looks like an entry there is something else.
  const strayed = jpeg(1);
  const tiff = strayed.findIndex((v, i) => v === 0x4d && strayed[i + 1] === 0x4d);
  const next = tiff + 26; // the next segment's marker
  const view = new DataView(strayed.buffer);
  view.setUint32(tiff + 4, next + 4 - tiff);
  view.setUint16(next + 4, 1);
  view.setUint16(next + 6, 0x0112);
  view.setUint16(next + 14, 6);
  assert.equal(jpegOrientation(strayed), 1);
});

test('withoutOrientation marks the picture upright and changes nothing else', () => {
  const turned = jpeg(6, true);
  const before = turned.slice();
  const out = withoutOrientation(turned);
  assert.equal(jpegOrientation(out), 1);
  assert.deepEqual(turned, before);
  assert.equal(out.filter((v, i) => v !== turned[i]).length, 1);
});

test('a photo taken with the phone upright becomes an upright page', async () => {
  // Where the picture's own top-left and top-right corners must be on the page (fractions, from the top-left), by
  // the EXIF definition: 6 means its first row is at the right and its first column at the top.
  const corners: Record<number, [number, number, number, number]> = {
    1: [0, 0, 1, 0], 2: [1, 0, 0, 0], 3: [1, 1, 0, 1], 4: [0, 1, 1, 1], 5: [0, 0, 0, 1], 6: [1, 0, 1, 1], 7: [1, 1, 1, 0], 8: [0, 1, 0, 0],
  };
  const doc = await PDFDocument.load(await pdf.imagesToPdf(Array.from({ length: 8 }, (_, i) => ({ bytes: jpeg(i + 1), type: 'jpeg' as const }))));
  for (let o = 1; o <= 8; o++) {
    const page = doc.getPage(o - 1);
    const { width, height } = page.getSize();
    assert.deepEqual([width, height], o > 4 ? [30, 40] : [40, 30], `size for ${o}`);
    const [a, b, c, d, e, f] = /q\s+([-\d. ]+) cm/.exec(pageContent(doc, o - 1))![1].split(' ').map(Number);
    const at = (x: number, y: number) => [(a * x + c * y + e) / width, 1 - (b * x + d * y + f) / height];
    assert.deepEqual([...at(0, 1), ...at(1, 1)].map((v) => Math.round(v) + 0), corners[o], `corners for ${o}`);
  }
});
