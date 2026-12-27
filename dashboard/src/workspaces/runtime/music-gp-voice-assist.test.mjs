// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { child, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { changeStrings, changeVoices } from '../../../../tools/alphatex/studio-web/gp-voice-assist.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = source => open('\\track "Guitar" \\instrument 25 ' + source)
const reopen = editor => open(editor.current.bytes)
const head = (editor, pos = {}) => noteAt(editor.current.score, { ...at, ...pos })
const stave = editor => editor.current.score.tracks[0].staves[0]
const played = editor => midiSourcePattern(importMidiSource(editor.performance().bytes))
  .notes.map(n => [n.start, n.pitch, n.duration, n.velocity])
const ringing = { strings: [1], enabled: true, mark: 'letRing', allVoices: false }

it('copies whole voices into slot four while keeping gaps, other tracks and subsequent edits independent', () => {
  const editor = guitar(':4 0.1 r r r | :2 1.2 r | :1 2.1 \\track "Other" \\instrument 25 :1 0.3 | 0.3 | 0.3')
  editor.edit(setMark(at, 'PalmMuted', true))
  editor.edit(changeVoices(at, 0, 1, 3, 'copy'))
  const copy = reopen(editor)
  expect(head(copy, { voice: 3 })).toMatchObject({ fret: 0, isPalmMute: true })
  expect(head(copy, { voice: 3, bar: 1 })).toMatchObject({ fret: 1, string: 5 })
  expect(stave(copy).bars[0].voices[3].beats.map(b => b.isRest)).toEqual([false, true, true, true])
  expect(stave(copy).bars[1].voices[3].beats.map(b => b.duration))
    .toEqual([engine.model.Duration.Half, engine.model.Duration.Half])
  for (const bar of stave(copy).bars) {
    expect(bar.voices[1].isEmpty).toBe(true)
    expect(bar.voices[2].isEmpty).toBe(true)
  }
  expect(stave(copy).bars[2].voices[3].isEmpty).toBe(true)
  expect(head(copy, { bar: 2 }).fret).toBe(2)
  expect(head(copy, { track: 1 }).string).toBe(4)
  const fourth = { ...at, voice: 3 }
  copy.edit(editBeat(fourth, 'rhythm', { duration: 'Eighth' }))
  copy.edit(editPitch(fourth, 'move', { string: 1, fret: 7 }))
  copy.edit(setMark(fourth, 'PalmMuted', false))
  const fresh = reopen(copy)
  expect(head(fresh, fourth)).toMatchObject({ fret: 7, isPalmMute: false })
  expect(head(fresh, fourth).beat.duration).toBe(engine.model.Duration.Eighth)
  expect(head(fresh)).toMatchObject({ fret: 0, isPalmMute: true })
  expect(head(fresh).beat.duration).toBe(engine.model.Duration.Quarter)
  editor.undo()
  expect(head(editor, fourth)).toBeUndefined()
  expect(head(editor).isPalmMute).toBe(true)
  editor.redo()
  expect(head(editor, fourth).isPalmMute).toBe(true)
})

it('moves and swaps occupied and empty slots without shifting sounding attacks or deleting a different bar', () => {
  const editor = guitar(':1 0.1 | :1 1.1 | :1 2.1')
  const original = played(editor)
  expect(original.map(([start]) => start)).toEqual([0, 4 * ticksPerQuarter, 8 * ticksPerQuarter])
  editor.edit(changeVoices(at, 0, 1, 3, 'move'))
  expect(stave(editor).bars[0].voices[0].isEmpty).toBe(true)
  expect(head(editor, { voice: 3, bar: 1 }).fret).toBe(1)
  expect(played(reopen(editor))).toEqual(original)
  editor.edit(changeVoices(at, 0, 2, 3, 'swap'))
  const copy = reopen(editor)
  expect(head(copy).fret).toBe(0)
  expect(head(copy, { bar: 1 }).fret).toBe(1)
  expect(head(copy, { bar: 2, voice: 3 }).fret).toBe(2)
  expect(head(copy, { bar: 2 })).toBeUndefined()
  expect(played(copy)).toEqual(original)
  copy.edit(changeVoices(at, 0, 2, 3, 'move'))
  expect(head(copy, { bar: 2, voice: 3 }).fret).toBe(2)
  expect(played(copy)).toEqual(original)
})

it('refuses to replace a written rest and exchanges two occupied voices as one undoable edit', () => {
  const editor = guitar(':1 0.1 | 2.1')
  const second = { ...at, bar: 1 }
  const bass = { ...second, voice: 1 }
  editor.edit(editBeat(second, 'voice', { duration: 'Half' }))
  const before = editor.current
  for (const action of ['copy', 'move']) {
    expect(() => editor.edit(changeVoices(at, 0, 1, 1, action))).toThrow(/교환/)
    expect(editor.current).toBe(before)
    expect(head(editor, { voice: 1 })).toBeUndefined()
  }
  editor.edit(editPitch(bass, 'add', { string: 6, fret: 3 }))
  editor.edit(changeVoices(at, 1, 1, 1, 'swap'))
  const copy = reopen(editor)
  expect(head(copy, second)).toMatchObject({ string: 1, fret: 3 })
  expect(head(copy, second).beat.duration).toBe(engine.model.Duration.Half)
  expect(head(copy, bass)).toMatchObject({ string: 6, fret: 2 })
  editor.undo()
  expect(head(editor, bass)).toMatchObject({ string: 1, fret: 3 })
  expect(() => editor.edit(changeVoices(at, 0, 1, 1, 'move'))).toThrow()
  editor.redo()
  expect(head(editor, second).string).toBe(1)
})

