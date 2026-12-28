import test from 'node:test'
import assert from 'node:assert/strict'
import { accidentalsFor, checkedHarmony, composition, fretsOf, hearingAt } from '../studio-web/harmony.mjs'
import { comparePassage } from '../studio-web/song-comparison.mjs'
import { fingersFor } from '../studio-web/score-layout.mjs'
import { stepOccupancy } from '../studio-web/note-edits.mjs'

const note = (pitch, tick, duration = 240) => ({ id: pitch + ':' + tick, pitch, tick, duration })
const part = (name, notes, channel = 0) => ({ id: name, name, notes, channel })
const song = (id, ppq, ...tracks) => ({ id, ppq, kind: 'midi', tracks, parts: [], meters: [] })
const range = { firstBar: 1, lastBar: 1, startTick: 0, endTick: 1920 }
const nextBar = { bar: 2, startTick: 1920, endTick: 3840 }
const guitar = { tuning: [64, 59, 55, 50, 45, 40], capo: 0, frets: 24 }
const selection = (track, ...others) => {
  const tracks = [track, ...others]
  return { song: song('a', 480, ...tracks), draft: { tracks: [], parts: tracks }, track, tracks, range, nextBar, tick: 0, step: 240,
    entry: null, picked: new Set(), sections: [], instrument: guitar }
}

test('a section distinguishes a chord tone from a semitone above it and the following chord', () => {
  const state = selection(part('lead', [note(64, 0), note(67, 480)]))
  state.sections = [
    { ...range, ...checkedHarmony({ tonic: 'C', scale: 'major', chord: 'Cmaj7' }) },
    { ...nextBar, ...checkedHarmony({ tonic: 'F', scale: 'major', chord: 'F/A' }) },
  ]
  const result = composition(state)
  const f = hearingAt(result.current, 65)
  assert.equal(f.kind, 'tension')
  assert.equal(f.resolves, 'E')
  assert.equal(hearingAt(result.next, 65).kind, 'chord')
  assert.equal(hearingAt(result.next, 70).name, 'Bb')
  assert.equal(hearingAt(result.next, 70).resolves, 'A')
  assert.equal(result.destination, nextBar.startTick)
  assert.equal(result.ideas.find(idea => idea.kind === 'land').pitch, 65)
  assert.equal(result.ideas.find(idea => idea.kind === 'style').pitch % 12, 7)
  const blues = composition(state, 'blues')
  assert.equal(blues.ideas.find(idea => idea.kind === 'style').pitch % 12, 11)
  assert.equal(result.current.classes.has(result.ideas.find(idea => idea.kind === 'new').pitch % 12), false)
})

test('automatic analysis reads both tracks, ignores percussion and respects sustained and released keys at a bar line', () => {
  const state = selection(part('lead', [note(67, 0, 1920), note(69, 1920)]),
    part('accompaniment', [note(48, 0, 1920), note(52, 0, 1920), note(50, 1800, 960), note(53, 1920)]),
    part('kit', [note(42, 0, 3840)], 9))
  const { current, next } = composition(state)
  assert.equal(current.chord.symbol, 'C')
  assert.equal(next.chord.symbol, 'Dm')
  assert.equal(next.source, 'held')
  assert.equal(next.classes.has(7), false)
  assert.equal(current.classes.has(6), false)
  assert.equal(next.classes.has(2), true)
  state.track = state.tracks.at(-1)
  assert.deepEqual(composition(state).ideas, [])
})

test('seeking back through out-of-order edits preserves sustained pitches, attacks and step boundaries', () => {
  const sustain = note(55, 0, 2160)
  const before = Array.from({ length: 128 }, (_, i) => note(60, i * 12, 6))
  const after = Array.from({ length: 128 }, (_, i) => note(69, 4200 + i * 240))
  const notes = [sustain, ...before, ...after, note(62, 1920), note(66, 2160, 0)]
  const lead = part('lead', notes)
  const state = selection(lead)
  const second = () => composition({ ...state, range: nextBar, nextBar: null, tick: 1920 })
  const result = second()
  assert.deepEqual(result.current.classes, new Set([7, 2]))
  assert.deepEqual(result.attacks.map(n => n.pitch), [62])
  assert.deepEqual(composition(state).current.classes, new Set([7, 0]))
  const enter = pitch => stepOccupancy(state.draft, lead, note(pitch, 1920))
  assert.deepEqual(enter(55), { kind: 'occupied', end: 2160 })
  assert.equal(enter(66).kind, 'overlap')
  lead.notes = [{ ...sustain, duration: 1920 }, ...notes.slice(1)]
  assert.deepEqual(second().current.classes, new Set([2]))
  assert.equal(enter(55).kind, 'free')
  lead.notes = notes
  assert.deepEqual(second().current.classes, new Set([7, 2]))
})

