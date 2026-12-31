// Colours to begin a foundation with, read off a picture: what is wide on it,
// what stands on that as letters do, and what is vivid, each at a place where
// it can be seen.
import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { crc32, deflateSync } from 'node:zlib'
import { fromHex, fromRgb, mix, toHex, toRgb } from '../src/colour.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { Refusal } from '../src/expression.ts'
import { candidates } from '../src/lift/candidates.ts'
import { lift } from '../src/lift/lift.ts'
import { browser as program, drawing } from './program.ts'

let eyes: Browser
before(async () => { if (program) eyes = await startBrowser(program) })
after(() => eyes?.close())

const PAPER = '#f3ead9', INK = '#2b211a', SEA = '#1f4f7a', SEAL = '#b3261e', UNSEEN = '#ff00ff'
const WIDE = 40, HIGH = 60, CLEAR = 4
type Four = readonly [r: number, g: number, b: number, a: number]
const four = (hex: string, a = 255): Four => { const [r, g, b] = toRgb(fromHex(hex)!).map(v => Math.round(v * 255)); return [r!, g!, b!, a] }
const colourAt = ({ width, data }: Pixels, x: number, y: number): string => { const [r = 0, g = 0, b = 0] = data.subarray((y * width + x) * 4); return toHex(fromRgb([r / 255, g / 255, b / 255])) }

/** A picture that is clear, and what paints a box on it. */
function sheet(width: number, height: number): { readonly made: Pixels; readonly box: (colour: Four, x: number, y: number, w: number, h: number) => void } {
  const data = new Uint8Array(width * height * 4)
  return { made: { width, height, channels: 4, data }, box: (colour, x, y, w, h) => { for (let row = y; row < y + h; row++) for (let i = x; i < x + w; i++) data.set(colour, (row * width + i) * 4) } }
}

/** A poster of 40 by 60 units with words on its paper and on the sea below, a small seal, and around it all a rim that is clear. */
function poster(unit: number): Pixels {
  const width = WIDE * unit, height = HIGH * unit, { made, box } = sheet(width, height)
  // Upright strokes, whose edges are soft as those of letters are.
  const words = (ink: string, on: string, top: number) => {
    const edge = four(toHex(mix(fromHex(ink)!, fromHex(on)!, 0.5))), thick = Math.round(unit * 0.4)
    for (let i = 8; i < 32; i++) { box(edge, i * unit - 1, top * unit, thick + 2, 2 * unit); box(four(ink), i * unit, top * unit, thick, 2 * unit) }
  }
  box(four(UNSEEN, 0), 0, 0, width, height)
  box(four(PAPER), CLEAR * unit, CLEAR * unit, width - 2 * CLEAR * unit, 34 * unit)
  box(four(SEA), CLEAR * unit, 38 * unit, width - 2 * CLEAR * unit, 18 * unit)
  words(INK, PAPER, 12)
  words(PAPER, SEA, 46)
  box(four(SEAL), 33 * unit, 6 * unit, unit, unit)
  return made
}

function pngOf({ width, height, data }: Pixels): Buffer {
  const chunk = (type: string, body: Buffer) => {
    const named = Buffer.concat([Buffer.from(type, 'latin1'), body]), size = Buffer.alloc(4), sum = Buffer.alloc(4)
    size.writeUInt32BE(body.length); sum.writeUInt32BE(crc32(named))
    return Buffer.concat([size, named, sum])
  }
  const head = Buffer.from([0, 0, 0, 0, 0, 0, 0, 0, 8, 6, 0, 0, 0]), rows = Buffer.alloc((width * 4 + 1) * height)
  head.writeUInt32BE(width, 0); head.writeUInt32BE(height, 4)
  for (let y = 0; y < height; y++) rows.set(data.subarray(y * width * 4, (y + 1) * width * 4), y * (width * 4 + 1) + 1)
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', head), chunk('IDAT', deflateSync(rows)), chunk('IEND', Buffer.alloc(0))])
}

