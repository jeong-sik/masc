// What the parts of this run share: the set, its two looks, and a page of the engine's own browser.
import { readdir, readFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { toCss } from '../src/css.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { ground } from '../src/ground.ts'
import { orderOf } from '../src/order.ts'
import { settle } from '../src/values.ts'

const SET = join(import.meta.dirname, 'set')
const partsIn = async folder => Promise.all((await readdir(folder)).filter(f => f.endsWith('.html') && f !== 'page.html').sort()
  .map(async f => ({ name: basename(f, '.html'), html: await readFile(join(folder, f), 'utf8') })))

/** The set in one of its looks. `odd` brings the parts that lack something on purpose. */
export async function setIn(look, odd = false) {
  const parts = [...await partsIn(join(SET, 'parts')), ...(odd ? await partsIn(join(SET, 'odd')) : [])].sort((a, b) => (a.name < b.name ? -1 : 1))
  const page = [await readFile(join(SET, 'page.html'), 'utf8'), ...(odd ? [await readFile(join(SET, 'odd', 'page.html'), 'utf8')] : [])].join('')
  const read = readFoundation(await readFile(join(SET, `${look}.txt`), 'utf8'))
  if (!read.ok) throw new Error(read.problems.map(p => `${look}.txt, line ${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(`${look}.txt: ${JSON.stringify(order)}`)
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(settled.problems.map(p => `${look}.txt, line ${p.line}: ${p.why}`).join('\n'))
  return { parts, page, css: toCss(read.value, settled.value) + ground(settled.value) }
}

export const browser = async () => startBrowser(await findBrowser(undefined))
export const HUNG = Symbol('hung')
/** What comes of a promise within so many ms. */
export const within = (ms, promise) => Promise.race([promise, pause(ms, HUNG, { ref: false })])
export const short = value => JSON.stringify(value)
export const say = line => console.log(line)

/** Does one part, and says what went wrong with it, so that the others are done all the same. */
export async function part(name, work, most = 180_000) {
  say(`\n==== ${name}`)
  const began = performance.now()
  const came = await within(most, work().catch(problem => { say(`  FAILED: ${problem?.stack ?? problem}`) }))
  if (came === HUNG) say(`  HUNG for ${most / 1000} s`)
  say(`  (${Math.round((performance.now() - began) / 100) / 10} s)`)
}

/** Forces pseudo-classes, by selectors of the page. The document is asked for once: asked again, the browser forgets them. */
export async function forcing(drawing) {
  await drawing.call('DOM.enable')
  await drawing.call('CSS.enable')
  const { root } = await drawing.call('DOM.getDocument', { depth: 0 })
  return async (selector, ...classes) => {
    const { nodeIds } = await drawing.call('DOM.querySelectorAll', { nodeId: root.nodeId, selector })
    for (const nodeId of nodeIds) await drawing.call('CSS.forcePseudoState', { nodeId, forcedPseudoClasses: classes })
    return nodeIds.length
  }
}
/** Runs a line in the page as if somebody had just pressed something. */
export async function asPressed(drawing, expression) {
  const { result, exceptionDetails } = await drawing.call('Runtime.evaluate', { expression, userGesture: true, awaitPromise: true, returnByValue: true })
  return exceptionDetails ? `REFUSED: ${exceptionDetails.exception?.description ?? exceptionDetails.text}` : result?.value ?? 'done'
}
/** The colour of a point of a picture that was read. */
export const pointOf = ({ width, channels, data }, x, y) => [0, 1, 2].map(i => data[(Math.floor(y) * width + Math.floor(x)) * channels + i])
