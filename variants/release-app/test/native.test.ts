// What a release has for apps: the tree that is read from a page on one phone,
// the font files that are made for it, and the code that is written from both.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { transform } from 'esbuild'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import type { Area, LayoutBox } from '../src/eyes/layout.ts'
import { draw } from '../src/eyes/look.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { ownFont } from '../src/native/own-font.ts'
import { ungridded } from '../src/native/plain.ts'
import { type Node, type Screen, turned, withEach } from '../src/native/screen.ts'
import { koreanSpace } from '../src/native/spaces.ts'
import { screenOf } from '../src/native/tree.ts'
import { isWords } from '../src/native/words.ts'
import { openFont } from '../src/sfnt.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { AT, laidAgain } from './native/relaid.ts'
import { browser, drawing, noFonts, start } from './program.ts'

const PAGE = `<style>
  * { box-sizing: border-box; margin: 0 }
  body { font: 16px/1.5 sans-serif; background: #faf3e6 }
  main { display: grid; gap: 24px; padding: 20px }
  h1 { font-size: 30px; line-height: 1.2; letter-spacing: -.02em }
  h1 + p { margin-top: 12px }
  .row { display: flex; gap: 12px; align-items: center }
  .row b { flex: 1 }
  .dot { width: 36px; height: 36px; border-radius: 50%; background: #b06c34 }
  .wraps { display: flex; flex-wrap: wrap; gap: 8px 12px }
  .wraps i { width: 96px; height: 24px; background: #dca }
  .cells { display: grid; grid-template-columns: 2fr 1fr; gap: 10px }
  .cells p { padding: 10px; background: #fff }
  .cells p:first-child { grid-column: 1 / 3 }
  .card { position: relative; width: 60%; min-height: 80px; margin: 0 auto; padding: 12px 16px; border: 2px solid #b06c34 }
  .card s { position: absolute; right: -8px; bottom: 10%; width: 24px; height: 24px; background: #2b1a10 }
  .bars { display: flex; gap: 6px }
  .bars i { width: 40px; height: 10px; background: #2b1a10 }
  .ends { display: flex; justify-content: space-between; align-items: baseline }
  .ends big { font-size: 28px }
  .film { aspect-ratio: 16 / 9; background: #2b1a10 }
  .late { width: 120px; margin-left: auto; text-align: right }
  pre { overflow-x: auto; padding: 16px; font: 13px/1.6 monospace; background: #2b1a10; color: #faf3e6 }
  table { width: 100%; border-collapse: collapse }
  td { padding: 6px 0; border-top: 1px solid #dca }
  td:last-child { width: 80px; text-align: right }
  details { padding: 12px 0; border-top: 1px solid #dca }
  summary { display: flex; justify-content: space-between; font-weight: 700 }
  details p { margin-top: 8px; padding-left: 12px; border-left: 3px solid #b06c34 }
</style>
<main>
  <header><h1>밤새 부푼 빵을 아침 여덟 시에 엽니다</h1><p>오늘은 식빵 마흔 개와 바게트 스무 개를 구웠습니다. 남은 빵은 저녁에 반값으로 팝니다.</p></header>
  <div class="row"><i class="dot"></i><b>느린 화덕</b><span>열림</span></div>
  <div class="wraps"><i></i><i></i><i></i><i></i></div>
  <div class="cells"><p>식빵은 내일도 굽습니다</p><p>바게트는 화요일과 목요일에만 굽습니다</p><p>둘</p></div>
  <div class="card">한 사람이 세 개까지<s></s></div>
  <div class="bars">${'<i></i>'.repeat(8)}</div>
  <div class="ends"><big>4,500원</big><small>한 개에</small></div>
  <div class="film"></div>
  <p class="late">오전 여덟 시부터</p>
  <pre>{
  "bread": "a loaf that takes the whole night to rise", "left": 12
}</pre>
  <table><tr><td>식빵</td><td>40</td></tr><tr><td>바게트</td><td>20</td></tr></table>
  <section>
    <details open><summary>몇 시에 여나요?<b>−</b></summary><p>아침 여덟 시에 엽니다.</p></details>
    <details><summary>맡아 두나요?<b>+</b></summary><p>오후 두 시까지 맡아 둡니다. 그 뒤에는 저녁 손님에게 반값으로 팝니다.</p><p>단체는 사흘 전에 알려 주세요.</p></details>
  </section>
</main>`

/** Where every element lies, by the name that `named` reads off it. */
function areas(box: LayoutBox, named: (box: LayoutBox) => string | undefined, all = new Map<string, Area>()): ReadonlyMap<string, Area> {
  const name = named(box)
  if (name !== undefined && box.at) all.set(name, box.at)
  for (const kid of box.kids) if (!isWords(kid)) areas(kid, named, all)
  return all
}
const withoutGrids = (screen: Screen): Screen => {
  const plain = (node: Node): Node => withEach(node.is === 'grid' ? ungridded(node, () => undefined) : node, plain)
  return turned(screen, plain)
}
const jobOf = (html: string) => ({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] })

