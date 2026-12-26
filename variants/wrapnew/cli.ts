// The studio without masc, from the command line.
//
//   node tools/design/cli.ts draw page.html --foundation f.txt --frames 390,1440 --out drawn
//   node tools/design/cli.ts carry page.html slow-bread@1.0.0 --foundation f.txt --out releases
//   node tools/design/cli.ts values f.txt
//   node tools/design/cli.ts cross f.txt --colour g.txt --type h.txt --name both
//   node tools/design/cli.ts read page.html e12        the twelfth element, as it is written
//   node tools/design/cli.ts edit page.html '[{"in":"e12","old":"a","new":"b"}]'
//   node tools/design/cli.ts differ page.html '[{"remove":"e12"}]'     what would come of an edit
//   node tools/design/cli.ts differ page.html new.html --after g.txt  or of a page typed anew and another foundation
//   node tools/design/cli.ts look page.html --state focus --at e12    what comes of an element, or of all, in a state
//   node tools/design/cli.ts look page.html --far                     what is seen of it first
//
// It ends with 1 when it could not do what was asked. A promise that a drawing
// breaks is told, and is no failure.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, dirname, extname, join } from 'node:path'
import { parseArgs } from 'node:util'
import { afar } from './src/board.ts'
import { carry, NAME, type Release, VERSION } from './src/carry/carry.ts'
import { tar } from './src/carry/tar.ts'
import { type Browser, startBrowser } from './src/eyes/browser.ts'
import { cross, write } from './src/cross.ts'
import { describe } from './src/css.ts'
import { differ } from './src/difference/differ.ts'
import { PAGE } from './src/difference/keys.ts'
import { told } from './src/difference/told.ts'
import { findBrowser } from './src/find-browser.ts'
import { FACETS, type Foundation, needs, readFoundation } from './src/foundation.ts'
import { openFetcher } from './src/fetch.ts'
import { openFonts } from './src/fonts.ts'
import { nameOf, readFrame } from './src/frames.ts'
import { orderOf } from './src/order.ts'
import { edit, read as readElement } from './src/nodes.ts'
import { outline } from './src/outline.ts'
import type { Answers } from './src/protocol.ts'
import { remember } from './src/remember.ts'
import { type Hand, type Job, type Made, openHand } from './src/studio.ts'
import { tell } from './src/tell.ts'
import { tellNothing, tellStates } from './src/tell-states.ts'
import type { Asset } from './src/compose.ts'
import type { Part } from './src/expand.ts'
import { readEdits, readState } from './src/serve/questions.ts'
import { Refused } from './src/serve/refused.ts'
import { settle, type Values } from './src/values.ts'
import { wantedBy } from './src/wanted.ts'

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    foundation: { type: 'string' }, after: { type: 'string' }, parts: { type: 'string' }, assets: { type: 'string' }, frames: { type: 'string', default: '390,1440' },
    out: { type: 'string', default: 'drawn' }, browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
    lang: { type: 'string', default: 'ko' }, name: { type: 'string', default: 'crossed' }, state: { type: 'string' }, at: { type: 'string' }, far: { type: 'boolean', default: false },
    colour: { type: 'string' }, type: { type: 'string' }, scale: { type: 'string' }, space: { type: 'string' }, shape: { type: 'string' }, motion: { type: 'string' },
  },
})
const say = (line: string) => process.stdout.write(`${line}\n`)
const stop = (why: string): never => { process.stderr.write(`${why}\n`); process.exit(1) }

const TYPES: Record<string, string> = { '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.gif': 'image/gif' }

async function foundationAt(path: string): Promise<Foundation> {
  const found = readFoundation(await readFile(path, 'utf8'))
  return found.ok ? found.value : stop(found.problems.map(p => `${path}, line ${p.line}: ${p.why}`).join('\n'))
}

function valued(foundation: Foundation): Values {
  const order = orderOf(needs(foundation))
  if (order.kind === 'missing') return stop(`${order.name} needs ${order.wanted}, which no line decides`)
  if (order.kind === 'circle') return stop(`these names need each other: ${order.names.join(', ')}`)
  const settled = settle(foundation, order.names)
  return settled.ok ? settled.value : stop(settled.problems.map(p => `line ${p.line}: ${p.why}`).join('\n'))
}

async function partsIn(folder: string): Promise<Part[]> {
  const files = (await readdir(folder)).filter(f => f.endsWith('.html'))
  return Promise.all(files.map(async f => ({ name: basename(f, '.html'), html: await readFile(join(folder, f), 'utf8') })))
}

async function pictures(): Promise<Map<string, Asset>> {
  const folder = values.assets, found = new Map<string, Asset>()
  if (folder) for (const f of await readdir(folder)) {
    const type = TYPES[extname(f).toLowerCase()]
    if (type) found.set(f, { name: f, type, data: await readFile(join(folder, f)) })
  }
  return found
}

