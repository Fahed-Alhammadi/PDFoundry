// A signature from a picture: the paper is made transparent and the image cropped to the ink. Pure functions over
// RGBA pixels (no DOM), the same steps as the iOS and Android apps, so the three give the same result.
// See docs/superpowers/specs/2026-12-16-signature-from-image-design.md.

export type Rgba = { data: Uint8ClampedArray; width: number; height: number };

/** The longest side a picked image is scaled down to (never up). */
export const MAX_SIDE = 1600;
/** Below this darkness (paper level minus a pixel's luminance) a pixel is paper: fully transparent. */
export const PAPER_DARKNESS = 18;
/** From this darkness on a pixel is ink: fully opaque. In between, the alpha ramps up for soft edges. */
export const INK_DARKNESS = 60;
/** A final alpha below this is dropped to 0, so faint shading and paper texture leave no haze. */
export const MIN_ALPHA = 32;
/** The paper level never goes below this, so a very dark picture is taken as already clean. */
export const MIN_PAPER = 140;
/** Kept pixels: alpha above this. */
export const TRIM_ALPHA = 8;
/** Space left around the ink after trimming, in pixels. */
export const TRIM_MARGIN = 6;

/** The size an image is drawn at before cleaning: the longer side at most `max`, never enlarged. */
export function fitSize(width: number, height: number, max = MAX_SIDE): { width: number; height: number } {
  const scale = Math.min(1, max / Math.max(width, height));
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

const luminance = (r: number, g: number, b: number) => 0.299 * r + 0.587 * g + 0.114 * b;

/**
 * The paper's brightness: the 90th percentile of luminance over all pixels, so shading and a grey photo of white
 * paper still count as paper. Luminance is rounded to a whole level (256-bin histogram); the paper is the smallest
 * level whose cumulative count reaches ceil(0.9 * pixels). At least MIN_PAPER.
 */
export function paperLevel(data: Uint8ClampedArray, width: number, height: number): number {
  const count = width * height;
  if (!count) return 255;
  const histogram = new Uint32Array(256);
  for (let i = 0; i < count * 4; i += 4) histogram[Math.round(luminance(data[i], data[i + 1], data[i + 2]))]++;
  const rank = Math.ceil(count * 0.9);
  let seen = 0;
  let level = 255;
  for (let l = 0; l < 256; l++) {
    seen += histogram[l];
    if (seen >= rank) {
      level = l;
      break;
    }
  }
  return Math.max(MIN_PAPER, level);
}

/** The picture laid on white paper, opaque: what is see-through is paper, whatever colour is stored under it. */
function onWhite(data: Uint8ClampedArray): Uint8ClampedArray {
  const out = new Uint8ClampedArray(data.length).fill(255);
  for (let i = 0; i < data.length; i += 4) {
    const alpha = data[i + 3] / 255;
    for (let c = i; c < i + 3; c++) out[c] = Math.round(data[c] * alpha + 255 * (1 - alpha));
  }
  return out;
}

/**
 * Makes the paper transparent, once the picture is laid on white (`onWhite`). Each pixel's alpha follows its darkness
 * against the paper (0 up to PAPER_DARKNESS, 255 from INK_DARKNESS, linear in between), and an alpha below MIN_ALPHA
 * becomes 0. Its colour keeps its hue with the paper's tint taken out (`c * 255 / paper`), so blue ink stays blue and
 * grey paper leaves no grey halo. Returns a new buffer.
 */
export function removeBackground(picture: Uint8ClampedArray, width: number, height: number): Uint8ClampedArray {
  const data = onWhite(picture);
  const paper = paperLevel(data, width, height);
  const out = new Uint8ClampedArray(width * height * 4);
  const lift = 255 / paper;
  const ramp = INK_DARKNESS - PAPER_DARKNESS;
  for (let i = 0; i < width * height * 4; i += 4) {
    const r = data[i], g = data[i + 1], b = data[i + 2];
    const darkness = paper - luminance(r, g, b);
    const coverage = darkness <= PAPER_DARKNESS ? 0 : darkness >= INK_DARKNESS ? 1 : (darkness - PAPER_DARKNESS) / ramp;
    const alpha = Math.round(coverage * 255);
    if (alpha < MIN_ALPHA) continue; // transparent (and black, as a canvas keeps it)
    out[i] = Math.min(255, Math.round(r * lift));
    out[i + 1] = Math.min(255, Math.round(g * lift));
    out[i + 2] = Math.min(255, Math.round(b * lift));
    out[i + 3] = alpha;
  }
  return out;
}

/** The image cropped to its pixels with alpha above `threshold`, plus `margin` (kept inside the image). Null when none are. */
export function trim(image: Rgba, threshold = TRIM_ALPHA, margin = TRIM_MARGIN): Rgba | null {
  const { data, width, height } = image;
  let left = width, top = height, right = -1, bottom = -1;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (data[(y * width + x) * 4 + 3] > threshold) {
        if (x < left) left = x;
        if (x > right) right = x;
        if (y < top) top = y;
        if (y > bottom) bottom = y;
      }
    }
  }
  if (right < 0) return null;
  left = Math.max(0, left - margin);
  top = Math.max(0, top - margin);
  right = Math.min(width - 1, right + margin);
  bottom = Math.min(height - 1, bottom + margin);
  const w = right - left + 1;
  const h = bottom - top + 1;
  if (w === width && h === height) return { data: data.slice(), width, height };
  const out = new Uint8ClampedArray(w * h * 4);
  for (let y = 0; y < h; y++) out.set(data.subarray(((top + y) * width + left) * 4, ((top + y) * width + left + w) * 4), y * w * 4);
  return { data: out, width: w, height: h };
}

/**
 * The whole cleanup. With `removePaper` the paper is made transparent and the result trimmed to the ink (alpha above
 * TRIM_ALPHA, TRIM_MARGIN around it). Without it only fully transparent borders are cut, the rest kept as it is.
 * Null when nothing is left (a blank or all-white picture).
 */
export function cleanSignature(image: Rgba, removePaper: boolean): Rgba | null {
  if (!removePaper) return trim(image, 0, 0);
  return trim({ data: removeBackground(image.data, image.width, image.height), width: image.width, height: image.height });
}
