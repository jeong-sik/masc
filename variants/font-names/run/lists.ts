// node run/lists.ts OUT: which font of a list draws which letters, on this machine, and what is told of it.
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

const out = join(process.argv[2]!, 'lists'), browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
await mkdir(out, { recursive: true })

function decided(list: string) {
  const read = readFoundation(`foundation lists\nscreen = 390px..1440px\ncolour\n  paper = #ffffff\n  ink = #111111\ntype\n  text.face = ${list}\n  text.lead = 1.6\nscale\n  text.size = 40px`)
  if (!read.ok) throw new Error(`${list}: ${read.problems.map(p => p.why).join('; ')}`)
  const order = orderOf(needs(read.value)), values = settle(read.value, order.kind === 'ordered' ? order.names : [])
  if (!values.ok) throw new Error(`${list}: ${values.problems.map(p => p.why).join('; ')}`)
  return { read: read.value, values: values.value }
}
async function made(list: string, words: string) {
  const foundation = decided(list), html = `<title>x</title><p>${words}</p>`
  for (const { family, why } of await fetcher.bring(wantedBy([html], foundation.values))) console.log(`${family} did not come: ${why}`)
  return hand.make({ html, lang: 'ko', foundation, parts: [], assets: new Map(), frames: [frameOf('900')] })
}

/** The lines that stand under the title "fonts". */
function toldOf(notes: readonly string[]): string[] {
  const after = notes.includes('fonts') ? notes.slice(notes.indexOf('fonts') + 1) : [], end = after.findIndex(line => !line.startsWith('  '))
  return after.slice(0, end < 0 ? after.length : end).map(line => line.trim())
}

const LETTERS = { Latin: 'Paper Boats', digits: '0123456789', Hangul: '종이배는 물때를 보고' }
let failed = 0
for (const [bare, quoted] of [
  ['Pretendard, "Noto Sans KR", system-ui, sans-serif', '"Pretendard", "Noto Sans KR", system-ui, sans-serif'],
  ['Noto Sans KR, system-ui, sans-serif', '"Noto Sans KR", system-ui, sans-serif'],
  ['Source Sans 3, Noto Sans KR', '"Source Sans 3", "Noto Sans KR"'],
  ['system-ui, "Noto Sans KR", sans-serif', '"system-ui", "Noto Sans KR", sans-serif'],
  ['-apple-system, BlinkMacSystemFont, system-ui, Noto Sans KR, sans-serif', '"-apple-system", "BlinkMacSystemFont", "system-ui", "Noto Sans KR", sans-serif'],
  ['ui-sans-serif, system-ui, sans-serif', '"ui-sans-serif", system-ui, sans-serif'],
  ['system-ui, sans-serif', '"system-ui", sans-serif'],
  ['Noto Sans KR, sans-serif', '"Noto Sans KR", sans-serif'],
] as const) {
  console.log(`== ${bare}`)
  for (const [what, words] of Object.entries(LETTERS)) {
    const one = await made(bare, words)
    console.log(`   ${what.padEnd(7)} drawn by ${one.fonts.map(f => (f.used ?? [f.drew]).join(', ')).join(' and ')}`)
  }
  const all = Object.values(LETTERS).join(' '), one = await made(bare, all), other = await made(quoted, all), picture = one.shown[0]!.picture
  if (!picture.equals(other.shown[0]!.picture)) { failed++; console.log('FAILED with quotes it is another picture') }
  console.log(`   told    ${toldOf(notesOn(one)).join(' / ') || 'nothing of fonts'}`)
  await writeFile(join(out, `${bare.replace(/[^\w-]+/g, '_')}.webp`), picture)
}
await browser.close()
console.log(failed ? `${failed} FAILED` : 'with quotes and without them every list drew one picture')
process.exitCode = failed ? 1 : 0
