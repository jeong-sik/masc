// How sharp a larger picture is where the browser makes a layer of something:
// of what says that it will move, and of what is turned in space.   node run/why.ts OUT
import { createHash } from 'node:crypto'
import { chmod, mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'

const out = join(process.argv[2]!, 'why'), program = (await findBrowser(undefined))!, FRAME = { width: 1080, height: 760, fixed: true, dark: false }
await mkdir(out, { recursive: true })
const page = (body: string, css = '') => `<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>Why</title><style>body{margin:0;padding:40px;background:#fff;color:#000}h1{font:400 150px/1.05 sans-serif;margin:0}${css}</style></head><body>${body}</body></html>`
/** The sheet x1, as it is handed over first, and then larger. */
async function pictures(browser: Browser, html: string, scale = 4): Promise<{ readonly larger: Buffer; readonly ms: number }> {
  const sheet = await draw(browser, html)
  try {
    await sheet.wants(FRAME)
    const shoot = async (times: number) => Buffer.from(String((await sheet.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width: FRAME.width, height: FRAME.height, scale: times } })).data), 'base64')
    await shoot(1)
    const begun = performance.now(), larger = await shoot(scale)
    return { larger, ms: Math.round(performance.now() - begun) }
  } finally { await sheet.close().catch(() => undefined) }
}
/** Black letters on white: how many px are neither, for each 100 that are black. A letter that was drawn small and made larger has a wide grey edge. */
function grey(png: Buffer): string {
  const { data, channels } = readPng(png)
  let edge = 0, black = 0
  for (let i = 0; i < data.length; i += channels) { const n = data[i + 1]!; if (n < 24) black++; else if (n < 232) edge++ }
  return `${((edge / Math.max(1, black)) * 100).toFixed(1)} grey for 100 black`
}
const named = (png: Buffer) => createHash('sha256').update(png).digest('hex').slice(0, 8)
const LETTERS = '밤새 굽는 빵', card = (width: number, css = '') => `<div style="perspective:900px"><div class="card" style="width:${width}px;box-sizing:border-box;height:${Math.round(width * 0.6)}px;font:400 ${Math.round(width / 9)}px/1.2 sans-serif;transform:rotateY(22deg);${css}">${LETTERS} ${LETTERS}</div></div>`
const shapes = `data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"><circle cx="50" cy="50" r="40"/><path d="M110 10h80l-40 80z"/></svg>')}`
const CASES: Readonly<Record<string, string>> = {
  'as it is': page(`<h1>${LETTERS}</h1>`),
  'will-change: transform': page(`<h1 style="will-change:transform">${LETTERS}</h1>`),
  'will-change: auto, and an identity instead': page(`<h1 style="will-change:auto;transform:translate(0)">${LETTERS}</h1>`),
  'will-change: transform on what holds it': page(`<main style="will-change:transform"><h1>${LETTERS}</h1></main>`),
  'will-change: transform on the root': page(`<h1>${LETTERS}</h1>`, 'html{will-change:transform}'),
  'will-change: translate': page(`<h1 style="will-change:translate">${LETTERS}</h1>`),
  'will-change: transform, and turned a little': page(`<h1 style="will-change:transform;rotate:-3deg">${LETTERS}</h1>`),
  'will-change: opacity': page(`<h1 style="will-change:opacity">${LETTERS}</h1>`),
  'will-change: filter': page(`<h1 style="will-change:filter">${LETTERS}</h1>`),
  'translateZ(0)': page(`<h1 style="transform:translateZ(0)">${LETTERS}</h1>`),
  'backface-visibility: hidden': page(`<h1 style="backface-visibility:hidden">${LETTERS}</h1>`),
  'held to the window': page(`<h1 style="position:fixed">${LETTERS}</h1>`),
  'a box that scrolls': page(`<div style="height:400px;overflow:auto"><h1>${LETTERS}</h1><p style="height:900px"></p></div>`),
  'it goes up and down for ever': page(`<h1 style="animation:up 4s infinite">${LETTERS}</h1>`, '@keyframes up{50%{transform:translateY(20px)}}'),
  'it goes up and down for ever, and says so': page(`<h1 style="animation:up 4s infinite;will-change:transform">${LETTERS}</h1>`, '@keyframes up{50%{transform:translateY(20px)}}'),
  'it came up': page(`<h1 style="animation:up 1s both">${LETTERS}</h1>`, '@keyframes up{0%{transform:translateY(20px)}}'),
  ...Object.fromEntries(['opacity:.999', 'filter:contrast(1.01)', 'filter:drop-shadow(0 0 0 #0000)', 'backdrop-filter:blur(2px)', 'mix-blend-mode:multiply', 'mask:linear-gradient(#000 0 0)', 'clip-path:inset(0)', 'overflow:clip;border-radius:20px', 'position:sticky;top:0', 'zoom:1.5', 'scale:1.5;transform-origin:0 0', 'scale:.5;will-change:transform', 'view-transition-name:title', 'contain:strict;height:200px', 'column-count:2', 'writing-mode:vertical-rl;height:600px', 'isolation:isolate;translate:.3px .3px'].map(css => [css, page(`<h1 style="${css}">${LETTERS}</h1>`)])),
  'letters of a drawing': page(`<svg width="1000" height="200" viewBox="0 0 1000 200"><text y="150" font-size="150">${LETTERS}</text></svg>`),
  'letters of a drawing that will change': page(`<svg width="1000" height="200" viewBox="0 0 1000 200"><g style="will-change:transform"><text y="150" font-size="150">${LETTERS}</text></g></svg>`),
  'shapes in an <img>': page(`<img width="800" height="400" src="${shapes}">`), 'shapes in an <img> that will change': page(`<img width="800" height="400" style="will-change:transform" src="${shapes}">`),
  'shapes as a ground': page(`<div style="width:800px;height:400px;background:url(${shapes}) 0 0/800px 400px no-repeat"></div>`), 'shapes as a ground that comes again': page(`<div style="width:800px;height:400px;background:url(${shapes}) 0 0/200px 100px"></div>`),
  'dots by a gradient': page('<div style="width:800px;height:400px;background:radial-gradient(#000 6px,#fff 6.5px) 0 0/26px 26px"></div>'), 'dots by a gradient that will change': page('<div style="width:800px;height:400px;will-change:transform;background:radial-gradient(#000 6px,#fff 6.5px) 0 0/26px 26px"></div>'),
  'turned, but not in depth': page(`<h1 style="transform:rotateX(20deg)">${LETTERS}</h1>`),
  ...Object.fromEntries([300, 460, 700, 1000].map(width => [`turned in depth, ${width} px wide`, page(card(width))])),
}
let browser = await startBrowser(program)
console.log(browser.product)
const KEPT: Readonly<Record<string, string>> = { 'as it is': 'plain', 'will-change: transform': 'will-change', 'turned in depth, 1000 px wide': 'turned', 'turned in depth, 460 px wide': 'turned-460' }
for (const [what, html] of Object.entries(CASES)) {
  const { larger, ms } = await pictures(browser, html).catch((problem: unknown) => { console.log(`${what}: ${String(problem)}`); return { larger: undefined, ms: 0 } })
  if (!larger) continue
  console.log(`${what}: ${grey(larger)}, ${ms} ms`)
  if (KEPT[what]) await writeFile(join(out, `${KEPT[what]}.png`), larger)
}
console.log('== ten times each: how many different pictures')
for (const what of ['as it is', 'will-change: transform', 'will-change: auto, and an identity instead', 'turned in depth, 460 px wide']) {
  const all: string[] = []
  for (let i = 0; i < 10; i++) all.push(named((await pictures(browser, CASES[what]!)).larger))
  console.log(`${what}: ${new Set(all).size} (${all.join(' ')})`)
}
await browser.close()

console.log('== with tiles of 1024 dots')
const larger = '/tmp/with-larger-tiles.sh'
await writeFile(larger, `#!/bin/sh\nexec "${program}" --default-tile-width=1024 --default-tile-height=1024 "$@"\n`)
await chmod(larger, 0o755)
browser = await startBrowser(larger)
for (const what of ['as it is', 'turned in depth, 300 px wide', 'turned in depth, 460 px wide', 'turned in depth, 700 px wide', 'turned in depth, 1000 px wide']) {
  const came = await pictures(browser, CASES[what]!)
  console.log(`${what}: ${grey(came.larger)}, ${came.ms} ms`)
  if (KEPT[what]) await writeFile(join(out, `${KEPT[what]}-tiles.png`), came.larger)
}
await browser.close()
