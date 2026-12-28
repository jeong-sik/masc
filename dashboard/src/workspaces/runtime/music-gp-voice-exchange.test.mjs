// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writePassage, readPassage } from '../../../../tools/alphatex/studio-web/gp-voice-exchange.mjs'
import { maxPassageText } from '../../../../tools/alphatex/studio-web/gp-voice-data.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { setBeatText } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { field, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'

const deps = { engine, zip }
const open = data => openGpArchive(data, deps)
const guitar = body => open('\\track "Guitar" \\instrument 25 ' + body)
const at = (bar = 0, beat = 0) => ({ track: 0, staff: 0, voice: 0, bar, beat, note: 0, anchor: bar })
const copy = (archive, pos = at()) => writePassage(archive.current, pos, deps)
const receive = (text, archive, pos = at()) => readPassage(text, archive.current, pos, deps)
const bars = (archive, track = 0) => open(archive.current.bytes).current.score.tracks[track].staves[0].bars
const notes = bar => bar.voices[0].beats.map(b => b.notes.map(n => n.realValue))

it('moves only the selected music even when the title, lyrics, neighbors and another track differ', () => {
  const pos = { ...at(0, 1), anchorBeat: 2 }
  const a = open('\\title "Private" \\artist "Artist" \\track "First" \\instrument 25 :4 0.6 0.1 r 0.6')
  const b = guitar(':4 2.6 0.1 r 2.6 \\track "Other" \\instrument 25 :1 0.2')
  a.edit(setBeatText(pos, 'hidden text', 'secret'))
  const text = copy(a, pos)
  expect(copy(b, pos)).toEqual(text)
  const target = guitar(':4 0.5 0.5 0.5 0.5 | :1 0.6')
  const before = target.current.bytes.slice()
  const plan = receive(text, target, at(0, 1))
  expect(plan.move).toMatchObject({ unit: 'beats', bar: 0, anchor: 0, beat: 2, anchorBeat: 1 })
  expect(target.canUndo).toBe(false)
  target.edit(plan.change)
  const [changed, next] = bars(target)
  expect(notes(changed)).toEqual([[45], [64], [], [45]])
  expect(changed.voices[0].beats[1].lyrics ?? []).toEqual([])
  expect(changed.voices[0].beats[1].text || '').toBe('')
  expect(notes(next)).toEqual([[40]])
  target.undo()
  expect(target.current.bytes).toEqual(before)
  expect(target.canUndo).toBe(false)
})

it('moves a reversed bar range across windows, preserving the original tie and rest across a bar line', () => {
  const source = guitar(':2 r 0.1 | :2 0.1 r')
  source.edit(tieForward(at(0, 1)))
  const original = source.current.bytes.slice()
  const text = copy(source, { ...at(), anchor: 1 })
  const target = guitar(':1 0.6 | r | r | 0.5')
  const plan = receive(text, target, at(1))
  expect(plan.move).toMatchObject({ unit: 'bars', anchor: 1, bar: 2 })
  target.edit(plan.change)
  const result = bars(target)
  expect(result.map(notes)).toEqual([[[40]], [[], [64]], [[64], []], [[45]]])
  expect(result[1].voices[0].beats[1].notes[0].tieDestination).toBe(result[2].voices[0].beats[0].notes[0])
  expect(source.current.bytes).toEqual(original)
  expect(() => copy(source, at())).toThrow(/붙임줄/)
  expect(() => receive(text, target, at(3))).toThrow(/마디/)
})

it('moves a keyboard chord to guitar strings and back with the same sounding pitches', () => {
  const keys = open('\\staff {score} \\tuning piano \\instrument 0 :1 (c4 e4)')
  const strings = guitar(':1 r')
  strings.edit(receive(copy(keys), strings).change)
  const chord = bars(strings)[0].voices[0].beats[0].notes
  expect(chord.map(n => n.realValue).sort()).toEqual([60, 64])
  expect(chord[0].string).not.toBe(chord[1].string)
  keys.edit(receive(copy(strings), keys).change)
  const returned = bars(keys)[0].voices[0].beats[0].notes
  expect(returned.every(n => n.isPiano)).toBe(true)
  expect(returned.map(n => n.realValue).sort()).toEqual([60, 64])
})

