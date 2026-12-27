import { expect, it } from 'vitest'
import { meterBytes, midiSourceFromEvents, midiSourcePattern, tempoBytes } from '../../../../tools/alphatex/midi-source.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'
import { checkedClock } from '../../../../tools/alphatex/studio-clock.mjs'
import { stringsFor, tunings } from '../../../../tools/alphatex/studio-sheet.mjs'
import { transcribeMidi } from '../../../../tools/alphatex/studio-web/midi-transcription.mjs'
import { writtenKeyChanges } from '../../../../tools/alphatex/studio-web/score-numbered.mjs'

const channel = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const meta = (tick, type, data) => ({ tick, kind: 'meta', type, data })
const note = (id, tick, duration, pitch) => ({ id, tick, duration, pitch, velocity: 87 })
const phrase = (id, notes) => ({ id, name: id, channel: 0, program: 0, notes })
const meter = (tick, numerator, denominator = 4) => ({ tick, numerator, denominator })
function source(events, ppq = 480, end = 4 * ppq) {
  const midi = midiSourceFromEvents([...events, meta(end, 0x2f, [])], { ppq })
  return { kind: 'midi', title: 'Test', midi, ...describePerformance({ kind: 'midi' }, midi), parts: [] }
}
function project(notes, ppq = 960) {
  return { ...source([], ppq), parts: [phrase('added', notes)] }
}
function row(track, options = {}) {
  return { id: track.id, destination: track.id, name: track.name || track.id, program: track.program ?? 0,
    staff: 'auto', grid: 0, dotted: true, triplets: false, voices: false, extend: false, ...options }
}
const plan = (...tracks) => ({ tempo: true, meter: true, key: true, tracks })
const rhythm = result => result.song.tracks[0].notes.map(n => [n.tick, n.duration])
const convert = (song, options) => transcribeMidi(song, plan(row(song.parts[0], options)))
const guitar = { tuning: [...tunings.Guitar], clef: 'treble8', capo: 2, frets: 24 }

it('combines selected live channels and added parts using only the destination settings', () => {
  const input = source([
    channel(0, 0xc0, 24), channel(0, 0xc1, 2),
    channel(0, 0x90, 64, 97), channel(0, 0x91, 67, 101), channel(0, 0x99, 38, 99),
    channel(240, 0x80, 64, 0), channel(240, 0x81, 67, 0), channel(480, 0x89, 38, 0),
  ])
  const lane = number => input.tracks.find(track => track.channel === number)
  const lead = lane(0), high = lane(1), drums = lane(9)
  // This pending edit is only on the current track, not in the source events.
  lead.notes[0].pitch = 63
  input.parts = [phrase('added', [note('x', 485, 235, 60)]), phrase('omit', [note('y', 0, 10, 76)])]
  const choice = plan(row(high, { destination: lead.id, grid: 1 }), row(drums),
    row(lead, { name: 'Combined', program: 41, staff: 'bass', grid: 8, voices: true, dotted: false }),
    row(input.parts[0], { destination: lead.id }))
  const before = structuredClone({ input, choice })
  const result = transcribeMidi(input, choice)
  expect(result.song).toMatchObject({ kind: 'midi', ppq: 960, ticks: 3840, parts: [], title: input.title })
  const [kit, joined] = result.song.tracks
  expect(result.song.tracks).toHaveLength(2)
  expect(kit).toMatchObject({ channel: 9, notes: [{ pitch: 38, velocity: 99, duration: 960 }] })
  expect(joined).toMatchObject({ id: lead.id, name: 'Combined', program: 41, channel: 0,
    transcription: { staff: 'bass', dotted: false, voices: true, triplets: false } })
  expect(joined.notes.map(n => [n.tick, n.duration, n.pitch, n.velocity]))
    .toEqual([[0, 480, 63, 97], [0, 480, 67, 101], [960, 480, 60, 87]])
  expect(result.changes).toEqual([{ track: lead.id, id: 'x', from: 485, duration: 235, to: 960, length: 480 }])
  expect(transcribeMidi(input, choice)).toEqual(result)
  expect({ input, choice }).toEqual(before)
  expect(midiSourcePattern(result.song.midi).notes).toEqual([])
  expect(midiSourcePattern(input.midi).notes.map(n => n.pitch)).toContain(64)
})

