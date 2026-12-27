// What the parts of this run share: the sets, a drawing with all that is told of its parts, and what a browser takes for it.
import { execFileSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { house } from '../src/house.ts'
import { orderOf } from '../src/order.ts'
import { tellKit } from '../src/parts/tell.ts'
import { pageFor } from '../src/specimen.ts'
import { lackingIn } from '../src/tell.ts'
import { settle } from '../src/values.ts'
import { verdictOf } from '../src/verdict.ts'

export const SET = join(import.meta.dirname, 'set')
export const say = line => console.log(line)
export const short = value => JSON.stringify(value)
export const PLAIN = { wear: async () => ({ cuts: [], unfetched: [], lacking: [], unheld: [] }) }
export const browser = async () => startBrowser(await findBrowser(undefined))

export async function partsIn(folder) {
  if (!existsSync(folder)) return []
  return Promise.all((await readdir(folder)).filter(f => f.endsWith('.html') && f !== 'page.html').map(async f => ({ name: basename(f, '.html'), html: await readFile(join(folder, f), 'utf8') })))
}
export function decide(text, name) {
  const read = readFoundation(text)
  if (!read.ok) throw new Error(read.problems.map(p => `${name}, line ${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(`${name}: ${short(order)}`)
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(settled.problems.map(p => `${name}, line ${p.line}: ${p.why}`).join('\n'))
  return { read: read.value, values: settled.value }
}
/** The set in one of its looks, with the parts and the page of these folders too. */
export async function setIn(look, ...more) {
  const parts = await partsIn(join(SET, 'parts')), pages = [await readFile(join(SET, 'page.html'), 'utf8')]
  for (const folder of more) { parts.push(...await partsIn(join(SET, folder)), ...await partsIn(join(SET, folder, 'parts'))); pages.push(await readFile(join(SET, folder, 'page.html'), 'utf8')) }
  return { parts, page: pages.join(''), foundation: decide(await readFile(join(SET, `${look}.txt`), 'utf8'), look) }
}
export const jobOf = ({ page, parts, foundation, assets = new Map() }, ...frames) => ({ ...pageFor({ html: page }, foundation, 'ko'), lang: 'ko', foundation, parts, assets, frames: frames.map(name => readFrame(name)) })

/** Does one part, and says what went wrong with it, so that the others are done all the same. */
export async function part(name, work, most = 240_000) {
  say(`\n==== ${name}`)
  const began = performance.now(), HUNG = Symbol('hung')
  const came = await Promise.race([work().catch(problem => { say(`  FAILED: ${problem?.stack ?? problem}`) }), pause(most, HUNG, { ref: false })])
  if (came === HUNG) say(`  HUNG for ${most / 1000} s`)
  say(`  (${Math.round((performance.now() - began) / 100) / 10} s)`)
}

export const faultsOf = seen => house([seen]).flatMap(bound => {
  const verdict = verdictOf(bound, bound.readings.filter(r => r.meant === undefined))
  return verdict.kind === 'broken' ? verdict.by.map(r => r.say) : []
})
export const sheetsIn = made => made.shown.filter(s => s.parts)
export const cellsIn = ({ parts: { kit }, seen }) => {
  const names = new Set(kit.rows.map(r => r.part))
  return seen.nodes.filter(n => !/[/@]/.test(n.mark) && names.has(n.mark.split(':')[0]))
}

/** Draws it, keeps the pictures, and says all that is told of the parts. */
export async function drawn(hand, out, name, job, isTold = true) {
  const began = performance.now(), made = await hand.make(job), took = Math.round(performance.now() - began)
  for (const { seen, picture } of made.shown) await writeFile(join(out, `${name}.${nameOf(seen.frame).replace(' ', '-')}.webp`), picture)
  say(`  ${name}: ${took} ms; ${made.shown.map(({ seen, picture }) => `${nameOf(seen.frame)} ${seen.whole.width}x${seen.whole.height}, ${Math.round(picture.length / 1024)} KB`).join('; ')}`)
  for (const shown of sheetsIn(made)) {
    const { seen, parts: { kit, came } } = shown, faults = faultsOf(seen)
    say(`  at ${nameOf(seen.frame)}: ${kit.rows.length} rows, ${kit.cells.length} cells made, ${cellsIn(shown).length} kept, ${kit.drawn.length} letters of markup; found wrong: ${faults.length}`)
    for (const line of faults) say(`    WRONG  ${line}`)
    if (isTold) for (const line of tellKit(kit, came)) say(`    ${line}`)
    const unsaid = came.tried.filter(one => !one.noticed).map(one => `${kit.rows[one.row].part}:${kit.rows[one.row].kind} ${one.state}`)
    if (unsaid.length) say(`    not held against each other, since something moves there or it lies below the picture: ${unsaid.join(', ')}`)
  }
  for (const line of lackingIn(made)) say(`    LACKING  ${line}`)
  for (const line of made.borrowed) say(`    ${line}`)
  return made
}

/** Does the work, and says how much of the memory all programs of the browser took at once. */
export async function weighed(eyes, work) {
  let most = 0, on = true
  const watch = (async () => {
    while (on) {
      const programs = await eyes.programs().catch(() => [])
      if (programs.length) try {
        const rows = execFileSync('ps', ['-o', 'rss=', '-p', programs.join(',')], { encoding: 'utf8' }).trim().split('\n')
        most = Math.max(most, rows.reduce((sum, kilobytes) => sum + Number(kilobytes), 0) / 1024)
      } catch { /* One of them has ended. */ }
      await pause(150)
    }
  })()
  try { return await work() } finally { on = false; await watch; say(`  the browser took ${Math.round(most)} MB at most, this program ${Math.round(process.memoryUsage().rss / 2 ** 20)} MB`) }
}
