// What a slide is written from, held against what a browser draws: which box
// lies above which, and where the words of a turned one stand.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { painted } from '../../src/carry/slides/order.ts'
import { type Laid, read, wayOf } from '../../src/carry/slides/read.ts'
import { facesFor } from '../../src/carry/slides/typefaces.ts'
import { textsOf } from '../../src/carry/slides/words.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { draw, type Drawing } from '../../src/eyes/look.ts'
import { browser as program } from '../program.ts'

const FRAME = { width: 600, height: 400, fixed: true, dark: false }
async function drawn<T>(html: string, work: (sheet: Drawing) => Promise<T>): Promise<T> {
  const browser = await startBrowser(program!)
  try {
    const sheet = await draw(browser, `<!doctype html><title>.</title>${html}`)
    await sheet.wants(FRAME)
    return await work(sheet)
  } finally { await browser.close() }
}

type Box = readonly [style: string, ...inside: readonly Box[]]
/** Boxes that lie on each other in each of the ways that a style has for it. */
const PILE: readonly Box[] = [
  ['width:220px;height:130px;margin:20px 0 0 20px', ['width:90px;height:60px;position:relative;left:150px;top:90px']],
  ['float:left;width:170px;height:110px;margin:-60px 0 0 110px', ['height:40px;margin-right:-50px']],
  ['width:320px;height:90px;margin-top:-30px', ['display:inline-block;width:120px;height:80px;margin:-40px 0 0 200px']],
  ['position:absolute;z-index:-1;left:10px;top:70px;width:330px;height:220px'],
  ['position:absolute;left:260px;top:40px;width:160px;height:120px', ['position:absolute;z-index:3;left:90px;top:60px;width:150px;height:110px']],
  ['isolation:isolate;position:relative;left:300px;top:-60px;width:200px;height:120px', ['position:absolute;z-index:9;left:-70px;top:50px;width:120px;height:60px']],
  ['position:absolute;z-index:2;left:380px;top:110px;width:120px;height:120px;transform:rotate(30deg)', ['width:60px;height:160px;translate:50% -20px']],
  ['display:flex;position:absolute;left:60px;top:260px;width:460px;height:110px', ['order:3;width:140px;margin:10px -40px 0 0'], ['order:1;width:160px;margin-right:-50px'], ['order:2;width:150px;margin:20px -30px 0 0'], ['order:-1;z-index:1;width:120px;margin:30px -20px 0 0']],
]
let count = 0
const boxed = ([style, ...inside]: Box): string => { const n = ++count; return `<div style="background:rgb(${40 + n * 9},${(n * 67) % 200},${(n * 131) % 200});${style}">${inside.map(boxed).join('')}</div>` }

test('of the boxes at a point, the one that is painted last is the one that is seen', { skip: !program }, async () => {
  const STEP = 5, EDGE = 1.5, { colours, all } = await drawn(`<style>body{margin:0;background:rgb(250,250,250)}</style>${PILE.map(boxed).join('')}`, async sheet => {
    const colours = await sheet.pixels({ x: 0, y: 0, width: FRAME.width, height: FRAME.height }, 1)
    return { colours, all: painted(await read(sheet)).filter(one => one.what === 'ground' || one.what === 'page').map(one => ({ of: one.of, page: one.what === 'page', way: wayOf(one.of) })).filter(({ of }) => of.style('background-color') !== 'rgba(0, 0, 0, 0)') }
  })
  /** How far inside of a box a point lies, which is less than 0 outside of it. */
  const depth = ({ of: { box }, page, way: [a, b, c, d, e, f] }: (typeof all)[number], x: number, y: number) => {
    const by = a * d - b * c, u = (d * (x - e) - c * (y - f)) / by, v = (a * (y - f) - b * (x - e)) / by
    return page ? Infinity : Math.min(u - box.x, v - box.y, box.x + box.width - u, box.y + box.height - v)
  }
  const amiss: string[] = []
  let deep = 0
  for (let y = 0.5; y < FRAME.height; y += STEP) for (let x = 0.5; x < FRAME.width; x += STEP) {
    const depths = all.map(one => depth(one, x, y)), here = all.filter((_, i) => depths[i]! > 0)
    if (depths.some(d => Math.abs(d) < EDGE)) continue
    if (here.length > 2) deep++
    const at = (Math.floor(y) * colours.width + Math.floor(x)) * colours.channels, seen = `rgb(${colours.data.subarray(at, at + 3).join(', ')})`, top = here.at(-1)?.of.style('background-color')
    if (seen !== top) amiss.push(`${x},${y} shows ${seen}, and ${top} is painted last`)
  }
  assert.deepEqual(amiss.slice(0, 5), [])
  assert.equal(all.length, count + 1)
  assert.ok(deep > 500, `only ${deep} points have more than one box`)
})

