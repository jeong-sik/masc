import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { type Area, type LayoutBox, isWords } from './kinds.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { screenOf } from '../src/native/tree.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
import { AT, laidAgain } from '../test/native/relaid.ts'

const out = process.argv[2]!, WIDTHS = [360, 390, 430], ONLY = process.env.ONLY?.split(',')
await mkdir(out, { recursive: true })
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
const report: string[] = []
interface Seen extends Area { readonly inline: boolean }
const areas = (box: LayoutBox, all = new Map<string, Seen>()): Map<string, Seen> => { if (box.mark && box.at) all.set(box.mark, { ...box.at, inline: box.style['display'] === 'inline' && !/^(svg|img)$/.test(box.tag) }); for (const kid of box.kids) if (!isWords(kid)) areas(kid, all); return all }
for (const file of (await readdir('scripts/planted')).filter(f => f.endsWith('.html') && (!ONLY || ONLY.includes(f.slice(0, -5))))) {
  const name = file.slice(0, -5), html = await readFile(join('scripts/planted', file), 'utf8')
  await fetcher.bring(wantedBy([html], new Map()))
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }
  try {
    const at390 = readFrame('390')!, from = performance.now(), box = await hand.layout(job, at390), took = performance.now() - from
    const { screen, lost } = screenOf(box, { frame: at390, pictureAt: () => undefined })
    await writeFile(join(out, `${name}.screen.json`), JSON.stringify(screen, null, 1))
    await writeFile(join(out, `${name}.390.layout.json`), JSON.stringify(box))
    const made = await hand.make({ ...job, frames: [at390] }), faces = /<style data-from="fonts">([^]*?)<\/style>/.exec(made.page)?.[1] ?? ''
    const dressed = (turns: boolean) => laidAgain(screen, turns).replace('<style>', `<style>${faces}</style><style>`)
    await writeFile(join(out, `${name}.390.webp`), made.shown[0]!.picture)
    const again = await draw(browser, dressed(false)), painted = await draw(browser, dressed(true))
    const lines: string[] = []
    for (const width of WIDTHS) {
      const frame = readFrame(`${width}`)!, layout = await hand.layout(job, frame), was = areas(layout)
      if (width !== 390) await writeFile(join(out, `${name}.${width}.layout.json`), JSON.stringify(layout))
      await again.wants(frame)
      const is = new Map(await again.run((AT: string) => [...document.querySelectorAll(`[${AT}]`)].map(e => { const r = e.getBoundingClientRect(); return [e.getAttribute(AT)!, { x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height }] as const }), AT))
      const far = [...is].flatMap(([mark, b]) => { const a = was.get(mark); return a ? [{ mark, a, b, off: Math.max(Math.abs(a.x - b.x), Math.abs(a.w - b.w), a.inline ? 0 : Math.abs(a.h - b.h)), y: a.inline ? 0 : Math.abs(a.y - b.y) }] : [] })
      const good = far.filter(f => f.off <= 1).length, level = far.filter(f => f.y <= 2).length
      lines.push(`  ${width}: ${far.length} boxes, x·w·h within 1px ${Math.round((100 * good) / far.length)}%, y within 2px ${Math.round((100 * level) / far.length)}%`)
      const worst = far.filter(f => f.off > 1).sort((a, b) => b.off - a.off).slice(0, width === 390 ? 14 : 4), show = ({ x, y, w, h }: Area) => [x, y, w, h].map(n => n.toFixed(1)).join(' ')
      for (const { mark, a, b } of worst) lines.push(`      ${mark}  ${show(a)}  ->  ${show(b)}`)
    }
    const seen = await painted.see(at390)
    await writeFile(join(out, `${name}.again.webp`), await painted.picture(undefined, 2))
    void seen
    report.push(`${name}: read in ${took.toFixed(0)} ms`, ...lines, ...lost.map(l => `    ${l.outcome} ${l.what}: ${l.say}`), '')
    await again.close(); await painted.close()
  } catch (problem) { report.push(`${name}: ${problem instanceof Error ? problem.stack : String(problem)}`, '') }
  console.log(report.splice(0).map(line => (line)).join('\n'))
}
await browser.close()
