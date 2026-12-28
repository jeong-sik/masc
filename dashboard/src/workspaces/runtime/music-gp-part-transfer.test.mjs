// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { readPassage, writeParts } from '../../../../tools/alphatex/studio-web/gp-voice-exchange.mjs'
import { passageData } from '../../../../tools/alphatex/studio-web/gp-voice-data.mjs'
import { setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'

const deps = { engine, zip }
const at = { track: 0, staff: 0, voice: 0, bar: 0, anchor: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, deps)
const part = (name, notes) => '\\track "' + name + '" \\instrument 25 ' + notes + ' '
const score = () => open(part('Private', ':2 0.1 0.1 | :1 0.1 | :1 r') +
  part('Unselected', ':1 6.1 | r | r') + part('Another', ':1 0.6 | r | 2.6'))
const dest = () => open(part('One', ':1 r | 0.3 | 0.4 | 0.5') +
  part('Two', ':1 0.5 | 0.5 | 0.5 | 0.5') + part('Three', ':1 0.3 | 0.2 | 0.1 | r'))
const copy = editor => writeParts(editor.current, { ...at, anchor: 2, beat: 1, anchorBeat: 0 }, [2, 0], deps)
const receive = (editor, text, targets) =>
  readPassage(text, editor.current, { ...at, bar: 1, anchor: 1 }, deps, () => ({ targets }))
const beats = (editor, track, bar, voice = 0, staff = 0) =>
  editor.current.score.tracks[track].staves[staff].bars[bar].voices[voice].beats
const notes = (editor, track, bar, voice = 0) =>
  beats(editor, track, bar, voice).flatMap(beat => beat.notes.map(n => n.realValue))

function addKit(editor) {
  editor.edit(addTrack({ kind: 'drums' }, deps))
  const hits = editor.current.score.tracks[1].percussionArticulations
  const articulation = hits.findIndex(value => hits.filter(h => h.outputMidiNumber === value.outputMidiNumber).length === 1)
  const start = { ...at, track: 1 }
  editor.edit(editBeat(start, 'insert', { duration: 'Whole' }))
  editor.edit(editPitch(start, 'add', { articulation }))
  return hits[articulation].outputMidiNumber
}

function addThird(editor, bar, fret) {
  const pos = { ...at, bar, voice: 2 }
  editor.edit(editBeat(pos, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch(pos, 'add', { string: 4, fret }))
}

it('copies selected tracks with an internal tie and voice gaps, then restores the whole edit in a single undo', () => {
  const source = score()
  addThird(source, 0, 1)
  addThird(source, 2, 3)
  source.edit(tieForward({ ...at, beat: 1 }))
  source.edit(setMark({ ...at, voice: 2 }, 'LeftFingering', 'M'))
  source.edit(setMark({ ...at, track: 2, bar: 2 }, 'PickStroke', 'Down'))
  source.edit(setBeatText(at, 'Private direction', 'Private lyrics'))
  const sent = source.current.bytes.slice(), text = copy(source)
  const parsed = passageData(text)
  expect(parsed.tracks.map(({ number }) => number)).toEqual([1, 3])
  expect(parsed.tracks[0].runs.map(r => [r.voice, r.offset, r.passage.bars.length]))
    .toEqual([[0, 0, 3], [2, 0, 1], [2, 2, 1]])
  expect(text).not.toMatch(/Private|Unselected|Another|lyrics|direction/)
  source.edit(editPitch({ ...at, track: 1 }, 'move', { string: 2, fret: 3 }))
  expect(copy(source)).toBe(text)
  source.undo()
  expect(source.current.bytes).toEqual(sent)
  const target = dest()
  addThird(target, 2, 4)
  target.edit(setBeatText({ ...at, track: 2, bar: 1 }, 'Replace here', 'Yes'))
  const before = target.current, { description, change, move } = receive(target, text, [2, 0])
  expect(description).toMatch(/가사와 지시문/)
  expect(move).toMatchObject({ track: 2, anchor: 1, bar: 3 })
  const apply = target.prepare(change)
  expect(target.current).toBe(before)
  apply()
  const result = open(target.current.bytes)
  expect([0, 1, 2, 3].map(bar => notes(result, 2, bar))).toEqual([[55], [64, 64], [64], []])
  expect([0, 1, 2, 3].map(bar => notes(result, 0, bar))).toEqual([[], [40], [], [42]])
  expect([0, 1, 2, 3].map(bar => notes(result, 1, bar))).toEqual([[45], [45], [45], [45]])
  expect(notes(result, 2, 1, 2)).toEqual([51])
  expect(notes(result, 2, 3, 2)).toEqual([53])
  expect(beats(result, 2, 1, 2)[0].notes[0].leftHandFinger).toBe(engine.model.Fingers.MiddleFinger)
  expect(beats(result, 0, 3)[0].pickStroke).toBe(engine.model.PickStroke.Down)
  expect(notes(result, 0, 2, 2)).toEqual([54])
  expect(beats(result, 2, 1)[1].notes[0].tieDestination).toBe(beats(result, 2, 2)[0].notes[0])
  expect(beats(result, 2, 1)[0].lyrics ?? []).toEqual([])
  expect(source.current.bytes).toEqual(sent)
  target.undo()
  expect(target.current.bytes).toEqual(before.bytes)
  target.redo()
  expect(target.current.bytes).toEqual(result.current.bytes)
})

it('leaves the destination third voice intact inside a hole and only sends an explicitly written rest', () => {
  const source = score(), target = dest()
  addThird(source, 0, 1)
  addThird(source, 2, 2)
  addThird(target, 2, 3)
  const plan = receive(target, copy(source), [0, 1])
  target.edit(plan.change)
  const reopened = open(target.current.bytes)
  expect([1, 2, 3].map(bar => notes(reopened, 0, bar, 2))).toEqual([[51], [53], [52]])
  expect(notes(reopened, 0, 3)).toEqual([])
  expect(beats(reopened, 0, 3)[0].isFullBarRest).toBe(true)
})

it('rejects incompatible drums, an empty choice, two sources on one track, or the wrong meter without consuming redo', () => {
  const source = score(), target = dest(), text = copy(source)
  expect(() => writeParts(source.current, at, [], deps)).toThrow(/트랙/)
  expect(() => writeParts(source.current, { ...at, selected: false }, [0], deps)).toThrow(/선택/)
  expect(() => receive(target, text, [0, 0])).toThrow(/다른 트랙/)
  expect(() => receive(target, text, [0, 3])).toThrow(/트랙/)
  const kit = open(part('Empty', ':1 r'))
  addKit(kit)
  const hits = writeParts(kit.current, at, [1], deps)
  expect(() => receive(target, hits, [0])).toThrow(/드럼/)
  target.edit(setMeasure({ ...at, bar: 2 }, { numerator: 3, denominator: 4 }))
  target.edit(setBeatText(at, 'Return', 'Later'))
  target.undo()
  const before = target.current
  expect(() => target.edit(receive(target, text, [0, 1]).change)).toThrow(/박자표/)
  expect(target.current).toBe(before)
  expect(target.canRedo).toBe(true)
  target.redo()
  expect(beats(target, 0, 0)[0].text).toBe('Return')
})

it('refuses a damaged last track even after planning the first and never writes a stale preview', () => {
  const target = dest(), text = copy(score())
  const before = target.current, data = JSON.parse(text)
  data.tracks[1].runs[0].staff = 1
  expect(() => receive(target, JSON.stringify(data), [0, 1])).toThrow(/보표/)
  expect(target.current).toBe(before)
  const save = target.prepare(receive(target, text, [0, 2]).change)
  target.edit(setBeatText(at, 'Keep this', 'Here'))
  const changed = target.current
  expect(() => save()).toThrow(/바뀌/)
  expect(target.current).toBe(changed)
  target.undo()
  expect(target.canUndo).toBe(false)
})

it('maps a keyboard part and drum kit by destination and keeps the receiving instrument definitions', () => {
  const keyboard = '\\track "Keys" \\staff{score} \\tuning piano \\instrument 0 :1 c4 '
  const source = open(keyboard), target = open(part('Guitar', ':1 r'))
  const audible = addKit(source)
  addKit(target)
  const names = target.current.score.tracks.map(t => t.name)
  const data = writeParts(source.current, at, [0, 1], deps)
  const plan = readPassage(data, target.current, at, deps, () => ({ targets: [0, 1] }))
  target.edit(plan.change)
  const result = open(target.current.bytes)
  expect(notes(result, 0, 0)).toEqual([60])
  expect(beats(result, 0, 0)[0].notes[0].isStringed).toBe(true)
  const drum = beats(result, 1, 0)[0].notes[0]
  expect(drum.isPercussion).toBe(true)
  expect(result.current.score.tracks[1].percussionArticulations[drum.percussionArticulation].outputMidiNumber).toBe(audible)
  expect(result.current.score.tracks.map(t => t.name)).toEqual(names)
})

it('validates every track and rejects duplicate or overlapping ranges and extra metadata', () => {
  const input = copy(score())
  for (const alter of [
    d => { d.version++ }, d => { d.length = 0 }, d => { d.tracks[1].number = 1 },
    d => { d.tracks[0].name = 'Private' }, d => { d.tracks[1].runs.length = 0 },
    d => { d.tracks[0].runs[0].offset = 1 }, d => { d.tracks[0].runs[0].voice = 4 },
    d => { d.tracks[0].runs.push(d.tracks[0].runs[0]) },
    d => { d.tracks[1].runs[0].passage.unit = 'beats' },
    d => { d.tracks[1].runs[0].passage.bars[0].numerator = 3 },
  ]) {
    const data = JSON.parse(input)
    alter(data)
    expect(() => passageData(JSON.stringify(data))).toThrow()
  }
})
