// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { expressionPath } from '../../../../tools/alphatex/score-expression.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { copyBeats, pasteBeats } from '../../../../tools/alphatex/studio-web/gp-beat-clip.mjs'
import { performanceSelection } from '../../../../tools/alphatex/studio-web/gp-performance-edit.mjs'
import { copyWritten, deleteWritten, pasteWritten } from '../../../../tools/alphatex/studio-web/gp-range.mjs'
import { rebarVoice } from '../../../../tools/alphatex/studio-web/gp-rebar.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { retuneStaff } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const row = { offset: 120, duration: 75, db: -4 }
function edit(archive, pos, setting = row) {
  archive.edit(performanceSelection({ ...archive.current, pos: { ...at, ...pos }, engine }, 'note').change(setting))
}
const heard = archive => midiSourcePattern(importMidiSource(open(archive.current.bytes).performance().bytes)).notes
  .map(n => [n.track, n.start, n.duration]).sort(([a, b], [c, d]) => a - c || b - d)

it('carries attacks through bar copy and special paste and removes the final discarded setting', () => {
  const a = open(':1 0.1 | r')
  edit(a)
  const clip = copyWritten(a.current, 0, 0)
  a.edit(pasteWritten(clip, 2, { exclude: ['text'] }))
  a.edit(pasteWritten(clip, 3, { exclude: ['performance'] }))
  expect(heard(a)).toEqual([[0, 120, 2880], [0, 7800, 2880], [0, 11520, 3840]])
  a.edit(deleteWritten(0, 2))
  expect(heard(a)).toEqual([[0, 0, 3840]])
  expect(zip.unzipSync(a.current.bytes)[expressionPath]).toBeUndefined()
  a.undo()
  expect(heard(a)[1]).toEqual([0, 7800, 2880])
  a.redo()
  expect(heard(a)).toEqual([[0, 0, 3840]])
})

it('moves sound with a copied staff and never retargets an old setting to a reused track index', () => {
  const a = open(':1 0.1')
  edit(a)
  a.edit(copyTrack(at, { name: 'B', empty: false }))
  edit(a, { track: 1 }, { offset: 0, duration: 50, db: 0 })
  a.edit(moveTrack({ ...at, track: 1 }, 0))
  expect(heard(a)).toEqual([[0, 0, 1920], [1, 120, 2880]])
  a.edit(removeTrack(at))
  expect(heard(a)).toEqual([[0, 120, 2880]])
  a.edit(copyTrack(at, { name: 'C', empty: true }))
  expect(heard(a)).toEqual([[0, 120, 2880]])
})

it('keeps timing when a copied note needs a different fingering and omits it for a rhythm-only paste', () => {
  const a = open(':4 0.5 r r r')
  edit(a)
  const clip = copyBeats(a.current, at, at)
  const b = open(':4 r r r r')
  b.edit(retuneStaff(at, { tuning: [62, 57, 53, 48, 43, 38], capo: 1, keep: 'pitch' }))
  b.edit(pasteBeats(clip, at, { mode: 'replace' }))
  expect(heard(b)).toEqual([[0, 120, 720]])
  const copied = b.current.score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]
  expect(copied.realValue).toBe(45)
  expect(copied.fret).toBeGreaterThan(0)
  const rest = open(':4 r r r')
  rest.edit(pasteBeats(clip, at, { mode: 'rhythm' }))
  expect(heard(rest)).toEqual([])
  expect(rest.current.expression.notes).toEqual([])
})

it('splits a long note at a new meter without reattacking or assigning a second sound to the tie', () => {
  const a = open('\\ts 3 4 :2 r 0.1 | \\ts 5 8 :4 r')
  edit(a, { beat: 1 })
  a.edit(rebarVoice(at, 0, 1))
  const copy = open(a.current.bytes)
  expect(copy.current.expression.notes).toHaveLength(1)
  expect(heard(copy)).toEqual([[0, 2040, 1440]])
  expect(copy.current.score.tracks[0].staves[0].bars[1].voices[0].beats[0].notes[0].isTieDestination).toBe(true)
})

it('rejects conflicting or partial sound on shared GP notes and retains unknown GP attachments', () => {
  const a = open(':4 0.1 r r')
  edit(a)
  a.edit(editBeat(at, 'duplicate'))
  const files = zip.unzipSync(a.current.bytes)
  const bytes = expression => zip.zipSync({ ...files, [expressionPath]: zip.strToU8(JSON.stringify(expression)),
    'Content/Other': Uint8Array.of(0, 33, 255) }, { level: 0 })
  const { notes, drums } = a.current.expression
  expect(notes).toHaveLength(2)
  expect(() => open(bytes({ drums, notes: [notes[0]] }))).toThrow()
  expect(() => open(bytes({ drums, notes: [notes[0], { ...notes[1], db: 3 }] }))).toThrow()
  const b = open(bytes({ notes, drums }))
  edit(b, { beat: 1 }, { ...row, duration: 50 })
  expect(heard(b)).toEqual([[0, 120, 720], [0, 1080, 480]])
  expect([...zip.unzipSync(b.current.bytes)['Content/Other']]).toEqual([0, 33, 255])
})