it('snaps both endpoints to straight or triplet ticks, retaining short hits, velocities and simultaneous starts', () => {
  const input = project([note('a', 1, 14, 60), note('b', 6, 652, 65), note('c', 331, 329, 60),
    note('d', 998, 255, 62)], 1000)
  expect(() => convert(input, {})).toThrow()
  const result = convert(input, { grid: 8, triplets: true })
  expect(rhythm(result)).toEqual([[0, 320], [0, 640], [320, 320], [960, 320]])
  expect(result.changes.map(item => item.id)).toEqual(['a', 'b', 'c', 'd'])
  expect(result.song.tracks[0].notes.every(n => n.velocity === 87)).toBe(true)
  expect(rhythm(convert(input, { grid: 8 }))).toEqual([[0, 480], [0, 480], [480, 480], [960, 480]])
  const exact = project([note('a', 250, 500, 62)], 1000)
  expect(convert(exact, {}).changes).toEqual([])
  expect(rhythm(convert(exact, {}))).toEqual([[240, 480]])
})

it('lengthens chords to the next attack without clipping sustained notes or extending the final note', () => {
  const input = project([note('short', 0, 240, 60), note('long', 0, 1920, 65),
    note('next', 960, 240, 61), note('last', 1440, 240, 60)])
  const result = convert(input, { extend: true })
  expect(rhythm(result)).toEqual([[0, 960], [0, 1920], [960, 480], [1440, 240]])
  expect(result.changes.map(item => item.id)).toEqual(['short', 'next'])
  expect(rhythm(convert(input, {}))).toEqual([[0, 240], [0, 1920], [960, 240], [1440, 240]])
})

it('starts the grid at each bar in an uneven meter and on the first full bar after a pickup', () => {
  const input = project([note('end', 1200, 220, 67), note('start', 1460, 460, 64)])
  input.meters = [meter(0, 3, 8)]
  expect(rhythm(convert(input, { grid: 4 }))).toEqual([[1440, 960], [1440, 960]])
  input.meters = [meter(0, 4), meter(480, 3)]
  expect(rhythm(convert(input, { grid: 4 }))).toEqual([[1440, 960], [1440, 960]])
  input.meters = [meter(0, 4), meter(4080, 3)]
  expect(() => convert(input, { grid: 4 })).toThrow()
})

it('moves keys with the edited clock, preserves Studio sections and carries the silent ending', () => {
  const input = source([meta(0, 0x59, [0, 0]), meta(0, 0x51, tempoBytes(99.5)),
    channel(0, 0x90, 63, 84), channel(120, 0x80, 63, 0), meta(1920, 0x59, [254, 1]),
    meta(1920, 0x58, meterBytes(meter(1920, 3)))], 480, 4800)
  const key = midiSourcePattern(input.midi).events.find(e => e.tick === 1920 && e.type === 0x59)
  const clock = checkedClock({ tempos: [{ tick: 0, bpm: 88.5 }, { tick: 2400, bpm: 93.375 }],
    meters: [meter(0, 4), meter(1920, 3)], moves: [{ id: key.id, tick: 3360 }] }, input.ppq)
  const section = { startTick: 0, endTick: 1920, label: 'Opening', tonic: 'G', scale: 'major', chord: 'G' }
  input.sheet = { endTick: 6240, sections: [section], clock, staves: [] }
  const choice = plan(row(input.tracks[0]))
  const { song, tempoChanges } = transcribeMidi(input, choice)
  expect(song.ticks).toBe(12480)
  expect(song.sheet.clock).toBeNull()
  expect(song.sheet.sections).toEqual([{ ...section, endTick: 3840 }])
  expect(song.meters).toEqual([meter(0, 4), meter(3840, 3)])
  expect(song.tempos).toEqual(clock.tempos.map(t => ({ ...t, tick: t.tick * 2 })))
  expect(tempoChanges).toBe(0)
  expect(writtenKeyChanges(song, song.ticks)).toEqual([
    { tick: 0, fifths: 1, minor: 0 }, { tick: 3840, fifths: 0, minor: 0 }, { tick: 6720, fifths: -2, minor: 1 },
  ])
  const fresh = transcribeMidi(input, { ...choice, key: false, meter: false, tempo: false }).song
  expect(fresh.meters).toEqual([meter(0, 4)])
  expect(fresh.tempos).toEqual([{ tick: 0, bpm: 120 }])
  expect(writtenKeyChanges(fresh, fresh.ticks)).toEqual([
    { tick: 0, fifths: 1, minor: 0 }, { tick: 3840, fifths: 0, minor: 0 },
  ])
})

