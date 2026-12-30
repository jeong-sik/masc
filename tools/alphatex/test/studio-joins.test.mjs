import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { playScore } from '../score-midi.mjs'
import { studioCommand } from '../studio-command.mjs'
import { guitarProBytes } from '../studio-gp.mjs'
import { linksOf } from '../studio-joins.mjs'
import { bendRangeEvents, bendRangeOf, laneEvents, slideLanes, staffStrokes } from '../studio-slide-sound.mjs'
import { instrumentFor, joinsFor } from '../studio-sheet.mjs'
import { joining } from '../studio-web/note-joins.mjs'
import { editBars } from '../studio-web/score-bars.mjs'
import { checkedDraft, fingering, scoreBody, withJoins } from '../studio-web/score-draft.mjs'
import { fingersFor } from '../studio-web/score-fingering.mjs'

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-joins-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return command => studioCommand(root, command)
}

// Beats of a new guitar song on one string, and how each goes on to the next.
async function riff(run, beats) {
  const song = await run({ op: 'new', title: 'Riff', instrument: 'guitar' }), { ppq } = song
  const notes = beats.map(([beat, pitch, length = 1], i) =>
    ({ id: 'n' + i, tick: beat * ppq, duration: length * ppq, pitch, velocity: 95 }))
  const lead = { ...song.parts[0], notes }
  const placed = fingering({ tracks: [], parts: [lead] }, lead, notes.map(({ id }) => ({ id, string: 3 })))
  const draft = withJoins(placed, lead, beats.map(([, , , kind], i) => ['n' + i, kind]))
  await run({ op: 'save', ...scoreBody(song, checkedDraft(song, draft)) })
  return run({ op: 'open', id: song.id })
}
const exported = async (run, id, format) => Buffer.from((await run({ op: 'export', id, format })).data, 'base64')
const marks = ({ sheet }, part) => part.notes.map(note => joinsFor(sheet, part).get(note.id))

test('a saved slide is struck once and bends up to the next note, and a hammered one is softer', async t => {
  const run = await workspace(t)
  const song = await riff(run, [[0, 60, 1, 'slide'], [1, 62], [2, 60, 1, 'hammer'], [3, 62]]), { ppq } = song
  assert.deepEqual(marks(song, song.parts[0]), ['slide', undefined, 'hammer', undefined])

  const { notes, events } = midiSourcePattern(importMidiSource(await exported(run, song.id, 'midi')))
  const heard = notes.toSorted((a, b) => a.start - b.start)
  assert.deepEqual(heard.map(n => [n.start / ppq, n.duration / ppq, n.pitch]), [[0, 2, 60], [2, 1, 60], [3, 1, 62]])
  assert.ok(heard[2].velocity < heard[1].velocity)

  const channel = heard[0].channel
  assert.notEqual(channel, heard[1].channel)
  const wheels = events.filter(e => e.kind === 'channel' && e.bytes[0] === (0xe0 | channel))
  const at = beat => {
    const { bytes } = wheels.findLast(e => e.tick <= beat * ppq)
    return Math.round(((bytes[1] | bytes[2] << 7) - 8192) / 8192 * 24 * 10) / 10
  }
  assert.deepEqual([at(0), at(0.5), at(1), at(2)], [0, 0, 2, 2])
})

test('Guitar Pro gets the slide from the end of a tied note, and the hammer-on', async t => {
  const run = await workspace(t)
  const { id } = await riff(run, [[2, 60, 3, 'slide'], [5, 62, 1, 'hammer'], [6, 64]])
  const [first, second] = playScore(await exported(run, id, 'gp')).score.tracks[0].staves[0].bars
  const heads = bar => bar.voices[0].beats.flatMap(beat => beat.notes)
    .map(head => [head.string, head.fret, head.isTieDestination, head.slideOutType, head.isHammerPullOrigin])
  assert.deepEqual(heads(first), [[4, 5, false, 0, false]])
  assert.deepEqual(heads(second), [[4, 5, true, 2, false], [4, 7, false, 0, true], [4, 9, false, 0, false]])
})

