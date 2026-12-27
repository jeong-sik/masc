// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { pendingInterpretation } from '../../../../tools/alphatex/studio-web/gp-interpretation-panel.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const deps = { engine, zip }
const open = source => openGpArchive(source, deps)
const guitar = body => open(String.raw`\track "A" \instrument 25 ` + body)
const reopen = a => open(a.current.bytes)
const style = (a, track = 0) => a.current.tree.interpretation.get(a.current.tree.order[track])
const played = (a, track = 0) => midiSourcePattern(importMidiSource(a.performance().bytes)).notes.filter(n => n.track === track)
const starts = a => Object.fromEntries(played(a).map(note => [note.pitch, note.start]))

function panel(a, write = change => a.edit(change)) {
  const host = document.createElement('section')
  document.body.append(host)
  onTestFinished(() => host.remove())
  const failures = []
  function select(track = 0, beat = 0) {
    gpInspector(host, 'performance', a.current, { ...at, track, beat }, (change, _move, afterWrite) => {
      try {
        write(change)
        afterWrite?.()
      } catch (error) {
        failures.push(error)
        select(track, beat)
        return false
      }
      select(track, beat)
      return true
    }, deps)
  }
  select()
  const field = id => host.querySelector('[data-gp-field="interpretation' + id + '"]')
  const action = id => host.querySelector('[data-gp-action="' + id + 'Interpretation"]')
  function input(key, value) {
    const item = field(key)
    item.value = String(value)
    item.dispatchEvent(new Event(item.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
  }
  const pending = () => pendingInterpretation(host, a.current.tree)
  return { host, field, action, input, failures, select, pending }
}

it('previews numerical examples and plays a GP copy with a reversible brush in either direction', () => {
  const a = guitar(':4 (0.1 0.2) r r r'), before = a.current, source = before.bytes.slice()
  const ui = panel(a)
  ui.input('Preset', 'pick')
  expect(ui.field('Accent').valueAsNumber).toBe(3)
  expect(ui.field('Palm').valueAsNumber).toBe(75)
  ui.input('Preset', 'fingers')
  expect(ui.field('Ring').checked).toBe(true)
  ui.input('Preset', 'strum')
  expect(ui.field('Brush').valueAsNumber).toBe(72)
  expect(ui.field('Ring').checked).toBe(false)
  expect(ui.pending()).toBe(true)
  expect(a.canUndo).toBe(false)
  expect(starts(a)).toEqual({ 59: 0, 64: 0 })
  ui.action('apply').click()
  expect(ui.failures).toEqual([])
  expect(ui.pending()).toBe(false)
  expect(starts(reopen(a))).toEqual({ 59: 0, 64: 72 })
  ui.input('Mode', 'key')
  ui.input('Brush', -96)
  ui.field('Ring').click()
  ui.action('apply').click()
  const copy = reopen(a)
  expect(style(copy)).toEqual({ accent: 2, palm: 100, brush: -96, ring: true, mode: 'key' })
  expect(starts(copy)).toEqual({ 59: 96, 64: 0 })
  expect(copy.current.score.tracks[0].staves[0].bars[0].voices[0].beats[0].brushType).toBe(engine.model.BrushType.None)
  expect(before.bytes).toEqual(source)
  a.undo()
  expect(starts(a)).toEqual({ 59: 0, 64: 72 })
  a.redo()
  ui.select()
  ui.action('reset').click()
  expect(style(reopen(a))).toBeUndefined()
  expect(starts(a)).toEqual({ 59: 0, 64: 0 })
})

it('keeps separate note and track edits and lets the individual duration take priority', () => {
  const a = guitar(':4 0.1 0.2 0.3 r'), ui = panel(a)
  ui.input('Preset', 'fingers')
  const duration = ui.host.querySelector('[data-gp-field=performanceDuration]')
  duration.value = '75'
  duration.dispatchEvent(new Event('input', { bubbles: true }))
  ui.host.querySelector('[data-gp-action=applyPerformance]').click()
  expect(style(a)).toBeUndefined()
  expect(ui.pending()).toBe(true)
  ui.select(0, 1)
  expect(ui.field('Ring').checked).toBe(true)
  ui.action('apply').click()
  const copy = reopen(a)
  expect(copy.current.tree.noteSound).toEqual(a.current.tree.noteSound)
  expect(played(copy).find(n => n.pitch === 64)).toMatchObject({ start: 0, duration: 720 })
  expect(played(copy).find(n => n.pitch === 59)).toMatchObject({ start: 960, duration: 1920 })
  a.undo()
  expect(style(a)).toBeUndefined()
  expect(played(a).find(n => n.pitch === 64).duration).toBe(720)
  expect(played(a).find(n => n.pitch === 59).duration).toBe(960)
})

it('preserves a copied track independently through reorder and deletion and leaves an empty part neutral', () => {
  const a = guitar(':4 0.1 r r r')
  a.edit(setMark(at, 'PalmMuted', true))
  const ui = panel(a)
  ui.input('Preset', 'pick')
  ui.action('apply').click()
  a.edit(copyTrack(at, { name: 'B', empty: false }))
  a.edit(copyTrack(at, { name: 'C', empty: true }))
  expect(style(a, 1)).toEqual(style(a))
  expect(style(a, 2)).toBeUndefined()
  ui.select(1)
  ui.input('Palm', 150)
  ui.action('apply').click()
  a.edit(moveTrack({ ...at, track: 1 }, 0))
  const copy = reopen(a)
  expect(style(copy, 0).palm).toBe(150)
  expect(style(copy, 1).palm).toBe(75)
  expect(played(copy, 0)[0].duration).toBeGreaterThan(played(copy, 1)[0].duration)
  a.edit(removeTrack(at))
  expect(style(reopen(a)).palm).toBe(75)
  expect(style(a, 1)).toBeUndefined()
})

it('follows only the live track identity for a draft and refuses a stale detached button', () => {
  const a = guitar(':4 0.1 r r r'), ui = panel(a)
  ui.input('Accent', 8)
  expect(pendingInterpretation(ui.host, reopen(a).current.tree)).toBe(false)
  const old = ui.action('apply')
  a.edit(copyTrack(at, { name: 'B', empty: false }))
  ui.select(1)
  const current = a.current
  old.click()
  expect(a.current).toBe(current)
  expect(ui.field('Accent').valueAsNumber).toBe(0)
  a.edit(moveTrack(at, 1))
  ui.select(1)
  expect(ui.field('Accent').valueAsNumber).toBe(8)
  a.edit(removeTrack({ ...at, track: 1 }))
  expect(ui.pending()).toBe(false)
  a.undo()
  ui.select(1)
  expect(ui.pending()).toBe(true)
  ui.action('discard').click()
  expect(ui.pending()).toBe(false)
  expect(ui.field('Accent').valueAsNumber).toBe(0)
})

it('restores only the pending fields on top of a different setting after undo', () => {
  const a = guitar(':4 (0.1 0.2) r r r'), ui = panel(a)
  ui.input('Preset', 'pick')
  ui.action('apply').click()
  ui.input('Brush', 120)
  a.undo()
  ui.select()
  expect(ui.field('Brush').valueAsNumber).toBe(120)
  expect(ui.field('Accent').valueAsNumber).toBe(0)
  expect(ui.field('Palm').valueAsNumber).toBe(100)
  ui.action('apply').click()
  expect(style(reopen(a))).toEqual({ accent: 0, palm: 100, brush: 120, ring: false, mode: 'string' })
})

it('rejects invalid settings, preserves a failed edit for retry and removes a neutral setting', () => {
  const a = guitar(':4 0.1 r r r'), before = a.current
  let lose = true
  const ui = panel(a, change => a.edit((...args) => {
    const verify = change(...args)
    if (lose) args[0].interpretation.clear()
    return verify
  }))
  for (const [name, value] of [['Accent', -1], ['Accent', 13], ['Palm', 24], ['Palm', 201],
    ['Brush', -241], ['Brush', 241], ['Brush', 1.5], ['Mode', 'unknown']]) {
    ui.input(name, value)
    expect(ui.action('apply').disabled).toBe(true)
    ui.action('discard').click()
    expect(ui.pending()).toBe(false)
  }
  ui.input('Accent', 12)
  ui.action('apply').click()
  expect(ui.failures).toHaveLength(1)
  expect(a.current).toBe(before)
  expect(a.canUndo).toBe(false)
  expect(ui.pending()).toBe(true)
  expect(ui.field('Accent').valueAsNumber).toBe(12)
  lose = false
  ui.action('apply').click()
  expect(style(reopen(a)).accent).toBe(12)
  ui.input('Accent', 0)
  ui.action('apply').click()
  expect(style(reopen(a))).toBeUndefined()
  expect(ui.pending()).toBe(false)
})

it('leaves track interpretation off the drum kit but keeps the selected note editable', () => {
  const a = open(String.raw`\track "Keys" \staff{score} \tuning piano \instrument 0 :4 c4 r r r
    \track "Kit" \instrument percussion :4 38 r r r`)
  const ui = panel(a)
  expect(ui.field('Mode').disabled).toBe(true)
  ui.input('Accent', 3)
  ui.action('apply').click()
  ui.select(1)
  expect(ui.action('apply')).toBeNull()
  expect(ui.host.querySelector('[data-gp-field=performanceDuration]').disabled).toBe(false)
  expect(style(a, 1)).toBeUndefined()
  expect(style(reopen(a)).accent).toBe(3)
})
