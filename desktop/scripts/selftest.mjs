// Runs the app's own checks in a real window (the Tauri app, a debug build) and fails if any of them does:
//   npm run selftest       the window can be closed and opened again, then the pixel checks of the PDF engine and a
//                          drive through the interface (src/ui/demo.ts)
//   npm run screenshots    fills a throwaway library with sample documents and saves each screen as a PNG into
//                          PDFOUNDRY_SHOTS_DIR (default: a new folder in the system's temp folder, printed at the end)
//
// The app is built once as a debug build with the development identifier (io.pdfoundry.desktop.dev) into
// src-tauri/target/selftest, and started with a throwaway data folder (PDFOUNDRY_DATA), which also holds the web
// view's own data. So the installed PDFoundry and its documents are never touched, and nothing is left behind.
//
// Options: --reopen (only the close-and-reopen check), --screenshots, --no-build (use the binary already built).
// PDFOUNDRY_APP=<binary> starts that binary instead of building one. On Linux without a display (CI) the app runs under
// xvfb-run, with WebKitGTK's GPU paths off (Xvfb has none), and under dbus-run-session when there is no session bus
// (the single-instance check needs one). Needs `npm run build:selftest` first: the window's files are built into the
// binary, and only that build has the self-test in them.
import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { SELF_TEST_MARK } from './window.mjs';

const desktop = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const tauriDir = path.join(desktop, 'src-tauri');
const targetDir = path.join(tauriDir, 'target', 'selftest');
const windows = process.platform === 'win32';

const shots = process.argv.includes('--screenshots');
const reopen = process.argv.includes('--reopen');
const build = !process.argv.includes('--no-build') && !process.env.PDFOUNDRY_APP;
/** The fewest checks a full self-test run has (src/ui/demo.ts). Fewer means part of it never ran. */
const MINIMUM = 200;
/** CI runners are slow: a full run has taken about 4 minutes there. */
const LIMIT_MS = 600_000;

function fail(message) {
  console.error(message);
  process.exit(1);
}

if (build) {
  const bundle = path.join(desktop, 'out', 'ui', 'app.js');
  if (!existsSync(bundle) || !readFileSync(bundle, 'utf8').includes(SELF_TEST_MARK)) {
    fail('Run `npm run build:selftest` first: out/ui is missing, or was built without the self-test.');
  }
  console.log('Building the debug app (src-tauri/target/selftest)…');
  const built = spawnSync('cargo', ['build', '--locked', '--features', 'tauri/custom-protocol'], {
    cwd: tauriDir,
    stdio: 'inherit',
    shell: windows,
    env: { ...process.env, CARGO_TARGET_DIR: targetDir, TAURI_CONFIG: JSON.stringify({ identifier: 'io.pdfoundry.desktop.dev' }) },
  });
  if (built.status !== 0) fail('The app could not be built.');
}
const binary = process.env.PDFOUNDRY_APP ? path.resolve(process.env.PDFOUNDRY_APP) : path.join(targetDir, 'debug', windows ? 'pdfoundry.exe' : 'pdfoundry');
if (!existsSync(binary)) fail(`There is no app at ${binary}.`);

const work = mkdtempSync(path.join(tmpdir(), 'pdfoundry-selftest-'));
const result = path.join(work, 'result.json');

/** Removes the work folder. WebView2 can hold files in it for a moment after the app has exited (EPERM/EBUSY on
 * Windows), so it is tried for a few seconds; if it is still there, that is reported and the run goes on. */
function removeWork() {
  try {
    rmSync(work, { recursive: true, force: true, maxRetries: 10, retryDelay: 500 });
  } catch (e) {
    console.warn(`Could not remove the work folder ${work}: ${e.message}`);
  }
}
const shotsDir = shots ? path.resolve(process.env.PDFOUNDRY_SHOTS_DIR || mkdtempSync(path.join(tmpdir(), 'pdfoundry-screenshots-'))) : null;

const env = { ...process.env };
for (const name of ['PDFOUNDRY_SELFTEST', 'PDFOUNDRY_SHOTS', 'PDFOUNDRY_REOPEN']) delete env[name];
env.PDFOUNDRY_DATA = path.join(work, 'data');
if (reopen) env.PDFOUNDRY_REOPEN = result;
else env.PDFOUNDRY_SELFTEST = result;
if (shotsDir) env.PDFOUNDRY_SHOTS = shotsDir;