test('a bar put into a held note leaves its slide with the piece before the next note', async t => {
  const run = await workspace(t)
  const song = await riff(run, [[2, 60, 3, 'slide'], [5, 62]])
  const { draft } = editBars(song, song, { startTick: 0, endTick: 4 * song.ppq }, { kind: 'insert', count: 1, after: true })
  const [part] = draft.parts
  assert.deepEqual(part.notes.map((n, i) => [n.tick / song.ppq, n.pitch, marks(draft, part)[i]]),
    [[2, 60, undefined], [8, 60, 'slide'], [9, 62, undefined]])
})

test('two picked notes are joined over the one between them, or not at all', () => {
  const instrument = instrumentFor(undefined, { program: 25, channel: 0 })
  const joined = (pitches, pins = []) => {
    const notes = pitches.map((pitch, i) => ({ id: 'abc'[i], tick: i * 240, duration: 240, pitch, velocity: 95 }))
    const strings = new Map(pins), state = { notes, instrument, strings, joins: new Map(), ppq: 480 }
    const { choices, positions, problem } = joining({ ...state, fingers: fingersFor(notes, instrument, strings) }, [notes[0], notes[2]], 'slide')
    if (problem) return problem
    for (const { id, string } of positions) strings.set(id, string)
    return linksOf(notes, fingersFor(notes, instrument, strings), new Map(choices), 480).get('a')?.note.id
  }
  assert.equal(joined([67, 66, 69]), 'c')
  // The one between can only be played on the string of the other two.
  assert.equal(joined([76, 86, 78], [['a', 1], ['c', 1]]), 'between')
})

test('Guitar Pro keeps a slide in one voice, and says so when it cannot', () => {
  const written = (rows, ids) => {
    const notes = rows.map(([id, beat, length, pitch]) => ({ id, tick: beat * 480, duration: length * 480, pitch, velocity: 95 }))
    const lead = { id: 'lead', name: 'Lead', channel: 0, program: 25, notes, transcription: { staff: 'tab', dotted: true, triplets: true, voices: true } }
    const placed = fingering({ tracks: [], parts: [lead] }, lead, rows.map(([id, , , , string]) => ({ id, string })))
    const { sheet } = withJoins(placed, lead, ids.map(id => [id, 'slide']))
    const bytes = guitarProBytes({ kind: 'phrase', ppq: 480, ticks: 1920, title: 'Voices', tempos: [{ tick: 0, bpm: 120 }],
      meters: [{ tick: 0, numerator: 4, denominator: 4 }], tracks: [], parts: [lead], sheet })
    return playScore(bytes).score.tracks[0].staves[0].bars[0].voices
  }
  // A longer low note starts together with the note that the slide leads to.
  const [melody] = written([['a', 0, 1, 60, 3], ['b', 1, 1, 62, 3], ['x', 1, 2, 40, 6]], ['a'])
  const [from, to] = melody.beats.flatMap(({ notes }) => notes)
  assert.deepEqual([from.fret, from.slideOutType, to.fret], [5, 2, 7])
  assert.equal(from.slideTarget, to)
  assert.throws(() => written([['a', 0, 1, 45, 6], ['A', 0, 1, 52, 5], ['b', 1, 2, 47, 6], ['B', 1, 1, 54, 5]], ['a', 'A']),
    ({ cause }) => cause.kind === 'voices' && cause.track === 'lead')
})

test('a slide along a long neck arrives at its pitch', () => {
  const instrument = { ...instrumentFor(undefined, { program: 25, channel: 0 }), frets: 36 }
  const notes = [40, 74].map((pitch, i) => ({ id: 'ab'[i], tick: i * 480, duration: 480, pitch, velocity: 95 }))
  const [groups] = slideLanes(staffStrokes(notes, { instrument, positions: [{ id: 'a', string: 6, join: 'slide' }, { id: 'b', string: 6 }] }, 480), 480)
  const range = bendRangeOf(groups), wheel = laneEvents(groups, 0, range).findLast(({ bytes }) => bytes[0] === 0xe0).bytes
  const [, , width] = bendRangeEvents(0, 0, range).find(({ bytes }) => bytes[1] === 6).bytes
  assert.ok(Math.abs(((wheel[1] | wheel[2] << 7) - 8192) / 8192 * width - 34) < 0.01)
})
