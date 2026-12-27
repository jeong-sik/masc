// node run/lift.ts OUT: reads a foundation off each of these pages, and holds the
// page with names in it against the page as it was. A line that begins with
// FAILED is a page that broke, or that looks another way where it has to look
// the same, or between those widths without a word about it, or that lost a name
// of its own without a word. Ten pages are made
// for this, and are told in full. The others were drawn by models for invented
// customers, and are told in one line; what was read off them is in OUT, and so
// are the pictures of a page that failed, before and after.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { compose } from '../src/compose.ts'
import { cssName, toCss } from '../src/css.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import type { Pixels } from '../src/eyes/png.ts'
import type { Value } from '../src/expression.ts'
import { findBrowser } from '../src/find-browser.ts'
import { ground } from '../src/ground.ts'
import { WATCHED } from '../src/lift/decides.ts'
import { lift } from '../src/lift/lift.ts'
import { frameOf } from '../src/serve/draft.ts'
import { declarations } from '../src/syntax.ts'
import { decided } from '../test/decided.ts'
import { account, ended } from './held.ts'

const out = process.argv[2]!, FRAMES = ['390', '768', '1440', '1440 dark'], NIGHT = '390 dark'
/** Where a page has dark styles, those for a narrow screen can have dark ones of their own. */
const framesOf = (source: string) => (/color-scheme|light-dark\(/.test(source) ? [...FRAMES, NIGHT] : FRAMES), isExact = (frame: string) => frame !== '768'
/** Chromium paints with a finer arithmetic where a colour lies a hair outside of what 8 bits hold, as white does when it is written as oklch(1 0 0). Edges come out up to so many steps of 255 off. */
const UNSEEN = 3, WHITE = 'oklch(1 0 0)'
const browser = await startBrowser((await findBrowser(undefined))!)

/** How two pictures differ: how many points, by how much, and the box around them. Counted here again, by other code than the engine's own. */
function apart(a: Pixels, b: Pixels) {
  if (a.width !== b.width || a.height !== b.height) return { points: Infinity, most: 255, box: `${a.width}x${a.height} is ${b.width}x${b.height}` }
  let points = 0, most = 0, left = Infinity, top = Infinity, right = -1, bottom = -1
  for (let y = 0; y < a.height; y++) for (let x = 0; x < a.width; x++) {
    const i = (y * a.width + x) * a.channels, k = (y * b.width + x) * b.channels
    const by = Math.max(Math.abs(a.data[i]! - b.data[k]!), Math.abs(a.data[i + 1]! - b.data[k + 1]!), Math.abs(a.data[i + 2]! - b.data[k + 2]!))
    if (by) { points++; most = Math.max(most, by); left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); bottom = Math.max(bottom, y) }
  }
  return { points, most, box: points ? `${left},${top} to ${right},${bottom}` : '' }
}

/** Another value of the same kind. */
function other(value: Value): string {
  switch (value.kind) {
    case 'colour': return 'rgb(1, 2, 3)'
    case 'face': return '"Courier New", monospace'
    case 'curve': return 'cubic-bezier(0.1, 0.2, 0.3, 0.4)'
    case 'shadow': return '1px 2px 3px rgb(1, 2, 3)'
    case 'number': return value.unit === '' ? (value.wide > 20 ? '321' : '2.75') : `${value.wide * 1.5 + (value.unit === 'em' ? 0.1 : 7)}${value.unit}`
  }
}
/** For each name, how many elements look another way when it has another value. Runs inside the page. */
function moved(names: readonly (readonly [string, string])[], watched: readonly string[]): number[] {
  const root = document.documentElement, all = [...document.querySelectorAll('body, body *')]
  const looks = () => all.map(e => ['', '::before', '::after', '::placeholder'].map(part => { const s = getComputedStyle(e, part || null); return watched.map(p => s.getPropertyValue(p)).join('|') }).join('~'))
  const before = looks()
  return names.map(([name, value]) => { root.style.setProperty(name, value); const after = looks(); root.style.removeProperty(name); return after.filter((look, i) => look !== before[i]).length })
}

/** The custom properties that a page gives to itself or to anything in it. What moves in steps of an animation is told as those. */
const ownOf = (source: string) => new Set(([['sheet', /<style[^>]*>([^]*?)<\/style>/g], ['attribute', / style="([^"]*)"/g]] as const).flatMap(([of, where]) => [...source.matchAll(where)].flatMap(([, css = '']) =>
  declarations(css, of).flatMap(({ property, within }) => (property.startsWith('--') && !within.some(w => /^@(?:-webkit-)?(?:keyframes|property)\b/.test(w)) ? [property] : [])))))

async function drawn(html: string, css: string, frames: readonly string[], stem: string | undefined, names: readonly (readonly [string, string])[]) {
  const page = await draw(browser, compose({ html, css, lang: 'en', parts: [], assets: new Map() }).drawn), pixels: Pixels[] = [], pictures: Buffer[] = []
  try {
    for (const frame of frames) {
      await page.see(frameOf(frame))
      pixels.push(await page.pixels())
      pictures.push(await page.picture())
      if (stem && isExact(frame)) await writeFile(`${stem}-${frame.replace(' ', '-')}.webp`, pictures.at(-1)!)
    }
    await page.see(frameOf('1440'))
    return { pixels, pictures, moved: !stem ? [] : await page.run(moved, names, [...WATCHED, 'outline-color', 'text-decoration-color', 'column-rule-color', 'text-shadow', 'filter', 'animation-duration', 'animation-timing-function']) }
  } finally { await page.close() }
}

