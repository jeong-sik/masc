// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { beatIn } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setAutomation, setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editMix } from '../../../../tools/alphatex/studio-web/gp-mix-edit.mjs'
import { markNotation } from '../../../../tools/alphatex/studio-web/gp-notation.mjs'
import { notationTools } from '../../../../tools/alphatex/studio-web/gp-notation-panel.mjs'
import { editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { append, attr, child, children, field, gpPlace, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open(String.raw`\track "Lead" \instrument 25 ` + body)
const reopen = a => open(a.current.bytes)
const beat = (a, p = at) => beatIn(a.current.score, p)
const pulse = (a, p = at) => gpPlace(a.current.tree, a.current.score, p).pulse
const heard = a => midiSourcePattern(importMidiSource(a.performance().bytes))
const notes = a => heard(a).notes.map(n => [n.track, n.start, n.pitch, n.duration, n.velocity])
const modes = engine.model.BeatBeamingMode

function renderedText(score, track) {
  const settings = new engine.Settings()
  Object.assign(settings.core, { engine: 'svg', useWorkers: false, enableLazyLoading: false })
  const renderer = new engine.rendering.ScoreRenderer(settings)
  renderer.width = 900
  const lines = []
  renderer.partialRenderFinished.on(({ renderResult }) => {
    const doc = new DOMParser().parseFromString(renderResult, 'image/svg+xml')
    for (const node of doc.querySelectorAll('text')) lines.push(node.textContent)
  })
  try {
    renderer.renderScore(score, [track])
    return lines
  } finally { renderer.destroy() }
}

it('edits beams between the selected beats only, preserving an unrelated flag and another occurrence', () => {
  const a = guitar(':16 0.1*4 r')
  a.edit((tree, score) => {
    const place = gpPlace(tree, score, at, 'beat')
    const extra = append(child(place.pulse, 'XProperties'), 'XProperty')
    extra.setAttribute('id', '4242000')
    field(extra, 'Int', 31)
  })
  a.edit(editMeasure(0, 'duplicate'))
  const original = notes(a)
  const selection = { ...at, anchor: 0, anchorBeat: 3 }
  for (const [choice, mode] of [['join', modes.ForceMergeWithNext], ['secondary', modes.ForceSplitOnSecondaryToNext],
    ['split', modes.ForceSplitToNext], ['auto', modes.Auto]]) {
    a.edit(markNotation(selection, 'beam', choice))
    const copy = reopen(a)
    const first = beat(copy).voice.beats
    expect(first.slice(0, 4).map(b => b.beamingMode)).toEqual([mode, mode, mode, modes.Auto])
    expect(beat(copy, { ...at, bar: 1 }).beamingMode).toBe(modes.Auto)
    const flags = children(one(pulse(copy), 'XProperties'), 'XProperty')
    expect(Number(textOf(flags.find(n => attr(n, 'id') === '4242000'), 'Int'))).toBe(31)
    expect(notes(copy)).toEqual(original)
  }
  a.undo()
  expect(beat(a).beamingMode).toBe(modes.ForceSplitToNext)
  a.redo()
  expect(beat(a).beamingMode).toBe(modes.Auto)
})

it('sets stem, slash and barre in a reversed multi-measure selection without changing any attacks', () => {
  const a = guitar(':4 0.1 0.1 | :4 0.1 0.1')
  const span = { ...at, bar: 0, beat: 1, anchor: 1, anchorBeat: 0 }
  a.edit(setMark(span, 'UserTransposedPitchStemOrientation', 'Downward'))
  const before = notes(a)
  a.edit(markNotation(span, 'stem', 'invert'))
  a.edit(markNotation(span, 'slash', true))
  a.edit(markNotation(span, 'barre', { shape: 'half', fret: 3 }))
  const copy = reopen(a)
  for (const p of [span, { ...at, bar: 1 }]) {
    expect(beat(copy, p)).toMatchObject({ slashed: true, invertBeamDirection: true,
      preferredBeamDirection: null, barreFret: 3, barreShape: engine.model.BarreShape.Half })
    expect(beat(copy, p).notes[0].realValue).toBe(64)
  }
  for (const p of [at, { ...at, bar: 1, beat: 1 }])
    expect(beat(copy, p)).toMatchObject({ slashed: false, isBarre: false, invertBeamDirection: false })
  expect(notes(copy)).toEqual(before)
  copy.edit(markNotation(span, 'stem', 'Upward'))
  expect(beat(copy, span).preferredBeamDirection).toBe(engine.rendering.BeamDirection.Up)
  expect(beat(copy, span).invertBeamDirection).toBe(false)
  copy.edit(markNotation(span, 'stem', 'auto'))
  copy.edit(markNotation(span, 'slash', false))
  copy.edit(markNotation(span, 'barre', { shape: 'none' }))
  expect(beat(reopen(copy), span)).toMatchObject({ slashed: false, preferredBeamDirection: null, isBarre: false })
})

it('times the first pass from performed MIDI after a tempo and volume change on a repeated second track', () => {
  const bars = ':4 0.1 r r r | :4 r r r 0.1 | :4 0.1 r r r'
  const a = guitar(bars + String.raw` \track "Other" \instrument 25 ` + bars)
  const point = { ...at, track: 1, bar: 1, beat: 3 }
  const level = { track: 1, bar: 1, position: 0.5, kind: 'volume', value: 37, linear: false }
  a.edit(setMeasure(at, { start: true }))
  a.edit(setMeasure(point, { times: 2 }))
  a.edit(setAutomation(at, 'Tempo', 0, 120, false, '2'))
  a.edit(setAutomation(point, 'Tempo', 0.5, 60, false, '2'))
  a.edit(editMix(null, level))
  const before = notes(a)
  a.edit(markNotation(point, 'timer', true))
  const copy = reopen(a), played = heard(copy)
  const visits = played.notes.filter(n => n.track === 1 && n.start % (8 * ticksPerQuarter) === 7 * ticksPerQuarter)
  expect(visits).toHaveLength(2)
  expect(beat(copy, point)).toMatchObject({ showTimer: true, timer: 4000 })
  expect(beat(copy, point).timer).toBe(Math.round(visits[0].seconds * 1000))
  expect(played.events.some(e => e.track === 1 && e.tick === 6 * ticksPerQuarter && e.kind === 'channel' &&
    (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 7 && e.bytes[2] === 37)).toBe(true)
  expect(notes(copy)).toEqual(before)
  expect(renderedText(copy.current.score, 1)).toContain('0:04')
  expect(beat(copy, point).timer).toBe(4000)
  copy.edit(setAutomation(at, 'Tempo', 0, 60, false, '2'))
  expect(beat(reopen(copy), point).timer).toBe(7000)
  copy.undo()
  expect(beat(copy, point).timer).toBe(4000)
  copy.redo()
  expect(beat(copy, point).timer).toBe(7000)
  copy.edit(markNotation(point, 'timer', false))
  expect(beat(reopen(copy), point)).toMatchObject({ showTimer: false, timer: null })
})

it('leaves a manually entered time alone and follows swing when the user recalculates it', () => {
  const a = guitar(':8 0.1 0.1 r r r r r r')
  const second = { ...at, beat: 1 }
  a.edit((tree, score) => { field(gpPlace(tree, score, second, 'beat').pulse, 'Timer', 9123) })
  a.edit(setBeatText(at, '표시'))
  a.edit(setMeasure(at, { feel: 'Triplet8th' }))
  a.edit(setAutomation(at, 'Tempo', 0, 120, false, '2'))
  expect(beat(reopen(a), second).timer).toBe(9123)
  const heardSecond = heard(a).notes.find(note => note.start > 0)
  a.edit(markNotation(second, 'timer', true))
  expect(beat(reopen(a), second).timer).toBe(Math.round(heardSecond.seconds * 1000))
  expect(beat(a).text).toBe('표시')
})

it('separates elapsed times when a duplicate still references the original GPIF beat', () => {
  const a = guitar(':1 0.1')
  a.edit(setAutomation(at, 'Tempo', 0, 120, false, '2'))
  a.edit(markNotation(at, 'timer', true))
  a.edit(editMeasure(0, 'duplicate'))
  const copy = reopen(a), second = { ...at, bar: 1 }
  expect(beat(copy).timer).toBe(0)
  expect(beat(copy, second).timer).toBe(2000)
  copy.edit(markNotation(second, 'timer', false))
  expect(beat(copy).showTimer).toBe(true)
  expect(beat(copy, second).showTimer).toBe(false)
  a.undo()
  expect(a.current.score.masterBars).toHaveLength(1)
  a.redo()
  expect(beat(a, second).timer).toBe(2000)
})

it('drives the notation controls through the GP edit callback', () => {
  const a = guitar(':8 0.1 0.1')
  const host = document.createElement('section')
  function show() {
    const { score, tree } = a.current
    host.replaceChildren()
    notationTools({ host, score, tree, engine, pos: at, place: gpPlace(tree, score, at), apply(change) {
      a.edit(change)
      show()
    } })
  }
  show()
  const choose = (key, value) => {
    const field = host.querySelector('[data-gp-field="' + key + '"]')
    field.value = value
    field.dispatchEvent(new Event('change'))
  }
  const press = key => host.querySelector('[data-gp-action="' + key + '"]').click()
  choose('beamMode', 'join')
  press('notationBeam')
  choose('stemMode', 'Downward')
  press('notationStem')
  choose('barreShape', 'full')
  choose('barreFret', '5')
  press('notationBarre')
  press('notationSlash')
  press('timer')
  expect(beat(reopen(a))).toMatchObject({ slashed: true, barreFret: 5, barreShape: engine.model.BarreShape.Full,
    showTimer: true, timer: 0, preferredBeamDirection: engine.rendering.BeamDirection.Down,
    beamingMode: modes.ForceMergeWithNext })
  press('removeTimer')
  expect(beat(a).showTimer).toBe(false)
})

it('rejects unplayable barres and unsupported beam pairs before changing a shared beat', () => {
  const a = guitar(':8 0.1 0.1 | :4 0.1 0.1')
  const before = a.current
  for (const fret of [0, 1.5, 200]) expect(() => a.edit(markNotation(at, 'barre', { shape: 'full', fret }))).toThrow()
  expect(() => a.edit(markNotation(at, 'beam', 'secondary'))).toThrow()
  expect(() => a.edit(markNotation({ ...at, beat: 1 }, 'beam', 'join'))).toThrow()
  expect(() => a.edit(markNotation({ ...at, anchor: 1, anchorBeat: 1 }, 'beam', 'split'))).toThrow()
  expect(() => a.edit(markNotation(at, 'stem', 'missing'))).toThrow()
  expect(a.current).toBe(before)
  expect(a.canUndo).toBe(false)
  const drum = open(String.raw`\instrument percussion :4 38`)
  expect(() => drum.edit(markNotation(at, 'barre', { shape: 'half', fret: 2 }))).toThrow()
})

it('rejects the whole transaction if a glyph disappears when the archive reopens', () => {
  const a = guitar(':4 0.1')
  const before = a.current
  let checked = false
  expect(() => a.edit((tree, score, ...args) => {
    const verify = markNotation(at, 'slash', true)(tree, score, ...args)
    one(gpPlace(tree, score, at).pulse, 'Slashed').remove()
    return next => { checked = true; verify(next) }
  })).toThrow()
  expect(checked).toBe(true)
  expect(a.current).toBe(before)
  expect(a.canUndo).toBe(false)
})
