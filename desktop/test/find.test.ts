import { test } from 'node:test';
import assert from 'node:assert/strict';
import { findText } from '../src/core/find.ts';

/** The text each match covers, piece by piece. */
const found = (pieces: { str: string; hasEOL?: boolean }[], query: string) =>
  findText(pieces, query).map((ranges) => ranges.map((r) => pieces[r.piece].str.slice(r.from, r.to)));

test('a phrase that goes on in the next line is found, in both lines', () => {
  const pieces = [{ str: 'to keep the', hasEOL: true }, { str: 'property in good condition' }];
  assert.deepEqual(found(pieces, 'keep the property'), [['keep the', 'property']]);
  assert.deepEqual(found(pieces, 'keep  THE\nProperty'), [['keep the', 'property']]);
});

test('a phrase cut into words, with spaces as pieces of their own, is found', () => {
  const pieces = [{ str: 'monthly' }, { str: ' ' }, { str: 'rent' }, { str: '', hasEOL: true }, { str: 'due' }];
  assert.deepEqual(found(pieces, 'monthly rent due'), [['monthly', 'rent', 'due']]);
  assert.deepEqual(found(pieces, 'rentdue'), []);
});

test('every match is one, also several in a line', () => {
  assert.deepEqual(found([{ str: 'a rose is a rose' }], 'rose'), [['rose'], ['rose']]);
  assert.deepEqual(found([{ str: 'text' }], '   '), []);
});

test('letters whose lower case is longer do not shift what comes after them', () => {
  assert.deepEqual(found([{ str: 'İİ Total due' }], 'total'), [['Total']]);
});
