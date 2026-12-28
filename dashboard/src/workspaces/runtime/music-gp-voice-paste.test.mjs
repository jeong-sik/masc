// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { copyBeats, pasteVoiceBars } from '../../../../tools/alphatex/studio-web/gp-beat-clip.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'

const open = bytes => openGpArchive(bytes, { engine, zip })
const guitar = text => open('\\track "Guitar" \\instrument 25 ' + text)
const at = (bar = 0, beat = 0, voice = 0) => ({ track: 0, staff: 0, voice, bar, beat, note: 0 })
const voiceAt = (archive, bar, voice = 0, track = 0) =>
  archive.current.score.tracks[track].staves[0].bars[bar].voices[voice]
const notes = (archive, bar, voice, track) => voiceAt(archive, bar, voice, track)
  .beats.map(beat => beat.notes.map(note => note.realValue))

it('replaces only the chosen voice by measure, even with a different beat count in every bar', () => {
  const source = guitar(':4 0.1 r 0.1 r | :1 r')
  const clip = copyBeats(source.current, at(), at(1))
  const target = guitar(':1 0.6 | r | :2 0.2 0.2 | :1 1.6 \\track "Bass" \\instrument 33 :1 0.4 | 1.4 | 2.4 | 3.4')
  target.edit(editBeat(at(1), 'voice', { duration: 'Whole' }))
  target.edit(editPitch(at(1, 0, 1), 'add', { string: 3, fret: 1 }))
  const before = target.current.bytes.slice()
  const other = [0, 1, 2, 3].map(bar => notes(target, bar, 0, 1))
  target.edit(pasteVoiceBars(clip, at(1)))
  const result = open(target.current.bytes)
  expect(notes(result, 0)).toEqual([[40]])
  expect(notes(result, 1)).toEqual([[64], [], [64], []])
  expect(notes(result, 2)).toEqual([[]])
  expect(notes(result, 3)).toEqual([[41]])
  expect(notes(result, 1, 1)).toEqual([[56]])
  expect([0, 1, 2, 3].map(bar => notes(result, bar, 0, 1))).toEqual(other)
  target.undo()
  expect(target.current.bytes).toEqual(before)
  target.redo()
  expect(notes(target, 1)).toEqual(notes(result, 1))
})

it('keeps a tie across two different meters when filling an unused third voice', () => {
  const source = guitar(':1 0.1 | \\ts 3 4 :2 0.1 :4 r')
  source.edit(tieForward(at()))
  const target = guitar(':1 0.6 | r | \\ts 3 4 :1 r | r')
  target.edit(pasteVoiceBars(copyBeats(source.current, at(), at(1, 1)), at(1, 0, 2)))
  const next = open(target.current.bytes)
  const origin = voiceAt(next, 1, 2).beats[0].notes[0]
  expect(origin.realValue).toBe(64)
  expect(origin.tieDestination).toBe(voiceAt(next, 2, 2).beats[0].notes[0])
  expect(voiceAt(next, 1, 1).isEmpty).toBe(true)
  expect(voiceAt(next, 3, 2).isEmpty).toBe(true)
  expect(notes(next, 1)).toEqual([[]])
})

it('does not truncate, retime a later bar, replace partial copies, or sever an existing link', () => {
  const from = guitar(':4 0.1 r 0.1 r | :1 r')
  const both = copyBeats(from.current, at(), at(1))
  const one = copyBeats(from.current, at(), at(0, 3))
  const partial = copyBeats(from.current, at(0, 1), at(0, 3))
  const target = guitar(':1 0.6 | 0.6 | \\ts 3 4 :1 r | \\ts 4 4 :1 r')
  target.edit(tieForward(at()))
  const original = target.current
  for (const [clip, pos] of [[both, at(3)], [both, at(1)], [one, at(2)], [partial, at(3)], [one, at(0)], [one, at(1)]]) {
    expect(() => target.edit(pasteVoiceBars(clip, pos))).toThrow()
    expect(target.current).toBe(original)
  }
  target.undo()
  expect(target.canUndo).toBe(false)
})

it('checks the reopened meter before committing and leaves redo available on failure', () => {
  const long = guitar(':1 0.1 0.1')
  const target = guitar(':1 r | 0.6')
  target.edit(editPitch(at(), 'add', { string: 4, fret: 0 }))
  target.undo()
  const before = target.current
  expect(() => target.edit(pasteVoiceBars(copyBeats(long.current, at(), at(0, 1)), at()))).toThrow()
  expect(target.current).toBe(before)
  target.redo()
  expect(notes(target, 0)).toEqual([[50]])
})
