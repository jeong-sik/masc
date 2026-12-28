// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as quarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenCapacity } from '../../../../tools/alphatex/studio-web/gp-capacity.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { setAutomation, setMeasure, tempoAt } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { children, one } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const next = { ...at, bar: 1 }
const second = { ...at, track: 1 }
const open = source => openGpArchive(source, { engine, zip })
const ensemble = () => open('\\track "A" \\instrument 25 :4 0.1 | :1 0.1 ' +
  '\\track "B" \\instrument 25 :2 0.2 | :1 0.2')
const starts = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
  .map(note => note.start).sort((a, b) => a - b)

function meter(archive, pos) {
  const host = document.createElement('div')
  gpInspector(host, 'measures', archive.current, pos, edit => archive.edit(edit), { engine, zip })
  return { pickup: host.querySelector('[data-gp-field=pickup]'), apply: host.querySelector('[data-gp-action=meter]') }
}

it('returns to the first downbeat in a saved GP without changing the pickup or the selected sign', () => {
  const editor = ensemble()
  const opening = meter(editor, at)
  opening.pickup.click()
  opening.apply.click()
  const host = document.createElement('div')
  gpInspector(host, 'measures', editor.current, next, edit => editor.edit(edit), { engine, zip })
  host.querySelector('[data-gp-field=jump]').value = 'DaCapo'
  host.querySelector('[data-gp-action=repeat]').click()
  const bytes = editor.current.bytes.slice()
  const copy = open(bytes)
  const order = () => copy.performance().bars.map(({ index }) => index)
  expect(order()).toEqual([0, 1, 1])
  expect(starts(copy)).toEqual([0, 0, 2 * quarter, 2 * quarter, 6 * quarter, 6 * quarter])
  expect(copy.current.score.masterBars[1].directions.has(engine.model.Direction.JumpDaCapo)).toBe(true)
  expect(copy.current.bytes).toEqual(bytes)
  const clear = meter(copy, at)
  clear.pickup.click()
  clear.apply.click()
  expect(order()).toEqual([0, 1, 0, 1])
  copy.undo()
  expect(order()).toEqual([0, 1, 1])
  expect(copy.current.bytes).toEqual(bytes)
  copy.redo()
  expect(order()).toEqual([0, 1, 0, 1])
})

it('keeps an explicit first-bar repeat and takes da capo only on its final pass', () => {
  const archive = open('\\track "Lead" \\instrument 25 :4 0.1 | :1 1.1 | :1 2.1')
  archive.edit(setMeasure(at, { pickup: true, start: true }))
  archive.edit(setMeasure(next, { times: 2, jump: 'DaCapo' }))
  const copy = open(archive.current.bytes)
  expect(copy.performance().bars.map(b => b.index)).toEqual([0, 1, 0, 1, 1, 2])
  expect(starts(copy)).toEqual([0, 1, 5, 6, 10, 14].map(n => n * quarter))
})

it('uses the longest written staff, keeps the meter, and restores both tracks and the original bytes', () => {
  const archive = ensemble()
  const source = archive.current.bytes.slice()
  const before = starts(archive)
  expect(before).toEqual([0, 0, 4 * quarter, 4 * quarter])
  expect(meter(archive, next).pickup).toBeNull()
  const form = meter(archive, at)
  expect(form.pickup.checked).toBe(false)
  form.pickup.click()
  form.apply.click()
  const saved = archive.current.bytes.slice()
  const copy = open(saved)
  const { tree, score } = copy.current
  expect(children(one(tree.root, 'MasterTrack'), 'Anacrusis')).toHaveLength(1)
  expect(meter(copy, second).pickup.checked).toBe(true)
  expect(score.masterBars.map(bar => bar.isAnacrusis)).toEqual([true, false])
  expect(score.masterBars[0].calculateDuration(false)).toBe(4 * quarter)
  expect(writtenCapacity(score, at)).toMatchObject({ status: 'pickup', fillable: false, used: 1 })
  expect(writtenMusic(copy.current).state(at).nextBar.startTick).toBe(2 * quarter)
  expect(starts(copy)).toEqual([0, 0, 2 * quarter, 2 * quarter])
  const clear = meter(copy, second)
  clear.pickup.click()
  clear.apply.click()
  const ordinary = open(copy.current.bytes)
  expect(one(one(ordinary.current.tree.root, 'MasterTrack'), 'Anacrusis')).toBeUndefined()
  expect(starts(ordinary)).toEqual(before)
  archive.undo()
  expect(archive.current.bytes).toEqual(source)
  expect(starts(archive)).toEqual(before)
  archive.redo()
  expect(archive.current.bytes).toEqual(saved)
  expect(starts(archive)).toEqual([0, 0, 2 * quarter, 2 * quarter])
})

