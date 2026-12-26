// What a photograph shows is no colour of the page that carries it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { area } from '../src/eyes/palette.ts'
import { alike, PHOTOGRAPH } from '../src/eyes/photographs.ts'
import { verdictOf } from '../src/verdict.ts'
import { drawing, start } from './program.ts'

type Bytes = readonly [number, number, number]
const PAPER: Bytes = [255, 255, 255], SEA: Bytes = [0, 120, 200], LEAF: Bytes = [40, 130, 60]

test('what is only there with the photographs counts for no colour', () => {
  const picture = (...pixels: readonly Bytes[]) => ({ width: pixels.length, height: 1, channels: 3 as const, data: Uint8Array.from(pixels.flat()) })
  const own = alike(picture(SEA, LEAF, PAPER, PAPER), picture(PAPER, LEAF, PAPER, PAPER))
  assert.deepEqual([SEA, LEAF, PAPER].map(([r, g, b]) => area(own, [r / 255, g / 255, b / 255])), [[0, 4], [1, 4], [2, 4]])
  assert.deepEqual(['data:image/webp;base64,AA', 'data:image/svg+xml;base64,AA', 'data:font/woff2;base64,AA'].map(address => PHOTOGRAPH.test(address)), [true, false, false])
})

test('a photograph breaks no promise about colours, and what lies on it and around it is counted', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  // A GIF of one pixel, drawn as large as the page wants it.
  const photograph = `data:image/gif;base64,${Buffer.from([...Buffer.from('GIF89a'), 1, 0, 1, 0, 128, 0, 0, ...SEA, 0, 0, 0, 44, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 68, 1, 0, 59]).toString('base64')}`
  const foundation = await told({ ask: 'read', text: 'foundation a\ncolour\n  paper = #ffffff\n  sea = #0078c8\n  leaf = #28823c\nkeep area(sea) <= 1%\nkeep area(leaf) >= 5%\nkeep hues <= 1' })
  // The border and the box on it are 6% of the picture, and neither is 5% alone.
  const page = `<img src="${photograph}" style="width:300px;height:300px;border:10px solid var(--leaf)"><b style="position:absolute;left:0;top:0;width:100px;height:100px;background:var(--leaf)"></b><p style="height:200px;background:url(${photograph})"></p>`
  const { bounds } = await told({ ask: 'draw', draft: { ...await draft(page), foundation, order: ['paper', 'sea', 'leaf'] }, frames: ['390'], brief: '' })
  const promises = bounds.filter(b => b.sort !== 'house')
  assert.deepEqual(promises.map(b => verdictOf(b, b.readings).kind), ['kept', 'kept', 'kept'], JSON.stringify(promises))
})
