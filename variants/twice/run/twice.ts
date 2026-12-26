// Draws one page again and again, and tells which of its points come out
// otherwise though nothing in it is other.
import { readFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { HELD, readAble, waitedOn } from '../src/eyes/able.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { holding } from '../src/eyes/hold.ts'
import { draw } from '../src/eyes/look.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { MARK } from '../src/expand.ts'
import { findBrowser } from '../src/find-browser.ts'

const FRAME = { width: 390, height: 844, fixed: false, dark: false }
const row = (name: string, body: string) => `<div class="row" id="${name}">${body}</div>`
const html = `<style>* { box-sizing: border-box } body { margin: 0; font: 16px/1.5 sans-serif; accent-color: #2050c0 } .row { height: 60px; padding: 10px 20px } button.round { border: 1px solid #222; border-radius: 8px; padding: 8px 16px; background: #fff } .moves { transition: color .2s }</style>
${row('words', 'Flour, water and salt')}${row('checkbox', '<input type="checkbox" checked>')}${row('unchecked', '<input type="checkbox">')}${row('radio', '<input type="radio" checked>')}${row('range', '<input type="range">')}
${row('select', '<select><option>Rye</select>')}${row('date', '<input type="date">')}${row('field', '<input value="Rye">')}${row('button', '<button>Order</button>')}${row('round', '<button class="round">Order</button>')}
${row('details', '<details><summary>When</summary>At six</details>')}${row('moves', '<a class="moves" href="#x">More</a>')}${row('progress', '<progress value=".4"></progress>')}`

function other(a: Pixels, b: Pixels, isRows = true): string {
  const rows = new Map<number, { points: number; most: number; left: number; right: number; such: string }>()
  for (let y = 0; y < Math.min(a.height, b.height); y++) for (let x = 0; x < a.width; x++) {
    const i = (y * a.width + x) * a.channels, j = (y * b.width + x) * b.channels, far = Math.abs(a.data[i]! - b.data[j]!) + Math.abs(a.data[i + 1]! - b.data[j + 1]!) + Math.abs(a.data[i + 2]! - b.data[j + 2]!)
    if (!far) continue
    const at = Math.floor(y / 60), known = rows.get(at) ?? { points: 0, most: 0, left: x, right: x, such: `${[...a.data.subarray(i, i + 3)].join(',')} and ${[...b.data.subarray(j, j + 3)].join(',')} at ${x},${y}` }
    rows.set(at, { points: known.points + 1, most: Math.max(known.most, far), left: Math.min(known.left, x), right: Math.max(known.right, x), such: known.such })
  }
  const names = isRows ? [...html.matchAll(/class="row" id="(\w+)"/g)].map(m => m[1]!) : []
  return [...rows].map(([at, { points, most, left, right, such }]) => `${names[at] ?? `from y ${at * 60}`}: ${points} points, by up to ${most}, x ${left} to ${right}, such as ${such}`).join('; ') || 'the same'
}

const browser = await startBrowser((await findBrowser(undefined))!), drawn = compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).drawn, pause = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
console.log(`${process.platform} ${process.arch}, ${browser.product}; marks stand under ${MARK}`)
try {
  const first = await draw(browser, drawn)
  await first.see(FRAME)
  const was = await first.pixels()
  for (const ms of [0, 50, 200, 1000]) { await pause(ms); console.log(`one drawing, a picture ${ms} ms later: ${other(was, await first.pixels())}`) }
  for (let i = 0; i < 4; i++) { await first.see(FRAME); console.log(`one drawing, laid out and read again: ${other(was, await first.pixels())}`) }
  for (let i = 0; i < 8; i++) { const next = await draw(browser, drawn); await next.see(FRAME); console.log(`another drawing: ${other(was, await next.pixels())}`); if (i % 2) await next.close() }
  console.log(`the first one again, with others open: ${other(was, await first.pixels())}`)
  await first.call('Page.bringToFront'); await pause(300)
  console.log(`and in front of them: ${other(was, await first.pixels())}`)

  // The same place before and after something happened to a button beside which nothing is other.
  const sheet = await draw(browser, compose({ html: await readFile('run/pages/controls.html', 'utf8'), lang: 'ko', css: '', parts: [], assets: new Map() }).drawn), { whole, worn: { rules } } = await sheet.see(FRAME)
  for (const [at, state] of [['e88', 'hover'], ['e63', 'focus'], ['e20', 'hover']] as const) {
    const found = await sheet.run(readAble, state, at, waitedOn(rules, state), rules.map(r => r.selector).join(' '), whole.height, MARK, HELD), { box } = found!.able[0]!, hold = await holding(sheet)
    const region = { x: Math.max(0, Math.floor(box.x - 24)), y: Math.floor(box.y - 24), width: Math.ceil(box.width + 48), height: Math.ceil(box.height + 48) }, rest = await sheet.pixels(region)
    for (let i = 0; i < 4; i++) {
      await hold.put(state, [0]); await sheet.settle(); const then = await sheet.pixels(region)
      await hold.back(); await sheet.settle(); const back = await sheet.pixels(region)
      console.log(`${at} in ${state}: ${other(rest, then, false)} | and back: ${other(rest, back, false)}`)
    }
  }
} finally { await browser.close() }
