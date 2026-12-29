// Turning what the user draws or types into PNG images that the PDF engine stamps onto a page.
import { fitSize } from '../core/signatureImage.ts';
import type { Rgba } from '../core/signatureImage.ts';

/** `marker`: the highlighter pen, saved see-through over the page (it darkens like a marker instead of covering). */
export type Stroke = { points: { x: number; y: number }[]; color: string; width: number; marker?: boolean };
export type Placed = { png: Uint8Array; url: string; aspect: number };

export async function toPng(canvas: HTMLCanvasElement): Promise<Uint8Array> {
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/png'));
  if (!blob) throw new Error('The image could not be made.');
  return new Uint8Array(await blob.arrayBuffer());
}

/** Gives a canvas's memory back at once: some web views keep it long after the last use. */
export function emptyCanvas(canvas: HTMLCanvasElement): void {
  canvas.width = canvas.height = 0;
}

export function pngUrl(png: Uint8Array): string {
  return URL.createObjectURL(new Blob([png as BlobPart], { type: 'image/png' }));
}

/** The canvas cropped to its ink (pixels that are not transparent), with a small margin. Null when it is empty. */
export function trim(canvas: HTMLCanvasElement, margin = 6): HTMLCanvasElement | null {
  const ctx = canvas.getContext('2d')!;
  const { data, width, height } = ctx.getImageData(0, 0, canvas.width, canvas.height);
  let left = width, top = height, right = -1, bottom = -1;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (data[(y * width + x) * 4 + 3] > 8) {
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
  const out = document.createElement('canvas');
  out.width = right - left + 1;
  out.height = bottom - top + 1;
  out.getContext('2d')!.drawImage(canvas, left, top, out.width, out.height, 0, 0, out.width, out.height);
  return out;
}

function drawStroke(ctx: CanvasRenderingContext2D, stroke: Stroke, toX: (x: number) => number, toY: (y: number) => number, width: number): void {
  ctx.strokeStyle = stroke.color;
  ctx.fillStyle = stroke.color;
  ctx.lineWidth = width;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  const [first, ...rest] = stroke.points;
  if (!rest.length) {
    ctx.beginPath();
    ctx.arc(toX(first.x), toY(first.y), width / 2, 0, Math.PI * 2);
    ctx.fill();
    return;
  }
  ctx.beginPath();
  ctx.moveTo(toX(first.x), toY(first.y));
  for (const p of rest) ctx.lineTo(toX(p.x), toY(p.y));
  ctx.stroke();
}

/** Draws strokes (points and widths are fractions of the page's width and height) on a canvas covering the page. */
export function paintStrokes(canvas: HTMLCanvasElement, strokes: Stroke[]): void {
  const ctx = canvas.getContext('2d')!;
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  for (const s of strokes) {
    ctx.globalAlpha = s.marker ? 0.55 : 1; // a preview of how the marker will look once saved
    drawStroke(ctx, s, (x) => x * canvas.width, (y) => y * canvas.height, s.width * canvas.width);
  }
  ctx.globalAlpha = 1;
}

/** `text` in lines no wider than `width` (in the context's font): broken between words, a longer word inside it. */
function wrapped(ctx: CanvasRenderingContext2D, text: string, width: number): string[] {
  const fits = (line: string) => ctx.measureText(line).width <= width;
  const lines: string[] = [];
  for (const paragraph of text.replace(/\r\n?/g, '\n').split('\n')) {
    let line = '';
    for (const word of paragraph.split(' ')) {
      const next = line ? `${line} ${word}` : word;
      if (fits(next)) {
        line = next;
        continue;
      }
      if (line) lines.push(line);
      line = '';
      for (const letter of word) {
        if (line && !fits(line + letter)) {
          lines.push(line);
          line = '';
        }
        line += letter;
      }
    }
    lines.push(line);
  }
  return lines;
}

/**
 * Typed text as an image, `points` high letters, in lines at most `maxWidth` points wide. Drawn by the browser, so
 * every script (Arabic included) is shaped correctly. A very large text gets fewer pixels, never less of the text.
 */
export async function textImage(text: string, color: string, points: number, maxWidth = Infinity): Promise<Placed & { widthPoints: number; heightPoints: number }> {
  const sharp = 3;
  const family = '-apple-system, "Segoe UI", "Helvetica Neue", Arial, "Noto Sans", sans-serif';
  const measure = document.createElement('canvas').getContext('2d')!;
  measure.font = `${points * sharp}px ${family}`;
  const [padX, padY] = [4, 2];
  const lines = wrapped(measure, text, (maxWidth - 2 * padX) * sharp);
  const lineHeight = points * 1.3;
  const width = Math.min(maxWidth, Math.max(...lines.map((l) => measure.measureText(l || ' ').width)) / sharp + 2 * padX);
  const height = lineHeight * lines.length + 2 * padY;
  const scale = Math.min(sharp, 6000 / Math.max(width, height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.ceil(width * scale);
  canvas.height = Math.ceil(height * scale);
  const ctx = canvas.getContext('2d')!;
  ctx.font = `${points * scale}px ${family}`;
  ctx.fillStyle = color;
  ctx.textBaseline = 'top';
  const rtl = isRtl(text);
  ctx.direction = rtl ? 'rtl' : 'ltr';
  ctx.textAlign = rtl ? 'right' : 'left';
  lines.forEach((line, i) => ctx.fillText(line, rtl ? canvas.width - padX * scale : padX * scale, (padY + i * lineHeight + points * 0.12) * scale));
  const png = await toPng(canvas);
  return { png, url: pngUrl(png), aspect: canvas.width / canvas.height, widthPoints: canvas.width / scale, heightPoints: canvas.height / scale };
}

/** Is the text written from right to left (Hebrew, Arabic, …)? */
export function isRtl(text: string): boolean {
  return /[\u0590-\u08ff\ufb50-\ufdff\ufe70-\ufefe]/.test(text);
}

/**
 * A picked picture's pixels, upright as its EXIF orientation says and scaled down so the longer side is at most
 * 1600 px. Throws when the bytes are not an image the window can decode.
 */
export async function pictureRgba(bytes: Uint8Array): Promise<Rgba> {
  const bitmap = await createImageBitmap(new Blob([bytes as BlobPart]), { imageOrientation: 'from-image' });
  try {
    const { width, height } = fitSize(bitmap.width, bitmap.height);
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext('2d', { willReadFrequently: true })!;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(bitmap, 0, 0, width, height);
    return { data: ctx.getImageData(0, 0, width, height).data, width, height };
  } finally {
    bitmap.close();
  }
}

/** RGBA pixels on a canvas of their size. */
export function rgbaCanvas(image: Rgba): HTMLCanvasElement {
  const canvas = document.createElement('canvas');
  canvas.width = image.width;
  canvas.height = image.height;
  canvas.getContext('2d')!.putImageData(new ImageData(image.data as Uint8ClampedArray<ArrayBuffer>, image.width, image.height), 0, 0);
  return canvas;
}

export async function placedFromPng(png: Uint8Array): Promise<Placed> {
  const url = pngUrl(png);
  const image = new Image();
  image.src = url;
  await image.decode();
  return { png, url, aspect: image.naturalWidth / image.naturalHeight };
}

/** The ink of typed text, dates, ✓ and ✗: the brand graphite. */
export const TEXT_INK = '#12141C';

/** Fill & Sign's ✓ and ✗: a square image, drawn large so it stays sharp when placed small and zoomed in. */
export function markPng(mark: 'check' | 'cross', side = 512): Promise<Uint8Array> {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = side;
  const ctx = canvas.getContext('2d')!;
  ctx.strokeStyle = TEXT_INK;
  ctx.lineWidth = side * 0.12;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  ctx.beginPath();
  const at = (x: number, y: number) => [x * side, y * side] as const;
  if (mark === 'check') {
    ctx.moveTo(...at(0.16, 0.54));
    ctx.lineTo(...at(0.4, 0.78));
    ctx.lineTo(...at(0.86, 0.22));
  } else {
    ctx.moveTo(...at(0.2, 0.2));
    ctx.lineTo(...at(0.8, 0.8));
    ctx.moveTo(...at(0.8, 0.2));
    ctx.lineTo(...at(0.2, 0.8));
  }
  ctx.stroke();
  return toPng(canvas);
}

const FIELD_FONT = '-apple-system, "Segoe UI", "Helvetica Neue", Arial, "Noto Sans", "Noto Sans Arabic", sans-serif';

/**
 * A form field's text drawn by the window, for text the standard PDF font cannot show (Arabic, say): the image is the
 * field's size (`size` in points), so it can be its appearance. One line is sized to the field's height and shrunk
 * to fit its width; several lines wrap at 11 points from the top. Right-to-left text is aligned to the right.
 */
export function fieldTextPng(text: string, size: { width: number; height: number }, multiline: boolean): Promise<Uint8Array> {
  const scale = Math.min(4, 4000 / Math.max(size.width, size.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(size.width * scale));
  canvas.height = Math.max(1, Math.round(size.height * scale));
  const ctx = canvas.getContext('2d')!;
  const rtl = isRtl(text);
  const pad = 2 * scale;
  ctx.fillStyle = TEXT_INK;
  ctx.direction = rtl ? 'rtl' : 'ltr';
  ctx.textAlign = rtl ? 'right' : 'left';
  const x = rtl ? canvas.width - pad : pad;
  if (!multiline) {
    let points = Math.max(6, Math.min(size.height * 0.62, 14));
    ctx.font = `${points * scale}px ${FIELD_FONT}`;
    const wide = ctx.measureText(text).width;
    if (wide > canvas.width - 2 * pad) points = Math.max(4, (points * (canvas.width - 2 * pad)) / wide);
    ctx.font = `${points * scale}px ${FIELD_FONT}`;
    ctx.textBaseline = 'middle';
    ctx.fillText(text, x, canvas.height / 2);
  } else {
    const points = Math.min(11, size.height * 0.62);
    ctx.font = `${points * scale}px ${FIELD_FONT}`;
    ctx.textBaseline = 'top';
    const lines = wrapped(ctx, text, canvas.width - 2 * pad);
    lines.forEach((line, i) => ctx.fillText(line, x, pad + i * points * scale * 1.25));
  }
  return toPng(canvas);
}

/** The rows of a list field drawn by the window, the chosen ones marked: see `fieldTextPng`. Starts at the first chosen row when it would not fit. */
export function fieldListPng(rows: { text: string; chosen: boolean }[], size: { width: number; height: number }): Promise<Uint8Array> {
  const scale = Math.min(4, 4000 / Math.max(size.width, size.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(size.width * scale));
  canvas.height = Math.max(1, Math.round(size.height * scale));
  const ctx = canvas.getContext('2d')!;
  const pad = 2 * scale;
  const points = Math.min(11, size.height * 0.62);
  const row = points * scale * 1.3;
  const fits = Math.max(1, Math.floor(canvas.height / row));
  const first = rows.findIndex((r) => r.chosen);
  const from = first < fits ? 0 : Math.min(first, rows.length - fits);
  ctx.font = `${points * scale}px ${FIELD_FONT}`;
  ctx.textBaseline = 'middle';
  rows.slice(from, from + fits).forEach(({ text, chosen }, i) => {
    if (chosen) {
      ctx.fillStyle = 'rgb(153, 193, 218)'; // as PDF readers mark it
      ctx.fillRect(0, i * row, canvas.width, row);
    }
    const rtl = isRtl(text);
    ctx.fillStyle = TEXT_INK;
    ctx.direction = rtl ? 'rtl' : 'ltr';
    ctx.textAlign = rtl ? 'right' : 'left';
    ctx.fillText(text, rtl ? canvas.width - pad : pad, (i + 0.5) * row, canvas.width - 2 * pad);
  });
  return toPng(canvas);
}
