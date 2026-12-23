// The app people install has none of the self-test in it (src/ui/demo.ts); the debug app the self-test runs has.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { build } from 'esbuild';
// @ts-expect-error: a plain JavaScript build script, without type declarations.
import { SELF_TEST_MARK, windowBuild } from '../scripts/window.mjs';

for (const selfTest of [false, true]) {
  test(`the window is bundled ${selfTest ? 'with the self-test when it is asked for' : 'without the self-test'}`, async () => {
    const result = await build({ ...windowBuild({ selfTest }), write: false });
    const text = result.outputFiles!.map((f) => f.text).join('');
    const inputs = Object.values(result.metafile!.outputs).flatMap((o) => Object.entries(o.inputs)).filter(([, i]) => i.bytesInOutput > 0).map(([name]) => name);
    assert.ok(inputs.includes('src/ui/app.ts'));
    assert.equal(inputs.includes('src/ui/demo.ts'), selfTest);
    assert.equal(text.includes(SELF_TEST_MARK), selfTest);
  });
}

test('printed pages are measured by the sheet, never by the window', () => {
  const css = readFileSync(new URL('../src/ui/app.css', import.meta.url), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '');
  const print = css.slice(css.indexOf('@media print'), css.indexOf('@media (prefers-reduced-motion'));
  assert.doesNotMatch(print, /\d(vh|vw|vmin|vmax)\b/);
  for (const rule of [/html, body \{ height: 100%; \}/, /#print \{[^}]*height: 100%/, /\.print-page \{[^}]*height: 100%/]) assert.match(css, rule);
});
