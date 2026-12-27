// node run/heavy.mjs OUT: a photograph in a part of eight kinds, so that it stands in 64 cells before those are taken out that no hand can bring
// about; a set of forty parts; and what a browser makes of the same photograph when it is written out in every cell.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { draw } from '../src/eyes/look.ts'
import { openHand } from '../src/studio.ts'
import { browser, drawn, jobOf, part, PLAIN, say, setIn, sheetsIn, weighed } from './common.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
let eyes = await browser()
const hand = openHand(eyes, PLAIN)

async function photograph(px) {
  const noise = `<!doctype html><style data-from="fonts"></style><style>body{margin:0}svg{display:block}</style><svg width="${px}" height="${px}"><filter id="n"><feTurbulence type="fractalNoise" baseFrequency=".8" numOctaves="4"/></filter><rect width="${px}" height="${px}" filter="url(#n)"/></svg>`
  const drawing = await draw(eyes, noise)
  try { await drawing.see({ width: px, height: px, fixed: true, dark: false }); return await drawing.picture(undefined, 1) } finally { await drawing.close() }
}
const { foundation } = await setIn('look-a'), LOOKS = ['one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight']
const card = { name: 'book-card', html: `<style>.book-card { display: grid; gap: 8px } .book-card img { width: 100%; aspect-ratio: 4/3; object-fit: cover } ${LOOKS.map((look, i) => `.book-card.${look} { padding: ${i}px }`).join(' ')}</style><article class="book-card {look}"><img src="asset:shelf.webp" alt="서가"><h3>{name}</h3></article>` }
const page = LOOKS.map(look => `<book-card look="${look}" name="토지"></book-card>`).join('')
const PHOTOGRAPHS = {}
for (const px of [1000, 3000]) await part(`a photograph of ${px}x${px} in eight kinds of a card`, async () => {
  const data = PHOTOGRAPHS[px] = await photograph(px), job = (...frames) => jobOf({ page, parts: [card], foundation, assets: new Map([['shelf.webp', { name: 'shelf.webp', type: 'image/webp', data }]]) }, ...frames)
  say(`  the photograph has ${Math.round(data.length / 1024)} KB`)
  await weighed(eyes, () => drawn(hand, out, `photograph-${px}-page`, job('390')))
  await weighed(eyes, () => drawn(hand, out, `photograph-${px}`, job('parts')))
})
await part('forty parts, each in four kinds', async () => {
  const set = await setIn('look-a'), button = set.parts.find(p => p.name === 'act-button')
  const parts = Array.from({ length: 40 }, (_, i) => ({ name: `act-button-${String.fromCharCode(97 + (i % 26))}${i}`, html: button.html }))
  const page = parts.flatMap(({ name }) => ['main', 'plain', 'risk', ''].map(kind => `<${name} kind="${kind}">자리 잡기</${name}>`)).join('')
  await weighed(eyes, () => drawn(hand, out, 'forty', jobOf({ page, parts, foundation: set.foundation }, 'parts'), false))
})
await part('the photograph written out in every cell', async () => {
  // It can end the browser, so it has one of its own.
  await eyes.close()
  for (const px of [1000, 3000]) {
    eyes = await browser()
    const data = PHOTOGRAPHS[px], { parts: [one] } = { parts: [card] }, assets = new Map([['shelf.webp', { name: 'shelf.webp', type: 'image/webp', data }]])
    const { sheetOf } = await import('../src/parts/sheet.ts'), { ground } = await import('../src/ground.ts'), { toCss } = await import('../src/css.ts')
    const kit = sheetOf({ html: page, lang: 'ko', css: toCss(foundation.read, foundation.values) + ground(foundation.values), parts: [one], assets })
    try {
      const html = kit.drawn.replaceAll('design-pictures/shelf.webp', `data:image/webp;base64,${data.toString('base64')}`), began = performance.now()
      say(`  ${px}: ${Math.round(html.length / 2 ** 20)} MB of markup`)
      await weighed(eyes, async () => { const drawing = await draw(eyes, html); await drawing.see({ width: 1440, height: 900, fixed: false, dark: false }); await drawing.close() })
      say(`  drawn in ${Math.round(performance.now() - began)} ms`)
    } catch (problem) { say(`  ${px}: ${problem instanceof Error ? problem.message : String(problem)}`) }
    await eyes.close().catch(() => {})
  }
}, 120_000)
await writeFile(join(out, 'done'), '')
process.exit(0)