const failed = new Set<string>()
const say = (line: string) => console.log(line)
const folder = new URL('./pages/', import.meta.url), pages = (await readdir(folder)).filter(f => f.endsWith('.html'))
const sources = await Promise.all(pages.map(async f => [f.replace('.html', ''), await readFile(new URL(f, folder), 'utf8')] as const))
// One page that is longer than a drawing shows, with sections that are all alike.
const essay = sources.find(([name]) => name === 'korean')?.[1]
if (essay) sources.push(['long', essay.replace(/<section class="books">[^]*?<\/section>/, section => section.repeat(60))])

let same = 0
const started = performance.now()
for (const [name, source] of sources) {
  const began = performance.now(), into = join(out, 'pages', name), isInFull = !/^(?:plain|tasteful)-/.test(name)
  await mkdir(into, { recursive: true })
  try {
    const { foundation = '', sheet = '', say: told, lost } = await lift('page', Buffer.from(source), name, 'en', browser), took = performance.now() - began
    await writeFile(join(into, 'foundation.txt'), foundation)
    await writeFile(join(into, 'lifted.html'), sheet)
    await writeFile(join(into, 'lost.txt'), lost.map(l => `${l.outcome}: ${l.what}. ${l.say}`).join('\n'))
    const size = await account(join(into, 'told.txt'), told)
    const { read, values } = decided(foundation), names = [...values].map(([n, v]) => [n, cssName(n), other(v.light)] as const), frames = framesOf(source)
    const was = await drawn(source, '', frames, isInFull ? join(into, 'was') : undefined, []), is = await drawn(sheet, toCss(read, values) + ground(values), frames, isInFull ? join(into, 'is') : undefined, names.map(([, css, value]) => [css, value]))
    const apartAt = frames.map((frame, i) => ({ frame, ...apart(was.pixels[i]!, is.pixels[i]!) })), dead = isInFull ? names.filter((_, i) => !is.moved[i]).map(([n]) => n) : []
    const off = apartAt.filter(a => a.most > UNSEEN), wrong = off.filter(a => isExact(a.frame)), between = off.find(a => !isExact(a.frame)), why = lost.find(l => l.what.startsWith('on a screen '))?.what
    const isUntold = between !== undefined && why === undefined, held = told.find(line => line.startsWith('The page was drawn again')) ?? 'nothing of it'
    // What the answer says of the picture has to be so by this count, too.
    const isUntrue = held.includes('It is the same picture.') !== (wrong.length === 0)
    // A name of the page is a line now, or the answer says what became of it.
    const lines = new Set(names.map(([, css]) => css)), said = lost.map(l => l.what).join('\n'), begun = [...said.matchAll(/(--[\w-]*-)\* \d+/g)].map(([, start = '']) => start)
    const quiet = [...ownOf(source)].filter(p => !lines.has(p) && !new RegExp(`${p}(?![\\w-])`).test(said) && !begun.some(start => p.startsWith(start)))
    // Of many names it says how they begin, and counts those that no beginning is shown of.
    const counted = [...said.matchAll(/\band (\d+) others\b/g)].reduce((sum, [, n]) => sum + Number(n), 0), vanished = quiet.length > counted ? quiet : []
    if (wrong.length || isUntold || isUntrue || vanished.length) failed.add(name)
    if (!off.length) same++
    if ((wrong.length || isUntold) && !isInFull) for (const [kind, { pictures }] of Object.entries({ was, is })) for (const { frame } of off) await writeFile(join(into, `${kind}-${frame.replace(' ', '-')}.webp`), pictures[frames.indexOf(frame)]!)
    say(`${wrong.length || isUntold || isUntrue || vanished.length ? 'FAILED ' : ''}${name}: ${Math.round(took)} ms, ${names.length} names, ${lost.length} losses, ${size}; ${apartAt.map(a => `${a.frame}: ${a.points ? `${a.points} points by ${a.most} (${a.box})` : 'the same'}`).join('; ')}`)
    if (dead.length) say(`  names that change nothing on the page: ${dead.join(', ')}`)
    if (isInFull) { say(foundation.split('\n').map(l => `  | ${l}`).join('\n')); say(lost.map(l => `  - ${l.outcome}: ${l.what}. ${l.say}`).join('\n')) }
    else if (between && why) say(`  told: ${why.slice(0, 220)}`)
    if (vanished.length) say(`  VANISHED: nothing says what became of ${vanished.join(', ')}`)
    if (isUntrue) say(`  UNTRUE: the answer says: ${held}`)
    if (isUntold) say(`  UNTOLD: nothing says why it is another one at ${between.frame}`)
    if (!wrong.length && apartAt.some(a => a.most > 1) && toCss(read, values).includes(WHITE)) {
      const plain = await drawn(sheet, toCss(read, values).replaceAll(WHITE, '#fff') + ground(values), frames, undefined, [])
      say(`  with its white written as #fff: ${frames.map((frame, i) => { const { points, most } = apart(was.pixels[i]!, plain.pixels[i]!); return `${frame}: ${points ? `${points} points by ${most}` : 'the same'}` }).join('; ')}`)
    }
  } catch (problem) { failed.add(name); say(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
ended(failed.size, sources.length, `pages failed; ${same} are the same at 768, too; ${Math.round((performance.now() - started) / 1000)} s`)
