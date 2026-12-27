// Why a page of a release is drawn a hair otherwise than its drawing. Draws each of its pages several times and tells
// whether that comes out the same each time, at which letters it differs from page.html, and how far the letters, the
// boxes and the texts stand from where page.html has them. The fonts are changed over as well: the page with the whole
// ones, the sheet with the cut ones, and every letter alone with both.
//   node run/again.ts SITE NAME OUT
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'
import { type Page, startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'
import { lengthOf } from '../src/frames.ts'
import { frameOf } from '../src/serve/draft.ts'
import { fineness } from '../src/studio.ts'
import { visit } from '../test/visit.ts'

type Placed = readonly [what: string, x: number, y: number, w: number, h: number]
interface Look { readonly png: Buffer; readonly picture: Pixels; readonly scale: number; readonly letters: readonly Placed[]; readonly boxes: readonly Placed[]; readonly texts: number; readonly fonts: string; readonly blobs: readonly string[]; readonly log: string }

const [site = '', name = '', out = ''] = process.argv.slice(2), release = join(site, name), TIMES = 5, SEEN = 16
const eyes = await startBrowser((await findBrowser(undefined))!)
await mkdir(out, { recursive: true })
const read = (file: string) => readFile(join(release, file), 'utf8').catch(() => '')

/** Runs in the page: where every letter and every box stands, and how many texts there are. */
function places() {
  const letters: unknown[] = [], boxes: unknown[] = [], walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), range = document.createRange()
  let texts = 0
  for (let node = walker.nextNode() as Text | null; node; node = walker.nextNode() as Text | null) {
    if (node.parentElement!.closest('script, style, template')) continue
    let drawn = false
    for (let i = 0; i < node.data.length; i++) {
      if (!node.data[i]!.trim()) continue
      range.setStart(node, i); range.setEnd(node, i + 1)
      const r = range.getClientRects()[0]
      if (r) { drawn = true; letters.push([node.data[i], r.x + scrollX, r.y + scrollY, r.width, r.height]) }
    }
    if (drawn) texts++
  }
  for (const e of document.body.querySelectorAll('*')) {
    if (e.id === 'root' || e.matches('script, style, link, template')) continue
    const r = e.getBoundingClientRect()
    boxes.push([e.localName, r.x + scrollX, r.y + scrollY, r.width, r.height])
  }
  return { letters, boxes, texts }
}

/** The fonts that the browser took, with the letters that each of them drew. */
async function fontsIn(page: Page): Promise<string> {
  await page.call('DOM.enable'); await page.call('CSS.enable')
  const { root } = await page.call('DOM.getDocument', { depth: -1 }) as { root: Node_ }, left = [root], counts = new Map<string, number>()
  for (let node = left.pop(); node; node = left.pop()) {
    left.push(...node.children ?? [])
    if (!node.children?.some(c => c.nodeType === 3 && c.nodeValue?.trim()) || /^(?:STYLE|SCRIPT|TITLE)$/.test(node.nodeName)) continue
    const { fonts } = await page.call('CSS.getPlatformFontsForNode', { nodeId: node.nodeId }) as { fonts: { familyName: string; isCustomFont: boolean; glyphCount: number }[] }
    for (const f of fonts) { const key = `${f.familyName}${f.isCustomFont ? '' : ' (of the machine)'}`; counts.set(key, (counts.get(key) ?? 0) + f.glyphCount) }
  }
  return [...counts].sort(([a], [b]) => (a < b ? -1 : 1)).map(([font, n]) => `${font} ${n}`).join(', ')
}
interface Node_ { readonly nodeId: number; readonly nodeType: number; readonly nodeName: string; readonly nodeValue?: string; readonly children?: readonly Node_[] }

/** What the browser is told to paint: the place of every text as it goes to the painter. */
async function paintedIn(page: Page): Promise<{ readonly blobs: readonly string[]; readonly log: string }> {
  try {
    const changed = new Promise<{ layers?: { layerId: string; drawsContent: boolean }[] }>((done, fail) => { page.on('LayerTree.layerTreeDidChange', p => { if (p['layers']) done(p as never) }); setTimeout(() => fail(new Error('no layers in five seconds')), 5000) })
    await page.call('LayerTree.enable')
    const { layers = [] } = await changed, all: { method: string; params?: Record<string, unknown> }[] = []
    for (const { layerId, drawsContent } of layers) if (drawsContent) {
      const made = await page.call('LayerTree.makeSnapshot', { layerId }).catch(() => undefined)
      if (!made) continue
      const { commandLog } = await page.call('LayerTree.snapshotCommandLog', { snapshotId: made['snapshotId'] }) as { commandLog: typeof all }
      all.push(...commandLog)
    }
    await page.call('LayerTree.disable')
    return { blobs: all.filter(c => /text|glyph/i.test(c.method)).map(c => JSON.stringify(c.params, (key, value) => (key === 'paint' || key === 'flags' ? undefined : value))), log: JSON.stringify(all) }
  } catch (problem) { return { blobs: [`not read: ${problem instanceof Error ? problem.message : String(problem)}`], log: '' } }
}