test('what was read on one phone lies on every other as the page does there', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  const { screen } = screenOf(await hand.layout(jobOf(PAGE), frame), { frame, pictureAt: () => undefined })
  for (const [what, tree] of [['with grids', screen], ['of rows and columns alone', withoutGrids(screen)]] as const) for (const width of ['360', '390', '430']) {
    const was = areas(await hand.layout(jobOf(PAGE), frameOf(width)), box => box.mark), is = areas(await hand.layout(jobOf(laidAgain(tree, false)), frameOf(width)), box => box.attributes[AT])
    assert.ok(is.size > 30, `only ${is.size} elements of the page are in the tree`)
    const away = [...is].flatMap(([mark, at]) => { const page = was.get(mark); return page && (['x', 'y', 'w', 'h'] as const).every(side => Math.abs(at[side] - page[side]) <= 1) ? [] : [`${mark} ${JSON.stringify(page)} came to ${JSON.stringify(at)}`] })
    assert.deepEqual(away, [], `${what}, on ${width}`)
  }
})

test('a title is told of that changes when its part opens, and no other', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390')
  t.after(() => eyes.close())
  const read = await openHand(eyes, noFonts).layout(jobOf(`<style>summary { list-style: none } .turns summary::after { content: "+"; transition: rotate .2s } .turns[open] summary::after { rotate: 45deg }</style>
    <details name="one" open><summary>몇 시에 여나요?</summary><p>아침 여덟 시에 엽니다.</p></details><details name="one" class="turns"><summary>맡아 두나요?</summary><p>오후 두 시까지 맡아 둡니다.</p></details>`), frame)
  const parts: string[] = [], titles: string[] = [], see = (node: Node): Node => { if (node.is === 'column' && node.folds) parts.push(node.folds); return withEach(node, see) }
  const walk = (box: LayoutBox): void => { if (box.tag === 'summary') titles.push(box.mark!); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(read)
  const { screen, lost } = screenOf(read, { frame, pictureAt: () => undefined })
  turned(screen, see)
  assert.deepEqual([parts, lost.map(({ what }) => what.split(':')[0])], [['open', 'closed'], [titles[1]]])
})

/** What lies behind things: a band at one end, lines and points that come again, and a light that begins somewhere. */
const GROUNDS = `<style>
  * { box-sizing: border-box; margin: 0 }
  main { display: grid; gap: 12px; padding: 20px }
  i { height: 72px }
  .band { border: 2px solid #b06c34; border-radius: 18px; background: linear-gradient(90deg, #b06c34, #2b1a10) 100% 0 / 40% 8px no-repeat, #faf3e6 }
  .paper { background: linear-gradient(#0000 23px, #b06c34 23px) 0 5px / 100% 24px, #faf3e6 }
  .dots { border: 3px solid #2b1a10; background: radial-gradient(circle at 3px 3px, #b06c34 2px, #0000 2px) 5px 7px / 16px 16px }
  .marks { background: linear-gradient(90deg, #2b1a10 1px, #0000 1px) 0 0 / 25% 100% }
  .light { background: radial-gradient(circle at 20% 30%, #b06c34, #faf3e6 60%) }
  .strip { background: repeating-linear-gradient(45deg, #dca 0 6px, #fff 6px 12px) }
</style><main>${'band paper dots marks light strip'.replace(/\w+/g, '<i class="$&"></i>')}</main>`

test('what lies behind things is laid on every phone as the page has it there', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390'), job = jobOf(GROUNDS)
  t.after(() => eyes.close())
  const { screen, lost } = screenOf(await hand.layout(job, frame), { frame, pictureAt: () => undefined }), THINGS = 6, TOP = 20, HIGH = 72, EVERY = 84, SEEN = 32
  assert.deepEqual(lost, [])
  const pointsOf = async (html: string, width: number): Promise<Pixels> => {
    const drawn = await draw(eyes, html)
    try { await drawn.wants(frameOf(`${width}`)); return await drawn.pixels({ x: 0, y: 0, width, height: TOP + THINGS * EVERY }) } finally { await drawn.close() }
  }
  for (const width of [360, 390, 430]) {
    const [was, is] = await Promise.all([pointsOf(compose({ ...job, css: '' }).leaving(''), width), pointsOf(laidAgain(screen, true), width)]), row = width * was.channels
    assert.equal(is.data.length, was.data.length)
    // One thing after the other, so that none of them hides among the others.
    const away = Array.from({ length: THINGS }, (_, i) => { const from = (TOP + i * EVERY) * row, to = from + HIGH * row; return was.data.subarray(from, to).reduce((n, one, at) => n + (Math.abs(one - is.data[from + at]!) > SEEN ? 1 : 0), 0) / (to - from) })
    assert.ok(away.every(share => share < 0.01), `on ${width}, of each of them so much has another colour: ${away.map(share => share.toFixed(3)).join(', ')}`)
  }
})