it('uses the new time signature, follows the longest voice, and keeps a point inside the pickup on its beat', () => {
  const archive = open('\\track "A" \\instrument 25 :4 0.1 | :1 0.1')
  archive.edit(editBeat(at, 'voice', { duration: 'Half' }))
  archive.edit(setMeasure(at, { numerator: 3, pickup: true }))
  archive.edit(setAutomation(at, 'Tempo', 0.25, 80))
  archive.edit(editBeat({ ...at, voice: 1 }, 'rhythm', { duration: 'Quarter' }))
  const copy = open(archive.current.bytes)
  expect(copy.current.score.masterBars[0].calculateDuration(false)).toBe(3 * quarter)
  expect(copy.current.score.masterBars[1].start).toBe(quarter)
  expect(tempoAt(copy.current.tree, 0, 0.25).bpm).toBe('80')
  expect(starts(copy)).toEqual([0, quarter])
})

it('rejects other bars, invalid flags, free time and overflow without spending an undo entry', () => {
  const archive = ensemble()
  const before = archive.current
  expect(() => archive.edit(setMeasure(next, { pickup: true }))).toThrow(/첫 마디/)
  expect(() => archive.edit(setMeasure(at, { pickup: 'false' }))).toThrow(/못갖춘마디/)
  expect(() => archive.edit(setMeasure(at, { pickup: true, free: true }))).toThrow(/자유 박자/)
  expect(() => archive.edit(setMeasure(at, { numerator: 1, pickup: true }))).toThrow(/박자표/)
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
})

for (const [type, value] of [['Tempo', 80], ['SustainPedal', 'down']]) {
  it('checks new ' + type + ' points even when the opening is still two beats long', () => {
    const archive = ensemble()
    archive.edit(setMeasure(at, { pickup: true }))
    archive.edit(setAutomation(second, type, 0.25, value))
    const copy = open(archive.current.bytes)
    const before = copy.current
    expect(() => copy.edit(setAutomation(second, type, 0.5, value))).toThrow(/변화 지점/)
    expect(copy.current).toBe(before)
    expect(copy.canUndo).toBe(false)
  })

  it('preserves the redo chain when a shorter opening would strand a ' + type + ' point', () => {
    const archive = ensemble()
    archive.edit(setAutomation(second, type, 0.5, value))
    archive.edit(setMeasure(at, { double: true }))
    archive.undo()
    const before = archive.current
    expect(() => archive.edit(setMeasure(at, { pickup: true }))).toThrow(/변화 지점/)
    expect(archive.current).toBe(before)
    expect(archive.canRedo).toBe(true)
    archive.redo()
    expect(archive.current.score.masterBars[0].isAnacrusis).toBe(false)
    archive.edit(setAutomation(second, type, 0.5, null))
    archive.edit(setAutomation(second, type, 0.375, value))
    archive.edit(setMeasure(at, { pickup: true }))
    const held = archive.current
    expect(() => archive.edit(editBeat(second, 'rhythm', { duration: 'Quarter' }))).toThrow(/변화 지점/)
    expect(archive.current).toBe(held)
    expect(open(archive.current.bytes).current.score.masterBars[1].start).toBe(2 * quarter)
  })
}

it('deleting the pickup makes an equally short second measure ordinary, with its own tempo', () => {
  const archive = open('\\track "A" \\instrument 25 :4 0.1 | :4 0.1 | :1 0.1')
  archive.edit(setAutomation(next, 'Tempo', 0.75, 88))
  archive.edit(setMeasure(at, { pickup: true }))
  const before = archive.current.bytes.slice()
  archive.edit(editMeasure(0, 'remove'))
  const copy = open(archive.current.bytes)
  expect(copy.current.score.masterBars[0].isAnacrusis).toBe(false)
  expect(tempoAt(copy.current.tree, 0, 0.75).bpm).toBe('88')
  expect(starts(copy)).toEqual([0, 4 * quarter])
  archive.undo()
  expect(archive.current.bytes).toEqual(before)
})