test('a turned page is read as it lies flat, and tells the way from there', { skip: !program }, async () => {
  const sheet = `<style>body{margin:0;font:20px/30px sans-serif} h1,p{margin:0} #card{position:absolute;left:100px;top:80px;width:300px;transform:rotate(-30deg) scale(2) !important} #card::after{content:"new";position:absolute;left:0;top:0;rotate:90deg}
    #space{position:absolute;width:100px;height:50px;transform:perspective(300px) rotateY(60deg)} #space b{display:block;width:40px;transform:rotate(10deg)}</style>
    <div id="card"><h1 style="text-transform:uppercase">Slow<br>bread</h1><p id="moved" style="translate:50% 0">Baked at <mark id="long">four and at five<br>and at six</mark></p></div><div id="space"><b>.</b></div><p id="large" style="zoom:2;transform:translate(10px)">.</p>`
  const { root } = await drawn(sheet, read), list = (one: Laid): readonly Laid[] => [one, ...one.inside.flatMap(list)], all = list(root), find = (id: string) => all.find(one => one.attribute('id') === id)!
  const card = find('card'), words = list(card).flatMap(one => one.pieces).filter(p => p.words.trim()), round = (n: number) => Math.round(n * 100) / 100 + 0
  assert.deepEqual(words.map(p => p.words), ['SLOW', 'BREAD', 'Baked at ', 'four and at five', 'and at six', 'new'])
  const [slow, bread, baked] = words.map(p => p.box)
  assert.deepEqual([slow!.x, bread!.x, baked!.x, bread!.y - slow!.y], [100, 100, 100, 30])
  const [a, b, c, d] = wayOf(find('long')), { box } = find('moved')
  assert.deepEqual([a, b, c, d].map(round), [Math.sqrt(3), -1, 1, Math.sqrt(3)].map(round))
  // Half of its width along the turned line, twice as long.
  assert.deepEqual(find('moved').turn?.map(round), [1, 0, 0, 1, box.width / 2, 0])
  assert.deepEqual(list(card).find(one => one.name === '::after')?.turn?.slice(0, 4).map(round), [0, 1, -1, 0])
  assert.equal(find('long').parts.length, 2)
  assert.deepEqual([find('large').zoom, find('large').turn?.map(round)], [2, [1, 0, 0, 1, 20, 0]])
  // Turned in space it stays as it is, with all that is in it.
  const space = find('space')
  assert.ok(space.askew && space.box.width < 90 && list(space).every(one => !one.turn))
})

test('letters stand on the baseline that is read for them, and begin and end where their line does', { skip: !program }, async () => {
  const TEXTS = [[13, 1.8, 10], [40, 1.6, 70], [96, 0.9, 200]] as const, html = TEXTS.map(([size, lead, top]) => `<p style="left:20px;top:${top}px;font-size:${size}px;line-height:${lead}">HEH<br>EH</p><p style="right:20px;top:${top + 5}px;font-size:${size}px;line-height:${lead};letter-spacing:.1em;text-align:right">HEH<br>EH</p>`).join('')
  const { picture, lines } = await drawn(`<style>body{margin:0;background:#fff} p{margin:0;position:absolute;font-family:sans-serif;color:#000}</style>${html}`, async sheet => {
    const picture = await sheet.pixels({ x: 0, y: 0, width: FRAME.width, height: FRAME.height }, 1), page = await read(sheet), faces = await facesFor([], { find: async () => undefined })
    return { picture, lines: painted(page).flatMap(one => (one.what === 'words' ? [textsOf(one, page, faces, () => undefined)] : [])).flatMap(texts => (texts === 'frozen' ? [] : texts)).flatMap(text => text.paragraphs.flatMap(p => p.lines)) }
  })
  const isInk = (x: number, y: number) => (picture.data[(y * picture.width + x) * picture.channels] ?? 255) < 128, NEAR = 1.5
  const amiss = lines.flatMap(({ base, left, right, runs }) => {
    // Not so far down that the next line is in it.
    const size = runs[0]!.look.size, rows = Array.from({ length: Math.ceil(0.8 * size) }, (_, i) => Math.round(base - 0.7 * size) + i), columns = Array.from({ length: Math.ceil(right - left) }, (_, i) => Math.floor(left) + i)
    const low = rows.findLast(y => columns.some(x => isInk(x, y))) ?? NaN, [first = NaN, last = NaN] = [columns.find(x => rows.some(y => isInk(x, y))), columns.findLast(x => rows.some(y => isInk(x, y)))]
    // An H and an E have a little room beside them, and the last letter the room that every letter of its line has.
    const spacing = runs[0]!.look.spacing, beside = 0.15 * size
    return Math.abs(low + 1 - base) > NEAR || first - left < -NEAR || first - left > beside || right - spacing - last < -NEAR || right - spacing - last > beside ? [`${size}px: ink from ${first} to ${last}, down to ${low}; read ${left} to ${right}, on ${base}`] : []
  })
  assert.equal(lines.length, 4 * TEXTS.length)
  assert.deepEqual(amiss, [])
})
