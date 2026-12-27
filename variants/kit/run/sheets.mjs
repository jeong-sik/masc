// node run/sheets.mjs OUT: a set of components in two looks, each part in each of its states. Says what is found wrong on a set that is right,
// whether the two looks lie at the same places, where things open, and whether a part looks on the sheet as it does on its page.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { MARK } from '../src/expand.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { outline } from '../src/outline.ts'
import { markOf } from '../src/parts/sheet.ts'
import { remember } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { browser, cellsIn, drawn, jobOf, part, PLAIN, say, setIn, sheetsIn, short } from './common.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
const eyes = await browser(), hand = openHand(eyes, PLAIN)
say(eyes.product)

let one, other
await part('the set in one look, by day and in the dark, and its page', async () => { one = await drawn(hand, out, 'look-a', jobOf(await setIn('look-a'), 'parts', 'parts dark', '1440', '390')) })
await part('in another look', async () => { other = await drawn(hand, out, 'look-b', jobOf(await setIn('look-b'), 'parts', '1440')) })

/** Cells of one sheet that lie at another place in the other. */
function moved(a, b, name) {
  const there = new Map(cellsIn(b).map(n => [n.mark, n])), here = cellsIn(a)
  const all = here.flatMap(n => { const o = there.get(n.mark); return !o ? [`${n.mark} is in the first alone`] : n.x === o.x && n.y === o.y ? [] : [`${n.mark}: ${n.x},${n.y} and ${o.x},${o.y}`] })
  say(`  ${name}: ${here.length} cells and ${there.size}, sheets of ${a.seen.whole.width}x${a.seen.whole.height} and ${b.seen.whole.width}x${b.seen.whole.height}; at another place: ${all.length}${all.length ? `\n    ${all.slice(0, 20).join('\n    ')}` : ''}`)
}
await part('do the cells lie at the same places', async () => {
  const [day, night] = sheetsIn(one), [there] = sheetsIn(other)
  moved(day, there, 'the two looks')
  moved(day, night, 'by day and in the dark')
  const heights = shown => Object.fromEntries(cellsIn(shown).filter(n => !/:[a-z]+$/.test(n.mark)).map(n => [n.mark, n.h]))
  say(`  heights at rest, a: ${short(heights(day))}\n  heights at rest, b: ${short(heights(there))}`)
})

await part('where things open', async () => {
  for (const [name, made] of [['a', one], ['b', other]]) for (const shown of sheetsIn(made)) {
    const { nodes } = shown.seen, opens = nodes.filter(n => /:open(\/|$)/.test(n.mark) && ['select', 'button', 'input'].includes(n.tag))
    for (const by of opens) {
      const cell = by.mark.split('/')[0], below = nodes.filter(n => n !== by && (n.mark.startsWith(`${cell}/`) || n.mark.endsWith(`@${cell}`)) && n.y >= by.y + by.h - 1), beside = nodes.filter(n => n.mark.endsWith(`@${cell}`) && n.y < by.y)
      say(`  ${name} ${nameOf(shown.seen.frame)} ${by.mark} ${by.tag} ${by.y}-${Math.round(by.y + by.h)}: ${below.length} things below it, down to ${Math.round(Math.max(0, ...below.map(n => n.y + n.h)))}; given to it and above it: ${beside.length}`)
    }
  }
})

