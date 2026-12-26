import test from 'node:test'
import assert from 'node:assert/strict'
import { printLayout } from '../studio-web/score-print-layout.mjs'
import { xAt } from '../studio-web/score-layout.mjs'

const settings = {
  paper: 'A4', orientation: 'portrait', margin: 12, staff: 7,
  perLine: 4, profile: 'score-tab', scope: 'all',
}
const meter = { tick: 0, numerator: 4, denominator: 4 }
const song = { ppq: 480, meters: [meter] }
const bar = song.ppq * meter.numerator
const guitar = { id: 'lead', channel: 0, program: 27, name: '리드 기타', notes: [] }
const note = (id, pitch, tick, duration) => ({ id, pitch, tick, duration, velocity: 90 })
const barsOf = row => row.page.rows[0].bars

test('print positions align every shared tick even with different note densities, empty bars and meter changes', () => {
  const lead = { ...guitar, notes: [note('last', 86, bar + 240, 240), note('initial', 64, 120, 360)] }
  const drums = { id: 'kit', channel: 9, program: 0, name: 'Drums',
    notes: Array.from({ length: 8 }, (_, i) => note(i, 42, i * 30, 30)) }
  const tracks = [lead, drums]
  const before = structuredClone(tracks)
  const input = {
    tracks, song: { ...song, meters: [meter, { tick: 2 * bar, numerator: 3, denominator: 4 }] },
    horizon: 2 * bar + 3 * song.ppq,
  }
  const { pages } = printLayout(input, { ...settings, orientation: 'landscape' })
  const [a, b] = pages[0]
  assert.equal(a.page.tab, true)
  assert.equal(b.page.tab, false)
  assert.deepEqual(barsOf(a).map(piece => piece.bar), [1, 2, 3])
  for (const [i, top] of barsOf(a).entries()) {
    const lower = barsOf(b)[i]
    assert.equal(top.left, lower.left)
    assert.equal(top.right, lower.right)
    for (const { tick } of [...top.columns, ...lower.columns]) assert.equal(xAt(top, tick), xAt(lower, tick))
  }
  assert.equal(barsOf(a)[1].signature, 0)
  assert(barsOf(a)[2].signature > 0)
  assert(barsOf(a)[2].columns[0].rest.fullBar)
  assert.deepEqual(tracks, before)
})

test('selected bars keep absolute numbering, the held note, its pinned string and the silent last bar', () => {
  const held = note('held', 64, bar - 240, 720)
  const lead = { ...guitar, notes: [held, note('later', 74, 3 * bar, 480)] }
  const instrument = { tuning: [64, 59, 55, 50, 45, 40], capo: 0, frets: 24, clef: 'treble8' }
  const sheet = { staves: [{ id: lead.id, instrument, positions: [{ id: held.id, string: 2 }] }], sections: [] }
  const input = { song: { ...song, sheet }, tracks: [lead], horizon: 4 * bar, range: { startTick: bar, endTick: 3 * bar } }
  const before = structuredClone(input)
  const rows = printLayout(input, { ...settings, scope: 'selected', perLine: 1 }).pages.flat()
  assert.deepEqual(rows.flatMap(barsOf).map(b => b.bar), [2, 3])
  assert.equal(barsOf(rows[0])[0].columns[0].heads[0].incoming, true)
  assert.equal(rows[0].page.fingers.get(held.id).fret, 5)
  assert(barsOf(rows[1])[0].columns[0].rest.fullBar)
  assert.deepEqual(input, before)
})

test('the same GP measure can occur twice after a pickup', () => {
  const bars = [
    { index: 0, tick: 0, end: 240 },
    { index: 1, tick: 240, end: 2160 },
    { index: 2, tick: 2160, end: 4080 },
    { index: 1, tick: 4080, end: 6000 },
  ]
  const input = { song: { ...song, bars }, tracks: [guitar], horizon: 6000 }
  const rows = printLayout(input, settings).pages.flat()
  assert.deepEqual(rows.flatMap(barsOf).map(b => [b.bar, b.startTick]), [[1, 0], [2, 240], [3, 2160], [2, 4080]])
})

test('the page turns between systems or between staves of one oversized system, with no clipping', () => {
  const tracks = Array.from({ length: 8 }, (_, i) => ({ ...guitar, id: 't' + i }))
  const input = { song, tracks, horizon: bar * 5 }
  const options = { ...settings, orientation: 'landscape', paper: 'Letter', perLine: 2 }
  const { widthMm, heightMm, width, height, inset, pages } = printLayout(input, options)
  assert(widthMm > heightMm)
  assert(pages.length > 3)
  for (const page of pages) {
    let previous = inset
    for (const { page: stave, y, x, scale } of page) {
      assert(y > previous)
      previous = y + stave.height * scale
      assert(previous < height - inset)
      assert(x >= inset && x + stave.width * scale <= width - inset + 1e-6)
    }
  }
  for (const track of tracks)
    assert.deepEqual(pages.flat().filter(row => row.state.track.id === track.id).flatMap(barsOf).map(b => b.bar), [1, 2, 3, 4, 5])
})

test('one dense bar scales as a unit and stays inside the printable area', () => {
  const notes = Array.from({ length: 64 }, (_, i) => note(i, 64, i * 30, 30))
  const { width, inset, pages } = printLayout({ song, tracks: [{ ...guitar, notes }, guitar], horizon: bar }, settings)
  const [dense, sparse] = pages[0]
  assert(dense.scale < 1)
  assert.equal(dense.scale, sparse.scale)
  assert.equal(barsOf(dense)[0].columns.length, 64)
  assert(barsOf(dense)[0].right * dense.scale < width - 2 * inset)
})

test('reject empty tracks, impossible margins and a partial bar instead of silently printing the wrong scope', () => {
  const input = { song, tracks: [guitar], horizon: bar }
  assert.throws(() => printLayout({ ...input, tracks: [] }, settings))
  assert.throws(() => printLayout(input, { ...settings, margin: 120 }))
  assert.throws(() => printLayout(input, { ...settings, scope: 'selected' }))
  assert.throws(() => printLayout({ ...input, range: { startTick: 30, endTick: bar } }, { ...settings, scope: 'selected' }))
  assert.throws(() => printLayout({ ...input, song: { ppq: 1, meters: [{ ...meter, numerator: 1, denominator: 8 }] } }, settings))
})
