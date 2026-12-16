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

/**
 * The strokes of one page as a PNG covering only their bounding box, plus that box as fractions of the page.
 * `page` is the page's size in points; the image has three pixels per point.
 */
export async function rasterize(strokes: Stroke[], page: { width: number; height: number }): Promise<{ png: Uint8Array; rect: { x: number; y: number; width: number; height: number } } | null> {
  if (!strokes.length) return null;
  let left = 1, top = 1, right = 0, bottom = 0;
  for (const s of strokes) {
    const padX = s.width / 2;
    const padY = (s.width * page.width) / page.height / 2;
    for (const p of s.points) {
      left = Math.min(left, p.x - padX);
      right = Math.max(right, p.x + padX);
      top = Math.min(top, p.y - padY);
      bottom = Math.max(bottom, p.y + padY);
    }
  }
  left = Math.max(0, left); top = Math.max(0, top); right = Math.min(1, right); bottom = Math.min(1, bottom);
  if (right <= left || bottom <= top) return null;
  const scale = Math.min(3, 4000 / Math.max((right - left) * page.width, (bottom - top) * page.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round((right - left) * page.width * scale));
  canvas.height = Math.max(1, Math.round((bottom - top) * page.height * scale));
  const ctx = canvas.getContext('2d')!;
  for (const s of strokes) {
    drawStroke(ctx, s, (x) => (x - left) * page.width * scale, (y) => (y - top) * page.height * scale, s.width * page.width * scale);
  }
  return { png: await toPng(canvas), rect: { x: left, y: top, width: right - left, height: bottom - top } };
}

/** Typed text as an image. Drawn by the browser, so every script (Arabic included) is shaped correctly. */
export async function textImage(text: string, color: string, points: number): Promise<Placed & { widthPoints: number }> {
  const scale = 3;
  const font = `${points * scale}px -apple-system, "Segoe UI", "Helvetica Neue", Arial, "Noto Sans", sans-serif`;
  const lines = text.replace(/\r/g, '').split('\n');
  const measure = document.createElement('canvas').getContext('2d')!;
  measure.font = font;
  const lineHeight = points * scale * 1.3;
  const width = Math.ceil(Math.max(...lines.map((l) => measure.measureText(l || ' ').width))) + 8 * scale;
  const canvas = document.createElement('canvas');
  canvas.width = Math.min(width, 6000);
  canvas.height = Math.ceil(lineHeight * lines.length + 4 * scale);
  const ctx = canvas.getContext('2d')!;
  ctx.font = font;
  ctx.fillStyle = color;
  ctx.textBaseline = 'top';
  const rtl = /[\u0590-\u08ff]/.test(text);
  ctx.direction = rtl ? 'rtl' : 'ltr';
  ctx.textAlign = rtl ? 'right' : 'left';
  lines.forEach((line, i) => ctx.fillText(line, rtl ? canvas.width - 4 * scale : 4 * scale, 2 * scale + i * lineHeight + points * scale * 0.12));
  const png = await toPng(canvas);
  return { png, url: pngUrl(png), aspect: canvas.width / canvas.height, widthPoints: canvas.width / scale };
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
  const rtl = /[\u0590-\u08ff\ufb50-\ufdff\ufe70-\ufefe]/.test(text);
  const pad = 2 * scale;
  const family = '-apple-system, "Segoe UI", "Helvetica Neue", Arial, "Noto Sans", "Noto Sans Arabic", sans-serif';
  ctx.fillStyle = TEXT_INK;
  ctx.direction = rtl ? 'rtl' : 'ltr';
  ctx.textAlign = rtl ? 'right' : 'left';
  const x = rtl ? canvas.width - pad : pad;
  if (!multiline) {
    let points = Math.max(6, Math.min(size.height * 0.62, 14));
    ctx.font = `${points * scale}px ${family}`;
    const wide = ctx.measureText(text).width;
    if (wide > canvas.width - 2 * pad) points = Math.max(4, (points * (canvas.width - 2 * pad)) / wide);
    ctx.font = `${points * scale}px ${family}`;
    ctx.textBaseline = 'middle';
    ctx.fillText(text, x, canvas.height / 2);
  } else {
    const points = Math.min(11, size.height * 0.62);
    ctx.font = `${points * scale}px ${family}`;
    ctx.textBaseline = 'top';
    const lines: string[] = [];
    for (const paragraph of text.replace(/\r/g, '').split('\n')) {
      let line = '';
      for (const word of paragraph.split(' ')) {
        const next = line ? `${line} ${word}` : word;
        if (line && ctx.measureText(next).width > canvas.width - 2 * pad) {
          lines.push(line);
          line = word;
        } else line = next;
      }
      lines.push(line);
    }
    lines.forEach((line, i) => ctx.fillText(line, x, pad + i * points * scale * 1.25));
  }
  return toPng(canvas);
}
