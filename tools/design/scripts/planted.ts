// Counts what the checks of a drawing find, and what they miss. Every kind of
// damage in plants.ts is put into each of the pages in planted/, one at a time,
// and the page is drawn at both widths. The pages look right to a person, so
// whatever is told of them as they are is a false alarm.
//
//   node scripts/planted.ts --out counted               every kind in every page
//   node scripts/planted.ts --out counted tight cut     the kinds that these checks should find
//   node scripts/planted.ts --out one --part 1/4        a quarter of the pages, for four machines at once
//   node scripts/planted.ts --out counted --from one --from two --from three --from four
//                                                       adds up what they found, and draws nothing
//
// The folder holds what was found (rows.jsonl), all of it in words (told.txt),
// the pictures that somebody has to look at, and, after a count of everything,
// data/eyes.json with the new numbers. What was found on several systems counts
// where every one of them found it. A run that was stopped goes on where it was;
// after a change to the checks everything is drawn again, and after a change to
// a plant its pages are.
import { createHash } from 'node:crypto'
import { appendFile, mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { platform } from 'node:os'
import { basename, join } from 'node:path'
import { parseArgs } from 'node:util'
import { startBrowser } from '../src/eyes/browser.ts'
import { CHECKS } from '../src/eyes/checks.ts'
import type { Frame, Seen } from '../src/eyes/look.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf } from '../src/frames.ts'
import { elements } from '../src/nodes.ts'
import { openHand } from '../src/studio.ts'
import { emptyIn } from '../src/tell.ts'
import { verdictOf } from '../src/verdict.ts'
import { wantedBy } from '../src/wanted.ts'
import { type Finder, markOf, type Plant, type Planted, type Right, type Width } from './planting.ts'
import { PLANTS } from './plants.ts'

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    out: { type: 'string', default: 'counted' }, part: { type: 'string', default: '1/1' }, from: { type: 'string', multiple: true },
    browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
  },
})
const stop = (why: string): never => { process.stderr.write(`${why}\n`); process.exit(1) }
const { out, from } = values, at = (path: string) => new URL(path, import.meta.url), HERE = at('./planted/'), EYES = at('../src/eyes/'), TABLE = at('../data/eyes.json')

interface Told { readonly check: Finder; readonly say: string }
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
interface Row {
  /** The state of the checks, and the page that was drawn, as a short hash of each. */
  readonly eyes: string
  readonly drew: string
  /** The system and the browser that drew it. */
  readonly on: string
  readonly kind: string
  readonly page: string
  /** What was planted. Null where the page has no place for it, or where it did not come out as it was meant. */
  readonly mark: string | null
  readonly at: readonly At[]
}
const AS_IT_WAS = 'nothing', AS_A_POSTER = 'nothing, as a poster'

const wrong = positionals.find(name => !PLANTS.some(p => p.checks.some(c => c === name)))
if (wrong !== undefined) stop(`nothing is planted for ${wrong}`)
const wanted = PLANTS.filter(p => !positionals.length || p.checks.some(c => positionals.includes(c)))
const [, part = '', parts = ''] = /^([1-9]\d*)\/([1-9]\d*)$/.exec(values.part) ?? stop(`"${values.part}" is not a part; write 1/4`)
const files = (await readdir(HERE)).filter(f => f.endsWith('.html')).toSorted().map((file, nth) => ({ file, nth, name: basename(file, '.html') }))
const pages = from ? files : files.filter(({ nth }) => nth % Number(parts) === Number(part) - 1)

const short = (...pieces: readonly (string | Buffer)[]) => pieces.reduce((hash, piece) => hash.update(piece), createHash('sha256')).digest('hex').slice(0, 12)
const table = await readFile(TABLE, 'utf8')
// How large an empty place has to be is said in tell.ts.
const looks = [...(await readdir(EYES)).toSorted().map(f => new URL(f, EYES)), at('../src/tell.ts')]
const eyes = short(...await Promise.all(looks.map(f => readFile(f))), JSON.stringify((JSON.parse(table) as { checks: unknown }).checks))