// Linux CI runners have no display: a virtual one, larger than the window. WebKitGTK's DMA-BUF renderer and
// compositing need a GPU that Xvfb does not have (the window stays blank or the web process fails without these).
// No session bus either: the single-instance plugin registers the app on D-Bus, so the run gets its own bus.
const headless = process.platform === 'linux' && !process.env.DISPLAY && !process.env.WAYLAND_DISPLAY;
let [command, args] = [binary, []];
if (headless) {
  env.WEBKIT_DISABLE_DMABUF_RENDERER = '1';
  env.WEBKIT_DISABLE_COMPOSITING_MODE = '1';
  [command, args] = ['xvfb-run', ['-a', '-s', '-screen 0 1600x1000x24', binary]];
  if (!process.env.DBUS_SESSION_BUS_ADDRESS) {
    if (spawnSync('dbus-run-session', ['--version'], { stdio: 'ignore' }).status !== 0) {
      removeWork();
      fail('dbus-run-session is missing (package dbus).');
    }
    [command, args] = ['dbus-run-session', ['--', command, ...args]];
  }
}

const started = Date.now();
// Its own process group (not on Windows), so a timeout stops the app and anything it started, and nothing else.
const child = spawn(command, args, { env, cwd: work, stdio: 'inherit', detached: !windows });

/** Ends whatever is left of the run's process group (POSIX): the app's helpers, Xvfb, the session bus. */
function killGroup() {
  if (windows) return;
  try {
    process.kill(-child.pid, 'SIGKILL');
  } catch {}
}

// SIGTERM first; if the app is still there 5 s later, SIGKILL. The exit handler below waits for the app, so this
// timer gets its turn.
let killTimer;
function stop() {
  if (child.exitCode !== null || child.signalCode !== null) return;
  if (windows) {
    spawnSync('taskkill', ['/pid', String(child.pid), '/t', '/f'], { stdio: 'ignore' });
    return;
  }
  try {
    process.kill(-child.pid, 'SIGTERM');
  } catch {
    child.kill('SIGTERM');
  }
  killTimer ??= setTimeout(killGroup, 5000);
}

let timedOut = false;
const timer = setTimeout(() => {
  timedOut = true;
  console.error(`The self-test did not finish within ${LIMIT_MS / 60_000} minutes.`);
  const step = path.join(work, 'result.step');
  if (existsSync(step)) console.error(`It stopped ${readFileSync(step, 'utf8')}.`);
  stop();
}, LIMIT_MS);
// Ctrl+C: stop the app, then the exit handler exits (130). A second Ctrl+C leaves at once.
let interrupted = false;
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => {
  if (interrupted) {
    killGroup();
    process.exit(130);
  }
  interrupted = true;
  stop();
});

child.on('exit', (code, signal) => {
  clearTimeout(timer);
  clearTimeout(killTimer);
  killGroup();
  if (interrupted) {
    removeWork();
    process.exit(130);
  }
  let failed = true;
  if (!timedOut && existsSync(result)) {
    let parsed;
    try {
      parsed = JSON.parse(readFileSync(result, 'utf8'));
    } catch (e) {
      console.error(`The result could not be read: ${e}`);
    }
    if (parsed) {
      const checks = Array.isArray(parsed.checks) ? parsed.checks : [];
      for (const c of checks) console.log(`${c.pass ? 'ok  ' : 'FAIL'} ${c.name}${c.pass || !c.detail ? '' : `\n     ${c.detail}`}`);
      const failures = checks.filter((c) => !c.pass);
      const minimum = reopen ? 1 : shots ? 0 : MINIMUM;
      if (parsed.error) console.error(`The self-test stopped with an error:\n${parsed.error}`);
      if (checks.length < minimum) console.error(`Only ${checks.length} checks ran; at least ${minimum} were expected.`);
      if (failures.length) {
        console.error(`\n${failures.length} of ${checks.length} checks failed:`);
        for (const c of failures) console.error(`  FAIL ${c.name}${c.detail ? `: ${c.detail}` : ''}`);
      }
      failed = !!parsed.error || failures.length > 0 || checks.length < minimum;
      const seconds = Math.round((Date.now() - started) / 1000);
      console.log(failed ? 'Self-test failed.' : `${checks.length} checks passed in ${seconds} s.`);
    }
  } else if (!timedOut) {
    console.error(`The app closed without a result (exit ${signal ?? code}).`);
    console.error('If a development copy of PDFoundry (io.pdfoundry.desktop.dev) is running, quit it first: it takes over a second start.');
  }
  if (shotsDir) {
    const pictures = existsSync(shotsDir) ? readdirSync(shotsDir).filter((f) => f.endsWith('.png')) : [];
    console.log(`${pictures.length} screenshots in ${shotsDir}`);
    if (!pictures.length) failed = true;
  }
  removeWork();
  process.exit(failed ? 1 : 0);
});
