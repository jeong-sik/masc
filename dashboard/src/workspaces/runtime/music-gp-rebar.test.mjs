// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as q } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenCapacity } from '../../../../tools/alphatex/studio-web/gp-capacity.mjs'
import { harmonyOf } from '../../../../tools/alphatex/studio-web/gp-harmony-edit.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editMix } from '../../../../tools/alphatex/studio-web/gp-mix-edit.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { rebarVoice } from '../../../../tools/alphatex/studio-web/gp-rebar.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { child, field, gpPlace, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { quarterLength } from '../../../../tools/alphatex/studio-web/musicxml-note.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open(String.raw`\track "Lead" \instrument 25 ` + body)
const reopen = archive => open(archive.current.bytes)
const beats = (archive, bar, voice = 0) => archive.current.score.tracks[0].staves[0].bars[bar].voices[voice].beats
const status = (archive, bar, voice = 0) => writtenCapacity(archive.current.score, { ...at, voice, bar }).status
const played = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
  .map(n => [n.track, n.start, n.pitch, n.duration]).sort(([a, b, c], [x, y, z]) => a - x || b - y || c - z)

it('splits a chord across a meter change while retaining both sounding durations and one lyric', () => {
  const archive = guitar(String.raw`\ts 3 4 :2 r (0.1 0.2) | \ts 5 8 :4 r`)
  archive.edit(setBeatText({ ...at, beat: 1 }, 'soft', '아'))
  archive.edit(rebarVoice(at, 0, 1))
  const copy = reopen(archive)
  expect([status(copy, 0), status(copy, 1)]).toEqual(['full', 'full'])
  const start = beats(copy, 0)[1], [end, rest, tail] = beats(copy, 1)
  expect(start).toMatchObject({ duration: 4, text: 'soft', lyrics: ['아'] })
  expect(end.text).toBeFalsy()
  expect(end.lyrics?.length ?? 0).toBe(0)
  for (const [i, head] of start.notes.entries()) {
    expect(head.tieDestination).toBe(end.notes[i])
    expect(end.notes[i].tieOrigin).toBe(head)
    expect(end.notes[i]).toMatchObject({ string: head.string, fret: head.fret })
  }
  expect(rest).toMatchObject({ isRest: true, duration: 4 })
  expect(tail).toMatchObject({ isRest: true, duration: 8 })
  expect(played(copy)).toEqual([[0, 2 * q, 59, 2 * q], [0, 2 * q, 64, 2 * q]])
  archive.undo()
  expect([status(archive, 0), status(archive, 1)]).toEqual(['over', 'under'])
  expect(beats(archive, 0)[1].notes[0].isTieOrigin).toBe(false)
  archive.redo()
  expect(played(reopen(archive))).toEqual(played(copy))
})

it('counts an explicit whole rest by its original meter and compacts later notes into earlier gaps', () => {
  const archive = guitar(String.raw`\ts 5 8 :8 r | \ts 3 4 :1 r | :4 0.1`)
  archive.edit(rebarVoice(at, 0, 2))
  const copy = reopen(archive)
  expect(beats(copy, 0).map(quarterLength)).toEqual([[1, 2], [2, 1]])
  expect(beats(copy, 1).map(quarterLength)).toEqual([[1, 1], [1, 1], [1, 1]])
  expect(beats(copy, 2)).toMatchObject([{ isFullBarRest: true }])
  expect(played(copy)).toEqual([[0, 7 * q / 2, 64, q]])
})

it('adds all required measures to every part but only extends the selected note', () => {
  const archive = guitar(String.raw`\ts 1 4 :1 0.1 \track "Other" \instrument 25 :4 0.2`)
  const point = { track: 1, bar: 0, position: 0, kind: 'pan', value: 32, linear: false }
  archive.edit(editMix(null, point))
  archive.setHarmony({ first: 0, last: 0 }, { tonic: 'C', scale: 'major', chord: 'C' })
  const original = archive.current
  archive.edit(rebarVoice(at, 0, 0))
  const copy = reopen(archive)
  expect(copy.current.mix).toEqual([point])
  expect([...harmonyOf(archive.current.tree).keys()]).toEqual([0])
  expect(copy.current.score.tracks.map(t => t.staves[0].bars.length)).toEqual([4, 4])
  expect(copy.current.score.tracks[1].staves[0].bars.slice(1).every(b => b.isEmpty)).toBe(true)
  expect(played(copy)).toEqual([[0, 0, 64, 4 * q], [1, 0, 59, q]])
  archive.undo()
  expect(archive.current.id).toBe(original.id)
  expect(archive.current.score.masterBars).toHaveLength(1)
  archive.redo()
  expect(played(archive)).toEqual(played(copy))
})

