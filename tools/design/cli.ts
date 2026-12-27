// The studio without masc, from the command line.
//
//   node tools/design/cli.ts draw page.html --foundation f.txt --frames 390,1440 --out drawn
//   node tools/design/cli.ts values f.txt
//   node tools/design/cli.ts cross f.txt --colour g.txt --type h.txt --name both
//   node tools/design/cli.ts read page.html e12        the twelfth element, as it is written
//   node tools/design/cli.ts edit page.html '[{"in":"e12","old":"a","new":"b"}]'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, extname, join } from 'node:path'
import { parseArgs } from 'node:util'
import { startBrowser } from './src/eyes/browser.ts'
import { cross, write } from './src/cross.ts'
import { describe } from './src/css.ts'
import { findBrowser } from './src/find-browser.ts'
import { FACETS, type Foundation, needs, readFoundation } from './src/foundation.ts'
import { openFetcher } from './src/fetch.ts'
import { openFonts } from './src/fonts.ts'
import { nameOf, readFrame } from './src/frames.ts'
import { orderOf } from './src/order.ts'
import { edit, read as readElement } from './src/nodes.ts'
import { outline } from './src/outline.ts'
import { openHand } from './src/studio.ts'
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
    foundation: { type: 'string' }, parts: { type: 'string' }, assets: { type: 'string' }, frames: { type: 'string', default: '390,1440' },
    out: { type: 'string', default: '.' }, browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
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

async function picturesIn(folder: string): Promise<Map<string, Asset>> {
  const found = new Map<string, Asset>()
  for (const f of await readdir(folder)) {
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

async function draw(sheet: string): Promise<void> {
  const frames = values.frames.split(',').map(f => readFrame(f) ?? stop(`"${f}" is not a frame; write 390 or 1080x1350`))
  const program = await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser')
  const parts = values.parts ? await partsIn(values.parts) : [], assets = values.assets ? await picturesIn(values.assets) : new Map<string, Asset>()
  const base = values.foundation ? await foundationAt(values.foundation) : undefined
  const foundation = base && { read: base, values: valued(base) }
  const started = performance.now(), html = await readFile(sheet, 'utf8'), fonts = openFonts(values.fonts)
  for (const { family, why } of await openFetcher(fonts).bring(wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))) say(`"${family}" could not be fetched: ${why}`)
  const browser = await startBrowser(program)
  try {
    const made = await openHand(browser, fonts).make({ html, lang: values.lang, foundation, parts, assets, frames })
    await mkdir(values.out, { recursive: true })
    const stem = join(values.out, basename(sheet, extname(sheet)))
    await writeFile(`${stem}.page.html`, made.page)
    for (const { seen, picture, glance } of made.shown) {
      const name = `${stem}.${nameOf(seen.frame).replace(' ', '-')}`
      await writeFile(`${name}.webp`, picture); await writeFile(`${name}.glance.webp`, glance)
    }
    await writeFile(`${stem}.json`, JSON.stringify({ ...made, page: undefined, shown: made.shown.map(({ seen: { tally: _, ...seen } }) => seen) }))
    await writeFile(`${stem}.outline.txt`, `${made.shown.map(({ seen }) => outline({ ...seen, carried: made.carried }, foundation?.values)).join('\n\n')}\n`)
    say(tell(made))
    say(`\n${Math.round(performance.now() - started)}ms; pictures in ${values.out}`)
  } finally { await browser.close() }
}

const [verb, file, more] = positionals
if (!file) stop('usage: cli.ts draw page.html | values foundation.txt | cross foundation.txt --colour other.txt | read page.html e12 | edit page.html edits')
else switch (verb) {
  case 'draw': await draw(file); break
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