async function look(file: string, frame: string, all = true): Promise<Look> {
  const page = await visit(eyes, file, frame), asked = frameOf(frame)
  // React draws in its own time, after the page has been read.
  await page.run(async () => {
    const root = document.getElementById('root')
    for (let turns = 0; root && turns < 250 && !root.firstElementChild; turns++) await new Promise(done => setTimeout(done, 20))
    document.body.getBoundingClientRect()
    await Promise.all([document.fonts.ready, ...[...document.images].map(i => i.decode().catch(() => undefined))])
  })
  const long = await page.run(() => document.documentElement.scrollHeight), whole = { x: 0, y: 0, width: asked.width, height: lengthOf(asked, long) }, scale = fineness({ frame: asked, whole })
  const { letters, boxes, texts } = await page.run(places) as { letters: Placed[]; boxes: Placed[]; texts: number }
  const { data } = await page.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { ...whole, scale } }), png = Buffer.from(String(data), 'base64')
  const fonts = all ? await fontsIn(page) : '', { blobs, log } = all ? await paintedIn(page) : { blobs: [], log: '' }
  await page.close()
  return { png, picture: readPng(png), scale, letters, boxes, texts, fonts, blobs, log }
}

const round = (n: number) => Math.round(n * 1e6) / 1e6
/** How far what stands in one page stands from where it is in the other. */
function moved(what: string, mine: readonly Placed[], theirs: readonly Placed[]): string {
  const at = theirs.findIndex((t, i) => mine[i]?.[0] !== t[0])
  if (at >= 0 || mine.length !== theirs.length) return `${mine.length} ${what} and not ${theirs.length}, the first other one is ${JSON.stringify(mine[at] ?? mine.at(-1))} for ${JSON.stringify(theirs[at])}`
  const far = [1, 2, 3, 4].map(k => Math.max(0, ...theirs.map((t, i) => Math.abs(Number(t[k]) - Number(mine[i]![k]))))), others = theirs.filter((t, i) => t.some((v, k) => k > 0 && v !== mine[i]![k])).length
  return others ? `${others} of ${theirs.length} ${what} stand elsewhere, by at most ${far.map((f, k) => `${'xywh'[k]} ${round(f)}`).join(', ')}` : `all ${theirs.length} ${what} stand where they do`
}