it('retains a prior tie through an additional split without reattacking the note', () => {
  const archive = guitar(String.raw`\ts 3 4 :2 0.1 0.1`)
  archive.edit(tieForward(at))
  archive.edit(rebarVoice(at, 0, 0))
  const copy = reopen(archive)
  const middle = beats(copy, 0)[1].notes[0]
  expect(middle.tieOrigin).toBe(beats(copy, 0)[0].notes[0])
  expect(middle.tieDestination).toBe(beats(copy, 1)[0].notes[0])
  expect(played(copy)).toEqual([[0, 0, 64, 4 * q]])
})

it('ties a piano note both within a 5/8 measure and across its barline', () => {
  const archive = open(String.raw`\staff {score} \tuning piano \instrument 0 \ts 5 8 :1 c4`)
  const pitch = beats(archive, 0)[0].notes[0].realValue
  archive.edit(rebarVoice(at, 0, 0))
  const copy = reopen(archive)
  expect(beats(copy, 0).map(quarterLength)).toEqual([[2, 1], [1, 2]])
  expect(beats(copy, 1).map(quarterLength)).toEqual([[3, 2], [1, 1]])
  const middle = beats(copy, 0)[1].notes[0]
  expect(middle.isPiano).toBe(true)
  expect(middle.tieOrigin).toBe(beats(copy, 0)[0].notes[0])
  expect(middle.tieDestination).toBe(beats(copy, 1)[0].notes[0])
  expect(played(copy)).toEqual([[0, 0, pitch, 4 * q]])
})

it('balances septuplets by exact fractions and completes a mixed tuplet remainder', () => {
  const archive = guitar(String.raw`\ts 1 4 :8 0.1{tu 7 4}*7`)
  archive.edit(editMeasure(0, 'insert'))
  archive.edit(rebarVoice(at, 0, 1))
  const copy = reopen(archive)
  expect([status(copy, 0), status(copy, 1)]).toEqual(['full', 'full'])
  const first = beats(copy, 0), second = beats(copy, 1)
  expect(quarterLength(first.at(-1))).toEqual([1, 7])
  expect(quarterLength(second[0])).toEqual([1, 7])
  expect(first.at(-1).notes[0].tieDestination).toBe(second[0].notes[0])
  expect(played(copy)).toHaveLength(7)
  const incomplete = guitar(String.raw`\ts 1 4 :8 0.1{tu 3 2} 0.1{tu 5 4}`)
  incomplete.edit(rebarVoice(at, 0, 0))
  expect(status(reopen(incomplete), 0)).toBe('full')
  expect(played(incomplete)).toHaveLength(2)
})

function sparseVoice(first) {
  const archive = guitar(String.raw`\ts 2 4 :2 0.1 | :2 0.1 | :2 0.1`)
  for (const bar of [0, 2]) {
    archive.edit(editBeat({ ...at, bar }, 'voice', bar ? { duration: 'Half' } : first))
    archive.edit(editPitch({ ...at, bar, voice: 1 }, 'add', { string: 3, fret: bar }))
  }
  return archive
}

it('keeps an unwritten voice between complete measures without creating a new revision', () => {
  const archive = sparseVoice({ duration: 'Half' })
  const before = archive.current
  expect(() => archive.edit(rebarVoice({ ...at, voice: 1 }, 0, 2))).toThrow(/이미 마디마다/)
  expect(archive.current).toBe(before)
  expect(beats(reopen(archive), 1, 1)[0].isEmpty).toBe(true)
})

