// Counts what the checks of a drawing find, and what they miss. Every kind of
// damage in plants.ts is put into each of the pages in planted/, one at a time,
// and the page is drawn at both widths. The pages look right to a person, so
// whatever is told of them as they are is a false alarm.
//
//   node tools/design/scripts/planted.ts --out counted            all kinds; writes data/eyes.json at the end
//   node tools/design/scripts/planted.ts --out counted tight cut  the kinds that these checks should find
//
// Each page is written down when it is done, with its pictures, so a run that
// was stopped goes on where it was. What another state of the eyes has seen
// counts for nothing.
import { createHash } from 'node:crypto'
import { appendFile, mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { parseArgs } from 'node:util'
import { startBrowser } from '../src/eyes/browser.ts'
import { type Check, CHECKS } from '../src/eyes/checks.ts'
import type { Frame, Seen } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf } from '../src/frames.ts'
import { elements } from '../src/nodes.ts'
import { openHand } from '../src/studio.ts'
import { verdictOf } from '../src/verdict.ts'
import { markOf, type Plant, PLANTS, type Right, type Width } from './plants.ts'

const { values, positionals } = parseArgs({ allowPositionals: true, options: { out: { type: 'string', default: 'counted' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') } } })
const { out } = values, HERE = new URL('./planted/', import.meta.url), EYES = new URL('../src/eyes/', import.meta.url), TABLE = new URL('../data/eyes.json', import.meta.url)

interface Told { readonly check: Check; readonly say: string }
interface At {
  readonly frame: string
  /** Whether the damage shows at this width, and where it lies. */
  readonly shows: boolean
  readonly box: readonly number[] | undefined
  /** What found it. */
  readonly caught: string | null
  /** What else is told now, and was not before. */
  readonly others: readonly Told[]
}
/** One page with one kind of damage, or with none. */
interface Row { readonly engine: string; readonly kind: string; readonly page: string; readonly mark: string | null; readonly at: readonly At[] }
const AS_IT_WAS = 'nothing', AS_A_POSTER = 'nothing, as a poster'

const table = JSON.parse(await readFile(TABLE, 'utf8')) as { checks: unknown }
const sources = await Promise.all((await readdir(EYES)).toSorted().map(f => readFile(new URL(f, EYES))))
const engine = createHash('sha256').update(Buffer.concat(sources)).update(JSON.stringify(table.checks)).digest('hex').slice(0, 12)

// -- What is told of a page, and which of it is the damage. --

const limits = new Map(CHECKS.map(c => [c.check, c]))
const told = (seen: Seen): Told[] => seen.measured.filter(m => m.meant === undefined && verdictOf(limits.get(m.check)!, [m]).kind === 'broken').map(({ check, say }) => ({ check, say }))
const MARK = /\be(\d+)\b/g
const keyOf = ({ check, say }: Told) => `${check} ${say.match(MARK)?.[0] ?? ''}`

function compare(plant: Plant, right: Right, html: string, mark: string, shows: readonly Width[], seen: Seen, before: Seen): At {
  const all = elements(html), here = all.find(e => e.mark === mark)!, more = all.length - elements(right.html).length, first = Number(mark.slice(1))
  // It is found when what holds it, or what it holds, is named, or when the page is told of as a whole.
  const near = new Set(all.filter(e => (e.from >= here.from && e.to <= here.to) || (e.from <= here.from && e.to >= here.to)).map(e => e.mark))
  // Marks behind something new have moved on.
  const back = (say: string) => say.replace(MARK, (whole, k: string) => (Number(k) < first ? whole : Number(k) < first + more ? 'new' : `e${Number(k) - more}`))
  const known = new Set(told(before).map(keyOf)), now = told(seen).filter(t => !known.has(keyOf({ ...t, say: back(t.say) })))
  const isIt = ({ check, say }: Told) => plant.checks.includes(check) && (say.match(MARK) ?? [mark]).some(m => near.has(m))
  const place = seen.nodes.find(n => n.mark === mark), found = now.find(isIt)
  return {
    frame: nameOf(seen.frame), shows: shows.some(w => w === seen.frame.width), box: place && [place.x, place.y, place.w, place.h], caught: found?.say ?? null,
    others: now.filter(t => !isIt(t) && !plant.brings?.includes(t.check)),
  }
}

// -- The run. --

const NARROW: Frame = { width: 390, height: 844, fixed: false, dark: false }, WIDE: Frame = { width: 1440, height: 900, fixed: false, dark: false }
await mkdir(out, { recursive: true })
const kept = join(out, 'rows.jsonl')
const rows: Row[] = (await readFile(kept, 'utf8').catch(() => '')).split('\n').filter(Boolean).map(l => JSON.parse(l) as Row).filter(r => r.engine === engine)
const done = (kind: string, page: string) => rows.some(r => r.kind === kind && r.page === page)
const wanted = PLANTS.filter(p => !positionals.length || p.checks.some(c => positionals.includes(c)))

const program = await findBrowser(undefined)
if (!program) throw new Error('no Chromium was found')
const browser = await startBrowser(program)
try {
  const hand = openHand(browser, openFonts(values.fonts)), files = (await readdir(HERE)).filter(f => f.endsWith('.html')).toSorted()
  const draw = async (kind: string, page: string, html: string, frames: readonly Frame[]) => {
    const { shown } = await hand.make({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames })
    for (const { seen, picture } of shown) await writeFile(join(out, `${kind.replace(/\W+/g, '-')}.${page}.${seen.frame.width}.webp`), picture)
    return shown.map(s => s.seen)
  }
  const write = async (row: Omit<Row, 'engine'>) => { const whole = { engine, ...row }; rows.push(whole); await appendFile(kept, `${JSON.stringify(whole)}\n`) }
  const asIs = (seen: Seen): At => ({ frame: nameOf(seen.frame), shows: false, box: undefined, caught: null, others: told(seen) })

  for (const [nth, file] of files.entries()) {
    const name = basename(file, '.html'), html = await readFile(new URL(file, HERE), 'utf8')
    const left = wanted.filter(p => !done(p.kind, name))
    if (!left.length && done(AS_IT_WAS, name)) continue
    const started = performance.now(), [narrow, wide] = await draw(AS_IT_WAS, name, html, [NARROW, WIDE])
    if (!narrow || !wide) throw new Error(`${name} was not drawn`)
    const right: Right = { name, nth, html, narrow, wide }
    if (!done(AS_IT_WAS, name)) await write({ kind: AS_IT_WAS, page: name, mark: null, at: [narrow, wide].map(asIs) })
    let posters: Seen[] | undefined
    for (const plant of left) {
      const planted = plant.plant(right), mark = planted && markOf(planted.html)
      if (!planted || !mark) { await write({ kind: plant.kind, page: name, mark: null, at: [] }); continue }
      const frames = plant.poster ? [narrow, wide].map(({ frame, whole }) => ({ ...frame, height: whole.height, fixed: true })) : [NARROW, WIDE]
      if (plant.poster && !posters) {
        posters = await draw(AS_A_POSTER, name, html, frames)
        if (!done(AS_A_POSTER, name)) await write({ kind: AS_A_POSTER, page: name, mark: null, at: posters.map(asIs) })
      }
      const before = plant.poster ? posters! : [narrow, wide], after = await draw(plant.kind, name, planted.html, frames)
      await write({ kind: plant.kind, page: name, mark, at: after.map((seen, i) => compare(plant, right, planted.html, mark, planted.at ?? [390, 1440], seen, before[i]!)) })
    }
    console.log(`${name}: ${left.length} kinds in ${Math.round((performance.now() - started) / 1000)}s`)
  }
} finally { await browser.close() }

// -- The count. --

interface Alarm extends Told { readonly page: string; readonly frame: string }
const alarmsIn = (some: readonly Row[]): Alarm[] => some.flatMap(r => r.at.flatMap(a => a.others.map(t => ({ page: r.page, frame: a.frame, ...t }))))
const falsely = alarmsIn(rows.filter(r => r.kind === AS_IT_WAS || r.kind === AS_A_POSTER))
const counted = wanted.map(plant => {
  const here = rows.filter(r => r.kind === plant.kind && r.mark !== null), missed = here.filter(r => r.at.some(a => a.shows && a.caught === null))
  // The same place at both widths is told once.
  const alarms = new Set(falsely.filter(a => plant.checks.includes(a.check)).map(a => `${a.page} ${keyOf(a)}`)).size
  return { plant, here, missed, planted: here.length, caught: here.length - missed.length, alarms }
})
for (const { plant, here, missed, planted, caught, alarms } of counted) {
  console.log(`\n${plant.kind} [${plant.checks.join(', ') || 'nothing looks for it'}]: ${caught} of ${planted}, ${alarms} false`)
  if (plant.checks.length) for (const r of missed) console.log(`  missed ${r.page} at ${r.at.filter(a => a.shows && a.caught === null).map(a => a.frame).join(', ')} (${r.mark})`)
  for (const a of alarmsIn(here)) console.log(`  also ${a.page} ${a.frame}: ${a.check}: ${a.say}`)
}
console.log(`\ntold of the pages as they are: ${falsely.length}`)
for (const a of falsely) console.log(`  ${a.page} ${a.frame}: ${a.check}: ${a.say}`)

// Nine of eleven, or as large a share of the pages that a kind fits.
const OF = 11, FOUND = 9, WRONG = 1
if (!positionals.length) {
  const line = (of: Record<string, unknown>) => `{ ${Object.entries(of).map(([name, value]) => `${JSON.stringify(name)}: ${JSON.stringify(value)}`).join(', ')} }`
  const kinds = counted.map(({ plant: { kind, checks, unseen }, planted, caught, alarms }) => {
    const passes = checks.length > 0 && caught * OF >= planted * FOUND && alarms <= WRONG
    return line({ kind, by: checks, planted, caught, false: alarms, ...(passes ? {} : { unseen }) })
  })
  const about = `What the checks find of the damage that scripts/planted.ts puts into pages that look right: into how many pages it was put, in how many it was found at every width where it shows, and how often the same checks told something of the pages as they are. A check stays while it finds ${FOUND} of ${OF} and is wrong at most once. unseen names what is not found; every drawing says so.`
  const before = (await readFile(TABLE, 'utf8')).replace(/,\s*"counted": [\s\S]*$|\s*}\s*$/, '')
  await writeFile(TABLE, `${before},\n  "counted": {\n    "about": ${JSON.stringify(about)},\n    "on": "${new Date().toISOString().slice(0, 10)}",\n    "kinds": [\n${kinds.map(k => `      ${k}`).join(',\n')}\n    ]\n  }\n}\n`)
}
