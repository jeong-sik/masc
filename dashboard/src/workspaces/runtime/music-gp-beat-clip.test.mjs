// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { copyBeats, cutBeats, maxBeatCopies, pasteBeats, pasteVoiceParts } from '../../../../tools/alphatex/studio-web/gp-beat-clip.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setBeatText } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'
import { retuneStaff } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'
import { child, field, gpPlace, one, property, setProperty, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { quarterLength } from '../../../../tools/alphatex/studio-web/musicxml-note.mjs'

const deps = { engine, zip }
const open = source => openGpArchive(source, deps)
const guitar = body => open('\\track "Guitar" \\instrument 25 ' + body)
const reopen = archive => open(archive.current.bytes)
const at = (beat = 0, bar = 0, track = 0, voice = 0) => ({ track, staff: 0, voice, bar, beat, note: 0 })
const beats = (archive, { track, staff, bar, voice } = at()) =>
  archive.current.score.tracks[track].staves[staff].bars[bar].voices[voice].beats
const pitches = (archive, pos) => beats(archive, pos).map(b => b.notes.map(n => n.realValue))
const played = (archive, track) => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
  .filter(n => n.track === track).map(n => n.pitch).sort((a, b) => a - b)
const replace = { mode: 'replace' }

it('checks two voices in the same measure together and refuses overlapping or incomplete edits', () => {
  const treble = guitar(':2 0.1 r'), bass = guitar(':1 0.6')
  const target = guitar(':1 r | :1 0.2')
  const before = target.current
  const first = { block: copyBeats(treble.current, at(), at(1)), pos: at() }
  const third = { block: copyBeats(bass.current, at(), at()), pos: at(0, 0, 0, 2) }
  expect(() => target.edit(pasteVoiceParts([first, first]))).toThrow()
  expect(() => target.edit(pasteVoiceParts([first, { ...third, pos: at(0, 2) }]))).toThrow()
  expect(target.current).toBe(before)
  expect(target.canUndo).toBe(false)
  const accept = target.prepare(pasteVoiceParts([first, third]))
  expect(target.current).toBe(before)
  accept()
  const reopened = reopen(target)
  expect(pitches(reopened)).toEqual([[64], []])
  expect(pitches(reopened, third.pos)).toEqual([[40]])
  expect(pitches(reopened, at(0, 1))).toEqual([[59]])
  expect(played(reopened, 0)).toEqual([40, 59, 64])
  target.undo()
  expect(target.current.bytes).toEqual(before.bytes)
  expect(target.canUndo).toBe(false)
})

it('cuts a cross-bar passage to equal rests, then repeats the original attacks over existing beats', () => {
  const archive = guitar(':4 0.1 (0.1 0.2) | :8 1.1 r r r \\track "Other" \\instrument 25 :4 0.6 | 2.6')
  const second = at(0, 0, 0, 1)
  archive.edit(editBeat(at(), 'voice', { duration: 'Half' }))
  archive.edit(editPitch(second, 'add', { string: 5, fret: 1 }))
  archive.edit(setBeatText(at(1), 'soft', '음'))
  archive.edit(setMark(at(0, 1), 'PalmMuted', true))
  const clip = copyBeats(archive.current, at(1), at(0, 1))
  expect(clip.length).toBe(2)
  expect(Object.isFrozen(clip)).toBe(true)
  archive.edit(cutBeats(at(1), at(0, 1)))
  const cut = reopen(archive)
  expect(pitches(cut)).toEqual([[64], []])
  expect(beats(cut)[1]).toMatchObject({ duration: 4, isRest: true })
  expect(beats(cut, at(0, 1))[0]).toMatchObject({ duration: 8, isRest: true })
  expect(pitches(cut, second)).toEqual([[46]])
  expect(played(cut, 1)).toEqual([40, 42])
  archive.undo()
  expect(beats(archive)[1].lyrics).toEqual(['음'])
  archive.redo()
  archive.edit(pasteBeats(clip, at(1), { mode: 'replace', times: 2 }))
  const pasted = reopen(archive)
  expect(pitches(pasted)).toEqual([[64], [64, 59]])
  expect(pitches(pasted, at(0, 1))).toEqual([[65], [64, 59], [65], []])
  expect(beats(pasted, at(0, 1))[1]).toMatchObject({ text: 'soft', lyrics: ['음'] })
  expect(beats(pasted, at(0, 1))[2].notes[0].isPalmMute).toBe(true)
  expect(pitches(pasted, second)).toEqual([[46]])
  expect(played(pasted, 1)).toEqual([40, 42])
  archive.undo()
  expect(pitches(archive)).toEqual(pitches(cut))
})

it('keeps copied ties inside each repeat and detaches later edits from equal GPIF IDs', () => {
  const source = guitar(':8 0.1 0.1')
  source.edit(tieForward(at()))
  const clip = copyBeats(source.current, at(), at(1))
  source.undo()
  source.edit(editPitch(at(), 'move', { string: 1, fret: 7 }))
  const dest = guitar(':4 1.2 2.2')
  dest.edit(pasteBeats(clip, at(1), { mode: 'insert', times: 2 }))
  const result = reopen(dest)
  expect(pitches(result)).toEqual([[60], [64], [64], [64], [64], [61]])
  for (const i of [1, 3]) {
    const from = beats(result)[i].notes[0], to = beats(result)[i + 1].notes[0]
    expect(from.tieDestination).toBe(to)
    expect(to.tieOrigin).toBe(from)
    expect(to.isTieOrigin).toBe(false)
  }
  expect(played(result, 0)).toEqual([60, 61, 64, 64])
  result.edit(setBeatText(at(1), 'one', '가'))
  expect(beats(reopen(result))[3].text).toBeFalsy()
  expect(pitches(source)).toEqual([[71], [64]])
})

it('retains exact tuplets and dotted durations when inserting just the rhythm', () => {
  const source = guitar(':8 0.1{tu 3 2}*3 r')
  source.edit(editBeat(at(3), 'rhythm', { duration: 'Quarter', dots: 1 }))
  const clip = copyBeats(source.current, at(), at(3))
  const target = guitar(':4 0.1')
  target.edit(pasteBeats(clip, at(), { mode: 'rhythm' }))
  const result = reopen(target)
  expect(pitches(result)).toEqual([[], [], [], [], [64]])
  expect(beats(result).map(quarterLength)).toEqual([[1, 3], [1, 3], [1, 3], [3, 2], [1, 1]])
})

it('joins equal piano keys even when no string is assigned, without tying a guitar unison across strings', () => {
  const keys = open('\\staff {score} \\tuning piano \\instrument 0 :4 c4 c4 r r')
  keys.edit(tieForward(at()))
  const saved = reopen(keys)
  expect(played(saved, 0)).toEqual([60])
  expect(beats(saved)[0].notes[0].tieDestination === beats(saved)[1].notes[0]).toBe(true)
  keys.undo()
  expect(played(keys, 0)).toEqual([60, 60])
  const strings = guitar(':4 0.1 5.2 r r')
  expect(() => strings.edit(tieForward(at()))).toThrow(/같은 높이와 줄/)
  expect(strings.canUndo).toBe(false)
})

it('maps chords by real pitch through a piano, a capo and a different tuning', () => {
  const archive = guitar(':4 (0.1 0.2) r')
  const strings = copyBeats(archive.current, at(), at())
  archive.edit(addTrack({ kind: 'piano' }, deps))
  const piano = at(0, 0, 1)
  archive.edit(pasteBeats(strings, piano))
  const other = reopen(archive)
  expect(played(other, 1)).toEqual([59, 64])
  expect(beats(other, piano)[0].notes.every(n => n.isPiano)).toBe(true)
  const keys = copyBeats(other.current, piano, piano)
  const target = guitar(':4 r r')
  target.edit(retuneStaff(at(), { tuning: [62, 57, 53, 48, 43, 38], capo: 1, keep: 'pitch' }))
  target.edit(pasteBeats(keys, at(), replace))
  target.edit(pasteBeats(strings, at(1), replace))
  const result = reopen(target)
  expect(played(result, 0)).toEqual([59, 59, 64, 64])
  for (const chord of beats(result)) {
    expect(new Set(chord.notes.map(note => note.string)).size).toBe(2)
    expect(chord.notes.every(note => note.fret >= 0)).toBe(true)
  }
})

it('preserves a written flat while changing the display octave between guitar and piano', () => {
  const source = guitar(':4 2.1')
  source.edit((tree, score) => {
    const { head } = gpPlace(tree, score, at(), 'note')
    const pitch = one(property(head, 'TransposedPitch'), 'Pitch')
    field(pitch, 'Step', 'G')
    field(pitch, 'Accidental', 'b')
  })
  const keys = at(0, 0, 1), clip = copyBeats(source.current, at(), at())
  source.edit(addTrack({ kind: 'keyboard' }, deps))
  source.edit(pasteBeats(clip, keys))
  const copy = reopen(source)
  const { head } = gpPlace(copy.current.tree, copy.current.score, keys)
  const pitch = one(property(head, 'TransposedPitch'), 'Pitch')
  const note = beats(copy, keys)[0].notes[0]
  expect(note.realValue).toBe(66)
  expect(note.accidentalMode).toBe(engine.model.NoteAccidentalMode.ForceFlat)
  expect(textOf(pitch, 'Step')).toBe('G')
  expect(Number(textOf(pitch, 'Octave'))).toBe(Math.floor(note.displayValueWithoutBend / 12))
})

it('keeps a drum hit between matching kits and pastes only rests between pitched and drum staves', () => {
  const archive = guitar(':8 0.1 r')
  archive.edit(addTrack({ kind: 'drums' }, deps))
  const drum = at(0, 0, 1)
  const articulation = archive.current.score.tracks[1].percussionArticulations.findIndex(t => t.outputMidiNumber === 38)
  archive.edit(editBeat(drum, 'insert', { duration: 'Quarter' }))
  archive.edit(editPitch(drum, 'add', { articulation }))
  const hit = copyBeats(archive.current, drum, drum), note = copyBeats(archive.current, at(), at())
  archive.edit(pasteBeats(hit, drum))
  expect(played(reopen(archive), 1)).toEqual([38, 38])
  archive.edit(pasteBeats(note, drum, replace))
  archive.edit(pasteBeats(hit, at(), replace))
  const result = reopen(archive)
  expect(beats(result, drum)[0]).toMatchObject({ duration: 8, isRest: true })
  expect(beats(result)[0]).toMatchObject({ duration: 4, isRest: true })
  expect(played(result, 1)).toEqual([38])
})

it('rejects split connections, forged clips and out-of-range edits without consuming redo', () => {
  const archive = guitar(':4 0.1 0.1 r')
  archive.edit(tieForward(at()))
  const all = copyBeats(archive.current, at(), at(1)), single = copyBeats(archive.current, at(2), at(2))
  archive.edit(cutBeats(at(), at(1)))
  archive.undo()
  const before = archive.current
  expect(() => copyBeats(before, at(), at())).toThrow(/붙임줄/)
  expect(() => copyBeats(before, at(), at(0, 0, 0, 1))).toThrow(/성부/)
  expect(() => copyBeats(before, at(), 0)).toThrow()
  for (const change of [cutBeats(at(1), at(1)), pasteBeats(single, at(1)), pasteBeats(single, at(), replace),
    pasteBeats(all, at(2), replace), pasteBeats({ ...all }, at()), pasteBeats(single, at(3)),
    pasteBeats(single, at(), { mode: 'unknown' }), pasteBeats(single, at(), { times: 0 }),
    pasteBeats(single, at(), { times: maxBeatCopies + 1 }), pasteBeats(single, at(), { times: 1.5 })])
    expect(() => archive.edit(change)).toThrow()
  expect(archive.current).toBe(before)
  expect(archive.canRedo).toBe(true)
})

it('spells out a full rest when inserting notes or pasting the rest between different meters', () => {
  const source = guitar('\\ts 5 8 :1 r')
  const other = guitar(':4 0.1')
  source.edit(setBeatText(at(), 'look', ''))
  const clip = copyBeats(source.current, at(), at())
  const original = source.current.id
  source.edit(pasteBeats(copyBeats(other.current, at(), at()), at()))
  const copy = reopen(source)
  expect(beats(copy).map(quarterLength)).toEqual([[1, 1], [2, 1], [1, 2]])
  expect(beats(copy).map(b => b.text || '')).toEqual(['', 'look', ''])
  expect(played(copy, 0)).toEqual([64])
  source.undo()
  expect(source.current.id).toBe(original)
  expect(beats(source)[0].isFullBarRest).toBe(true)
  other.edit(pasteBeats(clip, at()))
  const pasted = beats(reopen(other))
  expect(pasted.map(quarterLength)).toEqual([[2, 1], [1, 2], [1, 1]])
  expect(pasted[0].text).toBe('look')
  expect(pasted[2].playbackStart).toBe(pasted[0].playbackDuration + pasted[1].playbackDuration)
})

it('preserves a lone rest when the receiving meter would reinterpret its duration', () => {
  const full = guitar(':1 r'), short = guitar('\\ts 3 4 :1 r')
  const shortClip = copyBeats(short.current, at(), at())
  short.edit(pasteBeats(copyBeats(full.current, at(), at()), at(), replace))
  expect(beats(reopen(short)).map(quarterLength)).toEqual([[2, 1], [2, 1]])
  full.edit(pasteBeats(shortClip, at(), replace))
  expect(beats(reopen(full)).map(quarterLength)).toEqual([[3, 1]])
})

it('refuses a dangling diagram or a pitch outside the guitar', () => {
  const archive = guitar(':4 0.1')
  archive.edit((tree, score) => { field(gpPlace(tree, score, at(), 'beat').pulse, 'Chord', 'local') })
  expect(() => copyBeats(archive.current, at(), at())).toThrow(/코드/)
  const low = guitar(':4 r')
  low.edit(addTrack({ kind: 'keyboard' }, deps))
  const pos = at(0, 0, 1)
  low.edit(editBeat(pos, 'insert', { duration: 'Half' }))
  low.edit(editPitch(pos, 'add', { midi: 24 }))
  const before = low.current
  expect(() => low.edit(pasteBeats(copyBeats(low.current, pos, pos), at(), replace))).toThrow(/운지/)
  expect(low.current).toBe(before)
})

it.each([['SlideOut', '1', 'slideTarget'], ['HopoOrigin', true, 'hammerPullDestination']])(
  'requires both ends of a %s and keeps them on one new string after a tuning change', (key, mark, link) => {
    const source = guitar(':8 0.1 2.1')
    source.edit(setMark(at(), key, mark))
    expect(() => copyBeats(source.current, at(), at())).toThrow()
    expect(() => source.edit(cutBeats(at(1), at(1)))).toThrow()
    const clip = copyBeats(source.current, at(), at(1))
    const target = guitar(':4 r r')
    target.edit(retuneStaff(at(), { tuning: [67, 59, 55, 50, 45, 40], capo: 0, keep: 'pitch' }))
    target.edit(pasteBeats(clip, at(), replace))
    const [first, second] = beats(reopen(target)).map(beat => beat.notes[0])
    expect([first.realValue, second.realValue]).toEqual([64, 66])
    expect(first[link]).toBe(second)
    expect(first.string).toBe(second.string)
    expect(first.string).not.toBe(beats(source)[0].notes[0].string)
  })

it('can fill a vacant third voice without occupying the second voice or moving a shared beat', () => {
  const archive = guitar(':8 1.1 | 3.1')
  archive.edit(editBeat(at(), 'duplicate'))
  const third = at(0, 1, 0, 2)
  const clip = copyBeats(archive.current, at(), at(1))
  archive.edit(pasteBeats(clip, third))
  archive.edit(editPitch(third, 'move', { string: 1, fret: 4 }))
  const copy = reopen(archive)
  expect(pitches(copy, third)).toEqual([[68], [65]])
  expect(pitches(copy)).toEqual([[65], [65]])
  expect(pitches(copy, at(0, 1))).toEqual([[67]])
  const bars = copy.current.score.tracks[0].staves[0].bars
  expect(bars.every(b => b.voices.length === 3 && b.voices[1].isEmpty)).toBe(true)
  expect(bars[0].voices[2].isEmpty).toBe(true)
})

it('rejects an unresolved slide and a replacement over a file-local reference', () => {
  const source = guitar(':4 3.1')
  const clip = copyBeats(source.current, at(), at())
  source.edit(setMark(at(), 'SlideOut', '1'))
  expect(() => copyBeats(source.current, at(), at())).toThrow(/연결/)
  const archive = guitar(':4 0.1')
  archive.edit((tree, score) => {
    const { pulse } = gpPlace(tree, score, at(), 'beat')
    field(pulse, 'LocalDiagram', '').setAttribute('ref', '12')
  })
  const before = archive.current
  expect(() => archive.edit(pasteBeats(clip, at(), replace))).toThrow(/기호/)
  expect(archive.current).toBe(before)
})

it('checks the expanded passage against the decoding limit before editing the score', () => {
  const source = guitar(':8 0.1')
  const clip = copyBeats(source.current, at(), at())
  const archive = guitar(':4 r'), before = archive.current
  class SmallSettings extends engine.Settings {
    constructor() {
      super()
      this.importer.maxDecodingBufferSize = 1
    }
  }
  const paste = pasteBeats(clip, at(), { times: maxBeatCopies })
  expect(() => archive.edit((tree, score, views, id) =>
    paste(tree, score, views, id, { ...engine, Settings: SmallSettings }))).toThrow(/한도/)
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
})

it('protects the original of a simile, later fermatas and a rhythm the GP reader cannot express', () => {
  const archive = guitar(':4 0.1 | :1 r | :4 1.1 2.1 | :4 3.1')
  archive.edit((tree, score) => {
    field(gpPlace(tree, score, at(0, 1), 'bar').measure, 'SimileMark', 'Simple')
    const fermata = child(child(tree.masters[2], 'Fermatas'), 'Fermata')
    field(fermata, 'Type', 'Medium')
    field(fermata, 'Length', 1)
    field(fermata, 'Offset', '1/1')
    const { rhythm } = gpPlace(tree, score, at(0, 3), 'rhythm')
    const extra = child(rhythm, 'SecondaryTuplet')
    extra.setAttribute('num', '3')
    extra.setAttribute('den', '2')
  })
  const before = archive.current
  const clip = copyBeats(before, at(), at())
  expect(() => archive.edit(cutBeats(at(), at()))).toThrow(/반복/)
  expect(() => archive.edit(pasteBeats(clip, at(), replace))).toThrow(/반복/)
  expect(() => archive.edit(pasteBeats(clip, at(0, 2)))).toThrow(/늘임표/)
  expect(() => copyBeats(before, at(0, 3), at(0, 3))).toThrow(/잇단음표/)
  expect(archive.current).toBe(before)
})

it('discards a candidate when the GP round trip changed a note on an untouched track', () => {
  const archive = guitar(':4 0.1 r \\track "Other" \\instrument 25 :4 0.2 r')
  const before = archive.current
  const paste = pasteBeats(copyBeats(before, at(), at()), at(1), replace)
  let checked = false
  expect(() => archive.edit((tree, score, ...context) => {
    const verify = paste(tree, score, ...context)
    const { head } = gpPlace(tree, score, at(0, 0, 1), 'note')
    setProperty(head, 'Fret', 'Fret', 8)
    return next => {
      checked = true
      verify(next)
    }
  })).toThrow()
  expect(checked).toBe(true)
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
})
