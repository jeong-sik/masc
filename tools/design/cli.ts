// The studio without masc, from the command line.
//
//   node tools/design/cli.ts draw page.html --foundation f.txt --frames 390,1440 --out drawn
//   node tools/design/cli.ts draw f.txt                a foundation that has no page yet, in use; f.txt stands for a page wherever one is drawn
//   node tools/design/cli.ts carry page.html slow-bread@1.0.0 --foundation f.txt --out releases
//   node tools/design/cli.ts carry poster.html slow-bread@1.0.0 --frames 1080x1350 --print 297x420mm@300 --bleed 3   one that goes to a printer
//   node tools/design/cli.ts lift page.html slow-bread --out lifted   a foundation read off a page, a .css, a .json of tokens or a DESIGN.md, and a page again with its names in it; of a picture, colours to begin one with
//   node tools/design/cli.ts values f.txt
//   node tools/design/cli.ts cross f.txt --colour g.txt --type h.txt --name both
//   node tools/design/cli.ts read page.html e12        the twelfth element, as it is written
//   node tools/design/cli.ts edit page.html '[{"in":"e12","old":"a","new":"b"}]'
//   node tools/design/cli.ts differ page.html '[{"remove":"e12"}]'     what would come of an edit
//   node tools/design/cli.ts differ page.html new.html --after g.txt  or of a page typed anew and another foundation
//   node tools/design/cli.ts look page.html --state focus --at e12    what comes of an element, or of all, in a state
//   node tools/design/cli.ts look page.html --stress long             or with longer names, longer lists or none, larger letters
//   node tools/design/cli.ts look page.html --moments 0,200,400       or so many ms after it has opened
//   node tools/design/cli.ts look page.html --cases '[{"state":"open","at":"e12"},{"stress":"empty"}]'     or several of these beside each other
//   node tools/design/cli.ts look page.html --far                     what is seen of it first
//
// It ends with 1 when it could not do what was asked. A promise that a drawing
// breaks is told, and is no failure.
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, extname, join } from 'node:path'
import { parseArgs } from 'node:util'
import { afar } from './src/board.ts'
import { carry, NAME, type Release, VERSION } from './src/carry/carry.ts'
import { placeOf, put } from './src/carry/folder.ts'
import { print, type Printed, type Wish } from './src/carry/print.ts'
import { readSize } from './src/carry/sizes.ts'
import { type Browser, startBrowser } from './src/eyes/browser.ts'
import { cross, write } from './src/cross.ts'
import { describe } from './src/css.ts'
import { differ } from './src/difference/differ.ts'
import { PAGE } from './src/difference/keys.ts'
import { told } from './src/difference/told.ts'
import { findBrowser } from './src/find-browser.ts'
import { Refusal } from './src/expression.ts'
import { FACETS, type Foundation, needs, readFoundation } from './src/foundation.ts'
import { openFetcher } from './src/fetch.ts'
import { openFonts } from './src/fonts.ts'
import { nameOf, readFrame } from './src/frames.ts'
import { orderOf } from './src/order.ts'
import { type From, lift } from './src/lift/lift.ts'
import type { Loss } from './src/loss.ts'
import { edit, read as readElement } from './src/nodes.ts'
import { outline } from './src/outline.ts'
import type { Answers, Case, State, Stress } from './src/protocol.ts'
import { remember } from './src/remember.ts'
import { pageFor } from './src/specimen.ts'
import { type Hand, type Job, type Made, openHand } from './src/studio.ts'
import { tell } from './src/tell.ts'
import { tellCases } from './src/tell-cases.ts'
import { tellMoments, tellStill } from './src/tell-moments.ts'
import { tellNothing, tellStates } from './src/tell-states.ts'
import { tellStress, tellUnchanged } from './src/tell-stress.ts'
import type { Asset } from './src/compose.ts'
import type { Part } from './src/expand.ts'
import { readCases, readEdits, readMoments, readState, readStress } from './src/serve/questions.ts'
import { Refused } from './src/serve/refused.ts'
import { settle, type Values } from './src/values.ts'
import { wantedBy } from './src/wanted.ts'

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    foundation: { type: 'string' }, after: { type: 'string' }, parts: { type: 'string' }, assets: { type: 'string' }, frames: { type: 'string', default: '390,1440' },
    out: { type: 'string', default: 'drawn' }, browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
    lang: { type: 'string', default: 'ko' }, name: { type: 'string', default: 'crossed' }, state: { type: 'string' }, stress: { type: 'string' }, moments: { type: 'string' }, cases: { type: 'string' }, at: { type: 'string' }, far: { type: 'boolean', default: false },
    colour: { type: 'string' }, type: { type: 'string' }, scale: { type: 'string' }, space: { type: 'string' }, shape: { type: 'string' }, motion: { type: 'string' },
    print: { type: 'string' }, bleed: { type: 'string', default: '0' },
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

