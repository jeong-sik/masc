import { expect, it } from 'vitest'
import { exportMidiSource, importMidiSource, midiSourceFromTracks, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { currentMidiScore, midiScoreFile, playInput } from '../../../../tools/alphatex/studio-web/midi-score-source.mjs'
import { linesOf, midiScorePlan, switchLine } from '../../../../tools/alphatex/studio-web/midi-score-plan.mjs'
import { transcribeMidi } from '../../../../tools/alphatex/studio-web/midi-transcription.mjs'

const flags = { key: true, tempo: true, meter: true }
const track = (channel, pitch, program = 0) => [
  { tick: 0, kind: 'channel', bytes: [0xc0 + channel, program] },
  { tick: 0, kind: 'channel', bytes: [0x90 + channel, pitch, 80] },
  { tick: 480, kind: 'channel', bytes: [0x80 + channel, pitch, 0] },
  { tick: 480, kind: 'meta', type: 0x2f, data: [] },
]
const file = () => exportMidiSource(midiSourceFromTracks([track(0, 64, 25), track(2, 55), track(9, 36)], { ppq: 480 }))
const attacks = bytes => midiSourcePattern(importMidiSource(bytes)).notes.map(note => note.pitch).sort((a, b) => a - b)

it('selects an independent format-2 pattern without changing the original header or auditioning its siblings', async () => {
  const bytes = file()
  bytes[9] = 2
  const original = bytes.slice()
  const input = midiScoreFile(bytes, 'Session.MIDI')
  expect(input.patterns).toHaveLength(3)
  expect(() => input.read()).toThrow(/패턴/)
  const song = input.read(1), lines = linesOf(song)
  expect(song.title).toBe('Session')
  expect(song.tracks).toHaveLength(1)
  expect(attacks(await playInput(song, midiScorePlan(lines, flags), lines[0].id))).toEqual([55])
  expect(input.read(2).tracks[0].channel).toBe(9)
  expect(() => input.read(3)).toThrow()
  expect(Array.from(bytes)).toEqual(Array.from(original))
})

it('converts a SMPTE pattern with the original frame timing and leaves the input division in place', () => {
  const bytes = file()
  bytes[12] = 256 - 24
  bytes[13] = 20
  const input = midiScoreFile(bytes, 'Signal.mid')
  const song = input.read()
  expect(input.frameClock).toBe(true)
  expect(song.tempos[0].bpm).toBe(60)
  expect(song.tracks[0].notes[0].duration / song.ppq).toBe(1)
  expect(bytes[12]).toBe(232)
})

it('uses the current unsaved MIDI notes in the original audition and the transcription, leaving the saved project alone', async () => {
  const bytes = file(), song = midiScoreFile(bytes, 'Input.mid').read()
  const draft = { tracks: song.tracks.map((line, i) => i ? line : {
    ...line, notes: line.notes.map(note => ({ ...note, pitch: 65 })),
  }), parts: [] }
  const next = currentMidiScore(song, draft)
  const lines = linesOf(next)
  switchLine(lines, lines[1], { destination: lines[0].id })
  const plan = midiScorePlan(lines, flags)
  const heard = await playInput(next, plan, lines[0].id)
  expect(attacks(heard)).toEqual([55, 65])
  const score = transcribeMidi(next, plan).song
  expect(score.tracks).toHaveLength(2)
  expect(score.tracks[0].notes.map(n => n.pitch).sort((a, b) => a - b)).toEqual([55, 65])
  expect(score.tracks[1].channel).toBe(9)
  expect(song.tracks[0].notes[0].pitch).toBe(64)
  expect(Array.from(exportMidiSource(song.midi))).toEqual(Array.from(bytes))
  await expect(Promise.resolve().then(() => playInput(next, plan, 'missing'))).rejects.toThrow(/트랙/)
})

it('retains individual settings while moving the whole group and ungrouping a disabled destination', () => {
  const source = midiScoreFile(file(), 'Input.mid').read()
  const lines = linesOf(source)
  switchLine(lines, lines[1], { grid: 16, staff: 'tab', tuning: 'Drop D', destination: lines[0].id })
  expect(() => switchLine(lines, lines[0], { destination: lines[2].id })).toThrow(/종류/)
  expect(() => switchLine(lines, lines[0], { destination: lines[1].id })).toThrow(/종류/)
  switchLine(lines, lines[0], { enabled: false })
  const plan = midiScorePlan(lines, flags)
  expect(plan.tracks[0]).toMatchObject({ id: lines[1].id, destination: lines[1].id, grid: 16,
    instrument: { tuning: [64, 59, 55, 50, 45, 38] } })
  lines[1].capo = 25
  expect(() => midiScorePlan(lines, flags)).toThrow(/카포/)
})
