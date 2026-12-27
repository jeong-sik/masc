// node run/pictures.ts OUT FOLDER: what is told of pictures. A picture of a page
// comes first, since the foundation that was read off the page itself says what
// its paper, ink and accent are: they should be among the candidates. The same
// page in other formats has to give the same paper, and a photograph that a
// camera held sideways the same one as when it stands upright. At every place
// that is told the picture has to have the colour that is told. Of the pictures
// in FOLDER nobody has said what is right, so each is drawn once more with its
// candidates marked, to be looked at.
import { execFile } from 'node:child_process'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { promisify } from 'node:util'
import { fromHex, toHex, toOklab, toRgb } from '../src/colour.ts'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { putUp } from '../src/eyes/put-up.ts'
import { Refusal } from '../src/expression.ts'
import { findBrowser } from '../src/find-browser.ts'
import { apart as farApart, type Lab } from '../src/lift/kinds.ts'
import { lift } from '../src/lift/lift.ts'
import { frameOf } from '../src/serve/draft.ts'
import { decided } from '../test/decided.ts'
import { account, ended } from './held.ts'

const [out, folder] = process.argv.slice(2) as [string, string]
const browser = await startBrowser((await findBrowser(undefined))!)
await mkdir(join(out, 'pictures'), { recursive: true })
let failed = 0, looked = 0
const wrong = (name: string, problem: unknown) => { failed++; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }

