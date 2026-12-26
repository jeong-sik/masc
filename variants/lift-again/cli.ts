// The studio without masc, from the command line.
//
//   node tools/design/cli.ts draw page.html --foundation f.txt --frames 390,1440 --out drawn
//   node tools/design/cli.ts carry page.html slow-bread@1.0.0 --foundation f.txt --out releases
//   node tools/design/cli.ts lift page.html slow-bread --out lifted   a foundation read off a page, a .css or a .json of tokens, and a page again with its names in it
//   node tools/design/cli.ts values f.txt
//   node tools/design/cli.ts cross f.txt --colour g.txt --type h.txt --name both
//   node tools/design/cli.ts read page.html e12        the twelfth element, as it is written
//   node tools/design/cli.ts edit page.html '[{"in":"e12","old":"a","new":"b"}]'
//   node tools/design/cli.ts differ page.html '[{"remove":"e12"}]'     what would come of an edit
//   node tools/design/cli.ts differ page.html new.html --after g.txt  or of a page typed anew and another foundation
//
// It ends with 1 when it could not do what was asked. A promise that a drawing
// breaks is told, and is no failure.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, dirname, extname, join } from 'node:path'
import { parseArgs } from 'node:util'
import { carry, NAME, type Release, VERSION } from './src/carry/carry.ts'
import { tar } from './src/carry/tar.ts'
import { startBrowser } from './src/eyes/browser.ts'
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
import type { Answers } from './src/protocol.ts'
import { remember } from './src/remember.ts'
import { type Job, type Made, openHand } from './src/studio.ts'
import { tell } from './src/tell.ts'
import type { Asset } from './src/compose.ts'
import type { Part } from './src/expand.ts'
import { readEdits } from './src/serve/questions.ts'
import { Refused } from './src/serve/refused.ts'
import { settle, type Values } from './src/values.ts'
import { wantedBy } from './src/wanted.ts'

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    foundation: { type: 'string' }, after: { type: 'string' }, parts: { type: 'string' }, assets: { type: 'string' }, frames: { type: 'string', default: '390,1440' },
    out: { type: 'string', default: 'drawn' }, browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
    lang: { type: 'string', default: 'ko' }, name: { type: 'string', default: 'crossed' },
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

function editsIn(text: string) {
  try { return readEdits(JSON.parse(text)) }
  catch (problem) { if (problem instanceof Refused || problem instanceof SyntaxError) return stop(problem.message); throw problem }
}

/** A page with the parts and the values that it is drawn with. */
type Draft = Pick<Job, 'html' | 'parts' | 'foundation'>

async function decidedAt(path: string): Promise<NonNullable<Draft['foundation']>> {
  const read = await foundationAt(path)
  return { read, values: valued(read) }
}

const draftAt = async (sheet: string): Promise<Draft> =>
  ({ html: await readFile(sheet, 'utf8'), parts: values.parts ? await partsIn(values.parts) : [], foundation: values.foundation ? await decidedAt(values.foundation) : undefined })

const started = async () => startBrowser(await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser'))

/** Does its work with one browser, which draws a page after the other. */
async function drawing<T>(work: (make: (draft: Draft) => Promise<Made>) => Promise<T>): Promise<T> {
  const frames = values.frames.split(',').map(f => readFrame(f) ?? stop(`"${f}" is not a frame; write 390 or 1080x1350`))
  const assets = await pictures(), fonts = openFonts(values.fonts), fetcher = openFetcher(fonts)
  const browser = await started()
  try {
    const hand = openHand(browser, fonts)
    return await work(async ({ html, parts, foundation }) => {
      await fetcher.bring(wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
      return hand.make({ html, lang: values.lang, foundation, parts, assets, frames })
    })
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
    const facts = async (draft: Draft) => (await make(draft)).shown.map(shown => remember(shown, draft.foundation?.values ?? new Map()))
    return differ(await facts(before), await facts(after), marks)
  })
  const { asked, followed, unasked } = told(edited, changes), lines = (all: typeof changes) => all.map(c => c.say)
  const parts: readonly (readonly [part: string, all: readonly string[]])[] = [['you changed', lines(asked)], ['so', lines(followed)], ['not asked for', lines(unasked)], ['the same', same]]
  say(parts.filter(([, all]) => all.length).map(([part, all]) => [part, ...all.map(line => `  ${line}`)].join('\n')).join('\n\n'))
}

const [verb, file, more] = positionals
if (!file) stop('usage: cli.ts draw page.html | carry page.html name@1.0.0 | lift page.html name | differ page.html edits | values foundation.txt | cross foundation.txt --colour other.txt | read page.html e12 | edit page.html edits')
else switch (verb) {
  case 'draw': await draw(file); break
  case 'carry': {
    const [, name = '', version = ''] = /^(.*)@(.*)$/.exec(more ?? '') ?? []
    await (NAME.test(name) && VERSION.test(version) ? draw(file, { name, version }) : stop('say what the release is called and which version it is, such as slow-bread@1.0.0'))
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