/** At which points two pictures differ, and which letters stand there. */
function apart(mine: Look, theirs: Look): string {
  const a = mine.picture, b = theirs.picture
  if (a.width !== b.width || a.height !== b.height) return `${a.width}x${a.height} and not ${b.width}x${b.height}`
  const off = new Uint8Array(a.width * a.height)
  let points = 0, strong = 0, most = 0
  for (let i = 0; i < off.length; i++) {
    let d = 0
    for (let c = 0; c < 3; c++) d = Math.max(d, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (!d) continue
    off[i] = d; points++; most = Math.max(most, d); if (d > SEEN) strong++
  }
  if (!points) return 'the same picture'
  const { scale } = theirs, there: string[] = []
  let inLetters = 0, count = 0
  for (const [k, [letter, x, y, w, h]] of theirs.letters.entries()) {
    let n = 0, far = 0
    for (let py = Math.max(0, Math.floor(y * scale)); py < Math.min(a.height, Math.ceil((y + h) * scale)); py++) for (let px = Math.max(0, Math.floor(x * scale)); px < Math.min(a.width, Math.ceil((x + w) * scale)); px++) {
      const at = py * a.width + px
      if (off[at]) { n++; far = Math.max(far, off[at]!); off[at] = 0 }
    }
    if (!n) continue
    inLetters += n; count++
    const now = mine.letters[k]
    if (there.length < 24) there.push(`${letter} at ${round(x)},${round(y)}${now && now[0] === letter && now[1] !== x ? `, now ${round(now[1])}` : ''} (${n} points, at most ${far})`)
  }
  return `${points} points differ, ${strong} by more than ${SEEN}, at most ${most}. ${inLetters} of them are in ${count} letters: ${there.join('; ')}`
}

async function tell(way: string, mine: Look, theirs: Look, frame: string): Promise<boolean> {
  const said = apart(mine, theirs)
  console.log(`  ${way} against page.html: ${said}`)
  console.log(`    ${moved('letters', mine.letters, theirs.letters)}; ${moved('boxes', mine.boxes, theirs.boxes)}; ${mine.texts} texts and ${theirs.texts} in page.html${mine.fonts === theirs.fonts ? '' : `; fonts ${mine.fonts} and not ${theirs.fonts}`}`)
  const others = theirs.blobs.flatMap((b, i) => (mine.blobs[i] === b ? [] : [`${mine.blobs[i]?.slice(0, 200)} for ${b.slice(0, 200)}`]))
  console.log(`    ${mine.blobs.length} texts painted and ${theirs.blobs.length} in page.html, ${mine.blobs.length === theirs.blobs.length ? `${others.length} of them otherwise${others.length ? `: ${others.slice(0, 5).join(' | ')}` : ''}` : `the first is ${mine.blobs[0]?.slice(0, 200)}`}`)
  if (said === 'the same picture') return true
  const file = `${way.replace(/[^\w]+/g, '-')}.${frame.replace(' ', '-')}`
  await writeFile(join(out, `${file}.png`), mine.png); await writeFile(join(out, `page.${frame.replace(' ', '-')}.png`), theirs.png)
  if (mine.log) { await writeFile(join(out, `${file}.painted.json.gz`), gzipSync(mine.log)); await writeFile(join(out, `page.${frame.replace(' ', '-')}.painted.json.gz`), gzipSync(theirs.log)) }
  return false
}

const page = await read('page.html'), sheet = await read('sheet.html'), RULES = /^@font-face \{.*\}$/gm
const wholes = [...`${await read('fonts.css')}\n${await read('foundation.css')}`.matchAll(RULES)].map(m => m[0]), cuts = [...page.matchAll(RULES)].map(m => m[0])
const pairs = cuts.map((cut, i) => ({ cut, whole: wholes[i] ?? '' })), isPaired = pairs.length > 0 && pairs.every(p => p.whole.split('src:')[0] === p.cut.split('src:')[0])
if (pairs.length && !isPaired) console.log('NOT RIGHT: the rules for the fonts are other ones in page.html than in the files')
/** Lets a page load what lies beside it. */
const free = (html: string) => html.replace(/<meta http-equiv="Content-Security-Policy"[^>]*>/, '')
const put = async (file: string, html: string) => { await writeFile(join(release, file), html); return join(release, file) }
const inside = async (rule: string) => { const [, address = ''] = /url\("([^"]+)"\)/.exec(rule) ?? [], data = (await readFile(join(release, address))).toString('base64'); return rule.replace(/url\("[^"]+"\)/, () => `url(data:font/woff2;base64,${data})`) }
const withFonts = (to: ReadonlyMap<string, string>) => free(page).replace(RULES, rule => to.get(rule) ?? rule)
const withWhole = withFonts(new Map(pairs.map(p => [p.cut, p.whole])))

const ways: { readonly way: string; readonly file: string; readonly times: number }[] = [
  { way: 'page.html', file: join(release, 'page.html'), times: TIMES }, { way: 'sheet.html', file: join(release, 'sheet.html'), times: TIMES },
  ...(existsSync(join(site, `${name}.html`)) ? [{ way: 'React', file: join(site, `${name}.html`), times: TIMES }] : []),
]
if (isPaired) {
  ways.push({ way: 'page.html with the whole fonts', file: await put('page.whole.html', withWhole), times: 2 })
  const inlined = new Map(await Promise.all(pairs.map(async p => [p.cut, await inside(p.whole)] as const)))
  ways.push({ way: 'page.html with the whole fonts inside', file: await put('page.whole-inside.html', withFonts(inlined)), times: 2 })
  const LINK = '<link rel="stylesheet" href="fonts.css">'
  if (sheet.includes(LINK)) ways.push({ way: 'sheet.html with the cut fonts', file: await put('sheet.cut.html', free(sheet).replace(LINK, () => `<style>${cuts.join('\n')}</style>`)), times: 2 })
}