it('rounds only displaced tempo positions and refuses to erase two changes by rounding to the same tick', () => {
  const input = project([note('p', 0, 500, 60)], 1000)
  input.tempos = [{ tick: 0, bpm: 101.25 }, { tick: 11, bpm: 90.75 }, { tick: 500, bpm: 88.5 }]
  const result = convert(input, {})
  expect(result.tempoChanges).toBe(1)
  expect(result.song.tempos).toEqual([{ tick: 0, bpm: 101.25 }, { tick: 11, bpm: 90.75 }, { tick: 480, bpm: 88.5 }])
  input.tempos = [{ tick: 0, bpm: 101.25 }, { tick: 12, bpm: 90.75 }, { tick: 13, bpm: 88.75 }]
  expect(() => convert(input, {})).toThrow()
})

it('keeps unique source ids and playable string choices when multiple sources use the same note id', () => {
  const input = project([note('n', 0, 960, 66), note('other:n', 960, 480, 67)])
  input.parts.push(phrase('other', [note('n', 0, 960, 62)]))
  input.sheet = { sections: [], clock: null, endTick: 0, staves: [
    { id: 'added', instrument: guitar, positions: [{ id: 'n', string: 1 }] },
    { id: 'other', instrument: guitar, positions: [{ id: 'n', string: 2 }] },
  ] }
  const choice = plan(row(input.parts[0]), row(input.parts[1], { destination: 'added' }))
  const { song } = transcribeMidi(input, choice)
  const [track] = song.tracks
  expect(new Set(track.notes.map(n => n.id)).size).toBe(3)
  expect(track.notes.find(n => n.pitch === 67).id).toBe('other:n')
  expect(song.sheet.staves[0].instrument).toEqual(guitar)
  const strings = stringsFor(song.sheet, track)
  expect(track.notes.map(n => [n.pitch, strings.get(n.id)])).toEqual([[62, 2], [66, 1], [67, undefined]])
  const changed = convert(input, { staff: 'tab', instrument: { ...guitar, capo: 3 } })
  expect(changed.song.sheet.staves[0].instrument.capo).toBe(3)
  expect(changed.song.sheet.staves[0].positions).toEqual([])
  expect(convert(input, { staff: 'treble' }).song.sheet.staves).toEqual([])
  expect(input.sheet.staves[0].positions).toEqual([{ id: 'n', string: 1 }])
  const sheet = { ...input.sheet, staves: input.sheet.staves.slice(1) }
  const piano = transcribeMidi({ ...input, sheet }, choice).song
  expect(piano.sheet.staves).toEqual([])
  expect(piano.tracks[0].notes).toHaveLength(3)
})

it('rejects collisions, unselected destinations, cycles, invalid programs and mixed drum lanes', () => {
  const input = project([note('a', 0, 110, 64), note('b', 112, 12, 64)])
  expect(() => convert(input, { grid: 8 })).toThrow()
  expect(() => convert(input, { grid: 3 })).toThrow()
  expect(() => convert(input, { program: 128 })).toThrow()
  expect(() => transcribeMidi(input, plan())).toThrow()
  const a = row(input.parts[0])
  input.parts.push({ ...phrase('kit', [note('c', 0, 100, 36)]), channel: 9 })
  const b = row(input.parts[1])
  for (const option of [plan(a, a), plan({ ...a, destination: b.id }),
    plan({ ...a, destination: b.id }, { ...b, destination: a.id }),
    plan(a, { ...b, destination: a.id }), plan({ ...b, staff: 'tab' })]) {
    expect(() => transcribeMidi(input, option)).toThrow()
  }
  input.parts[1].channel = 1
  input.parts[1].notes[0].pitch = 64
  expect(() => transcribeMidi(input, plan(a, { ...b, destination: a.id }))).toThrow()
})

it('rejects an off-bar MIDI key independently of the score’s note grid', () => {
  const input = source([channel(0, 0x90, 64, 90), meta(100, 0x59, [1, 0]), channel(480, 0x80, 64, 0)])
  const option = plan(row(input.tracks[0], { grid: 4 }))
  expect(() => transcribeMidi(input, option)).toThrow()
  expect(rhythm(transcribeMidi(input, { ...option, key: false }))).toEqual([[0, 960]])
})

it('refuses a missing release on the selected channel even when MIDI key import is off', () => {
  const input = source([channel(0, 0x90, 60, 90), channel(0, 0x91, 62, 87), channel(240, 0x80, 60, 0)])
  const a = row(input.tracks.find(track => track.channel === 0))
  const b = row(input.tracks.find(track => track.channel === 1))
  expect(rhythm(transcribeMidi(input, plan(a)))).toEqual([[0, 480]])
  expect(() => transcribeMidi(input, { ...plan(a, b), key: false })).toThrow()
  expect(() => transcribeMidi(input, plan(a, { ...b, destination: a.id }))).toThrow()
})
