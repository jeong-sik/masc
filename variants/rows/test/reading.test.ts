import assert from 'node:assert/strict'
import { test } from 'node:test'
import { countsOf, measured as countMeasured } from '../src/eyes/counts.ts'
import { type Lettered, letters } from '../src/eyes/ink.ts'
import { measure } from '../src/eyes/measure.ts'
import type { Block, Facts, Line } from '../src/eyes/page.ts'
import { patchesOf, tally } from '../src/eyes/palette.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { ratio } from '../src/eyes/reading.ts'

function line(overrides: Partial<Lettered> = {}): Lettered {
  return {
    x: 20, y: 20, w: 120, h: 20, block: 0, chars: 6, text: '느린빵 공방', size: 16, weight: 400, family: 'sans-serif',
    track: 0, upper: false, ink: { x: 20, y: 20, w: 120, h: 20 }, points: [[30, 30], [50, 30], [70, 30]], blanks: [[30, 22]],
    colour: '#111111', strength: 1, drawn: false, cut: false, lost: 0, within: 1, out: null,
    under: '#ffffff', shows: '#111111', shown: true, covered: 0,
    ...overrides,
  }
}

function block(overrides: Partial<Block> = {}): Block {
  return {
    at: 'e1', tag: 'p', rows: [{ x: 20, right: 140, y: 20, h: 20, chars: 6 }], size: 16, lead: 1.5, align: 'left',
    hangul: true, vertical: false, loose: null,
    ...overrides,
  }
}

function factsOf(lines: readonly Line[], blocks: readonly Block[]): Facts {
  return {
    width: 390, height: 844, spill: 0, heldOpen: [], page: '#ffffff', lines, meetings: [], meant: {}, blocks, families: [],
    boxes: [], rows: [], runs: [], gaps: [], controls: [], figures: [], pictures: [], sideways: [], floating: [], moves: [], spilling: [],
  }
}

function solid(width: number, height: number, r: number, g: number, b: number): Pixels {
  const data = new Uint8Array(width * height * 3)
  for (let i = 0; i < data.length; i += 3) { data[i] = r; data[i + 1] = g; data[i + 2] = b }
  return { width, height, channels: 3, data }
}

test('unmeasured lines never become 0% covered or 0 overlap when no line could be measured', () => {
  // Vertical writing poster: canvas re-setting fails so points is empty and covered is null.
  const vertical = [
    line({ block: 0, points: [], blanks: [], covered: null }),
    line({ block: 0, y: 50, ink: { x: 20, y: 50, w: 120, h: 20 }, points: [], blanks: [], covered: null }),
  ]
  const blocks = [block({
    vertical: true,
    rows: [{ x: 20, right: 140, y: 20, h: 20, chars: 6 }, { x: 20, right: 140, y: 50, h: 20, chars: 6 }],
  })]
  const { measured, unmeasured } = measure({ facts: factsOf(vertical, blocks), lines: vertical, meetings: [], figures: [], frame: { height: 844, fixed: false } })
  assert.deepEqual(measured.filter(m => m.check === 'covered'), [])
  assert.deepEqual(measured.filter(m => m.check === 'overlap'), [])
  assert.deepEqual(measured.filter(m => m.check === 'tight'), [])
  assert.equal(unmeasured.find(u => u.check === 'covered')?.lines, 2)
  assert.equal(unmeasured.find(u => u.check === 'overlap')?.lines, 2)
  assert.equal(unmeasured.find(u => u.check === 'tight')?.lines, 2)
})

test('partially unmeasured lines are omitted from each and reported separately alongside measured readings', () => {
  const ok = line({ block: 0, covered: 0.4, text: '가로 글줄' })
  const skipped = line({ block: 1, points: [], blanks: [], covered: null, text: '세로 글줄' })
  const blocks = [block({ at: 'e1' }), block({ at: 'e2', vertical: true })]
  const { measured, unmeasured } = measure({ facts: factsOf([ok, skipped], blocks), lines: [ok, skipped], meetings: [], figures: [], frame: { height: 844, fixed: false } })
  const coveredReadings = measured.filter(m => m.check === 'covered')
  // Only the measured line is recorded; the null line must not inject a [0, 1] reading.
  assert.equal(coveredReadings.length, 1)
  assert.deepEqual(coveredReadings[0]!.value, [40, 100])
  assert.equal(unmeasured.find(u => u.check === 'covered')?.lines, 1)
  assert.equal(unmeasured.find(u => u.check === 'overlap')?.lines, 1)
  // The measured horizontal line still produces an overlap reading for the measured portion.
  assert.deepEqual(measured.filter(m => m.check === 'overlap').map(m => m.value), [[0, 1]])
})

test('transparent and aria-hidden visible lines are reported as unmeasured for contrast', () => {
  const transparent = line({ block: 0, strength: 0, text: '그라데이션 제목' })
  const hidden = line({ block: 1, drawn: true, text: '장식 글자' })
  const blocks = [block({ at: 'e1' }), block({ at: 'e2' })]
  const { measured, unmeasured } = measure({ facts: factsOf([transparent, hidden], blocks), lines: [transparent, hidden], meetings: [], figures: [], frame: { height: 844, fixed: false } })
  assert.deepEqual(measured.filter(m => m.check === 'contrast' || m.check === 'contrast.large'), [])
  const missedContrast = unmeasured.filter(u => u.check === 'contrast')
  assert.equal(missedContrast.length, 2)
  assert.ok(missedContrast.some(u => u.lines === 1 && /transparent|gradient/i.test(u.why)))
  assert.ok(missedContrast.some(u => u.lines === 1 && /aria-hidden|role="img"/i.test(u.why)))
})

test('countsOf leaves smallest null when there are no multi-character lines and keeps exact screens ratio', () => {
  const empty = countsOf(factsOf([], []), [], 40_000 / 844)
  assert.equal(empty.smallest, null)
  assert.equal(countMeasured(empty, 'smallest'), null)
  assert.equal(empty.screens, 47.39)
  const one = line({ size: 14, chars: 5 })
  const present = countsOf(factsOf([one], [block()]), [], 1688 / 844)
  assert.equal(present.smallest, 14)
  assert.equal(present.screens, 2)
})

test('ratio, letters and patchesOf work purely on pixels without a browser', () => {
  assert.equal(Math.round(ratio('#000000', '#ffffff')), 21)
  assert.equal(ratio('#555555', '#555555'), 1)
  const bare = solid(40, 40, 255, 255, 255), shot = solid(40, 40, 255, 255, 255)
  // Paint black ink on two pixels and leave one point unpainted (covered).
  for (const [x, y] of [[10, 10], [15, 10]] as const) {
    const at = (y * shot.width + x) * 3
    shot.data[at] = 0; shot.data[at + 1] = 0; shot.data[at + 2] = 0
  }
  const l = letters(line({ ink: { x: 0, y: 0, w: 40, h: 40 }, points: [[10, 10], [15, 10], [20, 10]], blanks: [[30, 30]], colour: '#000000' }), shot, bare, 1)
  assert.equal(l.shown, true)
  assert.equal(l.under, '#ffffff')
  assert.equal(l.shows, '#000000')
  assert.ok(l.covered !== null && Math.abs(l.covered - 1 / 3) < 0.01)
  const patches = patchesOf(tally(bare), 0.1)
  assert.equal(patches.length, 1)
  assert.equal(patches[0]!.hex, '#ffffff')
})
