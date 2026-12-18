# PDFoundry Windows/Linux on Tauri Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Electron desktop app with a Tauri 2 app for Windows and Linux that keeps the existing web interface and PDF engine, release it with the native Mac app as desktop 2.0.0, and fix iOS losing a PDF's title/author on save.

**Architecture:** `desktop/src/ui` and `desktop/src/core` stay as they are. The Electron main process (`desktop/src/main`, `desktop/src/preload`) is rewritten in Rust under `desktop/src-tauri`, behind the same `Bridge` the window already uses (`src/ui/api.ts`). Updates use `tauri-plugin-updater` with minisign signatures made from the project's existing Ed25519 update key.

**Tech Stack:** Tauri 2 (newest stable), Rust stable (local cargo 1.99), TypeScript 7 + esbuild, pdf-lib, pdf.js, tesseract.js 7 (web worker), Swift/PDFKit for the iOS fix.

**Spec:** `docs/superpowers/specs/2026-12-17-tauri-windows-linux-design.md`

## Global Constraints

- Every feature and rule of the Electron app stays; behaviour is ported, not redesigned. Port each Electron test to the new side with the same cases.
- Version 2.0.0 in `desktop/package.json`, `desktop/src-tauri/tauri.conf.json`, `desktop/src-tauri/Cargo.toml`; Mac target MARKETING_VERSION is already 2.0.0. The iOS target stays 1.1.0.
- Identifier `io.pdfoundry.desktop`, product name `PDFoundry`. **Local runs use identifier `io.pdfoundry.desktop.dev` and a data folder under the scratch/temp dir** (`PDFOUNDRY_DATA` env override, debug builds only) so the installed PDFoundry and its data are never touched (§16). Stop only processes you started, by PID.
- PDF bytes cross the IPC as raw binary (`tauri::ipc::Response`, raw request bodies), never JSON arrays.
- Window security: strict CSP (no remote content), capability file grants only the app's commands plus what dialog/updater/opener/clipboard need; no `fs` or `shell` plugin exposed to the window.
- `dev*` commands and the self-test exist only in debug builds (`#[cfg(debug_assertions)]`).
- Update feed `https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/latest.json`; never the GitHub API. Same update key as Sparkle (`UPDATE_SIGNING_KEY`, Ed25519 PEM); public key derived from `Keys/UPDATE_SIGNING_PUBLIC_KEY.pem` (public; reading it is fine). **Never read or print the private key**; tests use a throwaway key generated in the test.
- No secret names, key file names or signing details in README/website. No em dashes in user-facing text.
- iOS behaviour may change only by the info-dictionary fix (Task 8); iOS tests must pass. Never touch the App Store version in review.
- Never `git add -A`. Do not push. Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Mac app untouched except where a task says so; Mac tests (381) must keep passing when shared files change.

## Review Focus

1. A 50+ MB PDF opened, edited and saved on Windows/Linux: must not stall the window (raw bytes, no JSON arrays).
2. Saving over a file another app changed, or that was deleted, while it is open: conflict dialog, never a silent overwrite (Task 2 tests).
3. Closing the window with unsaved changes and with waiting redaction boxes: asked in the right order; Cancel keeps everything (Task 3).
4. Opening a PDF by double-click while the app runs: it opens in the running window, not a second app (Task 3).
5. An update whose signature does not match: refused, nothing installed (Task 5 test with a tampered file).

---

### Task 1: Tauri shell, bridge and build

**Files:**
- Create: `desktop/src-tauri/` (`Cargo.toml`, `build.rs`, `tauri.conf.json`, `capabilities/default.json`, `src/main.rs`, `src/lib.rs`, `src/commands.rs`, `icons/` from `desktop/assets`)
- Create: `desktop/src/ui/bridge.ts` (implements `Bridge` with `@tauri-apps/api`), load it before `app.ts`
- Modify: `desktop/package.json` (version 2.0.0; drop electron, electron-builder, electron-updater, @types/node only if unused; add `@tauri-apps/api`, `@tauri-apps/cli`; scripts `build` = tsc + esbuild UI into `out/`, `tauri:dev`, `tauri:build`, `test`), `desktop/scripts/build.mjs` (UI only), `desktop/tsconfig.json`
- Delete: `desktop/src/main/`, `desktop/src/preload/`, `desktop/electron-builder.json` (only after Task 2-5 move their logic; Task 1 deletes `preload` and `electron-builder.json`, keeps `src/main` types it still imports by moving shared types to `src/ui/types.ts`)

