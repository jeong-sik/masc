// The studio without masc: draw a sheet from the command line.
//
//   node tools/design/cli.ts draw page.html [--foundation f.txt] [--parts folder]
//     [--frames 390,1440] [--out folder] [--browser program]
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, extname, join } from 'node:path'
import { parseArgs } from 'node:util'
import { startBrowser } from './src/eyes/browser.ts'
import { findBrowser } from './src/find-browser.ts'
import { needs, readFoundation, settle } from './src/foundation.ts'
import { openFonts } from './src/fonts.ts'
import { nameOf, readFrame } from './src/frames.ts'
import { orderOf } from './src/order.ts'
import { openHand } from './src/studio.ts'
import { tell } from './src/tell.ts'
import type { Asset } from './src/compose.ts'

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    foundation: { type: 'string' }, parts: { type: 'string' }, assets: { type: 'string' }, frames: { type: 'string', default: '390,1440' },
    out: { type: 'string', default: '.' }, browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
    lang: { type: 'string', default: 'ko' },
  },
})
const say = (line: string) => process.stdout.write(`${line}\n`)
const stop = (why: string): never => { process.stderr.write(`${why}\n`); process.exit(1) }

const TYPES: Record<string, string> = { '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.gif': 'image/gif' }

async function foundation(path: string | undefined) {
  if (!path) return undefined
  const read = readFoundation(await readFile(path, 'utf8'))
  if (!read.ok) return stop(read.problems.map(p => `line ${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') return stop(order.kind === 'missing' ? `${order.name} needs ${order.wanted}, which no line decides` : `these names need each other: ${order.names.join(', ')}`)
  const settled = settle(read.value, order.names)
  return settled.ok ? { read: read.value, values: settled.value } : stop(settled.problems.map(p => `line ${p.line}: ${p.why}`).join('\n'))
}

const [verb, sheet] = positionals
if (verb !== 'draw' || !sheet) stop('usage: cli.ts draw page.html [--foundation file] [--parts folder] [--assets folder] [--frames 390,1440] [--out folder]')
const frames = values.frames.split(',').map(f => readFrame(f) ?? stop(`"${f}" is not a frame; write 390 or 1080x1350`))
const program = await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser')
const parts = values.parts ? await Promise.all((await readdir(values.parts)).filter(f => f.endsWith('.html')).map(async f => ({ name: basename(f, '.html'), html: await readFile(join(values.parts!, f), 'utf8') }))) : []
const assets = new Map<string, Asset>()
if (values.assets) for (const f of await readdir(values.assets)) { const type = TYPES[extname(f).toLowerCase()]; if (type) assets.set(f, { name: f, type, data: await readFile(join(values.assets, f)) }) }
const base = await foundation(values.foundation), started = performance.now()
const browser = await startBrowser(program)
try {
  const made = await openHand(browser, openFonts(values.fonts)).make({ html: await readFile(sheet!, 'utf8'), lang: values.lang, foundation: base, parts, assets, frames })
  await mkdir(values.out, { recursive: true })
  const stem = join(values.out, basename(sheet!, extname(sheet!)))
  await writeFile(`${stem}.page.html`, made.page)
  for (const { seen, picture, glance } of made.shown) {
    const name = `${stem}.${nameOf(seen.frame).replace(' ', '-')}`
    await writeFile(`${name}.webp`, picture); await writeFile(`${name}.glance.webp`, glance)
  }
  await writeFile(`${stem}.json`, JSON.stringify({ ...made, page: undefined, shown: made.shown.map(({ seen: { tally: _, ...seen } }) => seen) }))
  say(tell(made))
  say(`\n${Math.round(performance.now() - started)}ms; pictures in ${values.out}`)
} finally { await browser.close() }
