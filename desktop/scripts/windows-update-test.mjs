// Updater test on the Windows test VM (claude-win-vm): installs an older PDFoundry from its GitHub release, changes a
// setting, lets the app find and download the newest release through its own updater, presses "Restart to update" and
// checks that the new version is installed, starts, keeps the setting and calls itself the latest. Then it removes
// everything it made.
//
// Needs the VM's GUI helper (C:\tools\gui-helper) and Playwright (C:\tools\playwright). Run it over SSH from the
// project copy:
//   node C:\work\PDFoundry\desktop\scripts\windows-update-test.mjs --from 3.0.0
// Options: --port 9222 (WebView DevTools, 127.0.0.1 only), --keep (leave the install for a look; clean up by hand).
// It refuses to run next to an existing PDFoundry install or data, or another session's C:\work\_gui.lock.
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync, rmSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { attach, pageOf } from 'file:///C:/tools/playwright/webview.mjs';

const { values: o } = parseArgs({ options: {
  from: { type: 'string' }, port: { type: 'string', default: '9222' }, keep: { type: 'boolean', default: false },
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
const settings = () => JSON.parse(readFileSync(join(data, 'settings.json'), 'utf8'));

async function start() {
  const pid = Number(desk(`(Start-GuiApp -Path '${exe}' -WebViewDebugPort ${port}).Pid`));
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
try {
  const latest = await (await fetch(`${REPO}/latest/download/latest.json`)).json();
  const to = latest.version;
  step(`update ${o.from} -> ${to} (newest release)`);
  if (to === o.from) throw new Error(`--from ${o.from} is already the newest release: nothing to update to.`);

  // ---- install the old version, silently, like a user who never touched the defaults
  const setup = join(vm, `PDFoundry-${o.from}-windows-x64.exe`);
  if (!existsSync(setup)) {
    const r = await fetch(`${REPO}/download/desktop-${o.from}/PDFoundry-${o.from}-windows-x64.exe`);
    if (!r.ok) throw new Error(`download of ${o.from} failed: HTTP ${r.status}`);
    writeFileSync(setup, Buffer.from(await r.arrayBuffer()));
  }
  const inst = spawnSync(setup, ['/S'], { stdio: 'inherit' });
  if (inst.status !== 0 || !existsSync(exe)) throw new Error(`installer of ${o.from} failed (exit ${inst.status})`);
  step(`installed ${installedVersion()}`);

  // ---- start it, change a setting, let it find the update
  let { pid: started, browser, page } = await start();
  pid = started;
  step(`started, pid ${pid}`);
  await page.getByRole('radio', { name: 'Dark' }).click();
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
    for (const p of leftovers) rmSync(p, { recursive: true, force: true });
    // The NSIS installer's language key (Cloudy's key beside it is not ours) and the updater's downloaded installer.
    ps(`Remove-Item -Recurse -Force -ErrorAction SilentlyContinue 'HKCU:\\Software\\Fahed Alhammadi\\PDFoundry'`);
    ps(`Get-ChildItem $env:TEMP -Filter 'PDFoundry-*-updater-*' | Remove-Item -Recurse -Force`);
    const left = leftovers.filter(existsSync);
    step(left.length ? `left behind: ${left.join(', ')}` : 'uninstalled, data removed');
  }
  rmSync(lock, { force: true });
  step(ok ? 'PASS' : 'FAIL');
}
