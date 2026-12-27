// node run/hold.ts OUT FOLDER [--only-tell]: draws each page that was taken into this folder, as it was
// saved and again as `lift` reads it, and holds both against the picture of the live page, point by point.
// What the page marks as something that a file cannot have is left out, and so is what a live page has to the
// right of its screen, which no drawing shows. A photograph is packed once more,
// so it is held by how far its points are off on average. It ends with 1 when any other point is off by
// more than nobody sees. Where it is only to tell, it does so when the page that was read is farther off than the saved one.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { compose } from '../src/compose.ts'
import { toCss } from '../src/css.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw, type Frame, type Region } from '../src/eyes/look.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'
import { ground } from '../src/ground.ts'
import { lift } from '../src/lift/lift.ts'
import { decided } from '../test/decided.ts'
import { png } from './png.mjs'

interface Known { readonly width: number; readonly height: number; readonly isDark: boolean; readonly lost: readonly Region[]; readonly lossy: readonly Region[] }

/** Steps of 255. The engine itself allows as much where it rounds a colour, and so does the run of `lift`. */
const UNSEEN = 3
/** So far may the points of a photograph be off on average. */
const PACKED = 6
const [folder = '', only] = process.argv.slice(3), out = join(process.argv[2]!, folder)
const browser = await startBrowser((await findBrowser(undefined))!)

const inside = (all: readonly Region[], x: number, y: number) => all.some(r => x >= Math.floor(r.x) - 1 && x <= Math.ceil(r.x + r.width) && y >= Math.floor(r.y) - 1 && y <= Math.ceil(r.y + r.height))

interface Apart { readonly points: number; readonly most: number; readonly box: string; readonly mean: number; readonly picture: Buffer | undefined }
function apart(live: Pixels, drawn: Pixels, { lost, lossy }: Known): Apart {
  let points = 0, most = 0, left = Infinity, top = Infinity, right = -1, bottom = -1, far = 0, packed = 0
  const by = (x: number, y: number) => {
    const i = (y * live.width + x) * live.channels, k = (y * drawn.width + x) * drawn.channels
    return Math.max(...[0, 1, 2].map(part => Math.abs(live.data[i + part]! - drawn.data[k + part]!)))
  }
  const width = Math.min(live.width, drawn.width), height = Math.min(live.height, drawn.height), off = new Uint8Array(width * height)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const step = by(x, y)
    if (inside(lossy, x, y)) { packed++; far += step; continue }
    if (step <= UNSEEN || inside(lost, x, y)) continue
    points++; most = Math.max(most, step); off[y * width + x] = 1
    left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); bottom = Math.max(bottom, y)
  }
  // The live page in grey, and in red where the drawing is another one.
  const picture = points ? png(width, height, (x: number, y: number) => {
    if (off[y * width + x]) return [220, 0, 30]
    const i = (y * live.width + x) * live.channels, grey = 170 + (live.data[i]! + live.data[i + 1]! + live.data[i + 2]!) / 9
    return [grey, grey, grey]
  }) : undefined
  return { points, most, box: points ? `${left},${top} to ${right},${bottom}` : '', mean: packed ? far / packed : 0, picture }
}

async function drawn(html: string, css: string, frame: Frame) {
  const page = await draw(browser, compose({ html, css, lang: 'ko', parts: [], assets: new Map() }).drawn)
  try {
    await page.see(frame)
    return { pixels: await page.pixels(), picture: await page.picture(), refused: page.refused }
  } finally { await page.close() }
}

let failed = 0
for (const file of (await readdir(out)).filter(name => name.endsWith('.json'))) {
  const name = file.slice(0, -'.json'.length), began = performance.now()
  try {
    const known: Known = JSON.parse(await readFile(join(out, file), 'utf8')), html = await readFile(join(out, `${name}.html`), 'utf8'), live = readPng(await readFile(join(out, `${name}.png`)))
    const frame: Frame = { width: known.width, height: known.height, fixed: false, dark: known.isDark }
    const { foundation = '', sheet = '', say, lost } = await lift('page', Buffer.from(html), 'slow-bread', 'ko', browser), took = Math.round(performance.now() - began), { read, values } = decided(foundation)
    await writeFile(join(out, `${name}.foundation.txt`), foundation)
    await writeFile(join(out, `${name}.told.txt`), [...say, '', ...lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`)].join('\n'))
    const all = { saved: await drawn(html, '', frame), lifted: await drawn(sheet, toCss(read, values) + ground(values), frame) }
    console.log(`${name}: ${live.width}x${live.height}, read in ${took} ms into ${values.size} names, ${lost.length} losses told`)
    const off: number[] = []
    for (const [how, { pixels, picture, refused }] of Object.entries(all)) {
      const { points, most, box, mean, picture: where } = apart(live, pixels, known), isOther = pixels.width > live.width || pixels.height !== live.height, isFar = isOther || points > 0 || mean > PACKED
      await writeFile(join(out, `${name}.${how}.webp`), picture)
      if (where) await writeFile(join(out, `${name}.${how}.apart.png`), where)
      if (isFar && only === undefined) failed++
      off.push(isOther ? Infinity : points)
      const of = (100 * points) / (live.width * live.height)
      console.log(`  ${isFar && only === undefined ? 'FAILED ' : ''}${how}: ${isOther ? `it is ${pixels.width}x${pixels.height}; ` : ''}${points ? `${points} points (${of.toFixed(3)}%) by ${most} at most, within ${box}` : 'the same'}${mean ? `, photographs off by ${mean.toFixed(2)} on average` : ''}${refused.length ? `; it asked for ${refused.join(', ').slice(0, 300)}` : ''}`)
    }
    const [saved = 0, lifted = 0] = off
    if (only !== undefined && lifted > saved) { failed++; console.log('  FAILED the page that was read is farther off than the one that was saved') }
  } catch (problem) { failed++; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
process.exitCode = failed ? 1 : 0
