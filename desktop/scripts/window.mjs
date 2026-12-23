// How the window is bundled (esbuild). `selfTest` builds it with the self-test and the screenshots in it
// (src/ui/demo.ts), for the debug app scripts/selftest.mjs runs; without it nothing of them is in the bundle.
export const windowBuild = ({ selfTest = false, production = true } = {}) => ({
  metafile: true,
  bundle: true,
  platform: 'browser',
  format: 'esm',
  // The system web views: WebKit on the Mac, WebView2 (Chromium) on Windows, WebKitGTK on Linux.
  target: ['chrome120', 'safari17'],
  define: { SELF_TEST: String(selfTest) },
  sourcemap: !production,
  minify: production,
  logLevel: 'warning',
  entryPoints: ['src/ui/app.ts'],
  outfile: 'out/ui/app.js',
});

/** Only the self-test calls this: a bundle with this name in it has the self-test. */
export const SELF_TEST_MARK = 'devDone';
