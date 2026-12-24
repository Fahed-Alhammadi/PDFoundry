// Small pictures of pages (Organize Pages, Extract Pages, the reader's page panel): drawn when they scroll into view
// and let go when they are far out of it, so a long document costs no more than a short one.
import { h } from './dom.ts';
import { renderPage } from './pdfview.ts';
import type { PDFDocumentProxy, Size } from './pdfview.ts';

/** One drawing of a picture: `stop` ends it early, `done` is when it has ended. */
type Job = { stop?: () => void; done: Promise<void> };

export class Thumbs {
  private readonly doc: PDFDocumentProxy;
  private readonly observer: IntersectionObserver;
  private readonly pages = new Map<Element, number>();
  /** The pictures drawn or being drawn. */
  private readonly drawn = new Map<Element, Job>();
  private readonly last = new WeakMap<Element, Job>();

  /** `root`: what scrolls. */
  constructor(doc: PDFDocumentProxy, root: HTMLElement) {
    this.doc = doc;
    this.observer = new IntersectionObserver((entries) => {
      for (const { target, isIntersecting } of entries) {
        if (isIntersecting) this.draw(target as HTMLCanvasElement);
        else this.release(target as HTMLCanvasElement);
      }
    }, { root, rootMargin: '300px 0px' });
  }

  /** The picture of a page, as large as fits in `width` x `height`. */
  canvas(index: number, size: Size, width: number, height: number): HTMLCanvasElement {
    const scale = Math.min(width / size.width, height / size.height);
    const canvas = h('canvas', { width: 0, height: 0 });
    canvas.style.width = `${Math.max(1, Math.round(size.width * scale))}px`;
    canvas.style.height = `${Math.max(1, Math.round(size.height * scale))}px`;
    this.pages.set(canvas, index);
    this.observer.observe(canvas);
    return canvas;
  }

  private draw(canvas: HTMLCanvasElement): void {
    if (this.drawn.has(canvas)) return;
    const job: Job = { done: Promise.resolve() };
    const before = this.last.get(canvas);
    this.drawn.set(canvas, job);
    this.last.set(canvas, job);
    const wanted = () => this.drawn.get(canvas) === job;
    job.done = (async () => {
      await before?.done; // one drawing at a time in a canvas
      if (!wanted()) return;
      try {
        const task = await renderPage(this.doc, this.pages.get(canvas)!, canvas, parseFloat(canvas.style.width));
        job.stop = () => task.cancel();
        if (!wanted()) task.cancel();
        await task.promise;
      } catch {
        // stopped, or a page that can't be drawn: it stays white
      }
      if (!wanted()) canvas.width = canvas.height = 0;
    })();
  }

  private release(canvas: HTMLCanvasElement): void {
    const job = this.drawn.get(canvas);
    if (!job) return;
    this.drawn.delete(canvas);
    job.stop?.();
    canvas.width = canvas.height = 0;
  }

  /** Stops everything (the pages changed, or the pictures are no longer shown). */
  close(): void {
    this.observer.disconnect();
    for (const job of this.drawn.values()) job.stop?.();
    this.drawn.clear();
  }
}