test('grounds, letters and a small seal are told apart, each at a place that has its colour', () => {
  const made = poster(10), { papers, inks, accents } = candidates(made)
  assert.deepEqual(papers.map(p => p.hex), [PAPER, SEA])
  assert.deepEqual(inks.map(i => [i.hex, i.on]), [[INK, PAPER], [SEAL, PAPER], [PAPER, SEA]])
  assert.deepEqual(accents.map(a => a.hex), [SEAL, SEA])
  for (const { hex, x, y } of [...papers, ...inks, ...accents]) assert.equal(colourAt(made, x, y), hex, `at ${x},${y}`)
})

test('a card is told beside the page that it lies on, and letters with the one that they stand on', () => {
  const PAGE = '#f6f4ef', CARD = '#ffffff', { made, box } = sheet(200, 200)
  box(four(PAGE), 0, 0, 200, 200)
  box(four(CARD), 40, 40, 120, 100)
  // A JPEG leaves greys around its letters. Some of these look like the page.
  for (let y = 66; y < 94; y++) for (let x = 56; x < 143; x++) { const grey = 222 + ((x * 7 + y * 13) % 20); box([grey, grey, grey, 255], x, y, 1, 1) }
  for (let x = 60; x < 140; x += 8) box(four(INK), x, 70, 3, 20)
  const { papers, inks } = candidates(made)
  assert.deepEqual(papers.map(p => [p.hex, Math.round(p.covers * 10)]), [[PAGE, 7], [CARD, 2]])
  assert.deepEqual(inks.map(i => [i.hex, i.on]), [[INK, CARD]])
})

test('two accents that are painted are both told, also when one is a darker shade of the other', () => {
  const DARK = '#7d1a14', { made, box } = sheet(200, 200)
  box(four(PAPER), 0, 0, 200, 200)
  box(four(SEAL), 20, 20, 80, 40)
  box(four(DARK), 20, 80, 80, 40)
  assert.deepEqual(candidates(made).accents.map(a => a.hex), [SEAL, DARK])
})

test('the steps of a gradient are one ground, and it is told that these are shades', () => {
  const { made, box } = sheet(200, 200)
  for (let step = 0; step < 20; step++) box([250 - step, 240 - step, 230, 255], 0, step * 10, 200, 10)
  assert.deepEqual(candidates(made).papers.map(p => [p.covers, p.isPainted]), [[1, false]])
})

test('a picture without any even area still has its colours', () => {
  const threads = [PAPER, SEA, SEAL], size = 90, data = new Uint8Array(size * size * 4)
  for (let i = 0; i < size * size; i++) data.set(four(threads[i % threads.length]!), i * 4)
  const { papers } = candidates({ width: size, height: size, channels: 4, data })
  assert.ok(threads.includes(papers[0]?.hex ?? ''), JSON.stringify(papers))
})

test('a picture that is larger than what is looked at tells the same, at places on the picture itself', { ...drawing, timeout: 300_000 }, async () => {
  const made = poster(40), { foundation, say } = await lift('picture', pngOf(made), 'poster', 'en', eyes)
  const seen = say.flatMap(line => { const [, hex = '', on, x, y] = /(#[\da-f]{6})(?: on (#[\da-f]{6}))?.* (\d+),(\d+)/.exec(line) ?? []; return x ? [{ hex, on, x: Number(x), y: Number(y) }] : [] })
  assert.deepEqual(seen.map(({ hex, on }) => [hex, on]), [[PAPER, undefined], [SEA, undefined], [INK, PAPER], [SEAL, PAPER], [PAPER, SEA], [SEAL, undefined], [SEA, undefined]], say.join('\n'))
  for (const { hex, x, y } of seen) assert.equal(colourAt(made, x, y), hex, `at ${x},${y}`)
  assert.equal(foundation, undefined)
})

test('what shows no colour is refused', { ...drawing, timeout: 300_000 }, async () => {
  const clear: Pixels = { width: 9, height: 9, channels: 4, data: new Uint8Array(9 * 9 * 4) }
  for (const bytes of [pngOf(clear), Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><path d="M0 0h9v9z"/></svg>'), Buffer.from('no picture')]) {
    await assert.rejects(lift('picture', bytes, 'poster', 'en', eyes), Refusal)
  }
})