it('reconstructs dots, rests, tuplets, dynamics and attacks from values alone', () => {
  const source = guitar(':8 0.1 r r :4 r')
  for (let beat = 0; beat < 3; beat++)
    source.edit(editBeat(at(0, beat), 'rhythm', { duration: 'Eighth', numerator: 3, denominator: 2 }))
  source.edit(editBeat(at(0, 3), 'rhythm', { duration: 'Half', dots: 1 }))
  source.edit(setMark(at(), 'Dynamic', 'FF'))
  source.edit(setMark(at(), 'Staccato', true))
  source.edit(setMark(at(), 'PalmMuted', true))
  const target = guitar(':1 r')
  target.edit(receive(copy(source), target).change)
  const beats = bars(target)[0].voices[0].beats
  expect(beats.map(b => b.playbackDuration)).toEqual([320, 320, 320, 2880])
  expect(beats[0].dynamics).toBe(engine.model.DynamicValue.FF)
  expect(beats[0].notes[0]).toMatchObject({ isStaccato: true, isPalmMute: true })
  expect(beats[3].dots).toBe(1)
})

it('restores markings on the intended chord head and beat, leaving the next beat free of effects', () => {
  const source = guitar(':2 (3.1 2.2) 0.3')
  const head = { ...at(), note: 1 }
  for (const [name, value] of [
    ['Staccato', true], ['Accent', '4'], ['Vibrato', 'Wide'], ['LeftFingering', 'I'],
    ['RightFingering', 'A'], ['ShowStringNumber', true], ['PickStroke', 'Up'], ['VibratoWTremBar', 'Slight'],
  ]) source.edit(setMark(head, name, value))
  const target = guitar(':1 r'), original = target.current.bytes
  const text = copy(source)
  const plan = receive(text, target)
  expect(plan.description).toContain('왼손 운지')
  expect(plan.description).toContain('피킹')
  expect(target.canUndo).toBe(false)
  target.edit(plan.change)
  const [chord, next] = bars(target)[0].voices[0].beats
  const before = bars(source)[0].voices[0].beats[0]
  for (const key of ['pickStroke', 'vibrato']) {
    expect(chord[key]).toBe(before[key])
    expect(chord[key]).not.toBe(next[key])
  }
  for (const key of ['isStaccato', 'accentuated', 'leftHandFinger', 'rightHandFinger', 'showStringNumber', 'vibrato']) {
    expect(chord.notes[1][key]).toBe(before.notes[1][key])
    expect(chord.notes[1][key]).not.toBe(chord.notes[0][key])
  }
  expect(copy(target)).toBe(text)
  target.undo()
  expect(target.current.bytes).toEqual(original)
})

it('preserves the slap, pop, ornament and automation markings only on their chosen beats', () => {
  const source = guitar(':2 0.2 3.2')
  const target = guitar(':1 r')
  const edits = [
    [0, 'Slapped', true], [0, 'Wah', 'Closed'], [0, 'Ornament', 'Turn'],
    [1, 'Popped', true], [1, 'Fadding', 'VolumeSwell'], [1, 'Hairpin', 'Crescendo'],
  ]
  source.edit((tree, score) => {
    for (const [beat, key, value] of edits) setMark(at(0, beat), key, value)(tree, score)
  })
  target.edit(receive(copy(source), target).change)
  const [first, next] = bars(target)[0].voices[0].beats
  expect(first.slap && next.pop).toBe(true)
  expect(first.pop || next.slap).toBe(false)
  expect(first.notes[0].ornament).not.toBe(next.notes[0].ornament)
  for (const key of ['fade', 'crescendo', 'wahPedal']) expect(first[key]).not.toBe(next[key])
  expect(copy(target)).toBe(copy(source))
})