it.each([
  [{ duration: 'Quarter' }, q, true],
  [{ duration: 'Half', dots: 1 }, 3 * q, false],
])('keeps the next attack aligned after a vacant voice when correcting %j', (duration, held, vacant) => {
  const archive = sparseVoice(duration)
  const before = archive.current.id
  archive.edit(rebarVoice({ ...at, voice: 1 }, 0, 2))
  const copy = reopen(archive)
  expect(beats(copy, 1, 1)[0].isEmpty).toBe(vacant)
  expect(played(copy).filter(row => row[2] !== 64)).toEqual([[0, 0, 55, held], [0, 4 * q, 57, 2 * q]])
  expect(played(copy).filter(row => row[2] === 64).map(row => row[1])).toEqual([0, 2 * q, 4 * q])
  archive.undo()
  expect(archive.current.id).toBe(before)
  expect(beats(archive, 1, 1)[0].isEmpty).toBe(true)
})

it('materializes the chosen empty voice slot without changing another voice or track', () => {
  const archive = guitar(String.raw`\ts 2 4 :4 0.1 r | :4 0.1 r \track "Other" \instrument 25 :4 0.2 r | :4 0.2 r`)
  const other = { ...at, voice: 1 }
  archive.edit(editBeat(at, 'voice', { duration: 'Half', dots: 1 }))
  archive.edit(editPitch(other, 'add', { string: 3, fret: 0 }))
  const unaffected = played(archive).filter(row => row[2] !== 55)
  archive.edit(rebarVoice(other, 0, 1))
  const copy = reopen(archive)
  expect(played(copy).filter(row => row[2] !== 55)).toEqual(unaffected)
  expect(played(copy).filter(row => row[2] === 55)).toEqual([[0, 0, 55, 3 * q]])
  expect(beats(copy, 1, 1)).toMatchObject([{ duration: 4 }, { duration: 4, isRest: true }])
  archive.undo()
  expect(beats(archive, 1, 1)[0].isEmpty).toBe(true)
})

it('leaves a shared source rhythm and note alone when splitting only their duplicate', () => {
  const archive = guitar(String.raw`\ts 3 4 :1 0.1`)
  archive.edit(editMeasure(0, 'duplicate'))
  archive.edit(rebarVoice(at, 1, 1))
  const copy = reopen(archive)
  expect(beats(copy, 0)).toMatchObject([{ duration: 1, notes: [{ isTieOrigin: false }] }])
  expect(beats(copy, 1)).toMatchObject([{ duration: 2, dots: 1, notes: [{ isTieOrigin: true }] }])
  expect(beats(copy, 2)[0].notes[0].tieOrigin).toBe(beats(copy, 1)[0].notes[0])
})

it('rejects a mid-score overflow, an unsupported split and a disconnected tie without consuming redo', () => {
  const archive = guitar(String.raw`\ts 3 4 :1 0.1 | :4 0.1`)
  archive.edit(tieForward(at))
  const tied = archive.current
  expect(() => archive.edit(rebarVoice(at, 1, 1))).toThrow()
  expect(archive.current).toBe(tied)
  archive.undo()
  const original = archive.current
  expect(() => archive.edit(rebarVoice(at, 0, 0))).toThrow()
  expect(archive.current).toBe(original)
  expect(archive.canUndo).toBe(false)
  expect(archive.canRedo).toBe(true)
  archive.redo()
  expect(beats(archive, 1)[0].notes[0].isTieDestination).toBe(true)

  const marked = guitar(String.raw`\ts 3 4 :1 0.1`)
  marked.edit(setMark(at, 'PalmMuted', true))
  const before = marked.current
  expect(() => marked.edit(rebarVoice(at, 0, 0))).toThrow()
  expect(marked.current).toBe(before)
  expect(beats(reopen(marked), 0)[0].notes[0].isPalmMute).toBe(true)
})

