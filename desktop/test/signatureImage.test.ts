// A signature from a picture: paper made transparent, ink kept, cropped to the ink (src/core/signatureImage.ts).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { cleanSignature, fitSize, paperLevel, removeBackground, trim } from '../src/core/signatureImage.ts';
import type { Rgba } from '../src/core/signatureImage.ts';

type Colour = [number, number, number, number];

/** An image filled with `paper`, with `ink` in the rectangle [x0, x1) x [y0, y1). */
function picture(width: number, height: number, paper: Colour, ink?: Colour, box = { x0: 0, y0: 0, x1: 0, y1: 0 }): Rgba {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const inside = ink && x >= box.x0 && x < box.x1 && y >= box.y0 && y < box.y1;
      data.set(inside ? ink : paper, (y * width + x) * 4);
    }
  }
  return { data, width, height };
}

const pixel = (image: Rgba, x: number, y: number) => [...image.data.subarray((y * image.width + x) * 4, (y * image.width + x) * 4 + 4)];

test('white paper with a black stroke: the stroke stays opaque, the paper turns transparent', () => {
  const image = picture(100, 60, [255, 255, 255, 255], [0, 0, 0, 255], { x0: 20, y0: 25, x1: 80, y1: 31 });
  const out = removeBackground(image.data, image.width, image.height);
  const cleaned = { data: out, width: 100, height: 60 };
  assert.deepEqual(pixel(cleaned, 50, 28), [0, 0, 0, 255]);
  assert.equal(pixel(cleaned, 5, 5)[3], 0);
  assert.equal(pixel(cleaned, 50, 50)[3], 0);
});

test('grey paper with blue ink: the paper turns transparent and the ink stays blue, lifted by the paper tint', () => {
  // Paper luminance 200; blue ink well below it.
  const image = picture(100, 60, [200, 200, 200, 255], [30, 50, 160, 255], { x0: 10, y0: 20, x1: 90, y1: 30 });
  assert.equal(paperLevel(image.data, 100, 60), 200);
  const cleaned = { data: removeBackground(image.data, 100, 60), width: 100, height: 60 };
  assert.equal(pixel(cleaned, 3, 3)[3], 0);
  const [r, g, b, a] = pixel(cleaned, 50, 25);
  assert.equal(a, 255);
  assert.ok(b > r && b > g, `blue stays blue: ${[r, g, b]}`);
  assert.deepEqual([r, g, b], [38, 64, 204]); // c * 255 / 200
});

test('the alpha ramps up linearly between darkness 18 and 60 (soft edges)', () => {
  // Mostly white paper (paper level 255), three grey pixels of known darkness.
  const image = picture(20, 10, [255, 255, 255, 255]);
  const greys = [255 - 18, 255 - 39, 255 - 60];
  greys.forEach((v, i) => image.data.set([v, v, v, 255], i * 4));
  const out = removeBackground(image.data, 20, 10);
  assert.equal(out[3], 0);
  assert.equal(out[7], 128); // halfway: 21 / 42 * 255 = 127.5
  assert.equal(out[11], 255);
});

test('faint pixels (final alpha below 32) are dropped; 32 and above are kept', () => {
  const image = picture(20, 10, [255, 255, 255, 255]);
  // darkness 22: ramp alpha 24 -> 0. darkness 24: ramp alpha 36 -> kept. Half see-through, 215 is 235 on white: darkness 20 -> 0.
  image.data.set([233, 233, 233, 255], 0);
  image.data.set([231, 231, 231, 255], 4);
  image.data.set([215, 215, 215, 128], 8);
  image.data.set([234, 234, 234, 255], 12); // darkness 21: ramp alpha 18 -> 0
  const out = removeBackground(image.data, 20, 10);
  assert.deepEqual([out[3], out[7], out[11], out[15]], [0, 36, 0, 0]);
});

test('the paper level is the smallest whole luminance level reaching ceil(90%) of the pixels', () => {
  // 10 pixels: 9 at level 200, 1 at 250 -> ceil(9) is reached at 200. With 8 at 200 and 2 at 250 -> 250.
  const nine = picture(10, 1, [200, 200, 200, 255], [250, 250, 250, 255], { x0: 9, y0: 0, x1: 10, y1: 1 });
  assert.equal(paperLevel(nine.data, 10, 1), 200);
  const eight = picture(10, 1, [200, 200, 200, 255], [250, 250, 250, 255], { x0: 8, y0: 0, x1: 10, y1: 1 });
  assert.equal(paperLevel(eight.data, 10, 1), 250);
  // Luminance is rounded: (199.6) -> 200.
  const rounded = picture(4, 1, [200, 200, 197, 255]); // 0.299*200 + 0.587*200 + 0.114*197 = 199.66
  assert.equal(paperLevel(rounded.data, 4, 1), 200);
});

test('the paper level is the 90th percentile of luminance, and never below 140', () => {
  // 85% white, 15% black: the 90th percentile is white.
  const mostlyWhite = picture(20, 10, [255, 255, 255, 255], [0, 0, 0, 255], { x0: 0, y0: 0, x1: 3, y1: 10 });
  assert.equal(paperLevel(mostlyWhite.data, 20, 10), 255);
  const dark = picture(10, 10, [40, 40, 40, 255]);
  assert.equal(paperLevel(dark.data, 10, 10), 140);
});