const ROLES = ['paper', 'ink', 'accent'] as const
type Role = (typeof ROLES)[number]
interface Candidate { readonly role: Role; readonly hex: string; readonly on: string | undefined; readonly x: number; readonly y: number }
/** The candidates, as whoever reads the answer has them. */
function candidatesIn(say: readonly string[]): Candidate[] {
  let role: Role = 'paper'
  return say.flatMap(line => {
    role = ROLES.find(one => line.startsWith(`For ${one},`)) ?? role
    const [, hex, on, x, y] = /^ {2}(#[\da-f]{6})(?: on (#[\da-f]{6}))?: .* Seen at (\d+),(\d+)/.exec(line) ?? []
    return hex ? [{ role, hex, on, x: Number(x), y: Number(y) }] : []
  })
}
const lab = (hex: string): Lab => toOklab(toRgb(fromHex(hex)!)), apart = (a: string, b: string) => { const [one, other] = [lab(a), lab(b)]; return Math.hypot(...one.map((v, i) => v - other[i]!)) }
/** Two colours that look like one. */
const ALIKE = 0.05
/** Shades that are one kind of colour to src/lift/kinds.ts. The colour that is told is the mean of such, and the place is one of them. */
const SHADES = 0.12

/** The nine points around each place. Runs inside the page. */
function around(places: readonly (readonly [x: number, y: number])[]): number[][] {
  const cell = Object.assign(document.createElement('canvas'), { width: 3, height: 3 }).getContext('2d', { willReadFrequently: true })!
  return places.map(([x, y]) => { cell.clearRect(0, 0, 3, 3); cell.drawImage(document.images[0]!, 1 - x, 1 - y); return [...cell.getImageData(0, 0, 3, 3).data] })
}
const encoded = (bytes: Buffer) => `data:image/png;base64,${bytes.toString('base64')}`
/** The places whose colour is another one. A place in a picture that was made smaller to be read can be off by a point. */
async function misplaced(bytes: Buffer, all: readonly Candidate[]): Promise<string[]> {
  const nine = await putUp(browser, `<!doctype html><img decoding="sync" src="${encoded(bytes)}">`, page => page.run(around, all.map(c => [c.x, c.y] as const)))
  return all.flatMap((c, i) => {
    const there = Array.from({ length: 9 }, (_, p) => nine[i]!.slice(p * 4, p * 4 + 4)).filter(([, , , a]) => a === 255), far = Math.min(...there.map(([r, g, b]) => farApart(toOklab([r! / 255, g! / 255, b! / 255]), lab(c.hex))))
    return far <= SHADES ? [] : [`${c.role} ${c.hex} is not at ${c.x},${c.y} (${far.toFixed(3)} away)`]
  })
}

/** What a browser says of a picture that it cannot draw. Runs inside the page. */
async function saysOf(): Promise<object> {
  const img = document.images[0]!, { complete, naturalWidth, naturalHeight } = img
  return { complete, naturalWidth, naturalHeight, decode: await img.decode().then(() => 'done', (e: Error) => e.name) }
}

/** The picture with a ring at the place of each candidate, and their colours beside it. */
async function marked(bytes: Buffer, say: readonly string[]): Promise<Buffer> {
  const [, width = 1, height = 1] = (/^A picture of (\d+) by (\d+) /.exec(say[0] ?? '') ?? []).map(Number), scale = Math.min(1, 900 / height, 900 / width), all = candidatesIn(say), high = Math.max(Math.ceil(height * scale), all.length * 30)
  const nth = (one: Candidate) => `${one.role[0]!.toUpperCase()}${all.filter(c => c.role === one.role).indexOf(one) + 1}`
  const rings = all.map(c => `<i style="left:${c.x * scale - 8}px;top:${c.y * scale - 8}px"></i><b style="left:${c.x * scale + 10}px;top:${c.y * scale - 8}px">${nth(c)}</b>`).join('')
  const rows = all.map(c => `<p><span style="background:${c.on ?? c.hex}"><span style="background:${c.hex}"></span></span>${nth(c)} ${c.hex}</p>`).join('')
  const html = `<!doctype html><style>body{margin:0;background:#ddd;font:13px sans-serif}img{position:absolute;left:0;top:0;width:${width * scale}px;height:${height * scale}px}i,b{position:absolute}i{width:12px;height:12px;border:2px solid #fff;border-radius:50%;box-shadow:0 0 0 1px #000,inset 0 0 0 1px #000}b{color:#fff;text-shadow:0 0 2px #000,0 0 2px #000,0 0 2px #000}div{position:absolute;left:${width * scale + 10}px;top:0}p{display:flex;align-items:center;gap:8px;height:26px;margin:2px 0}p>span{width:52px;height:26px;display:grid;place-items:center}p>span>span{width:30px;height:14px}</style><img src="${encoded(bytes)}">${rings}<div>${rows}</div>`
  return putUp(browser, html, async page => {
    const size = { width: Math.ceil(width * scale) + 170, height: high }
    await page.call('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 1, mobile: false })
    const { data } = await page.call('Page.captureScreenshot', { format: 'webp', quality: 86, captureBeyondViewport: true, clip: { x: 0, y: 0, ...size, scale: 1 } })
    return Buffer.from(String(data), 'base64')
  })
}

/** The candidates of a picture, with what is told of it kept under this name. */
async function read(name: string, bytes: Buffer): Promise<{ readonly say: readonly string[]; readonly all: readonly Candidate[]; readonly size: string; readonly took: number }> {
  looked++
  const began = performance.now(), { say, foundation } = await lift('picture', bytes, 'one', 'en', browser), took = Math.round(performance.now() - began)
  if (foundation !== undefined) throw new Error('a picture gave a foundation')
  const all = candidatesIn(say), off = await misplaced(bytes, all), size = await account(join(out, 'pictures', `${name}.told.txt`), say)
  if (off.length) throw new Error(off.join('; '))
  return { say, all, size, took }
}
const paperOf = ({ all }: { readonly all: readonly Candidate[] }) => all.find(c => c.role === 'paper')!

console.log('-- pictures of pages, against what the pages themselves say')
const found: Record<Role, { all: number; there: number; first: number }> = { paper: { all: 0, there: 0, first: 0 }, ink: { all: 0, there: 0, first: 0 }, accent: { all: 0, there: 0, first: 0 } }
const pages = new URL('./pages/', import.meta.url), others: { readonly name: string; readonly kinds: ReadonlyMap<string, Buffer>; readonly paper: string }[] = []
for (const file of (await readdir(pages)).filter(f => f.endsWith('.html')).toSorted()) {
  const name = file.replace('.html', ''), isOurs = !/^(?:plain|tasteful)-/.test(name)
  try {
    // It was written by run/lift.ts.
    const { values } = decided(await readFile(join(out, 'pages', name, 'foundation.txt'), 'utf8')), page = await draw(browser, compose({ html: await readFile(new URL(file, pages), 'utf8'), css: '', lang: 'en', parts: [], assets: new Map() }).drawn), kinds = new Map<string, Buffer>()
    try {
      const { whole } = await page.see(frameOf('1440'))
      for (const format of isOurs ? ['png', 'jpeg', 'webp'] : ['png']) kinds.set(format, Buffer.from(String((await page.call('Page.captureScreenshot', { format, ...(format === 'png' ? {} : { quality: 90 }), captureBeyondViewport: true, clip: { ...whole, scale: 1 } })).data), 'base64'))
    } finally { await page.close() }
    const shown = await read(`page-${name}`, kinds.get('png')!), missed: string[] = []
    for (const role of ROLES) {
      const value = values.get(role)?.light, is = value?.kind === 'colour' ? toHex(value.colour).slice(0, 7) : undefined
      if (!is) continue
      const at = shown.all.filter(c => c.role === role).findIndex(c => apart(c.hex, is) < ALIKE), one = found[role]
      one.all++; if (at >= 0) one.there++; else missed.push(`${role} ${is}`); if (at === 0) one.first++
    }
    if (isOurs) others.push({ name, kinds, paper: paperOf(shown).hex })
    console.log(`${name}: ${shown.took} ms, ${shown.size}${missed.length ? `; not among the candidates: ${missed.join(', ')}` : ''}`)
  } catch (problem) { wrong(name, problem) }
}
for (const role of ROLES) console.log(`${role}: ${found[role].there} of ${found[role].all} are among the candidates, ${found[role].first} as the first`)
if (!found.paper.all || !found.ink.all) wrong('pages', 'no page said what its paper and its ink are')
if (found.paper.there < found.paper.all * 0.8 || found.ink.there < found.ink.all * 0.9) wrong('pages', 'more of them are missing than on the pages that this was made with')

console.log('-- the same pages in other formats')
const run = promisify(execFile), hasSips = await run('sips', ['--version']).then(() => true, () => false)
if (!hasSips) console.log('nothing here writes AVIF and GIF, so only JPEG and WebP are tried')
for (const { name, kinds, paper } of others) {
  const all = new Map([...kinds].filter(([format]) => format !== 'png')), png = kinds.get('png')!, size = [png.readUInt32BE(16), png.readUInt32BE(20)]
  if (hasSips) for (const format of ['avif', 'gif']) try {
    const [from, to] = ['png', format].map(ending => join(out, 'pictures', `page-${name}.${ending}`)) as [string, string]
    await writeFile(from, png)
    await run('sips', ['-s', 'format', format, from, '--out', to])
    all.set(format, await readFile(to))
  } catch (problem) { wrong(`${name} as ${format}`, problem) }
  const said: string[] = []
  for (const [format, bytes] of all) try {
    const { hex } = paperOf(await read(`page-${name}.${format}`, bytes))
    if (apart(hex, paper) >= ALIKE) wrong(`${name} as ${format}`, `its first paper is ${hex}, and ${paper} as a PNG`); else said.push(`${format} ${hex}`)
  } catch (problem) {
    // sips lays an AVIF in tiles, and with an odd side that breaks a rule of the format. A browser draws nothing of it.
    if (format === 'avif' && size.some(side => side % 2) && problem instanceof Refusal) said.push(`avif of ${size.join(' by ')} refused, as it has to be: ${JSON.stringify(await putUp(browser, `<!doctype html><img src="${encoded(bytes)}">`, page => page.run(saysOf)))}`)
    else wrong(`${name} as ${format}`, problem)
  }
  console.log(`${name}: png ${paper}, ${said.join(', ')}`)
}

console.log('-- photographs and posters')
for (const name of (await readdir(folder)).filter(f => !/_[2-8]\.jpg$/.test(f)).toSorted()) {
  try {
    const bytes = await readFile(join(folder, name)), { say, size, took } = await read(name, bytes)
    await writeFile(join(out, 'pictures', `${name}.marked.webp`), await marked(bytes, say))
    console.log(`${name}: ${took} ms, ${size}\n${say.map(line => `  ${line}`).join('\n')}`)
  } catch (problem) { wrong(name, problem) }
}

console.log('-- one photograph as eight cameras held it')
for (const shape of ['Portrait', 'Landscape']) try {
  const file = (i: number) => readFile(join(folder, `${shape}_${i}.jpg`)), upright = await read(`${shape}_1`, await file(1)), first = paperOf(upright)
  for (let i = 2; i <= 8; i++) {
    const other = await read(`${shape}_${i}`, await file(i)), paper = paperOf(other), says = `${other.say[0]} Its first paper ${paper.hex} at ${paper.x},${paper.y} is ${first.hex} at ${first.x},${first.y} on the upright one`
    if (upright.say[0] === other.say[0] && apart(paper.hex, first.hex) < ALIKE) console.log(`${shape}_${i}: ${says}`); else wrong(`${shape}_${i}`, says)
  }
} catch (problem) { wrong(shape, problem) }
await browser.close()
ended(failed, looked, 'pictures failed')
