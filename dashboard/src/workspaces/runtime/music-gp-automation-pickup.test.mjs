// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { automationLane } from '../../../../tools/alphatex/studio-web/gp-automation.mjs'
import { pointEditor } from '../../../../tools/alphatex/studio-web/gp-automation-panel.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { setAutomation, tempoAt } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editSound, soundPoints } from '../../../../tools/alphatex/studio-web/gp-sound-change.mjs'
import { writtenTempo } from '../../../../tools/alphatex/studio-web/gp-transport-time.mjs'

const open = (data = '\\ac \\ts 2 4 :8 0.1 r 0.1 | :2 0.1') => openGpArchive(data, { engine, zip })
const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 2, note: 0 }
const sounds = ({ current }) => soundPoints(current.tree, current.score, at.track)
const events = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).events
const played = (all, type, data) => all.filter(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === type &&
  data.every((value, i) => e.bytes[i + 1] === value)).map(e => e.tick)

it('uses the selected pickup beat for native graph points and actual length for Studio controls', () => {
  const archive = open()
  archive.edit(setAutomation(at, 'Tempo', 0, 120, true, '2'))
  const host = document.body.appendChild(document.createElement('div'))
  onTestFinished(() => host.remove())
  const errors = []
  const draw = pointEditor(host, engine, change => {
    archive.edit(change)
    draw(archive.current, at)
    return true
  }, message => errors.push(message))
  draw(archive.current, at)
  const field = name => host.querySelector('[data-curve=' + name + ']')
  function select(kind) {
    field('kind').value = kind
    field('kind').dispatchEvent(new Event('change'))
    field('here').click()
    expect(field('position').valueAsNumber).toBeCloseTo(200 / 3)
  }
  select('tempo')
  field('value').value = '80'
  field('apply').click()
  select('sound')
  field('program').value = '46'
  field('apply').click()
  select('volume')
  field('position').value = '50'
  field('value').value = '31'
  field('apply').click()
  expect(errors).toEqual([])

  const saved = open(archive.current.bytes)
  const { tree, score, mix } = saved.current
  expect(tempoAt(tree, 0, 0.5).bpm).toBe('80')
  expect(sounds(saved)).toMatchObject([{ bar: 0, position: 0.5, value: 46 }])
  expect(mix).toMatchObject([{ kind: 'volume', position: 0.5, value: 31 }])
  expect(writtenTempo(score)({ ...at, beat: 1 })).toBe(100)
  expect(writtenTempo(score)(at)).toBe(80)
  expect(writtenMusic(saved.current).state(at).song.tempos).toContainEqual({ tick: 960, bpm: 80 })
  const all = events(saved)
  expect(played(all, 0xc0, [46])).toEqual([960])
  expect(played(all, 0xb0, [7, 31])).toEqual([720])
  expect(all.map(tempoEvent).filter(Boolean).at(-1)).toMatchObject({ tick: 960, value: 80 })
})

it('writes, reads and removes the same pickup percentage for a tempo and a pedal in the inspector', () => {
  function middle(archive) {
    const host = document.createElement('section')
    gpInspector(host, 'text', archive.current, at, change => archive.edit(change), { engine, zip })
    const field = name => host.querySelector('[data-gp-field=' + name + ']')
    field('position').value = '50'
    field('position').dispatchEvent(new Event('change'))
    return { field, apply: name => host.querySelector('[data-gp-action=' + name + ']').click() }
  }
  const archive = open()
  const original = archive.current.bytes.slice()
  const input = middle(archive)
  input.field('tempo').value = '75'
  input.apply('tempo')
  input.field('pedal').value = 'down'
  input.apply('pedal')
  const saved = open(archive.current.bytes)
  const check = middle(saved)
  expect(check.field('tempo').value).toBe('75')
  expect(check.field('pedal').value).toBe('down')
  expect(tempoAt(saved.current.tree, 0, 0.375).bpm).toBe('75')
  const all = events(saved)
  expect(all.map(tempoEvent).filter(Boolean)).toContainEqual(expect.objectContaining({ tick: 720, value: 75 }))
  expect(played(all, 0xb0, [64, 127])).toEqual([720])
  check.apply('removeTempo')
  check.field('pedal').value = ''
  check.apply('pedal')
  expect(played(events(saved), 0xb0, [64, 127])).toEqual([])
  expect(tempoAt(saved.current.tree, 0, 0.375).bpm).toBe('')
  archive.undo()
  archive.undo()
  expect(archive.current.bytes).toEqual(original)
})

it('preserves the original GP ratio on a value edit and moves the point into a full bar', () => {
  const archive = open()
  const position = 0.5 - Number.EPSILON / 4
  archive.edit(editSound(0, null, { bar: 0, position, value: 29 }))
  const lane = () => automationLane(archive.current, engine, 0, 'sound')
  const source = lane()
  archive.edit(source.edit(source.points[0], { ...source.points[0], value: 35 }))
  expect(sounds(open(archive.current.bytes))[0]).toMatchObject({ position, value: 35 })
  const current = lane()
  archive.edit(current.edit(current.points[0], { bar: 1, position: 0.5, value: 35 }))
  expect(played(events(archive), 0xc0, [35])).toEqual([2400])
  archive.undo()
  expect(played(events(archive), 0xc0, [35])).toEqual([960])
  archive.redo()
  expect(sounds(open(archive.current.bytes))[0]).toMatchObject({ bar: 1, position: 0.5 })
})

it('compares sound switches at actual MIDI ticks and rejects invalid graph edits atomically', () => {
  const archive = open()
  function add(position, value) {
    archive.edit(editSound(0, null, { bar: 0, position, value }))
  }
  add(0.5001, 40)
  add(0.5003, 41)
  const before = archive.current
  expect(played(events(archive), 0xc0, [40])).toEqual([960])
  expect(played(events(archive), 0xc0, [41])).toEqual([961])
  expect(() => add(0.50036, 42)).toThrow(/MIDI/)
  const lane = automationLane(before, engine, 0, 'tempo')
  expect(() => archive.edit(lane.edit(null, { bar: 0, position: 1, value: 88 }))).toThrow()
  expect(() => archive.edit(lane.edit(null, { bar: 2, position: 0, value: 88 }))).toThrow()
  expect(archive.current).toBe(before)
})