test('a very dark picture counts as already clean: it is kept whole', () => {
  const dark = picture(10, 10, [20, 20, 20, 255]);
  const out = cleanSignature(dark, true)!;
  assert.equal(out.width, 10);
  assert.ok([...out.data].every((v, i) => i % 4 !== 3 || v === 255));
});

test('pixels already transparent in the source stay transparent', () => {
  const image = picture(40, 20, [0, 0, 0, 0], [0, 0, 0, 255], { x0: 10, y0: 5, x1: 30, y1: 15 });
  const out = removeBackground(image.data, 40, 20);
  for (let i = 0; i < out.length; i += 4) {
    const x = (i / 4) % 40, y = Math.floor(i / 4 / 40);
    const inked = x >= 10 && x < 30 && y >= 5 && y < 15;
    assert.equal(out[i + 3], inked ? 255 : 0, `pixel ${x},${y}`);
  }
});

test('see-through pixels count as white paper: they are laid on white before anything is measured', () => {
  // Nothing at all around grey-blue ink (transparent black, as a canvas keeps it): the paper is white, not black.
  const image = picture(100, 60, [0, 0, 0, 0], [120, 130, 180, 255], { x0: 20, y0: 25, x1: 80, y1: 31 });
  const out = { data: removeBackground(image.data, 100, 60), width: 100, height: 60 };
  assert.deepEqual(pixel(out, 50, 28), [120, 130, 180, 255], 'not lifted: the paper is 255');
  assert.deepEqual(pixel(out, 5, 5), [0, 0, 0, 0]);
  // Half see-through ink is the grey it looks like on white (0 at 128 of 255: 127), fully opaque.
  const half = picture(100, 60, [255, 255, 255, 0], [0, 0, 0, 128], { x0: 20, y0: 25, x1: 80, y1: 31 });
  assert.deepEqual(pixel({ data: removeBackground(half.data, 100, 60), width: 100, height: 60 }, 50, 28), [127, 127, 127, 255]);
  assert.deepEqual(pixel(half, 50, 28), [0, 0, 0, 128], 'the picture given is not changed');
});

test('an all-white picture leaves nothing', () => {
  assert.equal(cleanSignature(picture(50, 50, [255, 255, 255, 255]), true), null);
  assert.equal(cleanSignature(picture(50, 50, [240, 240, 238, 255]), true), null);
});

test('cleaning trims to the ink with a 6 px margin', () => {
  const image = picture(200, 100, [250, 250, 250, 255], [10, 10, 10, 255], { x0: 50, y0: 40, x1: 150, y1: 50 });
  const out = cleanSignature(image, true)!;
  assert.equal(out.width, 100 + 12);
  assert.equal(out.height, 10 + 12);
  assert.equal(pixel(out, 0, 0)[3], 0); // margin corner
  assert.equal(pixel(out, 6, 6)[3], 255); // first ink pixel
  assert.equal(pixel(out, 5, 6)[3], 0);
});

test('the margin stays inside the picture when the ink touches its edge', () => {
  const image = picture(100, 40, [255, 255, 255, 255], [0, 0, 0, 255], { x0: 0, y0: 2, x1: 97, y1: 40 });
  const out = cleanSignature(image, true)!;
  assert.equal(out.width, 100);
  assert.equal(out.height, 40);
});

test('trim keeps pixels with alpha above the threshold only', () => {
  const image = picture(30, 30, [0, 0, 0, 0]);
  image.data.set([0, 0, 0, 8], (10 * 30 + 10) * 4); // at the threshold: dropped
  image.data.set([0, 0, 0, 9], (20 * 30 + 20) * 4);
  const out = trim(image, 8, 0)!;
  assert.deepEqual([out.width, out.height], [1, 1]);
  assert.equal(trim(picture(5, 5, [0, 0, 0, 0])), null);
});

test('without Remove background, a picture with a transparent background only loses its transparent borders', () => {
  const image = picture(60, 40, [0, 0, 0, 0], [20, 60, 180, 200], { x0: 10, y0: 10, x1: 50, y1: 30 });
  image.data.set([255, 255, 255, 3], (12 * 60 + 12) * 4); // a faint pixel inside is kept as it is
  const out = cleanSignature(image, false)!;
  assert.deepEqual([out.width, out.height], [40, 20]);
  for (let y = 0; y < 20; y++) {
    for (let x = 0; x < 40; x++) assert.deepEqual(pixel(out, x, y), pixel(image, x + 10, y + 10));
  }
});

test('without Remove background, an opaque picture passes through unchanged', () => {
  const image = picture(30, 20, [200, 200, 200, 255], [0, 0, 255, 255], { x0: 5, y0: 5, x1: 10, y1: 10 });
  const out = cleanSignature(image, false)!;
  assert.deepEqual([out.width, out.height], [30, 20]);
  assert.deepEqual([...out.data], [...image.data]);
});

test('pictures are scaled down to 1600 px on the longer side, never up', () => {
  assert.deepEqual(fitSize(4000, 3000), { width: 1600, height: 1200 });
  assert.deepEqual(fitSize(1000, 3200), { width: 500, height: 1600 });
  assert.deepEqual(fitSize(800, 600), { width: 800, height: 600 });
});