it('keeps each attack independent, and refuses a string-only mark on a keyboard', () => {
  const source = guitar(':2 0.1 0.1')
  const keys = open('\\staff {score} \\tuning piano \\instrument 0 :1 r')
  const saved = keys.current
  source.edit(setMark(at(), 'Accent', '16'))
  source.edit(setMark(at(0, 1), 'Accent', '8'))
  source.edit(setMark(at(0, 1), 'PickStroke', 'Down'))
  expect(() => receive(copy(source), keys)).toThrow(/피킹/)
  expect(keys.current).toBe(saved)
  expect(keys.canUndo).toBe(false)
  source.undo()
  keys.edit(receive(copy(source), keys).change)
  const notes = bars(keys)[0].voices[0].beats.map(beat => beat.notes[0])
  expect(notes.map(n => n.accentuated)).toEqual([engine.model.AccentuationType.Tenuto, engine.model.AccentuationType.Normal])
  expect(notes.map(n => n.realValue)).toEqual([64, 64])
})

it('rejects a compound accent instead of keeping only the last flag the score reader reports', () => {
  const source = guitar(':1 0.1')
  source.edit((tree, score) => {
    field(gpPlace(tree, score, at(), 'note').head, 'Accent', 4 | 8)
  })
  const before = source.current
  expect(() => copy(source)).toThrow(/주법|강세/)
  expect(source.current).toBe(before)
})

it('maps a drum to the local kit by its audible MIDI key and refuses melodic destinations', () => {
  const make = () => {
    const a = guitar(':1 r')
    a.edit(addTrack({ kind: 'drums' }, deps))
    return a
  }
  const source = make(), dest = make(), where = { ...at(), track: 1 }
  const kit = source.current.score.tracks[1].percussionArticulations
  const articulation = kit.findIndex(hit => kit.filter(k => k.outputMidiNumber === hit.outputMidiNumber).length === 1)
  source.edit(editBeat(where, 'insert', { duration: 'Whole' }))
  source.edit(editPitch(where, 'add', { articulation }))
  const text = copy(source, where)
  expect(() => receive(text, dest)).toThrow(/드럼/)
  dest.edit(receive(text, dest, where).change)
  const hit = bars(dest, 1)[0].voices[0].beats[0].notes[0]
  expect(hit.beat.voice.bar.staff.track.percussionArticulations[hit.percussionArticulation].outputMidiNumber)
    .toBe(kit[articulation].outputMidiNumber)
})

it('refuses forged input, split links and unsupported playing techniques without touching history', () => {
  const source = guitar(':1 0.1')
  const text = copy(source)
  const target = guitar(':1 r')
  const before = target.current
  for (const change of [
    x => { x.version++ }, x => { x.xml = '<!DOCTYPE GPIF>' },
    x => { x.bars[0].beats[0].marks.PickStroke = 'Sideways' },
    x => { x.bars[0].beats[0].marks.Slapped = 'true' },
    x => { x.bars[0].beats[0].marks.LeftFingering = 'P' },
    x => { x.bars[0].beats[0].notes[0].marks = null },
    x => { x.bars[0].beats[0].notes[0].marks.Accent = '12' },
    x => { x.bars[0].beats[0].notes[0].marks.Vibrato = ['Wide'] },
    x => { x.bars[0].beats[0].notes[0].marks.RightFingering = '<text/>' },
    x => { x.bars[0].beats[0].path = 'artist' }, x => { x.bars[0].denominator = 7 },
    x => { x.bars[0].beats[0].duration = 13 }, x => { x.bars[0].beats[0].notes[0].fret++ },
    x => { x.bars[0].beats[0].notes[0].from = true }, x => { x.bars[0].beats[0].notes[0].to = true },
    x => { const notes = x.bars[0].beats[0].notes; notes.push(notes[0]) },
    x => { x.bars[0].beats[0].notes[0].pitch = '64' }, x => { x.bars[0].beats[0].num = 0 },
    x => { x.tuning[0] = -1 }, x => { x.bars[0].beats[0].dynamic = '<f/>' },
  ]) {
    const item = JSON.parse(text)
    change(item)
    expect(() => receive(JSON.stringify(item), target)).toThrow()
  }
  for (const raw of ['<Score/>', '{}', 'null', text.slice(0, -1), text + ' '.repeat(maxPassageText)])
    expect(() => receive(raw, target)).toThrow()
  source.edit(setMark(at(), 'HarmonicType', 'Natural'))
  expect(() => copy(source)).toThrow()
  expect(target.current).toBe(before)
  expect(target.canUndo).toBe(false)
})
