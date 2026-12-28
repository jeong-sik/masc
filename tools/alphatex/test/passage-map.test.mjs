import test from 'node:test'
import assert from 'node:assert/strict'
import { passageMap } from '../studio-web/passage-map.mjs'

const note = (pitch, tick, duration = 120, channel = 0) => ({ pitch, tick, duration, channel })
const section = (startTick, endTick, chord, tonic = 'C') => ({ startTick, endTick, chord, tonic, scale: 'major' })
const bars = [
  { index: 0, tick: 0, end: 240 }, { index: 1, tick: 240, end: 2160 },
  { index: 1, tick: 2160, end: 4080 }, { index: 2, tick: 4080, end: 6000 },
]
const base = { song: { bars }, range: { startTick: 0, endTick: 4080 }, tracks: [], sections: [] }

test('keeps a pickup, multiple visits and the following bar distinct, with the destination spelling', () => {
  const sections = [section(0, 240, 'C/E'), section(240, 2160, 'Am'),
    section(2160, 4080, 'C#', 'C#'), section(4080, 6000, 'Db', 'Db')]
  const { pages, page } = passageMap({ ...base, sections })
  assert.equal(pages, 1)
  const rows = page(0)
  assert.deepEqual(rows.map(({ measure, ahead }) => [measure.bar, measure.startTick, ahead]),
    [[1, 0, false], [2, 240, false], [2, 2160, false], [3, 4080, true]])
  assert.deepEqual(rows.map(row => row.harmony.chord.symbol), ['C/E', 'Am', 'C#', 'Db'])
  assert.deepEqual(rows.map(row => row.shared), [['C', 'E'], [], ['Db', 'F', 'Ab'], null])
  assert.deepEqual(rows[0].harmony.tensions.map(t => [t.name, t.resolves]), [['F', 'E']])
  assert.equal(rows[3].harmony.scale.tonic, 'Db')
})

test('clips the first and last bar to the chosen beats, retaining held pitches but excluding drums and rests', () => {
  const range = { startTick: 120, endTick: 720 }
  const tracks = [{ channel: 1, notes: [note(62, 0), note(60, 0, 240), note(64, 120), note(67, 120),
    note(69, 120, 60, 9), note(55, 240), note(59, 360), note(62, 480), note(69, 720)] },
    { channel: 9, notes: [note(40, 300)] }]
  const [first, last, next] = passageMap({ ...base, range, tracks }).page(0)
  assert.deepEqual([first.partial, last.partial, next.partial], [true, true, false])
  assert.deepEqual([first.harmony.source, last.harmony.source, next.harmony.source], ['held', 'collection', 'none'])
  assert.deepEqual([first.harmony.chord.symbol, last.harmony.chord.symbol], ['C', 'G'])
  assert.deepEqual(first.shared, ['G'])
  assert.equal(last.shared, null)
  assert.equal(next.harmony.scale, null)
  assert.equal(next.measure.startTick, bars[2].tick)
})

test('describes a section change inside a measure without borrowing the next bar on a rest', () => {
  const sections = [section(0, 120, 'F'), section(120, 240, 'G')]
  const [first, empty] = passageMap({ ...base, sections, range: { startTick: 0, endTick: 240 } }).page(0)
  assert.equal(first.harmony.chord.symbol, 'F')
  assert.equal(first.harmony.mixed, true)
  assert.equal(empty.harmony.chord, null)
  assert.equal(empty.harmony.scale, null)
  assert.equal(empty.ahead, true)
})

test('analyzes a page only on request, keeps the last connection across pages and stops at the score end', () => {
  const reads = []
  const state = { song: { ppq: 120, meters: [{ tick: 0, numerator: 4, denominator: 4 },
    { tick: 1440, numerator: 3, denominator: 4 }] }, horizon: 2520, range: { startTick: 0, endTick: 2520 },
    sections: [section(0, 1800, 'G7'), section(1800, 2520, 'C')], tracks: [],
    writtenHarmony(range, tick) { reads.push(tick) } }
  const { pages, page } = passageMap(state)
  assert.equal(pages, 2)
  assert.deepEqual(reads, [])
  const first = page(0)
  assert.deepEqual(reads, [0, 480, 960, 1440, 1800])
  assert.deepEqual(first.at(-1).shared, ['G'])
  const last = page(1)
  assert.deepEqual(last.map(row => row.measure.startTick), [1800, 2160])
  assert.equal(last.at(-1).ahead, false)
  assert.equal(last.at(-1).shared, null)
  assert.throws(() => page(2), /비교할 마디/)
  assert.throws(() => page(-1), /비교할 마디/)
})

test('does not bridge a meter gap that cannot be addressed in MIDI ticks', () => {
  const state = { song: { ppq: 1, meters: [{ tick: 0, numerator: 4, denominator: 4 },
    { tick: 4, numerator: 1, denominator: 8 }, { tick: 6, numerator: 4, denominator: 4 }] },
    horizon: 10, tracks: [], sections: [] }
  const first = passageMap({ ...state, range: { startTick: 0, endTick: 4 } }).page(0)
  assert.equal(first.length, 1)
  assert.throws(() => passageMap({ ...state, range: { startTick: 0, endTick: 10 } }), /마디 경계/)
})