/** Something that was typed, read as the add-on's questions are. */
function typed<T>(read: () => T): T {
  try { return read() }
  catch (problem) { if (problem instanceof Refused || problem instanceof SyntaxError) return stop(problem.message); throw problem }
}
const editsIn = (text: string) => typed(() => readEdits(JSON.parse(text)))

/** A page with the parts and the values that it is drawn with. */
type Draft = Pick<Job, 'html' | 'parts' | 'foundation'>

async function decidedAt(path: string): Promise<NonNullable<Draft['foundation']>> {
  const read = await foundationAt(path)
  return { read, values: valued(read) }
}

const draftAt = async (sheet: string): Promise<Draft> =>
  ({ html: await readFile(sheet, 'utf8'), parts: values.parts ? await partsIn(values.parts) : [], foundation: values.foundation ? await decidedAt(values.foundation) : undefined })

/** Does its work with one browser, which draws a page after the other. */
async function drawing<T>(work: (make: (draft: Draft) => Promise<Made>, hand: Hand, jobOf: (draft: Draft) => Promise<Job>, browser: Browser) => Promise<T>): Promise<T> {
  const frames = values.frames.split(',').map(f => readFrame(f) ?? stop(`"${f}" is not a frame; write 390 or 1080x1350`))
  const program = await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser')
  const assets = await pictures(), fonts = openFonts(values.fonts), fetcher = openFetcher(fonts)
  const browser = await startBrowser(program)
  try {
    const hand = openHand(browser, fonts), jobOf = async ({ html, parts, foundation }: Draft): Promise<Job> => {
      await fetcher.bring(wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
      return { html, lang: values.lang, foundation, parts, assets, frames }
    }
    return await work(async draft => hand.make(await jobOf(draft)), hand, jobOf, browser)
  } finally { await browser.close() }
}

async function draw(sheet: string, release?: Pick<Release, 'name' | 'version'>): Promise<void> {
  const started = performance.now(), draft = await draftAt(sheet), made = await drawing(make => make(draft))
  await mkdir(values.out, { recursive: true })
  const stem = join(values.out, basename(sheet, extname(sheet)))
  await writeFile(`${stem}.page.html`, made.page)
  for (const { seen, picture, glance } of made.shown) {
    const name = `${stem}.${nameOf(seen.frame).replace(' ', '-')}`
    await writeFile(`${name}.webp`, picture); await writeFile(`${name}.glance.webp`, glance)
  }
  await writeFile(`${stem}.json`, JSON.stringify({ ...made, page: undefined, shown: made.shown.map(({ seen: { tally: _, ...seen } }) => seen) }))
  await writeFile(`${stem}.outline.txt`, `${made.shown.map(({ seen }) => outline(seen, draft.foundation?.values)).join('\n\n')}\n`)
  say(tell(made))
  say(`\n${Math.round(performance.now() - started)}ms; pictures in ${values.out}`)
  if (release) await pack({ ...release, story: [], lang: values.lang, foundation: draft.foundation, sheet: draft.html, parts: draft.parts, assets: await pictures(), page: made.page, drawings: made.shown.map(({ seen, picture }) => ({ frame: nameOf(seen.frame), picture })) })
}

/** Writes a release: a folder, and the same as one file. */
async function pack(release: Release): Promise<void> {
  const { name, version } = release, { files, lost } = await carry(release, openFonts(values.fonts))
  for (const { name: path, data } of files) { await mkdir(dirname(join(values.out, path)), { recursive: true }); await writeFile(join(values.out, path), data) }
  await writeFile(join(values.out, `${name}-${version}.tar`), tar(files))
  for (const { in: where, what, outcome, say: why } of lost) say(`${outcome} in ${where}: ${what}. ${why}`)
  say(`${files.length} files in ${join(values.out, name)}, and as one in ${name}-${version}.tar`)
}

/** A draft after a change, and the keys of what was written in it. Without marks the page was typed anew. */
interface Version { readonly draft: Draft; readonly marks: Answers['edit']['marks'] | undefined; readonly edited: readonly string[] }

/** The change is a list of edits, or the path of another page. */
async function versionOf(draft: Draft, change: string): Promise<Version> {
  const foundation = values.after ? await decidedAt(values.after) : draft.foundation, [was, is] = [draft.foundation?.values, foundation?.values]
  const names = [...new Set([...was?.keys() ?? [], ...is?.keys() ?? []])].filter(name => was?.get(name)?.text !== is?.get(name)?.text)
  if (!change.startsWith('[')) return { draft: { ...draft, html: await readFile(change, 'utf8'), foundation }, marks: undefined, edited: [...names, PAGE] }
  const done = edit(draft.html, draft.parts.map(({ name, html }) => ({ name, text: html })), editsIn(change))
  if (!done.ok) return stop(`change ${done.edit + 1}: ${done.why}`)
  const { sheet, parts, marks, edited } = done.value
  return { draft: { html: sheet, parts: parts.map(({ name, text }) => ({ name, html: text })), foundation }, marks, edited: [...names, ...edited] }
}

async function compare(sheet: string, change: string): Promise<void> {
  const before = await draftAt(sheet), { draft: after, marks, edited } = await versionOf(before, change)
  const { changes, same } = await drawing(async make => {
    const facts = async (draft: Draft) => (await make(draft)).shown.map(shown => remember(shown, draft.foundation?.values ?? new Map()))
    return differ(await facts(before), await facts(after), marks)
  })
  const { asked, followed, unasked } = told(edited, changes), lines = (all: typeof changes) => all.map(c => c.say)
  const parts: readonly (readonly [part: string, all: readonly string[]])[] = [['you changed', lines(asked)], ['so', lines(followed)], ['not asked for', lines(unasked)], ['the same', same]]
  say(parts.filter(([, all]) => all.length).map(([part, all]) => [part, ...all.map(line => `  ${line}`)].join('\n')).join('\n\n'))
}

/** Tells for each frame what comes of the state, and keeps the picture of it. */
async function look(sheet: string): Promise<void> {
  const { at } = values, state = typed(() => readState(values.state)), draft = await draftAt(sheet)
  await mkdir(values.out, { recursive: true })
  await drawing(async (_make, hand, jobOf) => {
    const job = await jobOf(draft)
    for (const frame of job.frames) {
      const name = nameOf(frame), came = await hand.during(job, frame, { state, at, scale: 1 })
      if (!('tried' in came)) { say(tellNothing(state, name, at, came)); process.exitCode = 1; continue }
      const path = join(values.out, `${[basename(sheet, extname(sheet)), name.replace(' ', '-'), ...(at ? [at.replaceAll('/', '-')] : []), state].join('.')}.webp`)
      await writeFile(path, came.picture.picture)
      say(`${tellStates(state, name, came).join('\n')}\n${path}\n`)
    }
  })
}

/** Keeps one picture of the page at each frame, from far away. */
async function lookFrom(sheet: string): Promise<void> {
  const draft = await draftAt(sheet), path = join(values.out, `${basename(sheet, extname(sheet))}.far.webp`)
  await mkdir(values.out, { recursive: true })
  await drawing(async (_make, hand, jobOf, browser) => {
    const job = await jobOf(draft), seen = []
    for (const frame of job.frames) {
      const whole = await hand.look(job, frame, undefined, 1)
      if (whole) seen.push({ ...whole, label: nameOf(frame), screen: frame.height * whole.scale })
    }
    await writeFile(path, (await afar(browser, seen)).picture)
  })
  say(path)
}

const [verb, file, more] = positionals
if (!file) stop('usage: cli.ts draw page.html | carry page.html name@1.0.0 | look page.html --state focus | differ page.html edits | values foundation.txt | cross foundation.txt --colour other.txt | read page.html e12 | edit page.html edits')
else switch (verb) {
  case 'draw': await draw(file); break
  case 'carry': {
    const [, name = '', version = ''] = /^(.*)@(.*)$/.exec(more ?? '') ?? []
    await (NAME.test(name) && VERSION.test(version) ? draw(file, { name, version }) : stop('say what the release is called and which version it is, such as slow-bread@1.0.0'))
    break
  }
  case 'look': await (values.far ? lookFrom(file) : look(file)); break
  case 'differ': await compare(file, more ?? '[]'); break
  case 'values':
    for (const [name, { light, dark }] of valued(await foundationAt(file))) say(`${name.padEnd(16)} ${describe(light)}${dark ? ` | dark: ${describe(dark)}` : ''}`)
    break
  case 'cross': {
    const taken = await Promise.all(FACETS.flatMap(facet => { const from = values[facet]; return from ? [foundationAt(from).then(f => ({ facet, from: f }))] : [] }))
    const base = await foundationAt(file), made = cross(values.name, base, taken), facets = new Set(taken.map(t => t.facet))
    valued(made.foundation)
    process.stdout.write(write(made.foundation))
    const left = made.stays.filter(name => { const facet = base.definitions.find(d => d.name === name)?.facet; return facet && facets.has(facet) })
    if (left.length) process.stderr.write(`these keep their value, because neither they nor what they are made of was taken: ${left.join(', ')}\n`)
    break
  }
  case 'read': say(readElement(await readFile(file, 'utf8'), more ?? '') ?? stop(`there is no element ${more}`)); break
  case 'edit': {
    const done = edit(await readFile(file, 'utf8'), [], editsIn(more ?? '[]'))
    if (!done.ok) stop(`change ${done.edit + 1}: ${done.why}`)
    else await writeFile(file, done.value.sheet)
    break
  }
  default: stop(`"${verb}" is not something this program does`)
}
