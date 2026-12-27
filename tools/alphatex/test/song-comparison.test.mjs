import assert from 'node:assert/strict'
import test from 'node:test'
import { compareReferences } from '../studio-web/song-comparison-matches.mjs'

const note = (tick, pitch, duration) => ({ tick, pitch, duration })
const part = (id, notes) => ({ id, name: id, notes, channel: 0 })
const piece = (id, ...tracks) => ({ id, kind: 'midi', ppq: 960, parts: [], meters: [], tracks })
const source = {
  song: { id: 'here', ppq: 480 }, range: { startTick: 120, endTick: 840 },
  track: part('first', [
    note(0, 88, 240), note(120, 60, 240), note(120, 60, 60), note(360, 64, 120),
    note(600, 51, 960), note(600, 63, 240), note(840, 91, 120),
  ]),
}
const line = [note(960, 72, 480), note(1440, 76, 240), note(1920, 75, 480)]
const target = (id, ...after) => piece(id, part('lead', [...line, ...after]))
const compare = references => compareReferences(source, references, {
  signal: new AbortController().signal, progress() {},
  open: async id => references.find(song => song.id === id),
})

test('each chosen song contributes only the directed step following its winning top line', async () => {
  const descending = target('descending', note(2400, 39, 480), note(2400, 72, 120),
    { ...note(2400, 90, 480), channel: 9 }, note(960, 40, 1800))
  const repeated = target('unison', note(2400, 75, 120))
  const noNext = target('ends')
  const changed = piece('changed', part('line', [note(960, 70, 480), ...line.slice(1), note(2400, 79, 120)]))
  const slower = piece('rhythm', part('line', [note(0, 60, 120), note(960, 64, 120), note(1920, 63, 120), note(2880, 65, 120)]))
  const works = [changed, descending, repeated, noNext, slower]
  const before = structuredClone([source, works])
  const { rows, evidence } = await compare(works)
  assert.deepEqual(evidence, { lastPitch: 63, intervals: [-3, 0, 2] })
  assert.deepEqual(rows.map(row => row.choice.id), ['descending', 'unison', 'ends', 'changed', 'rhythm'])
  const winner = rows[0].passage
  assert.deepEqual(winner.hits, { intervals: 2, gaps: 2, lengths: 3, total: 7 })
  assert.equal(winner.transposition, 12)
  assert.deepEqual([winner.firstTick, winner.lastTick, winner.endTick], [960, 1920, 2760])
  assert.deepEqual([source, works], before)
})

test('neither an inferior occurrence nor a later tied one supplies a missing continuation', async () => {
  const secondary = part('later', [...line, note(2400, 78, 120)])
  const first = part('first', line)
  const early = part('early', [note(0, 60, 240), note(120, 64, 60), note(240, 63, 120), note(360, 60, 240)])
  const { rows, evidence } = await compare([piece('two', first, secondary), piece('better', early, first)])
  assert.deepEqual(rows.map(row => row.passage.trackId), ['first', 'first'])
  assert.deepEqual(evidence, { lastPitch: 63, intervals: [] })
})

test('a file track and an added part sharing one playback ID cannot become a combined B clip', async () => {
  const broken = target('ambiguous', note(2400, 76, 240))
  broken.parts.push(part('lead', [note(960, 41, 480)]))
  const { rows, evidence } = await compare([broken, target('ok', note(2400, 74, 120))])
  assert.deepEqual(rows.map(row => row.passage.kind), ['match', 'failure'])
  assert.equal(rows[1].song, undefined)
  assert.deepEqual(evidence, { lastPitch: 63, intervals: [-1] })
})