/** A font of a few tables, each by its bytes. */
function fontOf(tables: Readonly<Record<string, Buffer>>): Buffer {
  const all = Object.entries(tables).toSorted(([a], [b]) => (a < b ? -1 : 1)), head = Buffer.alloc(12 + 16 * all.length)
  head.writeUInt32BE(0x00010000, 0); head.writeUInt16BE(all.length, 4)
  let from = head.length
  const held = all.map(([tag, data], i) => { head.write(tag, 12 + 16 * i, 'latin1'); head.writeUInt32BE(from, 12 + 16 * i + 8); head.writeUInt32BE(data.length, 12 + 16 * i + 12); const whole = Buffer.concat([data, Buffer.alloc(-data.length & 3)]); from += whole.length; return whole })
  return Buffer.concat([head, ...held])
}
const words = (...all: number[]): Buffer => { const data = Buffer.alloc(2 * all.length); all.forEach((n, i) => { data.writeUInt16BE(n & 0xffff, 2 * i) }); return data }
const tag = (name: string): number[] => [name.charCodeAt(0) << 8 | name.charCodeAt(1), name.charCodeAt(2) << 8 | name.charCodeAt(3)]
/** Its glyphs are nothing, a space, and the space of Korean. */
const SPACE = 1, KOREAN_SPACE = 2, WIDTHS = [500, 224, 280]
const EM = 1000
const bread = (): Buffer => fontOf({
  // One letter, U+0020, by a table of format 4.
  'cmap': words(0, 1, 3, 1, 0, 12, 4, 32, 0, 4, 4, 1, 0, 0x20, 0xffff, 0, 0x20, 0xffff, SPACE - 0x20, 1, 0, 0),
  'head': Buffer.concat([words(1, 0, 1, 0, 0, 0, 0x5f0f, 0x3cf5, 0, EM), Buffer.alloc(34)]), 'OS/2': Buffer.alloc(96), 'hhea': words(1, 0, 900, -300, 0, 500, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, WIDTHS.length), 'hmtx': words(...WIDTHS.flatMap(width => [width, 0])),
  'name': Buffer.concat([words(0, 1, 18, 3, 1, 0x409, 13, 8, 0), Buffer.from('OFL!', 'utf16le').swap16()]),
  // For Korean the feature `locl` sets the one space in the place of the other.
  'GSUB': words(
    1, 0, 10, 36, 50, 1, ...tag('hang'), 8, 0, 1, ...tag('KOR '), 10, 0, 0xffff, 1, 0,
    1, ...tag('locl'), 8, 0, 1, 0, 1, 4, 1, 0, 1, 8, 1, 6, KOREAN_SPACE - SPACE, 1, 1, SPACE,
  ),
})

test('a file for a phone is called by its weight, has the space of Korean, stands as high as the page has it, and is a whole font', () => {
  const font = openFont(bread()), space = koreanSpace(font), level = { scale: 1.1, above: 0.9, below: 0.3 }
  assert.deepEqual(space, { glyph: SPACE, width: WIDTHS[KOREAN_SPACE] })
  const made = openFont(ownFont(font, { names: { family: 'Slow Bread', style: 'Bold', postscript: 'SlowBread-Bold' }, space, level })), { bytes, tables } = made, at = (name: string, offset: number) => bytes.readUInt16BE(tables.get(name)! + offset)
  assert.deepEqual([at('hmtx', 4 * SPACE), at('hmtx', 0)], [WIDTHS[KOREAN_SPACE], WIDTHS[0]])
  // Of letters that a page sets at one px: how large they come out, and how far a line goes over and under them.
  const em = at('head', 18), far = (name: string, offset: number) => bytes.readInt16BE(tables.get(name)! + offset) / em, near = (all: readonly number[]) => all.map(n => n.toFixed(2)), { scale, above, below } = level
  assert.deepEqual(near([EM / em, far('hhea', 4), far('hhea', 6), far('OS/2', 68), far('OS/2', 70)]), near([scale, above * scale, -below * scale, above * scale, -below * scale]))
  const names = new Map(Array.from({ length: at('name', 2) }, (_, i) => { const row = 6 + 12 * i, from = tables.get('name')! + at('name', 4) + at('name', row + 10); return [at('name', row + 6), Buffer.from(bytes.subarray(from, from + at('name', row + 8))).swap16().toString('utf16le')] as const }))
  // The licence stays what it was.
  assert.deepEqual([names.get(6), names.get(16), names.get(17), names.get(13)], ['SlowBread-Bold', 'Slow Bread', 'Bold', 'OFL!'])
  let sum = 0
  for (let from = 0; from < bytes.length; from += 4) sum = (sum + bytes.readUInt32BE(from)) >>> 0
  assert.equal(sum, 0xb1b0afba, 'the sum of a font is told in its head')
})

