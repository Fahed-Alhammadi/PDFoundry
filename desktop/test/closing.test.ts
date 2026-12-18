// The window's half of the close question (src/ui/closing.ts): after Save or Apply it closes the window only when that
// worked, and otherwise tells the app side the close did not happen, so a "Restart to update" waiting on it is dropped
// and a later ordinary close never installs and restarts by itself.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { answerClose } from '../src/ui/closing.ts';
import type { CloseSide } from '../src/ui/closing.ts';

function side(result: { save?: boolean | Error; apply?: boolean | Error }) {
  const calls: string[] = [];
  const outcome = async (r: boolean | Error | undefined) => {
    if (r instanceof Error) throw r;
    return r ?? true;
  };
  const s: CloseSide = {
    save: () => outcome(result.save),
    applyRedactions: () => outcome(result.apply),
    dropRedactions: () => true,
    closeWindow: async () => void calls.push('closeWindow'),
    closeNow: async () => void calls.push('closeNow'),
    closeCancelled: async () => void calls.push('closeCancelled'),
  };
  return { s, calls };
}

test('Save that works closes the window; a save that is cancelled or fails keeps it and says so', async () => {
  let t = side({ save: true });
  await answerClose('saveAndClose', null, t.s);
  assert.deepEqual(t.calls, ['closeNow']);
  t = side({ save: false });
  await answerClose('saveAndClose', null, t.s);
  assert.deepEqual(t.calls, ['closeCancelled']);
  t = side({ save: new Error('disk full') });
  await answerClose('saveAndClose', null, t.s);
  assert.deepEqual(t.calls, ['closeCancelled']);
});

test('Apply or Discard of waiting redactions goes on closing, unless applying did not happen', async () => {
  let t = side({ apply: true });
  await answerClose('redactionsOnClose', 'apply', t.s);
  assert.deepEqual(t.calls, ['closeWindow']);
  t = side({});
  await answerClose('redactionsOnClose', 'discard', t.s);
  assert.deepEqual(t.calls, ['closeWindow']);
  t = side({ apply: false });
  await answerClose('redactionsOnClose', 'apply', t.s);
  assert.deepEqual(t.calls, ['closeCancelled']);
  t = side({ apply: new Error('no') });
  await answerClose('redactionsOnClose', 'apply', t.s);
  assert.deepEqual(t.calls, ['closeCancelled']);
});
