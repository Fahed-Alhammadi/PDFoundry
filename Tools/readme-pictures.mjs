// Makes the pictures of the README and the guides in docs/assets/ from the current screenshots: the header, and the
// features cut down to what they show; and the website's link preview (Website/assets/share.png). Run it again after the screenshots change:
//   node Tools/readme-pictures.mjs
// Needs Node.js and Google Chrome, nothing to install. CHROME can name another Chrome or Chromium.
import { execFile } from 'node:child_process'
import { mkdtemp, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { promisify } from 'node:util'

const run = promisify(execFile)
const root = fileURLToPath(new URL('../', import.meta.url))
const url = (path) => pathToFileURL(root + path).href
const chrome = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const work = await mkdtemp(join(tmpdir(), 'readme-pictures-'))

/** Draws one HTML page in a throwaway Chrome profile and saves it, with see-through corners. */
async function draw(file, width, height, html, scale = 1.5, folder = 'docs/assets') {
  const page = join(work, `${file}.html`)
  await writeFile(page, `<!doctype html><meta charset="utf-8"><style>
    *{box-sizing:border-box;margin:0}html,body{background:transparent;overflow:hidden}
    body{font-family:-apple-system,"SF Pro Display","Segoe UI",Roboto,sans-serif;-webkit-font-smoothing:antialiased}
    #c{position:relative;width:${width}px;height:${height}px;overflow:hidden}
  </style>${html}`)
  const out = `${root}${folder}/${file}`
  await run(chrome, ['--headless=new', `--user-data-dir=${join(work, 'profile')}`, '--no-first-run', '--hide-scrollbars',
    '--allow-file-access-from-files', '--default-background-color=00000000', `--force-device-scale-factor=${scale}`,
    `--window-size=${width},${height}`, '--virtual-time-budget=4000', `--screenshot=${out}`, pathToFileURL(page).href])
  console.log(file, `${Math.round((await stat(out)).size / 1000)} KB`)
}

try {
  // The header: a page with the app's own three kinds of marks on it (a highlight, a redaction, a signature), next to
  // the real app. The logo and the brand colours (graphite, ember) are used as they are.
  const scene = (more = '') => `<style>
    #c{background:#12141c;border-radius:22px;color:#f2efea}
    #c::before{content:"";position:absolute;inset:0;background:radial-gradient(720px 380px at 74% 118%,rgba(226,81,27,.5),transparent 70%)}
    .page{position:absolute;left:56px;top:56px;width:560px;height:560px;background:#fdfcfa;color:#16181f;border-radius:10px 10px 0 0;padding:34px 46px}
    .page::after{content:"";position:absolute;right:0;top:0;border:27px solid;border-color:#12141c #12141c #cdd2de #cdd2de;border-bottom-left-radius:8px}
    .brand{display:flex;align-items:center;gap:14px;font-size:27px;font-weight:600;letter-spacing:-.01em}
    .brand img{width:46px;border-radius:11px}
    .line{position:absolute;left:46px;font-size:62px;line-height:1;font-weight:600;letter-spacing:-.035em;white-space:nowrap}
    .hl{background:#ffd84d;border-radius:5px;padding:2px 12px 8px;margin-left:-12px}
    .bar{display:inline-block;background:#12141c;width:150px;height:58px;border-radius:3px;vertical-align:-9px;margin-left:16px}
    .rule{position:absolute;left:46px;right:46px;top:440px;border-top:2px solid #b9bcc6}
    .small{position:absolute;left:46px;top:454px;font-size:17px;color:#4d515c}
    .ink{position:absolute;left:236px;top:338px;width:280px}
    .window{position:absolute;left:676px;top:92px;width:900px;border-radius:12px;box-shadow:0 26px 70px -18px #000}
    .phone{position:absolute;left:910px;top:52px;width:262px;border-radius:40px;border:7px solid #05060a;box-shadow:0 30px 70px -10px #000}
    ${more}
  </style><div id="c">
    <img class="window" src="${url('screenshots/desktop/macos/11-tools.png')}">
    <img class="phone" src="${url('screenshots/ios/iphone-6.9/08-fill-sign.png')}">
    <div class="page">
      <div class="brand"><img src="${url('Website/assets/icon.png')}">PDFoundry</div>
      <div class="line" style="top:136px"><span class="hl">Mark it up.</span></div>
      <div class="line" style="top:238px">Black it<span class="bar"></span></div>
      <div class="line" style="top:352px">Sign it.</div>
      <svg class="ink" viewBox="0 0 280 110" fill="none" stroke="#e2511b" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"><path d="M10 92C26 50 44 12 60 14c18 3 2 74 14 78 14 4 20-46 36-46 14 0 4 40 18 40 13 0 18-30 32-30 12 0 6 24 18 24 14 0 20-20 34-20 12 0 10 14 24 12 12-2 20-10 30-18"/></svg>
      <div class="rule"></div><div class="small">On your phone and your computer. Never on a server.</div>
    </div>
  </div>`
  await draw('header.png', 1280, 560, scene(), 1.35)
  // Shown when the website is shared. No rounded corners: the places that show it cut it themselves.
  await draw('share.png', 1200, 630, scene('#c{border-radius:0}.page{left:48px;top:88px;width:540px}.window{left:640px;top:150px}.phone{left:850px;top:72px;width:290px;border-radius:44px}'), 1, 'Website/assets')

  // Cut to the part that matters. x, y: where the cut starts in the screenshot, in its own pixels.
  const cut = (file, shot, x, y, width, height, from) => draw(file, width, height, `<div id="c" style="border-radius:14px">
    <img src="${url(`screenshots/${shot}.png`)}" style="position:absolute;width:${from}px;left:${-x}px;top:${-y}px"></div>`, 1)
  await cut('redact.png', 'desktop/macos/18-redact', 226, 0, 954, 768, 1180)
  await cut('tools.png', 'desktop/macos/11-tools', 226, 6, 954, 580, 1180)
  await cut('pages.png', 'desktop/macos/04-pages', 122, 26, 936, 344, 1180)
  await cut('form.png', 'desktop/macos/15-form', 226, 0, 954, 768, 1180)

  // Phone screens at reading size (shown about 260 px wide).
  for (const [file, shot, width, height] of [
    ['iphone-sign.png', 'ios/iphone-6.9/08-fill-sign', 1320, 2868],
    ['iphone-markup.png', 'ios/iphone-6.9/13-shapes-comment', 1320, 2868],
    ['android-sign.png', 'android/phone/02-fill-sign', 1080, 2400],
    ['android-library.png', 'android/phone/01-library', 1080, 2400],
  ]) {
    await draw(file, 260, Math.round((260 * height) / width), `<div id="c" style="border-radius:26px;border:1px solid #8a8d9666">
      <img src="${url(`screenshots/${shot}.png`)}" style="display:block;width:100%"></div>`, 2)
  }
} finally {
  await rm(work, { recursive: true, force: true })
}
