import { test } from 'node:test';
import assert from 'node:assert/strict';
import { trimHistory } from '../src/core/history.ts';

const version = (size: number, tag: number) => new Uint8Array(size).fill(tag);

test('the history keeps at most ten versions, dropping the oldest', () => {
  const stack = Array.from({ length: 12 }, (_, i) => version(1, i));
  trimHistory(stack);
  assert.deepEqual(stack.map((v) => v[0]), [2, 3, 4, 5, 6, 7, 8, 9, 10, 11]);
});

test('the history drops the oldest versions once Undo and Redo together pass the size limit', () => {
  const undo = [version(40, 1), version(40, 2), version(40, 3)];
  const redo = [version(30, 9)];
  trimHistory(undo, redo, 10, 100);
  assert.deepEqual(undo.map((v) => v[0]), [3], 'only the newest fits beside the redo version');
  assert.equal(redo.length, 1, 'the other history is never trimmed here');
});

test('the newest version stays even when it alone is over the limit', () => {
  const undo = [version(50, 1), version(500, 2)];
  trimHistory(undo, [], 10, 100);
  assert.deepEqual(undo.map((v) => v[0]), [2]);
});
