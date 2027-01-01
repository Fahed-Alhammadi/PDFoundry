// Updater test on the Windows test VM (claude-win-vm): installs an older PDFoundry from its GitHub release, changes a
// setting, lets the app find and download the newest release through its own updater, presses "Restart to update" and
// checks that the new version is installed, starts, keeps the setting, does not open the document of the first start
// again and calls itself the latest. Then it removes everything it made.
//
// Needs the VM's GUI helper (C:\tools\gui-helper) and Playwright (C:\tools\playwright). Run it over SSH from the
// project copy:
//   node C:\work\PDFoundry\desktop\scripts\windows-update-test.mjs --from 3.0.0
// Before a release that changes the updater: --build <folder> takes the installers and latest.json from a folder and
// serves them on 127.0.0.1:8099 (test builds with a throwaway key and that feed in tauri.conf.json).
// Options: --port 9222 (WebView DevTools, 127.0.0.1 only), --keep (leave the install for a look; clean up by hand).
// It refuses to run next to an existing PDFoundry install or data, or another session's C:\work\_gui.lock.
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync, rmSync, mkdirSync } from 'node:fs';
import { createServer } from 'node:http';
import { basename, join } from 'node:path';
import { parseArgs } from 'node:util';
import { attach, pageOf } from 'file:///C:/tools/playwright/webview.mjs';

const { values: o } = parseArgs({ options: {
  from: { type: 'string' }, port: { type: 'string', default: '9222' }, keep: { type: 'boolean', default: false }, build: { type: 'string' },
} });
if (!o.from) throw new Error('--from X.Y.Z is needed (see the top of this file)');

const REPO = 'https://github.com/Fahed-Alhammadi/PDFoundry/releases';
const port = Number(o.port);
const env = process.env;
const folder = join(env.LOCALAPPDATA, 'PDFoundry');
const exe = join(folder, 'pdfoundry.exe');
const data = join(env.APPDATA, 'io.pdfoundry.desktop');
const leftovers = [folder, data, join(env.LOCALAPPDATA, 'io.pdfoundry.desktop')];
const vm = 'C:\\work\\PDFoundry\\_vm';
const shots = join(vm, 'shots');
const lock = 'C:\\work\\_gui.lock';
// The document of the first start, as after a double click. Its time in the list of recent files says when it was opened.
const first = join(vm, 'Start.pdf'); // no space: the installer breaks such a path in two, and then nothing opens
const PAGE = `%PDF-1.4
1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj
2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1>> endobj
3 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]>> endobj
trailer <</Root 1 0 R/Size 4>>
%%EOF
`;
mkdirSync(shots, { recursive: true });