it('requires both ends of a tie and keeps a copied tie within its own voice', () => {
  const editor = guitar(':1 0.1 | 0.1')
  editor.edit(tieForward(at))
  const before = editor.current
  for (const action of ['move', 'copy', 'swap']) {
    expect(() => editor.edit(changeVoices(at, 0, 0, 2, action))).toThrow(/붙임줄/)
    expect(() => editor.edit(changeVoices(at, 1, 1, 2, action))).toThrow(/붙임줄/)
    expect(editor.current).toBe(before)
  }
  editor.edit(changeVoices(at, 0, 1, 2, 'copy'))
  const copy = reopen(editor)
  for (const voice of [0, 2]) {
    const from = head(copy, { voice }), to = head(copy, { voice, bar: 1 })
    expect(from.tieDestination).toBe(to)
    expect(to.tieOrigin).toBe(from)
  }
  copy.edit(tieForward({ ...at, voice: 2 }))
  expect(head(copy, { voice: 2 }).isTieOrigin).toBe(false)
  expect(head(copy).isTieOrigin).toBe(true)
})

it('rolls back a new middle attack that would capture an existing tie across an empty voice slot', () => {
  const editor = guitar(':1 0.1 | 2.1 | 0.1')
  for (const bar of [0, 2]) {
    editor.edit(editBeat({ ...at, bar }, 'voice', { duration: 'Whole' }))
    editor.edit(editPitch({ ...at, bar, voice: 1 }, 'add', { string: 1, fret: 0 }))
  }
  editor.edit((tree, score) => {
    for (const bar of [0, 2]) {
      const { head } = gpPlace(tree, score, { ...at, bar, voice: 1 }, 'note')
      const tie = child(head, 'Tie')
      tie.setAttribute('origin', String(bar === 0))
      tie.setAttribute('destination', String(bar === 2))
    }
  })
  const origin = head(editor, { voice: 1 })
  expect(head(editor, { bar: 2, voice: 1 }).tieOrigin).toBe(origin)
  const old = editor.current
  expect(() => editor.edit(changeVoices(at, 1, 1, 1, 'copy'))).toThrow()
  expect(editor.current).toBe(old)
  expect(head(editor, { bar: 2, voice: 1 }).tieOrigin).toBe(origin)
})

it('applies each mark to the indicated TAB strings and voices, even when other bars share the beats', () => {
  const editor = guitar(':2 (0.1 0.6) (2.1 2.6) | :1 3.1')
  editor.edit(editBeat(at, 'voice', { duration: 'Whole' }))
  editor.edit(editPitch({ ...at, voice: 1 }, 'add', { string: 1, fret: 5 }))
  editor.edit(editMeasure(0, 'duplicate'))
  editor.edit(changeStrings(at, 1, 1, ringing))
  const notes = (archive, bar, string) => stave(archive).bars[bar].voices[0].beats
    .map(beat => beat.notes.find(note => note.string === string))
  expect(notes(editor, 1, 6).every(n => n.isLetRing)).toBe(true)
  expect(notes(editor, 0, 6).some(n => n.isLetRing)).toBe(false)
  expect(head(editor, { voice: 1, bar: 1 }).isLetRing).toBe(false)
  editor.edit(changeStrings(at, 0, 1, { ...ringing, strings: [6], mark: 'palmMute', allVoices: true }))
  editor.edit(changeStrings(at, 1, 1, { ...ringing, allVoices: true }))
  const copy = reopen(editor)
  for (const bar of [0, 1]) {
    expect(notes(copy, bar, 1).every(n => n.isPalmMute && !n.isLetRing)).toBe(true)
    expect(notes(copy, bar, 6).some(n => n.isPalmMute)).toBe(false)
  }
  expect(head(copy, { voice: 1 }).isLetRing).toBe(false)
  expect(head(copy, { voice: 1, bar: 1 }).isLetRing).toBe(true)
  expect(head(copy, { bar: 2 }).isLetRing).toBe(false)
  copy.edit(changeStrings(at, 1, 1, { ...ringing, enabled: false }))
  expect(notes(copy, 1, 6).some(n => n.isLetRing)).toBe(false)
  expect(head(copy, { voice: 1, bar: 1 }).isLetRing).toBe(true)
  copy.undo()
  expect(notes(copy, 1, 6).every(n => n.isLetRing)).toBe(true)
  copy.redo()
  expect(notes(copy, 1, 6).some(n => n.isLetRing)).toBe(false)
})

it('rejects invalid or empty requests without changing the archive or its history', () => {
  const editor = guitar(':1 0.1')
  const before = editor.current
  for (const change of [
    changeVoices(at, 0, 1, 1, 'move'), changeVoices(at, 0, 0, 0, 'copy'),
    changeVoices(at, 0, 0, 4, 'swap'), changeVoices(at, 0, 0, 1, 'replace'),
    changeVoices({ ...at, voice: 2 }, 0, 0, 1, 'copy'),
    ...[{ strings: [] }, { strings: [1, 7] }, { strings: [2] }, { mark: 'ghost' },
      { enabled: false }, { enabled: 1 }, { allVoices: null }].map(patch =>
      changeStrings(at, 0, 0, { ...ringing, ...patch })),
  ]) {
    expect(() => editor.edit(change)).toThrow()
    expect(editor.current).toBe(before)
    expect(editor.canUndo).toBe(false)
  }
  const drums = open('\\instrument percussion :1 38')
  expect(() => drums.edit(changeStrings(at, 0, 0, ringing))).toThrow()
  expect(drums.dirty).toBe(false)
})
