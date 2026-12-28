// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writePassage, readPassage } from '../../../../tools/alphatex/studio-web/gp-voice-exchange.mjs'
import { maxPassageText } from '../../../../tools/alphatex/studio-web/gp-voice-data.mjs'
import { editPitch, setHarmonicFret, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { setBeatText } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setMark, setPitchCurve } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { field, gpPlace, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { retuneStaff } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'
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

it.each([
  ['SlideOut', '1', 'slideTarget'], ['SlideOut', '2', 'slideTarget'],
  ['HopoOrigin', true, 'hammerPullDestination'],
])('keeps both ends of %s %s on one string when a second window changes the tuning', (key, value, link) => {
  const source = guitar(':1 0.1 | :1 2.1')
  source.edit(setMark(at(), key, value))
  const original = source.current
  expect(() => copy(source, at())).toThrow()
  expect(() => copy(source, at(1))).toThrow()
  const text = copy(source, { ...at(1), anchor: 0 })
  const target = guitar(':1 r | :1 r')
  target.edit(retuneStaff(at(), { tuning: [67, 59, 55, 50, 45, 40], capo: 0, keep: 'pitch' }))
  const before = target.current.bytes
  target.edit(receive(text, target).change)
  const [a, b] = bars(target).map(bar => bar.voices[0].beats[0].notes[0])
  expect([a.realValue, b.realValue]).toEqual([64, 66])
  expect(a[link]).toBe(b)
  expect(a.string).toBe(b.string)
  expect(a.string).not.toBe(bars(source)[0].voices[0].beats[0].notes[0].string)
  target.undo()
  expect(target.current.bytes).toEqual(before)
  expect(source.current).toBe(original)
})

const bend = { start: 0, peak: 4, end: 0, from: 22.5, to: 65 }
const dip = { start: 0, peak: -4, end: 0, from: 30, to: 60 }
const points = curve => curve.map(({ offset, value }) => [offset, value])

it('keeps a bend on its chord tone and an arm dip on the next beat when the GP is reopened', () => {
  const source = guitar(':2 (3.1 2.2) 0.3')
  source.edit(setPitchCurve({ ...at(), note: 1 }, false, bend))
  source.edit(setPitchCurve(at(0, 1), true, dip))
  const text = copy(source)
  const target = guitar(':1 r'), before = target.current.bytes
  const plan = receive(text, target)
  expect(plan.description).toContain('벤드')
  expect(plan.description).toContain('트레몰로 암')
  expect(target.canUndo).toBe(false)
  target.edit(plan.change)
  const [first, second] = bars(target)[0].voices[0].beats
  const [left, right] = bars(source)[0].voices[0].beats
  expect(first.notes[0].hasBend).toBe(false)
  expect(first.hasWhammyBar).toBe(false)
  expect(first.notes[1].hasBend).toBe(true)
  expect(second.hasWhammyBar).toBe(true)
  expect(points(first.notes[1].bendPoints)).toEqual(points(left.notes[1].bendPoints))
  expect(points(second.whammyBarPoints)).toEqual(points(right.whammyBarPoints))
  expect(copy(target)).toBe(text)
  target.undo()
  expect(target.current.bytes).toEqual(before)
})

it('round-trips simultaneous slide flags and rejects a curve that starts late without trimming it', () => {
  const source = guitar(':1 3.1')
  source.edit(setMark(at(), 'SlideIn', '32'))
  source.edit(setMark(at(), 'SlideOut', '4'))
  const target = guitar(':1 r')
  target.edit(receive(copy(source), target).change)
  expect(bars(target)[0].voices[0].beats[0].notes[0]).toMatchObject({
    slideInType: engine.model.SlideInType.IntoFromAbove, slideOutType: engine.model.SlideOutType.OutDown,
  })
  source.edit(setPitchCurve(at(), false, bend))
  source.edit((tree, score) => {
    const { head } = gpPlace(tree, score, at(), 'note')
    setProperty(head, 'BendOriginOffset', 'Float', 10)
  })
  expect(() => copy(source)).toThrow(/곡선/)
})

it('refuses a lost release in a receiving copy and never adds that edit to undo', () => {
  const source = guitar(':1 3.1'), target = guitar(':1 r')
  source.edit(setPitchCurve(at(), false, bend))
  const before = target.current
  const plan = receive(copy(source), target)
  expect(() => target.edit((...args) => {
    const verify = plan.change(...args)
    return next => {
      const note = next.score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]
      note.bendPoints.at(-1).value++
      verify(next)
    }
  })).toThrow(/편집을 취소/)
  expect(target.current).toBe(before)
  expect(target.canUndo).toBe(false)
})