await mkdir(out, { recursive: true })
const ROWS = 'rows.jsonl', kept = join(out, ROWS), latest = new Map<string, Row>(), idOf = ({ on, kind, page }: Pick<Row, 'on' | 'kind' | 'page'>) => `${on} | ${kind} | ${page}`
for (const file of [...(from ?? []).map(folder => join(folder, ROWS)), kept]) {
  // The folder can be new. One that is named has to hold something.
  const text = await readFile(file, 'utf8').catch((problem: NodeJS.ErrnoException) => (file === kept && problem.code === 'ENOENT' ? '' : stop(problem.message)))
  for (const row of text.split('\n').filter(Boolean).map(l => JSON.parse(l) as Row)) if (row.eyes === eyes) latest.set(idOf(row), row)
}

// -- What is told of a page, and which of it is the damage. --

const limits = new Map(CHECKS.map(c => [c.check, c]))
const told = (seen: Seen): Told[] => [
  ...seen.measured.filter(m => m.meant === undefined && verdictOf(limits.get(m.check)!, [m]).kind === 'broken').map(({ check, say }) => ({ check, say })),
  ...emptyIn([seen]).map((say): Told => ({ check: 'room', say })),
]
const MARK = /(?<!#)\be(\d+)\b/g   // Not a colour.
/** What the same check says of another element is another thing, and so is what it says in other words where it names none. */
const keyOf = ({ check, say }: Told) => `${check} ${say.match(MARK)?.[0] ?? say}`

interface Shot { readonly seen: Seen; readonly picture: Buffer }

/** Whether the damage came out where it was put, and can be seen where it is of that kind. */
const took = (mark: string, { after, whole, heard }: Planted, { seen, picture }: Shot, before: Shot): boolean => {
  const it = seen.nodes.find(n => n.mark === mark), above = seen.nodes.find(n => n.mark === after)
  return (heard || !picture.equals(before.picture)) && (!!whole || (!!it && (!above || it.y + 1 > above.y + above.h || it.x + 1 > above.x + above.w)))
}

function compare(plant: Plant, right: Right, html: string, mark: string, shows: readonly Width[], { seen }: Shot, { seen: before }: Shot): At {
  const all = elements(html), here = all.find(e => e.mark === mark), more = all.length - elements(right.html).length, first = here ? Number(mark.slice(1)) : Infinity
  // It is found when what holds it, or what it holds, is named, or when the page is told of as a whole.
  const near = new Set(all.filter(e => !here || (e.from >= here.from && e.to <= here.to) || (e.from <= here.from && e.to >= here.to)).map(e => e.mark)).add(mark)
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

// -- The drawings. --

const NARROW: Frame = { width: 390, height: 844, fixed: false, dark: false }, WIDE: Frame = { width: 1440, height: 900, fixed: false, dark: false }
/** Draws what is not known yet, and tells on which system. */
async function run(): Promise<string> {
  const program = await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser')
  const fonts = openFonts(values.fonts), fetcher = openFetcher(fonts), browser = await startBrowser(program), on = `${platform()} ${browser.product}`, hand = openHand(browser, fonts)
  const draw = async (page: string, html: string, frames: readonly Frame[]): Promise<readonly Shot[]> => {
    await fetcher.bring(wantedBy([html], new Map()))
    const all: Shot[] = []
    // One at a time: between two widths others are measured as well, and nobody has looked at these pages there.
    for (const frame of frames) {
      const { shown, unfetched: [lost] } = await hand.make({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [frame] })
      // In another font it would be another page.
      if (lost) throw new Error(`${page} was drawn without "${lost.family}": ${lost.why}`)
      all.push(...shown)
    }
    return all
  }
  const know = async (kind: string, page: string, html: string, see: () => Promise<Pick<Row, 'mark' | 'at'>>) => {
    const drew = short(html), id = idOf({ on, kind, page })
    if (latest.get(id)?.drew === drew) return
    const row = { eyes, drew, on, kind, page, ...await see() }
    await appendFile(kept, `${JSON.stringify(row)}\n`)
    latest.set(id, row)
  }
  const keep = (kind: string, page: string, { seen, picture }: Shot) => writeFile(join(out, `${kind.replace(/\W+/g, '-')}.${page}.${seen.frame.width}.webp`), picture)
  const asIs = async (kind: string, page: string, shots: readonly Shot[]) => {
    for (const shot of shots) await keep(kind, page, shot)
    return { mark: null, at: shots.map(({ seen }): At => ({ frame: nameOf(seen.frame), shows: false, box: undefined, caught: null, others: told(seen) })) }
  }
  try {
    for (const { file, nth, name } of pages) {
      const started = performance.now(), html = await readFile(new URL(file, HERE), 'utf8'), [narrow, wide] = await draw(name, html, [NARROW, WIDE])
      if (!narrow || !wide) throw new Error(`${name} was not drawn`)
      const right: Right = { name, nth, html, narrow: narrow.seen, wide: wide.seen }
      await know(AS_IT_WAS, name, html, () => asIs(AS_IT_WAS, name, [narrow, wide]))
      // As a poster it ends where it ends now.
      const ends = [narrow, wide].map(({ seen: { frame, whole } }) => ({ ...frame, height: whole.height, fixed: true }))
      let posters: Promise<readonly Shot[]> | undefined
      const asPoster = () => posters ??= draw(name, html, ends)
      if (wanted.some(p => p.poster)) await know(AS_A_POSTER, name, html, async () => asIs(AS_A_POSTER, name, await asPoster()))
      for (const plant of wanted) {
        const planted = plant.plant(right), mark = planted && markOf(planted), shows = planted?.at ?? [390, 1440]
        await know(plant.kind, name, planted?.html ?? '', async () => {
          if (!planted || !mark) return { mark: null, at: [] }
          const before = plant.poster ? await asPoster() : [narrow, wide], after = await draw(name, planted.html, plant.poster ? ends : [NARROW, WIDE])
          const pairs = after.flatMap((shot, i) => { const was = before[i]; return was ? [{ shot, was }] : [] })
          if (!pairs.every(({ shot, was }) => !shows.some(w => w === shot.seen.frame.width) || took(mark, planted, shot, was))) return { mark: null, at: [] }
          const found = pairs.map(({ shot, was }) => ({ shot, is: compare(plant, right, planted.html, mark, shows, shot, was) }))
          for (const { shot, is } of found) if ((is.shows && is.caught === null) || is.others.length) await keep(plant.kind, name, shot)
          return { mark, at: found.map(f => f.is) }
        })
      }
      console.log(`${name}: ${wanted.length} kinds in ${Math.round((performance.now() - started) / 1000)}s`)
    }
  } finally { await browser.close() }
  return on
}

// -- The count. --

const systems = from ? [...new Set([...latest.values()].map(r => r.on))] : [await run()]
const kinds = [AS_IT_WAS, ...(wanted.some(p => p.poster) ? [AS_A_POSTER] : []), ...wanted.map(p => p.kind)]
const asked = systems.flatMap(on => pages.flatMap(({ name }) => kinds.map(kind => idOf({ on, kind, page: name })))), undone = asked.filter(id => !latest.has(id))
if (!asked.length || undone.length) stop(`nothing was counted, since this was not drawn: ${undone.slice(0, 5).join('; ') || 'any page'}${undone.length > 5 ? ` and ${undone.length - 5} more` : ''}`)
const rows = asked.map(id => latest.get(id)!)

interface Alarm extends Told { readonly page: string; readonly on: string; readonly frame: string }
const alarmsIn = (some: readonly Row[]): Alarm[] => some.flatMap(r => r.at.flatMap(a => a.others.map(t => ({ page: r.page, on: r.on, frame: a.frame, ...t }))))
const falsely = alarmsIn(rows.filter(r => r.kind === AS_IT_WAS || r.kind === AS_A_POSTER)), placed = (some: readonly Row[]) => new Set(some.map(r => r.page)).size
// Nine of eleven, or as large a share of the pages that a kind fits.
const OF = 11, FOUND = 9, WRONG = 1
const counted = wanted.map(plant => {
  const here = rows.filter(r => r.kind === plant.kind && r.mark !== null), missed = here.filter(r => r.at.some(a => a.shows && a.caught === null))
  const planted = placed(here), caught = planted - placed(missed)
  // The same place at both widths is told once.
  const alarms = new Set(falsely.filter(a => plant.checks.includes(a.check)).map(a => `${a.page} ${keyOf(a)}`)).size
  return { plant, here, missed, planted, caught, alarms, stays: plant.checks.length > 0 && planted > 0 && caught * OF >= planted * FOUND && alarms <= WRONG }
})

const say = (a: Alarm) => `${a.page} ${a.frame} (${a.on}): ${a.check}: ${a.say}`
await writeFile(join(out, 'told.txt'), `${[
  ...counted.flatMap(({ plant, here, missed, planted, caught, alarms }) => [
    '', `${plant.kind} [${plant.checks.join(', ') || 'nothing looks for it'}]: ${caught} of ${planted}, ${alarms} false`,
    ...(plant.checks.length ? missed.map(r => `  missed ${r.page} at ${r.at.filter(a => a.shows && a.caught === null).map(a => a.frame).join(', ')} (${r.on}): ${r.mark}`) : []),
    ...alarmsIn(here).map(a => `  also ${say(a)}`),
  ]),
  '', `told of the pages as they are: ${falsely.length}`, ...falsely.map(a => `  ${say(a)}`),
].join('\n').trimStart()}\n`)

console.log(`\ncounted on ${systems.join(' and ')}; everything in words is in ${join(out, 'told.txt')}\n\n found  false`)
for (const { plant: { kind, checks }, planted, caught, alarms, stays } of counted) {
  const but = stays ? '' : checks.length ? `  FAILS: ${checks.join(', ')}` : '  (nothing looks for it)'
  console.log(`${`${caught}/${planted}`.padStart(6)} ${String(alarms).padStart(6)}  ${kind}${but}`)
}
console.log(`\ntold of the pages as they are: ${falsely.length}`)
for (const a of falsely.slice(0, 10)) console.log(`  ${say(a)}`)

if (!positionals.length && pages.length === files.length) {
  const line = (of: Record<string, unknown>) => `{ ${Object.entries(of).map(([name, value]) => `${JSON.stringify(name)}: ${JSON.stringify(value)}`).join(', ')} }`
  const about = 'What the checks find of the damage that scripts/planted.ts puts into pages that look right: into how many pages it was put, in how many it was found ' +
    'at every width where it shows and on every system, and how often the same checks told something of the pages as they are. ' +
    `A check stays while it finds ${FOUND} of ${OF} and is wrong at most once. unseen names what is not found; every drawing says so.`
  const each = counted.map(({ plant: { kind, checks, unseen }, planted, caught, alarms, stays }) => line({ kind, by: checks, planted, caught, false: alarms, ...(stays ? {} : { unseen }) }))
  const counts = [
    `"about": ${JSON.stringify(about)}`, `"on": "${new Date().toISOString().slice(0, 10)}"`, `"with": ${JSON.stringify(systems)}`,
    `"kinds": [\n${each.map(l => `      ${l}`).join(',\n')}\n    ]`,
  ]
  await writeFile(join(out, 'eyes.json'), `${table.replace(/,\s*"counted": [\s\S]*$|\s*}\s*$/, '')},\n  "counted": {\n    ${counts.join(',\n    ')}\n  }\n}\n`)
  console.log(`\nthe table with these numbers is ${join(out, 'eyes.json')}; it goes to data/eyes.json`)
}