await part('does a part look on the sheet as it does on its page', async () => {
  const sheet = sheetsIn(one)[0], page = one.shown.find(s => nameOf(s.seen.frame) === '1440').seen, { kit: { rows } } = sheet.parts, seen = new Map()
  let held = 0
  for (const row of rows) {
    if (row.at === undefined) continue
    const mark = markOf(row)
    for (const [at, look] of Object.entries(page.worn.looks)) {
      if (at !== row.at && !at.startsWith(`${row.at}/`)) continue
      const there = sheet.seen.worn.looks[mark + at.slice(row.at.length)]
      held++
      if (!there) { seen.set(`${mark + at.slice(row.at.length)} is not there`, 1); continue }
      const [a, b] = [page.worn.dresses[look.dress], sheet.seen.worn.dresses[there.dress]]
      for (const of of ['style', 'before', 'after']) for (const name of new Set([...Object.keys(a[of] ?? {}), ...Object.keys(b[of] ?? {})])) {
        if (a[of]?.[name] !== b[of]?.[name]) { const key = `${of} ${name}: ${a[of]?.[name]} on the page, ${b[of]?.[name]} on the sheet`; seen.set(key, [...(seen.get(key) ?? []), mark + at.slice(row.at.length)]) }
      }
    }
  }
  say(`  ${held} elements; otherwise in ${seen.size} ways${[...seen].slice(0, 30).map(([key, all]) => `\n    ${key}${Array.isArray(all) ? `: ${all.slice(0, 6).join(', ')}${all.length > 6 ? ` and ${all.length - 6} more` : ''}` : ''}`).join('')}`)
})

await part('with parts that lack something', async () => drawn(hand, out, 'odd', jobOf(await setIn('look-a', 'odd'), 'parts')))
await part('with parts that are awkward to show', async () => {
  const { seen, parts: { came } } = sheetsIn(await drawn(hand, out, 'more', jobOf(await setIn('look-a', 'more'), 'parts', '1440')))[0]
  say(`  hung below: ${came.hung.length}; shut: ${short(came.shut)}`)
  for (const name of ['wide-sheet:open', 'side-menu:open', 'low-bar', 'top-bar', 'order-row:hover']) {
    const all = seen.nodes.filter(n => n.mark.split('/')[0] === name || n.mark.endsWith(`@${name}`))
    say(`  ${name}: ${all.map(n => `${n.mark} ${n.tag} ${Math.round(n.x)},${Math.round(n.y)} ${Math.round(n.w)}x${Math.round(n.h)}`).join('; ')}`)
  }
})
await part('parts that have no page yet, and a draft without parts', async () => {
  const set = await setIn('look-a')
  await drawn(hand, out, 'no-page', jobOf({ ...set, page: '' }, 'parts'))
  await drawn(hand, out, 'no-parts', jobOf({ ...set, parts: [], page: '<main><h1>책방</h1></main>' }, 'parts', '390'))
})

await part('a closer look', async () => {
  const job = jobOf(await setIn('look-a')), frame = readFrame('parts')
  for (const at of ['act-button', 'act-button:hover', 'act-button:8:focus', 'pick-one:open', 'e5@pick-one:open', 'find-one:open', 'act-button:checked', undefined]) {
    const began = performance.now(), seen = await hand.look(job, frame, at && `[${MARK}="${at}"]`, 2)
    if (seen) await writeFile(join(out, `look.${(at ?? 'whole').replace(/[:@/]/g, '-')}.webp`), seen.picture)
    say(`  ${at ?? 'the whole sheet'}: ${seen ? `${Math.round(seen.region.width)}x${Math.round(seen.region.height)} at ${seen.region.x},${seen.region.y}, shown at ${seen.scale}` : 'is not there'}, ${Math.round(performance.now() - began)} ms`)
  }
})

await part('what it takes', async () => {
  const set = await setIn('look-a')
  for (const frames of [['390', '1440'], ['parts'], ['parts', '390', '1440']]) {
    const all = []
    for (let i = 0; i < 4; i++) { const began = performance.now(); await hand.make(jobOf(set, ...frames)); all.push(Math.round(performance.now() - began)) }
    say(`  ${frames.join(', ')}: ${all.join(', ')} ms`)
  }
  const { seen } = sheetsIn(one)[0], { foundation } = set, told = outline({ ...seen, carried: [] }, foundation.values), facts = JSON.stringify(remember(sheetsIn(one)[0], foundation.values, sheetsIn(one)[0].built))
  say(`  its outline has ${told.split('\n').length} lines, and what is remembered of it ${Math.round(facts.length / 1024)} KB; of its page at 1440 ${Math.round(JSON.stringify(remember(one.shown[2], foundation.values, one.shown[2].built)).length / 1024)} KB`)
  await writeFile(join(out, 'outline.txt'), told)
})

await eyes.close()
