import assert from 'node:assert/strict'
import test from 'node:test'
import { barClip, clearing, landing, clipLength, laneNotes } from '../studio-web/bar-clip.mjs'
import { lengthSteps, lengthened, untilNextBeat } from '../studio-web/note-lengths.mjs'

const note = (id, tick, pitch, duration = 480) => ({ id, tick, pitch, duration, velocity: 90 })
function resized(notes, ids, lengthOf, strings = new Map()) {
  const { changes, pushed } = lengthened(notes, notes.filter(n => ids.includes(n.id)), lengthOf, strings)
  const after = new Map(changes)
  return { pushed, notes: notes.map(n => after.get(n) ?? n).map(n => [n.id, n.tick, n.duration]) }
}

test('a longer note pushes what follows on its string until a rest takes it up', () => {
  const notes = [note('a', 0, 64), note('b', 480, 65), note('c', 960, 67), note('d', 1920, 69), note('e', 2400, 70)]
  const strings = new Map(notes.map(n => [n.id, 1]))
  assert.deepEqual(resized(notes, ['a'], () => 960, strings), { pushed: 2, notes: [
    ['a', 0, 960], ['b', 960, 480], ['c', 1440, 480], ['d', 1920, 480], ['e', 2400, 480],
  ] })
  // On strings of their own the notes ring together, and nothing has to move.
  assert.equal(resized(notes, ['a'], () => 960).pushed, 0)
})

test('several notes that double in length keep their order, and a chord moves as one', () => {
  const notes = [note('a', 0, 60), note('b', 480, 60), note('low', 960, 48), note('c', 960, 60)]
  assert.deepEqual(resized(notes, ['a', 'b'], n => n.duration * 2).notes,
    [['a', 0, 960], ['b', 960, 960], ['low', 1920, 480], ['c', 1920, 480]])
})

test('written lengths halve, double and take a dot, and a tie goes to the next beat', () => {
  assert.equal(lengthSteps.dot(480, 480), 720)
  assert.equal(lengthSteps.dot(480, 720), 480)
  assert.equal(lengthSteps.shorter(480, 60), 30)
  assert.equal(lengthSteps.shorter(480, 30), 30)
  const beatAt = tick => ({ start: Math.floor(tick / 480) * 480, ticks: 480 })
  assert.equal(untilNextBeat(note('a', 240, 60, 120), beatAt), 240)
  assert.equal(untilNextBeat(note('a', 1440, 60, 480), beatAt), 960)
})

test('copied bars hold what sounds in them, keep their rests and strings, and fit another resolution', () => {
  const track = { id: 'lead', channel: 0, notes: [note('before', 0, 60, 2400), note('in', 2400, 64, 480), note('held', 3360, 67, 960)] }
  const clip = barClip(480, { startTick: 1920, endTick: 3840 }, [track], () => new Map([['in', 2]]), () => new Map([['in', 'slide']]))
  assert.equal(clipLength(clip, 960), 3840)
  assert.deepEqual(laneNotes(clip, clip.lanes[0], 0, 960).map(n => [n.tick, n.duration, n.pitch, n.string, n.join]),
    [[0, 960, 60, undefined, undefined], [960, 960, 64, 2, 'slide'], [2880, 960, 67, undefined, undefined]])
  assert.deepEqual(barClip(480, { startTick: 9600, endTick: 11520 }, [track], () => new Map(), () => new Map()).lanes[0].notes, [])
})

test('room for other bars leaves what sounds on either side of them', () => {
  const [before, inside, out, across, next] = [note('before', 0, 60, 2400), note('in', 2400, 64, 480), note('out', 3360, 67, 960),
    note('across', 960, 72, 4800), note('next', 3840, 50, 480)]
  const edits = clearing({ id: 'lead', channel: 0, notes: [before, inside, out, across, next] }, 1920, 3840)
  assert.deepEqual(edits.map(([was, left, source]) => [was?.id, left && [left.tick, left.duration], source?.id]), [
    ['before', [0, 1920], undefined], ['in', undefined, undefined], ['out', [3840, 480], undefined],
    ['across', [960, 960], undefined], [undefined, [3840, 1920], 'across'],
  ])
  assert.equal(edits.at(-1)[1].id, undefined)
})

test('bars of every track go back to their own, also when only one could be copied', () => {
  const lead = { id: 'lead', name: 'Lead', channel: 0, notes: [note('a', 0, 60, 480)] }, other = { ...lead, id: 'other' }
  const clip = barClip(960, { startTick: 0, endTick: 3840 }, [lead], () => new Map(), () => new Map())
  const to = clip => landing(clip, [lead, other], other).map(({ t }) => t.id)
  assert.deepEqual([to(clip), to({ ...clip, every: true })], [['other'], ['lead']])
  assert.equal(landing({ ...clip, every: true }, [other], other)[0].t, undefined)
})