it('does not cross repeats, flatten pickups, round an unwritable gap or silently change the interval', () => {
  const repeat = guitar(String.raw`\ts 3 4 :4 0.1 | :4 0.1 | :4 r`)
  repeat.edit(setMeasure(at, { start: true }))
  repeat.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  const before = repeat.current
  expect(() => repeat.edit(rebarVoice(at, 0, 2))).toThrow()
  for (const [first, last] of [[-1, 1], [0, 3], [1, 0], [0, 0.5]])
    expect(() => repeat.edit(rebarVoice(at, first, last))).toThrow()
  expect(() => repeat.edit(rebarVoice({ ...at, voice: 4 }, 0, 0))).toThrow()
  expect(repeat.current).toBe(before)
  const pickup = guitar(String.raw`\ac :4 0.1 | :4 0.1`)
  const starting = pickup.current
  expect(() => pickup.edit(rebarVoice(at, 0, 0))).toThrow(/못갖춘마디/)
  expect(pickup.current).toBe(starting)
  pickup.edit(rebarVoice(at, 0, 1))
  const changed = reopen(pickup)
  expect([status(changed, 0), status(changed, 1)]).toEqual(['pickup', 'full'])
  expect(beats(changed, 0)).toHaveLength(1)
  expect(played(changed)).toEqual([[0, 0, 64, q], [0, q, 64, q]])
  pickup.undo()
  expect(pickup.current.bytes).toEqual(starting.bytes)
  expect(pickup.current.id).toBe(starting.id)
  const tiny = guitar(':4 0.1')
  tiny.edit(setMeasure(at, { numerator: 1, denominator: 64 }))
  tiny.edit(editBeat(at, 'rhythm', { duration: '128th', dots: 2 }))
  const exact = tiny.current
  expect(() => tiny.edit(rebarVoice(at, 0, 0))).toThrow()
  expect(tiny.current).toBe(exact)
})