test('seeking a long part examines nearby notes after the first pass', () => {
  let touched = 0
  const notes = Array.from({ length: 4096 }, (_, i) => ({
    ...note(60, i * 240), get tick() { touched++; return i * 240 },
  }))
  const track = part('lead', notes)
  const { draft } = selection(track)
  const enter = i => stepOccupancy(draft, track, note(60, i * 240))
  assert.deepEqual(enter(0), { kind: 'occupied', end: 240 })
  touched = 0
  for (const i of [4095, 120, 2048, 0]) assert.deepEqual(enter(i), { kind: 'occupied', end: (i + 1) * 240 })
  assert.ok(touched < notes.length, 'Four distant seeks must read fewer notes than one full scan')
})

test('a broken chord is labelled as a collection and an empty destination borrows only the scale', () => {
  const state = selection(part('lead', [note(60, 0), note(64, 480), note(67, 960)]))
  const result = composition(state)
  assert.equal(result.current.chord.symbol, 'C')
  assert.equal(result.current.source, 'collection')
  assert.equal(result.next.chord, null)
  assert.equal(result.next.scale, null)
  assert.equal(result.borrowed, true)
  assert.ok(result.ideas.every(idea => idea.tone.kind !== 'chord'))
  assert.equal(composition({ ...state, nextBar: null }).destination, range.endTick)
  const empty = composition(selection(part('lead', [])))
  assert.equal(empty.current.scale, null)
  assert.deepEqual(empty.ideas, [])
})

test('capo-relative strings can play the same MIDI pitch at different frets without extending past the instrument', () => {
  const positions = fretsOf({ ...guitar, capo: 2 })
  const top = positions.filter(location => location.string === 1)
  assert.equal(top[0].pitch, 66)
  assert.equal(positions.find(location => location.string === 2 && location.fret === 5).pitch, top[0].pitch)
  assert.equal(top.at(-1).pitch, 88)
  assert.equal(top.at(-1).fret, 22)
  const instrument = { tuning: [120, 115], capo: 3, frets: 7 }
  const state = selection(part('lead', [note(60, 0), note(64, 480)]))
  const ideas = composition({ ...state, instrument }).ideas
  assert.ok(ideas.length)
  for (const idea of ideas) {
    assert.ok(idea.pitch <= 127)
    assert.ok(fretsOf(instrument).some(position => position.pitch === idea.pitch))
  }
})

test('unknown pitches, scales, chords and invalid slash basses cannot replace a section', () => {
  const harmony = { tonic: 'C#', scale: 'minor', chord: null }
  assert.deepEqual(checkedHarmony(harmony), harmony)
  for (const change of [
    { tonic: 'C4' }, { scale: 'unknown' }, { chord: '' }, { chord: undefined }, { chord: 'Cmaj7junk' },
    { chord: 'Dm/E/' }, { chord: 'G/H' }, { chord: 'G7/B/F' },
  ]) assert.throws(() => checkedHarmony({ ...harmony, ...change }))
})

test('a chromatic chord can respell the same fret while unassigned letters stay out of the map', () => {
  const section = checkedHarmony({ tonic: 'F', scale: 'major', chord: null })
  assert.equal(accidentalsFor(section).get(10), -1)
  assert.equal(accidentalsFor(section).has(1), false)
  assert.equal(accidentalsFor({ ...section, chord: 'F#' }).get(10), 1)
  assert.equal(accidentalsFor({ ...section, chord: 'Cdim7' }).get(9), -2)
})

test('next-bar suggestions skip keys that would overlap the step and do not assume a clashing scale', () => {
  const track = part('lead', [note(67, 1440, 960), note(65, 1925)])
  const state = selection(track)
  state.sections = [{ ...nextBar, ...checkedHarmony({ tonic: 'F', scale: 'major', chord: 'F' }) }]
  const { ideas } = composition(state)
  assert.ok(ideas.length)
  assert.ok(ideas.every(idea => idea.pitch !== 65 && idea.pitch !== 67))
  const different = selection(part('lead', [note(60, 0), note(64, 480), note(67, 960), note(66, 1920)]))
  assert.equal(composition(different).borrowed, false)
  assert.deepEqual(composition(different).ideas, [])
})

test('a suggestion can be entered on its real port and channel when a second track holds the nearest pitch', () => {
  const source = (id, channel, port, tick) => ({
    id, channel, ports: [{ tick: 0, port }], notes: [{ ...note(64, tick), channel, port }],
  })
  const lead = source('lead', 2, 4, 1440)
  for (const [channel, port, free] of [[2, 4, false], [3, 4, true], [2, 0, true]]) {
    const state = selection(lead, source('other', channel, port, 1920))
    state.draft = { tracks: state.tracks, parts: [] }
    state.sections = [{ ...nextBar, tonic: 'C', scale: 'major', chord: 'C' }]
    const { ideas, destination } = composition(state)
    assert.ok(ideas.length)
    assert.equal(ideas[0].pitch === 64, free)
    for (const { pitch } of ideas) {
      const entry = { pitch, tick: destination, duration: state.step, channel: lead.channel, port: 4 }
      assert.equal(stepOccupancy(state.draft, lead, entry).kind, 'free')
    }
  }
})

