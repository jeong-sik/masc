// Of elements of which nothing was read that is other in a state: which points
// of their pictures are, by how much, and which of the two pictures is like
// that of a page that nobody touched. Then it goes the same way step by step,
// and tells after which element a place at rest no longer looks as it did.
//   node run/faint.ts PAGE FRAME STATE...
import { readFile } from 'node:fs/promises'
import { basename } from 'node:path'
import { compose } from '../src/compose.ts'
import { HELD, readAble, waitedOn } from '../src/eyes/able.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { holding } from '../src/eyes/hold.ts'
import { draw, type Region } from '../src/eyes/look.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { MARK } from '../src/expand.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'
import type { State } from '../src/protocol.ts'
import { openHand } from '../src/studio.ts'

interface Clip extends Region { readonly scale: number }
interface Shot { readonly clip: Clip; readonly pixels: Pixels; readonly steady: boolean }
const [page = '', size = '', ...states] = process.argv.slice(2), frame = frameOf(size)
const html = await readFile(page, 'utf8'), composed = compose({ html, lang: 'ko', css: '', parts: [], assets: new Map() }).drawn

/** How far two pictures of a place are from each other, and where. */
function other(a: Pixels, b: Pixels, { x: left, y: top }: Region): { readonly any: number; readonly over: number; readonly most: number; readonly say: string } {
  let any = 0, over = 0, most = 0
  const places: string[] = [], steps = [0, 6, 12, 18, 30, 60, 120, 765], counts = steps.map(() => 0)
  for (let y = 0; y < a.height; y++) for (let x = 0; x < a.width; x++) {
    const i = (y * a.width + x) * a.channels, j = (y * b.width + x) * b.channels, p = [...a.data.subarray(i, i + 3)], q = [...b.data.subarray(j, j + 3)]
    const far = p.reduce((sum, light, k) => sum + Math.abs(light - q[k]!), 0)
    if (!far) continue
    any++; most = Math.max(most, far); counts[steps.findIndex(step => far <= step)]!++
    if (far > 18) { over++; if (places.length < 14) places.push(`${x + left},${y + top} ${p.join(' ')} -> ${q.join(' ')}`) }
  }
  return { any, over, most, say: any ? `${any} points other, ${over} by more than 18, at most ${most}; ${steps.slice(1).map((step, i) => `up to ${step}: ${counts[i + 1]}`).filter(s => !s.endsWith(': 0')).join(', ')}${places.length ? `\n      ${places.join('\n      ')}` : ''}` : 'the same' }
}

const eyes = await startBrowser((await findBrowser(undefined))!), shots: Shot[] = []
const watched: Browser = {
  ...eyes,
  async open() {
    const page = await eyes.open()
    return {
      ...page,
      async call(method: string, params: Record<string, unknown> = {}) {
        const came = await page.call(method, params)
        if (method !== 'Page.captureScreenshot' || params['format'] !== 'png') return came
        const next = await page.call(method, params), pixels = readPng(Buffer.from(String(came['data']), 'base64')), again = readPng(Buffer.from(String(next['data']), 'base64'))
        shots.push({ clip: params['clip'] as Clip, pixels, steady: Buffer.from(pixels.data).equals(again.data) })
        return came
      },
    }
  },
}
console.log(`=== ${basename(page)} at ${size}, ${process.platform}, ${eyes.product}`)
try {
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }, hand = openHand(watched, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) })
  const untouched = await draw(eyes, composed)
  await untouched.see(frame)
  for (const state of states as State[]) {
    shots.length = 0
    const came = await hand.during(job, frame, { state, at: undefined, scale: 0.9 })
    if (!('tried' in came)) { console.log(`${state}: nothing was tried`); continue }
    // The page at rest is the first picture of its size. Then come all in the state, and then all without it.
    const flat = shots.filter(s => s.clip.scale === 1).slice(1), { tried } = came, n = tried.length, odd: number[] = []
    console.log(`\n${state}: ${n} tried, ${flat.length} pictures, ${shots.filter(s => !s.steady).length} of ${shots.length} came out otherwise when they were taken twice`)
    for (const [i, { mark, noticed, changes, moves }] of tried.entries()) {
      const held = flat[i], still = flat[n + i]
      if (!held || !still || JSON.stringify(held.clip) !== JSON.stringify(still.clip)) { console.log(`  ${mark}: the pictures do not go together`); continue }
      const far = other(still.pixels, held.pixels, held.clip)
      if (changes.findings.length || !far.any) continue
      odd.push(i)
      const rest = await untouched.pixels(held.clip)
      console.log(`  ${mark}${moves.length ? ` (moves: ${moves.join(' ')})` : ''}: ${noticed.points} noticed; without it and in it: ${far.say}`)
      console.log(`    untouched and without it: ${other(rest, still.pixels, held.clip).say}\n    untouched and in it: ${other(rest, held.pixels, held.clip).say}`)
    }
    if (!odd.length) { console.log('  nothing is other but what was read'); continue }

    // The same way once more, step by step, looking at those places after each step.
    const sheet = await draw(eyes, composed), { whole, worn: { rules } } = await sheet.see(frame), clips = odd.map(i => flat[i]!.clip)
    const found = await sheet.run(readAble, state, null, waitedOn(rules, state), rules.map(r => r.selector).join(' '), whole.height, MARK, HELD), hold = await holding(sheet)
    const was: Pixels[] = []
    for (const clip of clips) was.push(await sheet.pixels(clip))
    let told = 0
    for (const [i, one] of found!.able.slice(0, n).entries()) {
      const clip = flat[i]!.clip
      const look = async (when: string) => {
        for (const [k, place] of clips.entries()) {
          const now = await sheet.pixels(place), far = other(was[k]!, now, place)
          if (!far.any) continue
          was[k] = now
          if (told++ < 12) console.log(`    ${when} ${one.mark}, the place of ${tried[odd[k]!]!.mark}: ${far.say}`)
        }
      }
      await hold.put(state, [i]); await sheet.wants(frame); await sheet.settle(); await sheet.pixels(clip); await sheet.picture(clip, 0.9)
      if (odd.includes(i)) await look('in the state')
      await hold.back(); await look('just after')
      await sheet.wants(frame); await sheet.settle(); await look('laid out after')
    }
    console.log(told ? `    (${told} such steps)` : '    step by step nothing is other')
    await sheet.close()
  }
} finally { await eyes.close() }