it.each(['Natural', 'Artificial', 'Pinch', 'Tap', 'Semi', 'Feedback'])(
  'keeps the %s harmonic on just one chord tone, including its contact and sounding pitch', type => {
    const source = guitar(':1 (7.1 3.2)'), target = guitar(':1 r')
    const contact = type === 'Natural' ? 7 : 2.4
    const pos = { ...at(), note: 1 }
    source.edit(setMark(pos, 'HarmonicType', type))
    source.edit(setHarmonicFret(pos, contact))
    const original = bars(source)[0].voices[0].beats[0].notes[1]
    const text = copy(source)
    const plan = receive(text, target)
    expect(plan.description).toContain('하모닉스')
    const before = target.current.bytes
    target.edit(plan.change)
    const [other, note] = bars(target)[0].voices[0].beats[0].notes
    expect(other.isHarmonic).toBe(false)
    expect([note.string, note.fret, note.realValueWithoutHarmonic])
      .toEqual([original.string, original.fret, original.realValueWithoutHarmonic])
    expect([note.harmonicType, note.harmonicValue]).toEqual([engine.model.HarmonicType[type], contact])
    const base = original.realValueWithoutHarmonic
    expect(note.realValue).toBe(type === 'Natural' ? base - original.fret + 19 : base + 36)
    expect(copy(target)).toBe(text)
    target.undo()
    expect(target.current.bytes).toEqual(before)
  })

it('requires the same effective open string for a natural harmonic, even with a different capo', () => {
  const source = guitar(':1 7.1'), target = guitar(':1 r')
  source.edit(setMark(at(), 'HarmonicType', 'Natural'))
  const text = copy(source)
  target.edit(retuneStaff(at(), { tuning: [63, 58, 54, 49, 44, 39], capo: 1, keep: 'pitch' }))
  target.edit(receive(text, target).change)
  const note = bars(target)[0].voices[0].beats[0].notes[0]
  expect([note.fret, note.harmonicValue, note.realValue]).toEqual([7, 7, 83])
  const mismatch = guitar(':1 r')
  mismatch.edit(retuneStaff(at(), { tuning: [63, 58, 54, 49, 44, 39], capo: 0, keep: 'pitch' }))
  const before = mismatch.current
  expect(() => mismatch.edit(receive(text, mismatch).change)).toThrow()
  expect(mismatch.current).toBe(before)
  const piano = open('\\staff {score} \\tuning piano \\instrument 0 :1 r')
  expect(() => receive(text, piano)).toThrow(/하모닉스/)
  expect(piano.canUndo).toBe(false)
})

it('rejects a changed harmonic contact even if the resulting pitch is unchanged', () => {
  const source = guitar(':1 7.1'), target = guitar(':1 r')
  source.edit(setMark(at(), 'HarmonicType', 'Natural'))
  const before = target.current
  const text = copy(source)
  for (const invalid of [null, 'Natural', { type: 'Unknown' }, { fret: -1 }, { fret: 25 },
    { fret: '7' }, { pitch: 82 }, { pitch: '83' }, { xml: '<note/>' }]) {
    const packet = JSON.parse(text)
    const { marks } = packet.bars[0].beats[0].notes[0]
    marks.HarmonicType = invalid && typeof invalid === 'object' ? { ...marks.HarmonicType, ...invalid } : invalid
    expect(() => receive(JSON.stringify(packet), target)).toThrow()
  }
  const plan = receive(text, target)
  expect(() => target.edit((...args) => {
    const verify = plan.change(...args)
    return next => {
      const note = next.score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]
      note.harmonicValue = 6.5
      expect(note.realValue).toBe(83)
      verify(next)
    }
  })).toThrow(/편집을 취소/)
  expect(target.current).toBe(before)
  expect(target.canUndo).toBe(false)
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
    x => { x.bars[0].beats[0].notes[0].marks.SlideOut = '1' },
    x => { x.bars[0].beats[0].notes[0].marks.HopoOrigin = true },
    x => { x.bars[0].beats[0].notes[0].marks.SlideIn = '48' },
    x => { x.bars[0].beats[0].notes[0].marks.Bend = dip },
    x => { x.bars[0].beats[0].notes[0].marks.Bend = { ...bend, peak: 13 } },
    x => { x.bars[0].beats[0].notes[0].marks.Bend = { ...bend, to: '80' } },
    x => { x.bars[0].beats[0].notes[0].marks.Bend = { ...bend, from: 90 } },
    x => { x.bars[0].beats[0].notes[0].marks.Bend = { ...bend, name: '<x/>' } },
    x => { x.bars[0].beats[0].marks.Whammy = { ...dip, peak: -13 } },
    x => { x.bars[0].beats[0].marks.Whammy = null },
    x => { x.bars[0].beats[0].marks.Bend = bend },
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
  expect(() => copy(source)).toThrow(/하모닉스 위치/)
  expect(target.current).toBe(before)
  expect(target.canUndo).toBe(false)
})