**Interfaces:**
- Produces: Rust command `call(name: String, args: serde_json::Value)` dispatch for JSON commands, and binary commands `read_bytes`, `open_document`, `save_bytes` (raw body; path and flags in headers) used by `bridge.ts`. Event `pdfoundry:event` with `{ event, data }`. `bridge.platform` = `win32 | linux | darwin`.
- Commands in this task: `info` (version from the app, platform, `packaged` = release build, settings, update state `{state:'idle'}`, `canUpdate`, `dark`, `selfTest`, `shots`), `open` (link names from `main.ts` LINKS via opener plugin), `copyText` (clipboard plugin), `setAppearance` (window theme; persisted by Task 2's store, stubbed in memory here).

- [ ] Step 1: Rust test `info_reports_version_and_platform` (version == "2.0.0") and a TS test that `bridge.ts` maps `call` to `invoke('call', {name, args})` (mock `@tauri-apps/api/core`).
- [ ] Step 2: run, see them fail.
- [ ] Step 3: implement; CSP in `tauri.conf.json`; window 1100x760 min 760x520, background `#12141c`/`#f6f4f1` by theme.
- [ ] Step 4: `npm run build`, `npm test`, `cargo test`, `cargo clippy -- -D warnings`, and `npm run tauri:dev` locally with the dev identifier: the start screen appears (screenshot via the computer-use tools is not required; a log line from `info` is enough). Stop the process by PID.
- [ ] Step 5: commit.

### Task 2: Store in Rust

**Files:** Create `desktop/src-tauri/src/store.rs` (+ tests in the same file or `tests/store.rs`); modify `commands.rs`; delete `desktop/test/store.test.ts` once every case is ported.

**Interfaces:** Rust port of `desktop/src/main/store.ts` `Store` with the same methods, rules and JSON file names (`recent.json`, `settings.json`, `Recovery/`, signatures folders); `clean_name` identical to `cleanName`. Commands: `recent`, `openPaths`, `read`, `openDocument`, `save`, `forget`, `pin`, `unpin`, `clearRecent`, `writeRecovery`, `recoveries`, `dropRecovery`, `recover`, `discardRecovery`, `signatures`, `addSignature`, `removeSignature`, `setAutoUpdate`, `setAppearance` (persisted), `partsExisting`, `saveParts`, and the write half of `saveAs`.

- [ ] Step 1: port every `it(...)` of `store.test.ts` as a Rust `#[test]` with the same expectations (conflict `changed` / `missing`, replace, symlink follow, fsync'd exclusive temp + rename, keep-list refusals, ".pdf" added + existing refused, 60-recent cap, pins order, recovery never for password docs, signature kinds apart).
- [ ] Step 2: run, fail. Step 3: implement. Step 4: `cargo test`, clippy. Step 5: commit.

### Task 3: Dialogs, window, menu, open-with

**Files:** Create `desktop/src-tauri/src/window.rs`, `menu.rs`, `dialogs.rs`; modify `lib.rs`, `bridge.ts` (drag-drop paths: `pathOf` returns the path Tauri's `onDragDropEvent` gave for that drop).

**Interfaces:** Commands `openDialog`, `saveAs` (dialog half), `pickPdf`, `pickFolder`, `pickImages`, `pickSignatureImage` (one PNG/JPEG/WebP, max 50 MB), `reveal`, `setDocument`, `closeWindow`, `closeNow`; events `opened`, `menu`, `saveAndClose`, `redactionsOnClose`, `theme`. Plugins: dialog, opener, clipboard-manager, single-instance (argv PDFs → `opened`), file association for `.pdf` in `tauri.conf.json`. Menu items and accelerators as in `main.ts` `menuTemplate` (read it). Print: the window's `window.print()`.

- [ ] Step 1: Rust tests for the close-question decision (`edited`/`redactions` → which question first, what each answer sends) as a pure function, and for argv → PDF paths filtering. Step 2: fail. Step 3: implement. Step 4: tests + local dev run (dev identifier). Step 5: commit.

### Task 4: Make Searchable in a web worker

**Files:** Create `desktop/src/ui/ocr.ts` (worker set-up), modify `desktop/scripts/build.mjs` (copy tesseract.js worker, core wasm and `eng`/`ara` data into `out/ocr/`), `desktop/scripts/check-package-ocr.mjs` (checks the Tauri bundle), delete `desktop/src/main/ocr.ts`; move its word-parsing tests (`ocr.test.ts`) to the new module.

**Interfaces:** `api.ocrPage(png): Promise<OcrWord[]>` and `api.ocrStop()` now run in the window, same `OcrWord` type; no network (worker, core and language paths are local app URLs; CSP allows `worker-src 'self' blob:` and `wasm-unsafe-eval` only if tesseract needs it).

- [ ] Steps: test (word parsing + a real recognition of a rendered "Hello 123" PNG in node if the module allows, else in the self-test), fail, implement, run, commit.

### Task 5: Updates

**Files:** Create `desktop/src-tauri/src/updater.rs`, `desktop/scripts/tauri-update.mjs` (signs files with minisign signatures from the Ed25519 PEM in env `UPDATE_SIGNING_KEY`, writes `latest.json`, derives the minisign public key from a public PEM and refuses a private key whose public half differs from `tauri.conf.json`'s), `desktop/test/tauriUpdate.test.ts`; modify `tauri.conf.json` (`plugins.updater.endpoints`, `pubkey` derived from `Keys/UPDATE_SIGNING_PUBLIC_KEY.pem`), delete `src/main/updater.ts`, `updateSignature.ts`, `latestVersion.ts` and their tests.

**Interfaces:** `UpdateState` unchanged; `checkForUpdates`, `installUpdate`, `setAutoUpdate`; daily background check + download when `autoUpdate`; event `update` with the state; `.deb`/dev builds → `{state:'available', url}`. `tauri-update.mjs sign <file>` → `<file>.sig`; `tauri-update.mjs latest <version> <dir>` → `latest.json` with `windows-x86_64`, `windows-aarch64`, `linux-x86_64`, `linux-aarch64` (AppImage) entries and release-download URLs; `tauri-update.mjs pubkey <public.pem>` prints the config value.

- [ ] Step 1: tests: a throwaway Ed25519 key signs a file; a Rust test verifies the `.sig` with `minisign-verify` against the derived pubkey; a tampered file fails; a mismatched key is refused by the script. Step 2: fail. Step 3: implement. Step 4: run. Step 5: commit.

### Task 6: Self-test and screenshots on Tauri

**Files:** modify `desktop/scripts/selftest.mjs` (build the debug app, start it with `PDFOUNDRY_SELFTEST=<result.json>` / `PDFOUNDRY_SHOTS=<dir>`, dev identifier, temp data folder, wait, read result, stop by PID; Linux under `xvfb-run` when no display), `desktop/src-tauri/src/dev.rs` (`dev*` commands, debug only; `devCapture` writes a PNG of the window: on Windows/Linux use the web view's own capture or a canvas snapshot from `demo.ts`), `desktop/src/ui/demo.ts` only where Electron-specific; the `--reopen` check becomes "close and reopen the window".

- [ ] Steps: run the self-test locally on macOS with the dev identifier (WebKit is close to WebKitGTK); all checks that apply pass; list any check that cannot run under Tauri with the reason. Commit.

### Task 7: Release workflow

**Files:** `.github/workflows/desktop.yml`, `scripts/github-release.sh`, `.github/dependabot.yml` (cargo `/desktop/src-tauri`, weekly Monday, grouped), `scripts/check-desktop-version.sh` (tag vs package.json vs tauri.conf.json vs Cargo.toml vs Mac MARKETING_VERSION; fails on any mismatch).

Jobs: `test` (ubuntu: npm ci, tsc, npm test, cargo test, clippy -D warnings, `npm audit --omit=dev`, `cargo audit`), `selftest` (windows-latest, ubuntu with xvfb + webkit2gtk deps), `package` (windows x64 + arm64 NSIS, ubuntu x64 + ubuntu-24.04-arm AppImage + deb; artifact names `PDFoundry-<v>-<os>-<arch>.<ext>`), existing Swift `macos` job, `release` on tag: version check, `tauri-update.mjs` signs and writes `latest.json` (key only in that step), Mac appcast step as now, publish via `github-release.sh` (asset list updated: no `latest.yml`/`update-signatures.json`). Keep §2a: read-only token default, SHA-pinned actions with version comments, `persist-credentials: false`, `timeout-minutes` everywhere, weekly audit job opens one issue. actionlint + shellcheck clean.

### Task 8: iOS keeps title and author on save

**Files:** the iOS save path in `PDFoundry/Core` (find where the Mac `keepingInfo` lives and where iOS writes), `PDFoundryTests/` new test, `PDFoundry/Resources/WhatsNew.txt`, `AppStore/whatsnew/en-US.txt` ("New in this build").

- [ ] Steps: test (a PDF without an Info dictionary gets a title/author via Document Info, is saved through the iOS path and read back with both), fail, port the Mac fix (shared code, `#if os(iOS)` not needed if the Mac already shares it; Mac tests must pass), iOS 207+ tests and Mac tests pass, commit.

### Task 9: Docs and screenshots

**Files:** `README.md`, `Website/index.html`, `Website/privacy.html`, `desktop/README.md`, `desktop/whatsnew.txt`, `CHANGELOG.md` (`## 2.0.0 (2026-12-17)` desktop: native Mac, Tauri Windows/Linux, **Before you update**: Electron 1.x Windows/Linux installs do not update to 2.0.0 by themselves, download it once), project `CLAUDE.md` is the controller's. Windows/Linux screenshots come from the CI self-test artifacts after the first CI run (controller copies them in).