try {
  const frames = (await readdir(join(release, 'drawings'))).sort().map(d => d.replace('.webp', '').replace('-', ' '))
  for (const frame of frames) {
    let theirs: Look | undefined
    for (const { way, file, times } of ways) {
      const looks: Look[] = []
      for (let i = 0; i < times; i++) looks.push(await look(file, frame, i === 0))
      const [mine] = looks as [Look], other = looks.find(l => !l.png.equals(mine.png))
      console.log(`${name}, ${way} at ${frame}: ${other ? `ANOTHER PICTURE in ${looks.filter(l => !l.png.equals(mine.png)).length} of ${times} times, ${apart(other, mine)}` : `the same picture ${times} times`}`)
      if (theirs) await tell(way, mine, theirs, frame)
      else { theirs = mine; console.log(`  ${mine.letters.length} letters, ${mine.fonts}`) }
    }
  }

  // Which way of setting words makes the two fonts differ. Each is switched off in both pages.
  if (isPaired) for (const change of ['', 'text-spacing-trim: space-all', 'text-autospace: no-autospace', 'font-kerning: none', 'font-feature-settings: "chws" 0, "calt" 0, "liga" 0, "locl" 0', 'letter-spacing: 0', 'text-wrap: wrap', 'text-rendering: optimizeSpeed']) for (const frame of frames) {
    const style = change && `<style>* { ${change} !important }</style>`, add = (html: string) => html.replace('</head>', () => `${style}</head>`)
    const cut = await look(await put('page.a.html', add(free(page))), frame, false), whole = await look(await put('page.b.html', add(withWhole)), frame, false)
    console.log(`${name} at ${frame} with ${change || 'nothing changed'}: the cut and the whole fonts, ${apart(whole, cut)}`)
  }

  // Every letter alone, in the sizes and weights that the page has, at four places between two points.
  if (isPaired) {
    const families = cuts.map(rule => /font-family: "([^"]+)"/.exec(rule)?.[1] ?? '').filter((f, i, all) => all.indexOf(f) === i), shown = await visit(eyes, join(release, 'page.html'), '1440')
    const used = await shown.run((families: readonly string[]) => {
      const all: Record<string, string> = {}, walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
      for (let node = walker.nextNode() as Text | null; node; node = walker.nextNode() as Text | null) {
        const own = getComputedStyle(node.parentElement!), family = families.find(f => own.fontFamily.includes(f))
        if (!family || !node.data.trim() || !node.parentElement!.getClientRects().length) continue
        const key = JSON.stringify([family, own.fontWeight, own.fontSize])
        all[key] = [...new Set((all[key] ?? '') + node.data.replace(/\s/g, ''))].join('')
      }
      return all
    }, families)
    await shown.close()
    const OFFSETS = [0, 0.25, 0.5, 0.75], WIDE = 1440, safe = (t: string) => t.replaceAll('&', '&amp;').replaceAll('<', '&lt;')
    let others = 0, all = 0
    for (const [key, letters] of Object.entries(used)) {
      const [family, weight, size] = JSON.parse(key) as [string, string, string], cell = Math.ceil(parseFloat(size) * 2), row = Math.floor(WIDE / cell), cells = [...letters].flatMap(letter => OFFSETS.map(offset => ({ letter, offset })))
      const body = cells.map(({ letter, offset }, i) => `<b style="left:${(i % row) * cell + 4 + offset}px;top:${Math.floor(i / row) * cell + 4}px">${safe(letter)}</b>`).join('')
      const html = (rules: readonly string[]) => `<!doctype html><html lang="ko"><head><meta charset="utf-8"><style>${rules.join('\n')}\nbody { margin: 0; position: relative; height: ${Math.ceil(cells.length / row) * cell}px; background: #fff; color: #000 } b { position: absolute; white-space: pre; font: ${weight} ${size}/1.4 "${family}"; font-synthesis: none }</style></head><body>${body}</body></html>`
      const [cut, whole] = [await look(await put('cells.cut.html', html(cuts)), '1440', false), await look(await put('cells.whole.html', html(wholes)), '1440', false)]
      const bad: string[] = [], { width, data, channels } = cut.picture
      for (const [i, { letter, offset }] of cells.entries()) {
        let n = 0, far = 0
        for (let y = Math.floor(i / row) * cell; y < (Math.floor(i / row) + 1) * cell; y++) for (let x = (i % row) * cell; x < ((i % row) + 1) * cell; x++) { const at = (y * width + x) * channels, d = Math.abs(data[at]! - (whole.picture.data[at] ?? 0)); if (d) { n++; far = Math.max(far, d) } }
        if (n) bad.push(`${letter}+${offset} (${n}, ${far})`)
      }
      all += cells.length; others += bad.length
      if (bad.length) { console.log(`  ${family} ${weight} ${size}: ${bad.length} of ${cells.length} letters alone are drawn otherwise with the whole font: ${bad.slice(0, 30).join(' ')}; ${moved('letters', whole.letters, cut.letters)}`); await writeFile(join(out, `cells.${family}.${weight}.${size}.cut.png`), cut.png); await writeFile(join(out, `cells.${family}.${weight}.${size}.whole.png`), whole.png) }
    }
    console.log(`${name}: ${others} of ${all} letters alone are drawn otherwise with the whole fonts, in ${Object.keys(used).length} sizes and weights`)
  }
  console.log(`${process.platform}, ${eyes.product}`)
} finally { await eyes.close() }