/** What a foundation is kept in. */
const FOUNDATION = '.txt'
/** A page by its file. The file of a foundation is a draft without one. */
async function draftAt(file: string): Promise<Draft> {
  const isPage = extname(file) !== FOUNDATION, from = isPage ? values.foundation : file
  if (!isPage && values.foundation) stop(`${file} is a foundation itself; leave out --foundation`)
  return { html: isPage ? await readFile(file, 'utf8') : '', parts: values.parts ? await partsIn(values.parts) : [], foundation: from ? await decidedAt(from) : undefined }
}

const started = async () => startBrowser(await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser'))

/** Does its work with one browser, which draws a page after the other. */
async function drawing<T>(work: (make: (draft: Draft) => Promise<Made>, hand: Hand, jobOf: (draft: Draft) => Promise<Job>, browser: Browser) => Promise<T>): Promise<T> {
  const frames = values.frames.split(',').map(f => readFrame(f) ?? stop(`"${f}" is not a frame; write 390 or 1080x1350`))
  const assets = await pictures(), fonts = openFonts(values.fonts), fetcher = openFetcher(fonts)
  const browser = await started()
  try {
    const hand = openHand(browser, fonts), jobOf = async ({ html, parts, foundation }: Draft): Promise<Job> => {
      const page = pageFor({ html }, foundation, values.lang)
      await fetcher.bring(wantedBy([page.html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
      return { ...page, lang: values.lang, foundation, parts, assets, frames }
    }
    return await work(async draft => hand.make(await jobOf(draft)), hand, jobOf, browser)
  } finally { await browser.close() }
}

/** What a release is to have for paper. */
function wished(): Wish {
  const { print: size } = values, bleed = Number(values.bleed)
  if (!(bleed >= 0)) stop(`"${values.bleed}" is not how much is to be cut off; write it in mm, such as 3`)
  return { bleed, size: size === undefined ? undefined : readSize(size) ?? stop(`"${size}" is not a size for print; write 4320x5400 for px, or 297x420mm@300 for paper and dots to an inch`) }
}

async function draw(sheet: string, release?: Pick<Release, 'name' | 'version'>): Promise<void> {
  const started = performance.now(), draft = await draftAt(sheet), wish = wished()
  const { made, printed } = await drawing(async (make, _hand, _jobOf, browser) => {
    const made = await make(draft), printed: Printed[] = []
    for (const { seen: { frame } } of made.shown) if (release && frame.fixed) printed.push(await print(browser, made.page, frame, wish))
    return { made, printed }
  })
  await mkdir(values.out, { recursive: true })
  const stem = join(values.out, basename(sheet, extname(sheet)))
  await writeFile(`${stem}.page.html`, made.page)
  for (const { seen, picture, glance } of made.shown) {
    const name = `${stem}.${nameOf(seen.frame).replace(' ', '-')}`
    await writeFile(`${name}.webp`, picture); await writeFile(`${name}.glance.webp`, glance)
  }
  await writeFile(`${stem}.json`, JSON.stringify({ ...made, page: undefined, shown: made.shown.map(({ seen: { tally: _, ...seen } }) => seen) }))
  await writeFile(`${stem}.outline.txt`, `${made.shown.map(({ seen }) => outline({ ...seen, carried: made.carried }, draft.foundation?.values)).join('\n\n')}\n`)
  say(tell(made))
  say(`\n${Math.round(performance.now() - started)}ms; pictures in ${values.out}`)
  if (release) await pack({ ...release, story: [], lang: values.lang, foundation: draft.foundation, sheet: made.specimen ? undefined : draft.html, parts: draft.parts, assets: await pictures(), page: made.page, drawings: made.shown.map(({ seen, picture }) => ({ frame: nameOf(seen.frame), picture })), printed })
}

const linesOf = (lost: readonly Loss[]): string => lost.map(({ in: where, what, outcome, say: why }) => `${outcome} in ${where}: ${what}. ${why}\n`).join('')

/** What a file is read as, by its ending. */
const READ_AS: Readonly<Record<string, From>> = { '.html': 'page', '.htm': 'page', '.css': 'css', '.json': 'tokens', '.md': 'design.md', '.png': 'picture', '.jpg': 'picture', '.jpeg': 'picture', '.webp': 'picture', '.gif': 'picture', '.avif': 'picture' }

async function read(path: string, name: string): Promise<void> {
  const from = READ_AS[extname(path).toLowerCase()] ?? stop(`${path} has none of these endings: ${Object.keys(READ_AS).join(' ')}`), bytes = await readFile(path), browser = await started()
  const made = await lift(from, bytes, name, values.lang, browser).catch((problem: unknown) => { if (problem instanceof Refusal) return problem; throw problem }).finally(() => browser.close())
  if (made instanceof Refusal) return stop(`${path}: ${made.message}`)
  const { foundation, sheet, say: account, lost } = made, files: Readonly<Record<string, string | undefined>> = { txt: foundation, html: sheet, 'lost.txt': linesOf(lost) }
  await mkdir(values.out, { recursive: true })
  say(account.join('\n'))
  for (const [ending, text] of Object.entries(files)) if (text) { const path = join(values.out, `${name}.${ending}`); await writeFile(path, text); say(`written to ${path}`) }
}

async function pack(release: Release): Promise<void> {
  const { files, lost } = await carry(release, openFonts(values.fonts))
  await put(values.out, release, files)
  process.stdout.write(linesOf(lost))
  for (const { say: lines } of release.printed) lines.forEach(say)
  say(`${files.length} files in ${join(placeOf(values.out, release), release.name)}, and beside it all of them as one .tar`)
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
    const facts = async (draft: Draft) => { const { shown, parts, specimen } = await make(draft); return shown.map(one => remember(one, draft.foundation?.values ?? new Map(), parts.built, specimen)) }
    return differ(await facts(before), await facts(after), marks)
  })
  const { asked, followed, unasked } = told(edited, changes), lines = (all: typeof changes) => all.map(c => c.say)
  const parts: readonly (readonly [part: string, all: readonly string[]])[] = [['you changed', lines(asked)], ['so', lines(followed)], ['not asked for', lines(unasked)], ['the same', same]]
  say(parts.filter(([, all]) => all.length).map(([part, all]) => [part, ...all.map(line => `  ${line}`)].join('\n')).join('\n\n'))
}

/** Tells for each frame what comes of a state, of other content or of several cases, or how the page opens, and keeps the picture of it. */
async function look(sheet: string): Promise<void> {
  const { at, stress, moments, cases } = values, scale = 1, draft = await draftAt(sheet)
  const asked: { readonly moments: readonly number[] } | { readonly cases: readonly Case[] } | { readonly stress: Stress } | { readonly state: State } =
    moments !== undefined ? { moments: typed(() => readMoments(moments.split(',').map(Number))) } : cases !== undefined ? { cases: typed(() => readCases(JSON.parse(cases))) }
    : stress !== undefined ? { stress: typed(() => readStress(stress)) } : { state: typed(() => readState(values.state)) }
  /** A picture and what is told of it, or why there is none. */
  const see = async (hand: Hand, job: Job, frame: Job['frames'][number], name: string): Promise<{ readonly picture: Buffer; readonly told: readonly string[] } | string> => {
    if ('state' in asked) {
      const { state } = asked, came = await hand.during(job, frame, { state, at, scale })
      return 'tried' in came ? { picture: came.picture.picture, told: tellStates(state, name, came) } : tellNothing(state, name, at, came)
    }
    if ('moments' in asked) {
      const came = await hand.after(job, frame, { ...asked, at, scale })
      return 'moves' in came ? { picture: came.picture.picture, told: tellMoments(name, at, came) } : tellStill(name, at, came)
    }
    if ('cases' in asked) {
      const came = await hand.cases(job, frame, { ...asked, at, scale })
      if (!came) return `there is no ${at} in the drawing at ${name}`
      const told = tellCases(name, at, came)
      return came.picture ? { picture: came.picture.picture, told } : told.join('\n')
    }
    const { stress } = asked, came = await hand.under(job, frame, { stress, at, scale })
    return 'done' in came ? { picture: came.picture.picture, told: tellStress(name, at, came) } : tellUnchanged(stress, name, at, came)
  }
  await mkdir(values.out, { recursive: true })
  await drawing(async (_make, hand, jobOf) => {
    const job = await jobOf(draft)
    for (const frame of job.frames) {
      const name = nameOf(frame), seen = await see(hand, job, frame, name)
      if (typeof seen === 'string') { say(seen); process.exitCode = 1; continue }
      const path = join(values.out, `${[basename(sheet, extname(sheet)), name.replace(' ', '-'), ...(at ? [at.replaceAll('/', '-')] : []), 'state' in asked ? asked.state : 'stress' in asked ? asked.stress : Object.keys(asked)[0]].join('.')}.webp`)
      await writeFile(path, seen.picture)
      say(`${seen.told.join('\n')}\n${path}\n`)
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
if (!file) stop('usage: cli.ts draw page.html | draw foundation.txt | carry page.html name@1.0.0 | lift page.html name | look page.html --state focus | look page.html --stress long | look page.html --moments 0,200,400 | look page.html --cases cases | look page.html --far | differ page.html edits | values foundation.txt | cross foundation.txt --colour other.txt | read page.html e12 | edit page.html edits')
else switch (verb) {
  case 'draw': await draw(file); break
  case 'carry': {
    const [, name = '', version = ''] = /^(.*)@(.*)$/.exec(more ?? '') ?? []
    if (!NAME.test(name) || !VERSION.test(version)) stop('say what the release is called and which version it is, such as slow-bread@1.0.0')
    const there = placeOf(values.out, { name, version })
    await (existsSync(there) ? stop(`${there} is there already, and a release is not written over another one. Give the next version, or name another folder with --out.`) : draw(file, { name, version }))
    break
  }
  case 'look': {
    const { state, stress, moments, cases, far, at } = values
    if ([state, stress, moments, cases, far].filter(Boolean).length > 1 || (far && at)) stop('look at a state, at other content, at moments, at cases or from afar, one at a time, and from afar at the whole page')
    await (far ? lookFrom(file) : look(file))
    break
  }
  case 'lift': await (NAME.test(more ?? '') ? read(file, more ?? '') : stop('say what the foundation is called, such as slow-bread')); break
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
