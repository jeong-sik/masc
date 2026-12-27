// node run/real.ts OUT: a screen of masc's own dashboard, with the data of its tests, as the script of the skill took it out
// of a running browser. Font files are left out of such a page, so its letters have to come by the names that it writes. Told is
// how far they are from the live page. That one was drawn on Linux, without Pretendard, and has JetBrains Mono in weight 400 alone:
// where it asks for 700 the browser made the strokes thicker by itself. It ends with 1 when that family does not come or does not draw.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { compose, type Cut, face } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { lettersOf } from '../src/letters.ts'
import { frameOf } from '../src/serve/draft.ts'
import { wantedBy } from '../src/wanted.ts'

/** Steps of 255 that nobody sees. */
const UNSEEN = 3
const MONO = 'JetBrains Mono'
const out = join(process.argv[2]!, 'real'), html = await readFile('run/pages/lanes.html', 'utf8'), live = readPng(await readFile('run/pages/lanes.png')), frame = frameOf('1440')
const fonts = openFonts('/tmp/fonts'), letters = lettersOf([html]), browser = await startBrowser((await findBrowser(undefined))!)
await mkdir(out, { recursive: true })
for (const { family, why } of await openFetcher(fonts).bring(wantedBy([html], new Map()))) { process.exitCode = 1; console.log(`FAILED ${family} did not come: ${why}`) }

/** The words that ask for a family first, each where it stands. */
const places = (family: string) => [...document.querySelectorAll('body *')].flatMap(one => {
  const own = [...one.childNodes].map(n => (n.nodeType === Node.TEXT_NODE ? n.textContent : '')).join('').trim(), style = getComputedStyle(one), { x, y, width, height } = one.getBoundingClientRect()
  return own && width && style.visibility === 'visible' && style.fontFamily.startsWith(`"${family}"`) ? [{ own, weight: style.fontWeight, x, y, width, height }] : []
})
async function drawn(may: (family: string) => boolean, isLevelled: boolean) {
  const page = await draw(browser, compose({ html, css: '', lang: 'ko', parts: [], assets: new Map() }).drawn), cuts = new Map<string, Cut>()
  try {
    for (const used of await page.wants(frame)) for (const cut of (await fonts.wear({ ...used, stack: used.stack.filter(may) }, letters, [])).cuts) cuts.set(`${cut.family} ${cut.weight}`, isLevelled ? cut : { ...cut, level: undefined })
    await page.carry([...cuts.values()].map(cut => face(cut)).join('\n'))
    await page.see(frame)
    return { worn: [...cuts.keys()], pixels: await page.pixels(), picture: await page.picture(), close: await page.picture({ x: 0, y: 0, width: 360, height: 90 }, 4), drew: (await page.fonts()).find(f => f.asked === MONO)?.drew ?? [], words: await page.run(places, MONO) }
  } finally { await page.close() }
}

interface Box { readonly x: number; readonly y: number; readonly width: number; readonly height: number }
/** How many points of a part of the page are other ones than in the live page, and by how much at most. */
function apart(pixels: Pixels, { x, y, width, height }: Box): string {
  let points = 0, most = 0
  for (let row = Math.floor(y); row < Math.min(live.height, pixels.height, y + height); row++) for (let column = Math.floor(x); column < Math.min(live.width, pixels.width, x + width); column++) {
    const i = (row * live.width + column) * live.channels, k = (row * pixels.width + column) * pixels.channels, step = Math.max(...[0, 1, 2].map(part => Math.abs(live.data[i + part]! - pixels.data[k + part]!)))
    if (step > UNSEEN) { points++; most = Math.max(most, step) }
  }
  return points ? `${points} points by ${most} at most` : 'the same'
}

const ways: readonly [name: string, may: (family: string) => boolean, isLevelled: boolean][] = [
  ['no-fonts', () => false, true], ['jetbrains-mono', family => family === MONO, true], ['jetbrains-mono-not-levelled', family => family === MONO, false], ['all-that-it-names', () => true, true],
]
for (const [name, may, isLevelled] of ways) {
  const { worn, pixels, picture, close, drew, words } = await drawn(may, isLevelled), isWrong = may(MONO) && !drew.some(family => family.startsWith(MONO))
  if (isWrong) process.exitCode = 1
  console.log(`${isWrong ? 'FAILED ' : ''}${name}: brought ${worn.join(', ') || 'nothing'}; ${MONO} was drawn by ${drew.join(', ')}`)
  await writeFile(join(out, `${name}.webp`), picture)
  await writeFile(join(out, `${name}.close.webp`), close)
  // On another system the other letters of the page are other ones too.
  if (process.platform !== 'linux') continue
  console.log(`  the page: ${apart(pixels, { x: 0, y: 0, width: live.width, height: live.height })}`)
  for (const { own, weight, ...box } of words) console.log(`  "${own}" in ${weight}: ${apart(pixels, box)}`)
}
await browser.close()