const step = (s) => console.log(`${new Date().toISOString().slice(11, 19)}  ${s}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// Runs PowerShell in the signed-in desktop session (the GUI helper) and returns its output.
const desk = (script, timeout = 120) => execFileSync('pwsh', ['-NoProfile', '-File', 'C:\\tools\\gui-helper\\gui.ps1', '-Timeout', String(timeout)],
  { input: script, encoding: 'utf8' }).trim();
const ps = (cmd) => execFileSync('pwsh', ['-NoProfile', '-Command', cmd], { encoding: 'utf8' }).trim();
const running = () => ps(`(Get-Process pdfoundry -ErrorAction SilentlyContinue | Where-Object Path -eq '${exe}').Id`)
  .split(/\s+/).filter(Boolean).map(Number);
const installedVersion = () => ps(`(Get-Item '${exe}').VersionInfo.ProductVersion`);
const openedAt = () => JSON.parse(readFileSync(join(data, 'recent.json'), 'utf8')).find((f) => basename(f.path) === basename(first))?.opened;
const settings = () => JSON.parse(readFileSync(join(data, 'settings.json'), 'utf8'));

async function start(file) {
  const pid = Number(desk(`(Start-GuiApp -Path '${exe}' ${file ? `-Arguments '${file}' ` : ''}-WebViewDebugPort ${port}).Pid`));
  const browser = await attach(port);
  const page = await pageOf(browser, () => true);
  await page.getByRole('button', { name: 'Settings', exact: true }).click({ timeout: 30_000 });
  return { pid, browser, page };
}

async function stop(pid) {
  if (pid && running().includes(pid)) ps(`Stop-Process -Id ${pid} -Force`);
  for (let i = 0; i < 20 && pid && running().includes(pid); i++) await sleep(500);
}

// ---- refuse to touch anything that isn't ours
const found = leftovers.filter(existsSync);
if (found.length) throw new Error(`PDFoundry is installed or has data here already (${found.join(', ')}): not touching it.`);
if (existsSync(lock)) throw new Error(`${lock} exists: another GUI test runs (${readFileSync(lock, 'utf8').trim()}).`);
writeFileSync(lock, `PDFoundry: windows-update-test.mjs, pid ${process.pid}`);

let pid = null;
let ok = false;
let to = '';
let server = null;
try {
  if (o.build) {
    server = createServer((req, res) => {
      const file = join(o.build, basename(req.url));
      if (!existsSync(file)) return void res.writeHead(404).end();
      res.end(readFileSync(file));
    }).listen(8099, '127.0.0.1');
  }
  const latest = o.build ? JSON.parse(readFileSync(join(o.build, 'latest.json'), 'utf8'))
    : await (await fetch(`${REPO}/latest/download/latest.json`)).json();
  to = latest.version;
  step(`update ${o.from} -> ${to} (newest release)`);
  if (to === o.from) throw new Error(`--from ${o.from} is already the newest release: nothing to update to.`);

  // ---- install the old version, silently, like a user who never touched the defaults
  const setup = join(o.build ?? vm, `PDFoundry-${o.from}-windows-x64.exe`);
  if (!existsSync(setup)) {
    const r = await fetch(`${REPO}/download/desktop-${o.from}/PDFoundry-${o.from}-windows-x64.exe`);
    if (!r.ok) throw new Error(`download of ${o.from} failed: HTTP ${r.status}`);
    writeFileSync(setup, Buffer.from(await r.arrayBuffer()));
  }
  const inst = spawnSync(setup, ['/S'], { stdio: 'inherit' });
  if (inst.status !== 0 || !existsSync(exe)) throw new Error(`installer of ${o.from} failed (exit ${inst.status})`);
  step(`installed ${installedVersion()}`);

  // ---- start it, change a setting, let it find the update
  writeFileSync(first, PAGE);
  let { pid: started, browser, page } = await start(first);
  pid = started;
  step(`started, pid ${pid}`);
  for (let i = 0; i < 40 && !(existsSync(join(data, 'recent.json')) && openedAt()); i++) await sleep(500);
  const opened = openedAt();
  if (!opened) throw new Error(`${first} was not opened`);
  // The document takes the window when it opens.
  await sleep(1_500);
  await page.getByRole('button', { name: 'Settings', exact: true }).click();
  await page.getByRole('radio', { name: 'Dark' }).last().click(); // since 3.2.0 the sidebar has one too
  const restart = page.getByRole('button', { name: 'Restart to update', exact: true });
  // Automatic updates are on by default, so the app may already be downloading; otherwise ask.
  try { await restart.waitFor({ timeout: 20_000 }); } catch {
    await page.getByRole('button', { name: 'Check for updates' }).click();
    step('pressed Check for updates');
    await restart.waitFor({ timeout: 180_000 });
  }
  await page.getByText(`Version ${to} is ready`).first().waitFor({ timeout: 5_000 });
  await page.screenshot({ path: join(shots, `update-01-ready-${o.from}.png`) });
  step(`"Version ${to} is ready to install" shown`);
  if (settings().appearance !== 'dark') throw new Error('the Dark setting was not saved');

  // ---- restart to update: the old process goes, the installer runs, the new version starts by itself
  await restart.click();
  await browser.close().catch(() => {});
  const old = pid;
  for (let i = 0; i < 120 && running().includes(old); i++) await sleep(500);
  if (running().includes(old)) throw new Error('the old version did not quit after Restart to update');
  let next = [];
  for (let i = 0; i < 180 && !(next = running()).length; i++) await sleep(500);
  if (!next.length) throw new Error('no new PDFoundry started after the update');
  pid = next[0];
  const version = installedVersion();
  step(`restarted by the updater: pid ${pid}, installed ${version}`);
  if (version !== to) throw new Error(`installed version is ${version}, not ${to}`);
  await sleep(5_000);
  if (!running().includes(pid)) throw new Error('the updated app did not keep running');
  if (settings().appearance !== 'dark') throw new Error(`the setting was lost: ${JSON.stringify(settings())}`);
  step('the updated app keeps running and kept the Dark setting');
  desk(`Get-GuiWindow -ProcessId ${pid} | Save-GuiShot -Path '${join(shots, 'update-03-after-restart.png')}'`);
  // The version before starts the update, so only an update from 3.2.1 or later leaves the document closed.
  const again = openedAt() !== opened;
  const [major, minor, patch] = o.from.split('.').map(Number);
  const known = major < 3 || (major === 3 && (minor < 2 || (minor === 2 && patch < 1)));
  step(again ? `the document of the first start opened again${known ? ` (known in ${o.from})` : ''}` : 'the document of the first start stayed closed');
  if (again && !known) throw new Error('the update opened the document of the first start again');

  // ---- the updater's restart has no DevTools port: start it again with one and ask for updates
  await stop(pid);
  ({ pid, browser, page } = await start());
  await page.getByRole('button', { name: 'Check for updates' }).click();
  await page.getByText(`Version ${to} is the latest.`).waitFor({ timeout: 60_000 });
  await page.screenshot({ path: join(shots, `update-02-latest-${to}.png`) });
  step(`"Version ${to} is the latest." shown`);
  await browser.close().catch(() => {});
  ok = true;
} finally {
  if (o.keep) step('--keep: install left in place');
  else {
    await stop(pid);
    for (const p of running()) await stop(p);
    const uninstaller = join(folder, 'uninstall.exe');
    if (existsSync(uninstaller)) spawnSync(uninstaller, ['/S'], { stdio: 'inherit' });
    for (let i = 0; i < 60 && existsSync(exe); i++) await sleep(500);
    rmSync(first, { force: true });
    for (const p of leftovers) rmSync(p, { recursive: true, force: true });
    // The installer's registry key (the keys beside it belong to other apps): 3.2.3 and older leave it behind.
    const key = 'HKCU:\\Software\\Fahed Alhammadi\\PDFoundry';
    let kept = true;
    for (let i = 0; i < 10 && (kept = ps(`Test-Path '${key}'`) === 'True'); i++) await sleep(500);
    if (kept) {
      const [major, minor, patch] = to.split('.').map(Number);
      const known = major < 3 || (major === 3 && (minor < 2 || (minor === 2 && patch <= 3)));
      step(`the uninstaller left its registry key behind${known ? ` (known in ${to})` : ''}`);
      if (!known) ok = false;
      ps(`Remove-Item -Recurse -Force -ErrorAction SilentlyContinue '${key}'`);
    }
    // The updater's downloaded installer.
    ps(`Get-ChildItem $env:TEMP -Filter 'PDFoundry-*-updater-*' | Remove-Item -Recurse -Force`);
    const left = leftovers.filter(existsSync);
    step(left.length ? `left behind: ${left.join(', ')}` : 'uninstalled, data removed');
  }
  server?.close();
  rmSync(lock, { force: true });
  step(ok ? 'PASS' : 'FAIL');
}
