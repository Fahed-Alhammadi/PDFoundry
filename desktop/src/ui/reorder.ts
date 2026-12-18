// Organize Pages: moving a page by dragging it with the mouse or a pen. Pointer events, not HTML drag and drop: on
// Windows the app's native file-drop handler takes every drag over the window and refuses those that carry no files,
// so an HTML drag inside the page would never drop. This file holds the index math; organizer.ts the events.

/** How far (in CSS pixels) the pointer must move before a press becomes a drag. A shorter move is a click. */
export const DRAG_START = 6;

export type Box = { left: number; top: number; right: number; bottom: number };

export function dragStarted(dx: number, dy: number): boolean {
  return Math.hypot(dx, dy) >= DRAG_START;
}

/** The page whose box holds the point, or null (between pages, or outside the grid). */
export function pageAt(boxes: Box[], x: number, y: number): number | null {
  const index = boxes.findIndex((b) => x >= b.left && x <= b.right && y >= b.top && y <= b.bottom);
  return index < 0 ? null : index;
}

/** Where a page dropped on page `over` goes: to that page's place (null: nothing moves). */
export function moveTarget(from: number, over: number | null): number | null {
  return over === null || over === from ? null : over;
}
