// The studio without masc, from the command line.
//
//   node tools/design/cli.ts draw page.html --foundation f.txt --frames 390,1440 --out drawn
//   node tools/design/cli.ts draw f.txt                a foundation that has no page yet, in use; f.txt stands for a page wherever one is drawn
//   node tools/design/cli.ts specimen f.txt --design hearth           the same in another of its ways: strata, hearth or letter
//   node tools/design/cli.ts specimen f.txt g.txt --words "Sold out"  or two or three foundations on one sheet, with words of the brief
//   node tools/design/cli.ts carry page.html slow-bread@1.0.0 --foundation f.txt --out releases
//   node tools/design/cli.ts lift page.html slow-bread --out lifted   a foundation read off a page, a .css or a .json of tokens, and a page again with its names in it
//   node tools/design/cli.ts values f.txt
//   node tools/design/cli.ts cross f.txt --colour g.txt --type h.txt --name both
//   node tools/design/cli.ts read page.html e12        the twelfth element, as it is written
//   node tools/design/cli.ts edit page.html '[{"in":"e12","old":"a","new":"b"}]'
//   node tools/design/cli.ts differ page.html '[{"remove":"e12"}]'     what would come of an edit
//   node tools/design/cli.ts differ page.html new.html --after g.txt  or of a page typed anew and another foundation
//   node tools/design/cli.ts look page.html --state focus --at e12    what comes of an element, or of all, in a state
//   node tools/design/cli.ts look page.html --stress long             or with longer names, longer lists or none, larger letters
//   node tools/design/cli.ts look page.html --moments 0,200,400       or so many ms after it has opened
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
import type { Answers, State, Stress } from './src/protocol.ts'
import { remember } from './src/remember.ts'
import { beside, DESIGNS, isDesign, MOST_BESIDE, pageFor, specimen } from './src/specimen.ts'
import { type Hand, type Job, type Made, openHand } from './src/studio.ts'
import { tell } from './src/tell.ts'
import { tellMoments, tellStill } from './src/tell-moments.ts'
import { tellNothing, tellStates } from './src/tell-states.ts'
import { tellStress, tellUnchanged } from './src/tell-stress.ts'
import type { Asset } from './src/compose.ts'
import type { Part } from './src/expand.ts'
import { readEdits, readMoments, readState, readStress } from './src/serve/questions.ts'
import { Refused } from './src/serve/refused.ts'
import { settle, type Values } from './src/values.ts'
import { wantedBy } from './src/wanted.ts'

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    foundation: { type: 'string' }, after: { type: 'string' }, parts: { type: 'string' }, assets: { type: 'string' }, frames: { type: 'string', default: '390,1440' },
    out: { type: 'string', default: 'drawn' }, browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
    lang: { type: 'string', default: 'ko' }, name: { type: 'string', default: 'crossed' }, state: { type: 'string' }, stress: { type: 'string' }, moments: { type: 'string' }, at: { type: 'string' }, far: { type: 'boolean', default: false },
    design: { type: 'string' }, words: { type: 'string', multiple: true, default: [] },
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
type Draft = Pick<Job, 'html' | 'specimen' | 'parts' | 'foundation'>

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
    const hand = openHand(browser, fonts), jobOf = async ({ parts, foundation, ...written }: Draft): Promise<Job> => {
      const page = pageFor(written, foundation, values.lang)
      await fetcher.bring(wantedBy([page.html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
      return { ...page, lang: values.lang, foundation, parts, assets, frames }
    }
    return await work(async draft => hand.make(await jobOf(draft)), hand, jobOf, browser)
  } finally { await browser.close() }
}

/** Draws it at each frame, and keeps all that comes of it under this name. */
async function drawAs(name: string, draft: Draft, release?: Pick<Release, 'name' | 'version'>): Promise<void> {
  const started = performance.now(), made = await drawing(make => make(draft))
  await mkdir(values.out, { recursive: true })
  const stem = join(values.out, name)
  await writeFile(`${stem}.page.html`, made.page)
  for (const { seen, picture, glance } of made.shown) {
    const name = `${stem}.${nameOf(seen.frame).replace(' ', '-')}`
    await writeFile(`${name}.webp`, picture); await writeFile(`${name}.glance.webp`, glance)
  }
  await writeFile(`${stem}.json`, JSON.stringify({ ...made, page: undefined, shown: made.shown.map(({ seen: { tally: _, ...seen } }) => seen) }))
  await writeFile(`${stem}.outline.txt`, `${made.shown.map(({ seen }) => outline({ ...seen, carried: made.carried }, draft.foundation?.values)).join('\n\n')}\n`)
  say(tell(made))
  say(`\n${Math.round(performance.now() - started)}ms; pictures in ${values.out}`)
  if (release) await pack({ ...release, story: [], lang: values.lang, foundation: draft.foundation, sheet: made.specimen ? undefined : draft.html, parts: draft.parts, assets: await pictures(), page: made.page, drawings: made.shown.map(({ seen, picture }) => ({ frame: nameOf(seen.frame), picture })) })
}
const draw = async (sheet: string, release?: Pick<Release, 'name' | 'version'>): Promise<void> => drawAs(basename(sheet, extname(sheet)), await draftAt(sheet), release)

/** Draws a foundation that has no page in the way that is asked for, or several beside each other, and keeps the sheet too. */
async function show(paths: readonly string[]): Promise<void> {
  const { design, words, lang } = values, all = await Promise.all(paths.map(decidedAt)), [one, ...others] = all, asked = { lang, words }
  if (design !== undefined && !isDesign(design)) return stop(`"${design}" is no design of a specimen. There are ${DESIGNS.join(', ')}`)
  if (all.length > MOST_BESIDE) return stop(`there is room for ${MOST_BESIDE} foundations on one sheet`)
  if (others.length && design !== undefined) return stop('several foundations on one sheet are shown in one way only; leave out --design')
  const isOne = one !== undefined && !others.length, html = isOne ? specimen(one, asked, design) : beside(all, asked), name = `${paths.map(p => basename(p, extname(p))).join('+')}.specimen`
  await mkdir(values.out, { recursive: true })
  await writeFile(join(values.out, `${name}.html`), html)
  await drawAs(name, { html, specimen: true, parts: [], foundation: isOne ? one : undefined })
  const left = isOne ? [] : all.flatMap(({ read }) => read.promises.map(p => p.text))
  if (left.length) say(`each foundation is held to its promises when it is drawn by itself: ${left.join('; ')}`)
}

const sayLost = (lost: readonly Loss[]) => { for (const { in: where, what, outcome, say: why } of lost) say(`${outcome} in ${where}: ${what}. ${why}`) }

/** What a file is read as, by its ending. */
const READ_AS: Readonly<Record<string, From>> = { '.html': 'page', '.htm': 'page', '.css': 'css', '.json': 'tokens', '.md': 'design.md', '.png': 'picture', '.jpg': 'picture', '.jpeg': 'picture', '.webp': 'picture' }

async function read(path: string, name: string): Promise<void> {
  const from = READ_AS[extname(path).toLowerCase()] ?? stop(`${path} has none of these endings: ${Object.keys(READ_AS).join(' ')}`), bytes = await readFile(path), browser = await started()
  const made = await lift(from, bytes, name, values.lang, browser).catch((problem: unknown) => { if (problem instanceof Refusal) return problem; throw problem }).finally(() => browser.close())
  if (made instanceof Refusal) return stop(`${path}: ${made.message}`)
  const { foundation, sheet, lost } = made, stem = join(values.out, name)
  await mkdir(values.out, { recursive: true })
  await writeFile(`${stem}.txt`, foundation)
  if (sheet !== undefined) await writeFile(`${stem}.html`, sheet)
  say(foundation)
  sayLost(lost)
  say(`written to ${stem}.txt${sheet === undefined ? '' : ` and ${stem}.html`}`)
}

/** Writes a release: a folder, and the same as one file. */
async function pack(release: Release): Promise<void> {
  const { name, version } = release, { files, lost } = await carry(release, openFonts(values.fonts))
  for (const { name: path, data } of files) { await mkdir(dirname(join(values.out, path)), { recursive: true }); await writeFile(join(values.out, path), data) }
  await writeFile(join(values.out, `${name}-${version}.tar`), tar(files))
  sayLost(lost)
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
    const facts = async (draft: Draft) => { const { shown, parts, specimen } = await make(draft); return shown.map(one => remember(one, draft.foundation?.values ?? new Map(), parts.built, specimen)) }
    return differ(await facts(before), await facts(after), marks)
  })
  const { asked, followed, unasked } = told(edited, changes), lines = (all: typeof changes) => all.map(c => c.say)
  const parts: readonly (readonly [part: string, all: readonly string[]])[] = [['you changed', lines(asked)], ['so', lines(followed)], ['not asked for', lines(unasked)], ['the same', same]]
  say(parts.filter(([, all]) => all.length).map(([part, all]) => [part, ...all.map(line => `  ${line}`)].join('\n')).join('\n\n'))
}