it('vetoes the draft if reopening changes the split pitch', () => {
  const archive = guitar(String.raw`\ts 3 4 :1 0.1`)
  const before = archive.current
  let checked = false
  expect(() => archive.edit((tree, score, ...context) => {
    const verify = rebarVoice(at, 0, 0)(tree, score, ...context)
    const { head } = gpPlace(tree, score, at, 'note')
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

it('refuses to move a beat with a rhythm the reader cannot fully represent', () => {
  const archive = guitar(':4 r | :4 0.1')
  archive.edit((tree, score) => {
    const { rhythm } = gpPlace(tree, score, { ...at, bar: 1 }, 'rhythm')
    const extra = child(rhythm, 'SecondaryTuplet')
    extra.setAttribute('num', '3')
    extra.setAttribute('den', '2')
  })
  const before = archive.current
  expect(() => archive.edit(rebarVoice(at, 0, 1))).toThrow()
  expect(archive.current).toBe(before)
  expect(played(archive)).toEqual([[0, 4 * q, 64, q]])
})

it('protects a double repeat that refers back to the last selected bar', () => {
  const archive = guitar(':4 0.1 | :4 0.1 | :1 r | :1 r')
  archive.edit((tree, score) => {
    for (const [bar, tag] of [[2, 'FirstOfDouble'], [3, 'SecondOfDouble']]) {
      const { measure } = gpPlace(tree, score, { ...at, bar }, 'bar')
      field(measure, 'SimileMark', tag)
    }
  })
  const before = archive.current
  expect(() => archive.edit(rebarVoice(at, 0, 0))).toThrow()
  expect(archive.current).toBe(before)
  expect(status(archive, 0)).toBe('under')
})

for (const type of ['BeforeBeat', 'OnBeat']) {
  it('moves a ' + type + ' group to the next measure with its principal and no extra metrical time', () => {
    const archive = guitar(String.raw`\ts 2 4 :4 0.6 0.5 1.1 2.1 3.1 | :4 r`)
    const reference = guitar(String.raw`\ts 2 4 :4 0.6 0.5 | :4 1.1 2.1 3.1 r`)
    for (const beat of [0, 1]) {
      archive.edit(setMark({ ...at, beat: beat + 2 }, 'GraceNotes', type))
      reference.edit(setMark({ ...at, bar: 1, beat }, 'GraceNotes', type))
    }
    const before = archive.current.bytes.slice()
    expect(status(archive, 0)).toBe('over')
    archive.edit(rebarVoice(at, 0, 1))
    const copy = reopen(archive)
    expect([status(copy, 0), status(copy, 1)]).toEqual(['full', 'full'])
    expect(beats(copy, 0)).toHaveLength(2)
    const [a, b, main, rest] = beats(copy, 1)
    expect([a, b, main].map(beat => beat.notes[0].fret)).toEqual([1, 2, 3])
    expect([a.graceType, b.graceType]).toEqual([engine.model.GraceType[type], engine.model.GraceType[type]])
    expect(main.graceGroup.beats[0]).toBe(a)
    expect(main.graceGroup.beats[1]).toBe(b)
    expect(rest.isRest).toBe(true)
    const heard = played(copy)
    expect(heard).toEqual(played(reference))
    expect(heard.map(note => note[2])).toEqual([40, 45, 65, 66, 67])
    const firstTick = heard[2][1], mainTick = heard[4][1]
    if (type === 'BeforeBeat') {
      expect(firstTick).toBeLessThan(2 * q)
      expect(mainTick).toBe(2 * q)
    } else {
      expect(firstTick).toBe(2 * q)
      expect(mainTick).toBeGreaterThan(2 * q)
    }
    archive.undo()
    expect(archive.current.bytes).toEqual(before)
    archive.redo()
    expect(played(reopen(archive))).toEqual(heard)
  })
}

it('puts an on-beat grace only on the attack of a note split across a barline', () => {
  const archive = guitar(String.raw`\ts 2 4 :4 r 1.1 :2 2.1 | :4 r`)
  archive.edit(setMark({ ...at, beat: 1 }, 'GraceNotes', 'OnBeat'))
  archive.edit(rebarVoice(at, 0, 1))
  const copy = reopen(archive)
  const [, grace, main] = beats(copy, 0)
  const [tail, rest] = beats(copy, 1)
  expect(grace.graceType).toBe(engine.model.GraceType.OnBeat)
  expect(main.graceGroup.beats[0]).toBe(grace)
  expect(main.notes[0].tieDestination).toBe(tail.notes[0])
  expect(tail.graceGroup).toBeFalsy()
  expect(rest.isRest).toBe(true)
  const attacks = played(copy)
  expect(attacks.map(n => n[2])).toEqual([65, 66])
  expect(attacks[0][1]).toBe(q)
  expect(attacks[1][1] + attacks[1][3]).toBe(3 * q)
})

it('keeps orphaned and mixed ornaments out of the new voice, without losing a pending redo', () => {
  const archive = guitar(':4 0.6 1.1 2.1')
  archive.edit(setMark({ ...at, beat: 1 }, 'GraceNotes', 'BeforeBeat'))
  archive.edit(setMark(at, 'GraceNotes', 'OnBeat'))
  const mixed = archive.current
  expect(() => archive.edit(rebarVoice(at, 0, 0))).toThrow(/통일/)
  expect(archive.current).toBe(mixed)
  const orphan = guitar(':4 0.6 1.1 | :1 2.1')
  orphan.edit(setMark({ ...at, beat: 1 }, 'GraceNotes', 'BeforeBeat'))
  orphan.edit(setMeasure(at, { double: true }))
  orphan.undo()
  const before = orphan.current
  expect(() => orphan.edit(rebarVoice(at, 0, 1))).toThrow(/같은 마디/)
  expect(orphan.current).toBe(before)
  expect(orphan.canRedo).toBe(true)
})

it('leaves a complete voice, a grace before the start and a free-time bar unchanged', () => {
  const complete = guitar(':1 0.1')
  const grace = guitar(':8 0.1 0.1')
  grace.edit(setMark(at, 'GraceNotes', 'BeforeBeat'))
  const opening = reopen(grace)
  const free = guitar(':4 0.1')
  free.edit(setMeasure(at, { free: true }))
  for (const archive of [complete, opening, free]) {
    const before = archive.current
    expect(() => archive.edit(rebarVoice(at, 0, 0))).toThrow()
    expect(archive.current).toBe(before)
  }
  expect(opening.canUndo).toBe(false)
  expect(status(free, 0)).toBe('free')
  expect(status(complete, 0)).toBe('full')
})

it('checks the size of new measures and tied copies before making any GPIF rows', () => {
  const source = guitar(':1 0.1*8')
  source.edit(setMeasure(at, { numerator: 1, denominator: 64 }))
  const { bytes } = source.current
  // The lower bound for 511 new measure and voice rows alone fits.
  // Including the tied copies of the notes exceeds the budget.
  const size = 128 * 1024
  class Settings extends engine.Settings {
    constructor() {
      super()
      this.importer.maxDecodingBufferSize = size
    }
  }
  const archive = openGpArchive(bytes, { engine: { ...engine, Settings }, zip })
  const before = archive.current
  let draft
  expect(() => archive.edit((tree, ...args) => {
    draft = tree
    return rebarVoice(at, 0, 0)(tree, ...args)
  })).toThrow(/읽기 한도/)
  for (const tag of ['MasterBar', 'Bar', 'Voice', 'Beat', 'Note'])
    expect(draft.doc.getElementsByTagName(tag)).toHaveLength(before.tree.doc.getElementsByTagName(tag).length)
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
})