test('the next attack and its release need the same MIDI port, including a switch on the release tick', () => {
  const lead = { ...part('source', []), ports: [{ tick: 1920, port: 1 }] }
  const state = selection(lead)
  state.draft = { tracks: [lead], parts: [] }
  state.sections = [{ ...nextBar, tonic: 'C', scale: 'major', chord: 'C' }]
  const entry = { ...note(64, 1920), channel: 0, port: 1 }
  assert.ok(composition(state).ideas.length)
  lead.ports.push({ tick: 2160, port: 2 })
  assert.deepEqual(composition(state).ideas, [])
  assert.equal(stepOccupancy(state.draft, lead, entry).kind, 'port')
  lead.ports[1].tick = 2040
  assert.deepEqual(composition(state).ideas, [])
  lead.ports.push({ tick: 2160, port: 1 })
  assert.ok(composition(state).ideas.length)
  assert.equal(stepOccupancy(state.draft, lead, entry).kind, 'free')
})

test('a next note avoids a string still ringing or reserved by another strike during its duration', () => {
  const held = note(67, 1680, 480), soon = note(60, 2040, 240)
  const instrument = { ...guitar, tuning: [64, 59] }
  const state = selection(part('duo', [held]))
  state.instrument = instrument
  state.sections = [{ ...nextBar, tonic: 'C', scale: 'major', chord: 'C' }]
  state.fingers = fingersFor([held], instrument, new Map([[held.id, 1]]))
  const choices = composition(state).ideas
  assert.ok(choices.length)
  for (const idea of choices) {
    assert.equal(idea.string, 2)
    assert.equal(idea.pitch, 59 + idea.fret)
  }
  state.track.notes = [held, soon]
  state.fingers = fingersFor(state.track.notes, instrument, new Map([[held.id, 1], [soon.id, 2]]))
  assert.deepEqual(composition(state).ideas, [])
})

test('comparison finds a transposed top voice within the chosen song across tick resolutions and a meter change', async () => {
  const state = selection(part('guitar', [note(48, 0), note(62, 960), note(65, 480), note(67, 1440), note(60, 0), note(72, 1920)]))
  const match = [note(63, 3840, 480), note(68, 4800, 480), note(65, 5760, 480), note(70, 6720, 480)]
  const target = song('b', 960, part('kit', match, 9), part('doubled', [note(40, 0), note(42, 960)]))
  target.meters = [{ tick: 3840, numerator: 3, denominator: 4 }]
  target.parts = [part('second verse', [note(31, 0), note(39, 960), ...match, note(43, 4800, 720)])]
  const result = await comparePassage(state, target)
  assert.equal(result.track, 'second verse')
  assert.equal(result.firstTick, 3840)
  assert.equal(result.bars.firstBar, 2)
  assert.equal(result.bars.lastBar, 3)
  assert.equal(result.transposition, 3)
  assert.equal(result.hits.intervals, 3)
  assert.equal(result.hits.gaps, 3)
  assert.equal(result.hits.lengths, 4)
})

test('one changed attack affects its two adjacent gaps without changing the interval comparison', async () => {
  const state = selection(part('lead', [note(70, 0), note(68, 480), note(75, 960)]))
  const target = song('b', 480, part('lead', [note(70, 0), note(68, 481, 241), note(75, 960)]))
  const result = await comparePassage(state, target)
  assert.equal(result.hits.gaps, 0)
  assert.equal(result.hits.lengths, 2)
  assert.equal(result.hits.intervals, 2)
  const other = song('b', 480, part('lead', [note(70, 0), note(72, 480), note(75, 960)]))
  const changed = await comparePassage(state, other)
  assert.equal(changed.transposition, null)
  assert.equal(changed.hits.intervals, 0)
  assert.equal(changed.hits.gaps, 2)
})

test('comparison refuses the same song, aborted requests and claims from insufficient attacks', async () => {
  const chord = part('single attack', [note(60, 0), note(64, 0), note(67, 0)])
  const phrase = part('phrase', [note(60, 0), note(62, 480)])
  const state = selection(phrase)
  assert.equal((await comparePassage(selection(chord), song('b', 480, phrase))).kind, 'short-selection')
  assert.equal((await comparePassage(state, song('b', 480, chord))).kind, 'short-reference')
  await assert.rejects(comparePassage(state, state.song))
  await assert.rejects(comparePassage(state, { id: 'b', kind: 'audio' }))
  await assert.rejects(comparePassage(state, song('b', 480, phrase), AbortSignal.abort()), { name: 'AbortError' })
})