const LOAF = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 32" onload="alert(1)"><path d="M4 28C4 12 12 4 24 4s20 8 20 24z" fill="#b06c34"/></svg>'
/** Three pictures of one dot each. */
const DOTS = ['iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4+PgYAAVjApsuyil5AAAAAElFTkSuQmCC', 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mPYkGMCAAMgAVHnnAfHAAAAAElFTkSuQmCC', 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mNgYGAAAAAEAAHI6uv5AAAAAElFTkSuQmCC'].map(dot => Buffer.from(dot, 'base64')) as [Buffer, Buffer, Buffer]
test('the code for apps comes with every file that it asks for, and none of it runs what an author wrote', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, kept, drawn } = await start(t), folder = await mkdtemp(join(tmpdir(), 'design-app-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  await hello()
  const sheet = `<style>.paper { padding: 20px; background: url(asset:grain.png) } button { border: 0 } .pick { background: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 9 9'%3E%3Cpath d='M1 1h7'/%3E%3C/svg%3E") }</style>
<main class="paper"><h1>"느린" \\(빵) \${x} {y}</h1><img src="asset:loaf.svg" alt="빵 하나"><img src="asset:oven.png" alt="화덕"><svg width="24" height="24" viewBox="0 0 9 9" id="종"><path d="M1 1h7"/></svg><button class="pick">예약하기</button></main>`
  const picture = async (name: string, type: string, data: string | Buffer) => ({ name, type, bytes: await kept.put(data) })
  const draft = { lang: 'ko', order: [], sheet: await kept.put(sheet), parts: [], pictures: [await picture('loaf.svg', 'image/svg+xml', LOAF), await picture('grain.png', 'image/png', DOTS[0]), await picture('oven.png', 'image/png', DOTS[1]), await picture('unused.png', 'image/png', DOTS[2])] }
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' })
  const { tar } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture: bytes }) => ({ frame, picture: bytes })), name: 'slow-bread', version: '1.0.0', story: [] })
  await writeFile(join(folder, 'release.tar'), (await drawn.get(tar))!)
  await promisify(execFile)('tar', ['-xf', join(folder, 'release.tar'), '-C', folder])
  const release = join(folder, 'slow-bread'), files = new Set(await readdir(release, { recursive: true })), read = (file: string) => readFile(join(release, file), 'utf8'), all = (text: string, what: RegExp) => [...text.matchAll(what)].map(([, one]) => one!)
  const manifest = await read('Package.swift'), swift = await read('swift/SlowBreadScreen.swift'), native = await read('react-native/SlowBreadScreen.tsx')
  // The package takes each file or leaves it out by name, and says nothing of one that is not there.
  const taken = all(manifest, /\.process\("([^"]+)"\)/g), left = all(manifest.slice(manifest.indexOf('exclude'), manifest.indexOf('sources')), /"([^"]+)"/g)
  assert.deepEqual([...taken, ...left].filter(file => !files.has(file)), [])
  assert.deepEqual([...files].filter(file => file.includes('.') && !file.startsWith('swift/') && !file.startsWith('Package') && ![...taken, ...left].some(one => file === one || file.startsWith(`${one}/`))), [])
  for (const file of all(swift, /Image\(file: "([^"]+)"/g)) assert.ok(taken.includes(`pictures/${file}`), `${file} is not in the package`)
  for (const name of all(swift, /Image\("([^"]+)", bundle/g)) assert.ok(files.has(`swift/Design.xcassets/${name}.imageset/${name}.svg`), `${name} is not in the catalog`)
  for (const file of all(native, /require\('\.\.\/([^']+)'\)/g)) assert.ok(files.has(file), `${file} is not in the release`)
  assert.ok(taken.includes('pictures/oven.png') && taken.includes('pictures/grain.png') && !taken.includes('pictures/unused.png'))
  for (const file of ['SlowBreadScreen.tsx', 'theme.tsx', 'drawings.ts']) await transform(await read(`react-native/${file}`), { loader: 'tsx', jsx: 'automatic' })
  for (const file of files) if (/\.(svg|swift|tsx?|json)$/.test(file) && file !== 'release.json') assert.doesNotMatch(await read(file), /alert\(1\)/, file)
  // What is written in the page is a string in the code, whatever its letters mean there.
  assert.ok(swift.includes('"\\"느린\\" \\\\(빵) ${x} {y}"'), 'the title is another in Swift')
})
