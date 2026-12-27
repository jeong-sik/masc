// node run/lines.ts OUT: what is told of lists that begin with the font of the machine, and which font draws a family by its old name.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { notesOn } from '../src/tell.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'

const out = join(process.argv[2]!, 'lines'), browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
await mkdir(out, { recursive: true })
let failed = 0
const fail = (what: string) => { failed++; console.log(`   FAILED ${what}`) }

function decided(lines: readonly string[]) {
  const read = readFoundation(`foundation lines\nscreen = 390px..1440px\ncolour\n  paper = #ffffff\n  ink = #111111\ntype\n${lines.map(line => `  ${line}`).join('\n')}\n  text.lead = 1.6`)
  if (!read.ok) throw new Error(`${lines.join('; ')}: ${read.problems.map(p => p.why).join('; ')}`)
  const order = orderOf(needs(read.value)), values = settle(read.value, order.kind === 'ordered' ? order.names : [])
  if (!values.ok) throw new Error(`${lines.join('; ')}: ${values.problems.map(p => p.why).join('; ')}`)
  return { read: read.value, values: values.value }
}
async function made(lines: readonly string[], html: string) {
  const foundation = decided(lines), missing = await fetcher.bring(wantedBy([html], foundation.values))
  for (const { family, why } of missing) fail(`${family} did not come: ${why}`)
  return hand.make({ html: `<title>x</title>${html}`, lang: 'ko', foundation, parts: [], assets: new Map(), frames: [frameOf('900')] })
}
const MACHINE = 'the font of whichever machine opens the page'
const toldOf = (notes: readonly string[]) => notes.map(line => line.trim()).filter(line => line.includes(MACHINE))

const LATIN = '<p>Paper Boats 0123</p>', HANGUL = '<p>종이배는 물때를 보고 띄운다</p>', MIXED = '<p>Paper Boats 7시</p><p>종이배는 물때를 보고 띄운다</p>'
/** Whether it has to be told: always, never, or where another font than that of the page drew. */
for (const [what, lines, html, when] of [
  ['Latin, then a font of the page', ['text.face = system-ui, "Noto Sans KR"'], LATIN, 'drew'],
  ['Hangul alone, then a font of the page', ['text.face = system-ui, "Noto Sans KR"'], HANGUL, 'never'],
  ['both, then a font of the page', ['text.face = system-ui, "Noto Sans KR"'], MIXED, 'drew'],
  ['both, as Apple calls it', ['text.face = -apple-system, BlinkMacSystemFont, "Noto Sans KR"'], MIXED, 'drew'],
  ['both, nothing of the page', ['text.face = system-ui, sans-serif'], MIXED, 'always'],
  ['Hangul alone, nothing of the page', ['text.face = system-ui, sans-serif'], HANGUL, 'always'],
  ['two lists', ['text.face = system-ui, sans-serif', 'code.face = ui-monospace, monospace'], `${MIXED}<code style="font-family:var(--code-face)">let 7 = 0</code>`, 'always'],
  ['the font of the page first', ['text.face = "Noto Sans KR", system-ui, sans-serif'], MIXED, 'never'],
  ['a product has it', ['text.face = own(system-ui, sans-serif)'], MIXED, 'never'],
  ['a second name', ['text.face = system-ui, sans-serif', 'title.face = text.face'], `${MIXED}<h1 style="font-family:var(--title-face)">Paper</h1>`, 'always'],
] as const) {
  const one = await made(lines, html), told = toldOf(notesOn(one)), used = one.fonts.flatMap(f => f.used ?? [f.drew]), others = used.filter(name => !/noto ?sans ?kr/i.test(name))
  console.log(`== ${what}: ${lines.join('; ')}\n   drawn by ${used.join(', ')}\n   told     ${told.join(' / ') || 'nothing'}`)
  const must = when === 'always' || (when === 'drew' && others.length > 0)
  if (told.length !== Number(must)) fail(`it is told ${told.length} times`)
  for (const name of must && told.length ? one.machine.drew : []) if (!others.includes(name)) fail(`${name} did not draw`)
  await writeFile(join(out, `${what.replace(/[^\w]+/g, '-')}.webp`), one.shown[0]!.picture)
}

// The same words by the old name and by the present one. Their widths were held against the files of Google before; here the browser has to take the font.
const WORDS = 'The harbour opens at seven and closes with the tide'
for (const [old, now] of [['Source Sans Pro', 'Source Sans 3'], ['Source Serif Pro', 'Source Serif 4'], ['Big Shoulders Display', 'Big Shoulders']] as const) {
  const lines = (family: string) => `<div style="font-family:'${family}'">${[14, 24, 60].map(size => `<p style="font-size:${size}px;white-space:nowrap;margin:0"><span>${WORDS}</span></p>`).join('')}<p style="font-size:24px;margin:0"><em>${WORDS}</em> <b>${WORDS}</b></p></div>`
  const one = await made([`text.face = "${old}", "${now}", serif`], lines(old) + lines(now)), drew = new Map(one.fonts.map(f => [f.asked, f.used ?? [f.drew]]))
  console.log(`== ${old} beside ${now}\n   ${[...drew].map(([asked, used]) => `${asked} drawn by ${used.join(', ')}`).join('; ')}`)
  const widths = one.shown[0]!.seen.facts.lines.filter(l => l.text.startsWith('The harbour')).map(l => `${l.size}px ${l.w}`)
  console.log(`   widths ${widths.join(', ')}`)
  const plain = (name: string) => name.toLowerCase().replace(/[\s_-]/g, '')
  if (!drew.get(old)?.every(name => plain(name).startsWith(plain(old)))) fail(`${old} is not drawn by its own font`)
  await writeFile(join(out, `${old.replace(/ /g, '-')}.webp`), one.shown[0]!.picture)
}
await browser.close()
console.log(failed ? `${failed} FAILED` : 'what is told is so')
process.exitCode = failed ? 1 : 0