/** Tells for each frame what comes of a state or of other content, or how the page opens, and keeps the picture of it. */
async function look(sheet: string): Promise<void> {
  const { at, stress, moments } = values, scale = 1, draft = await draftAt(sheet)
  const asked: { readonly moments: readonly number[] } | { readonly stress: Stress } | { readonly state: State } =
    moments !== undefined ? { moments: typed(() => readMoments(moments.split(',').map(Number))) } : stress !== undefined ? { stress: typed(() => readStress(stress)) } : { state: typed(() => readState(values.state)) }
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
    const { stress } = asked, came = await hand.under(job, frame, { stress, at, scale })
    return 'done' in came ? { picture: came.picture.picture, told: tellStress(name, at, came) } : tellUnchanged(stress, name, at, came)
  }
  await mkdir(values.out, { recursive: true })
  await drawing(async (_make, hand, jobOf) => {
    const job = await jobOf(draft)
    for (const frame of job.frames) {
      const name = nameOf(frame), seen = await see(hand, job, frame, name)
      if (typeof seen === 'string') { say(seen); process.exitCode = 1; continue }
      const path = join(values.out, `${[basename(sheet, extname(sheet)), name.replace(' ', '-'), ...(at ? [at.replaceAll('/', '-')] : []), 'moments' in asked ? 'moments' : Object.values(asked)[0]].join('.')}.webp`)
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
if (!file) stop('usage: cli.ts draw page.html | draw foundation.txt | specimen foundation.txt | carry page.html name@1.0.0 | lift page.html name | look page.html --state focus | look page.html --stress long | look page.html --moments 0,200,400 | look page.html --far | differ page.html edits | values foundation.txt | cross foundation.txt --colour other.txt | read page.html e12 | edit page.html edits')
else switch (verb) {
  case 'draw': await draw(file); break
  case 'specimen': await show(positionals.slice(1)); break
  case 'carry': {
    const [, name = '', version = ''] = /^(.*)@(.*)$/.exec(more ?? '') ?? []
    await (NAME.test(name) && VERSION.test(version) ? draw(file, { name, version }) : stop('say what the release is called and which version it is, such as slow-bread@1.0.0'))
    break
  }
  case 'look': {
    const { state, stress, moments, far, at } = values
    if ([state, stress, moments, far].filter(Boolean).length > 1 || (far && at)) stop('look at a state, at other content, at moments or from afar, one at a time, and from afar at the whole page')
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
