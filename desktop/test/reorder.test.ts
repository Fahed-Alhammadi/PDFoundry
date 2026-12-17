// Organize Pages: dragging a page with the pointer (src/ui/reorder.ts). The index math only; the self-test drives the
// real drag in the window.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DRAG_START, dragStarted, moveTarget, pageAt } from '../src/ui/reorder.ts';

const grid = [
  { left: 0, top: 0, right: 100, bottom: 140 },
  { left: 110, top: 0, right: 210, bottom: 140 },
  { left: 0, top: 150, right: 100, bottom: 290 },
];

test('a press becomes a drag only after the pointer moved a few pixels (a click stays a click)', () => {
  assert.equal(dragStarted(0, 0), false);
  assert.equal(dragStarted(DRAG_START - 1, 0), false);
  assert.equal(dragStarted(3, 4), false);
  assert.equal(dragStarted(DRAG_START, 0), true);
  assert.equal(dragStarted(-5, -5), true);
});

test('the page under the pointer is found by its box; gaps and outside are none', () => {
  assert.equal(pageAt(grid, 50, 70), 0);
  assert.equal(pageAt(grid, 150, 10), 1);
  assert.equal(pageAt(grid, 99, 289), 2);
  assert.equal(pageAt(grid, 105, 70), null, 'the gap between pages');
  assert.equal(pageAt(grid, 300, 300), null);
  assert.equal(pageAt([], 1, 1), null);
});

test('dropping a page on another moves it to that place, as the HTML drag did; on itself or nowhere does nothing', () => {
  assert.equal(moveTarget(0, 2), 2);
  assert.equal(moveTarget(2, 0), 0);
  assert.equal(moveTarget(1, 1), null);
  assert.equal(moveTarget(1, null), null);
});
