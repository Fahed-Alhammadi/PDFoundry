/** Undo and Redo keep whole earlier versions of the document. They are bounded by count and by size together, so ten
 * edits of a 100 MB scan do not hold a gigabyte. */
export const HISTORY_STEPS = 10;
export const HISTORY_BYTES = 256 * 1024 * 1024;

const size = (stack: Uint8Array[]) => stack.reduce((sum, bytes) => sum + bytes.byteLength, 0);

/** Drops the oldest versions of `stack` until it holds at most `steps` and, with `other` (the opposite history),
 * at most `bytes`. The newest version always stays, so one Undo works even for a very large document. */
export function trimHistory(stack: Uint8Array[], other: Uint8Array[] = [], steps = HISTORY_STEPS, bytes = HISTORY_BYTES): void {
  while (stack.length > steps) stack.shift();
  let total = size(stack) + size(other);
  while (stack.length > 1 && total > bytes) total -= stack.shift()!.byteLength;
}
