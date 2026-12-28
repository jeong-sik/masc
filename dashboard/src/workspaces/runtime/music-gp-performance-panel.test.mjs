// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { beatIn } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { performanceSelection } from '../../../../tools/alphatex/studio-web/gp-performance-edit.mjs'
import { pendingPerformance } from '../../../../tools/alphatex/studio-web/gp-performance-panel.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { attr, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open(String.raw`\track "A" \instrument 25 ` + body)
const reopen = a => open(a.current.bytes)
const beat = (a, pos) => beatIn(a.current.score, { ...at, ...pos })
const played = a => midiSourcePattern(importMidiSource(a.performance().bytes)).notes
const id = ({ tree, score }, pos) => attr(gpPlace(tree, score, { ...at, ...pos }).head, 'id')
const sound = (a, pos) => a.current.tree.noteSound.get(id(a.current, pos))

function editor(a, start = {}) {
  const host = document.createElement('section')
  document.body.append(host)
  onTestFinished(() => host.remove())
  const failures = []
  function select(pos) {
    gpInspector(host, 'performance', a.current, { ...at, ...pos }, (change, move, afterWrite) => {
      try {
        a.edit(change)
        afterWrite?.()
      } catch (error) {
        failures.push(error)
        select(pos)
        return false
      }
      select({ ...pos, ...move })
      return true
    }, { engine, zip })
  }
  select(start)
  const field = key => host.querySelector('[data-gp-field="performance' + key + '"]')
  const button = name => host.querySelector('[data-gp-action="' + name + '"]')
  const press = name => button(name).click()
  const input = (key, value) => {
    const node = field(key)
    node.value = String(value)
    node.dispatchEvent(new Event(node.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
  }
  return { field, button, press, input, select, failures, pending: () => pendingPerformance(host, a.current.tree) }
}

it('writes a single attack from the inspector, plays it from a copy and restores the original GP and rhythm', () => {
  const start = { beat: 1 }
  const source = guitar(':4 r 0.1 r r').current.bytes, original = source.slice()
  const a = open(source), [plain] = played(a), ui = editor(a, start)
  ui.input('Duration', 125)
  ui.input('Offset', -120)
  ui.input('Db', -6)
  expect(ui.pending()).toBe(true)
  expect(a.dirty).toBe(false)
  ui.field('Db').focus()
  ui.field('Db').dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
  expect(ui.failures).toEqual([])
  expect(ui.pending()).toBe(false)
  expect(document.activeElement).toBe(ui.field('Db'))
  const saved = reopen(a)
  expect(sound(saved, start)).toEqual({ duration: 125, offset: -120, db: -6 })
  expect(beat(saved, start)).toMatchObject({ duration: engine.model.Duration.Quarter, playbackStart: 960, playbackDuration: 960 })
  expect(played(saved)[0]).toMatchObject({ start: 840, duration: 1200, velocity: Math.round(plain.velocity * 10 ** -0.3) })
  expect(source).toEqual(original)
  a.undo()
  expect(a.current.bytes).toEqual(original)
  expect(a.canUndo).toBe(false)
  a.redo()
  ui.select(start)
  expect(ui.field('Offset').valueAsNumber).toBe(-120)
  ui.input('Duration', 100)
  ui.input('Offset', 0)
  ui.input('Db', 0)
  ui.press('applyPerformance')
  expect(reopen(a).current.tree.noteSound.size).toBe(0)
  expect(played(a)).toEqual([plain])
  ui.input('Duration', 1200)
  ui.input('Offset', -960)
  ui.input('Db', 15)
  ui.press('applyPerformance')
  expect(played(reopen(a))[0]).toMatchObject({ start: 0, duration: 11520, velocity: 127 })
})

it('changes only the requested chord field on a shared beat and resets the whole chord in one edit', () => {
  const a = guitar(':4 (0.1 0.2) r r r'), ui = editor(a)
  ui.input('Duration', 65)
  ui.input('Offset', 30)
  ui.press('applyPerformance')
  a.edit(editMeasure(0, 'duplicate'))
  const second = { bar: 1 }, other = { bar: 1, note: 1 }
  expect(id(a.current, at)).toBe(id(a.current, second))
  ui.select(second)
  ui.input('Scope', 'chord')
  expect(ui.field('Duration').value).toBe('')
  expect(ui.field('Offset').value).toBe('')
  ui.input('Db', -5)
  ui.press('applyPerformance')
  const copy = reopen(a)
  expect(id(copy.current, at)).not.toBe(id(copy.current, second))
  expect(sound(copy, at)).toEqual({ duration: 65, offset: 30, db: 0 })
  expect(sound(copy, { note: 1 })).toBeUndefined()
  expect(sound(copy, second)).toEqual({ duration: 65, offset: 30, db: -5 })
  expect(sound(copy, other)).toEqual({ duration: 100, offset: 0, db: -5 })
  expect(ui.field('Scope').value).toBe('chord')
  ui.press('resetPerformance')
  expect(sound(a, second)).toBeUndefined()
  expect(sound(a, other)).toBeUndefined()
  expect(sound(a, at)).toEqual(sound(copy, at))
  a.undo()
  expect(sound(a, second)).toEqual(sound(copy, second))
  expect(sound(a, other)).toEqual(sound(copy, other))
})

it.each(['measure', 'beat'])('edits a surviving attack after removing a shared %s', kind => {
  const a = guitar(':4 0.1 r r')
  const apply = patch => a.edit(performanceSelection({ ...a.current, pos: at, engine }, 'note').change(patch))
  apply({ duration: 75, offset: 24 })
  if (kind === 'measure') {
    a.edit(editMeasure(0, 'duplicate'))
    a.edit(editMeasure(0, 'remove'))
  } else {
    a.edit(editBeat(at, 'duplicate'))
    a.edit(editBeat({ ...at, beat: 1 }, 'rhythm', { duration: 'Half' }))
    a.edit(editBeat(at, 'remove'))
  }
  const written = kind === 'measure' ? 960 : 1920
  apply({ duration: 50 })
  expect(played(reopen(a))[0]).toMatchObject({ start: 24, duration: written / 2 })
  apply({ duration: 100, offset: 0, db: 0 })
  expect(played(reopen(a))[0]).toMatchObject({ start: 0, duration: written })
  a.undo()
  expect(played(reopen(a))[0]).toMatchObject({ start: 24, duration: written / 2 })
  a.redo()
  expect(sound(reopen(a), at)).toBeUndefined()
})

it('uses both ends of a backward beat selection in one voice, then all voices in selected bars only', () => {
  const a = guitar(String.raw`\voice :2 0.1 0.1 | :2 0.1 0.1 | :1 0.1
    \voice :1 0.2 | :1 0.2 | :1 0.2 \track "B" \instrument 25 :1 0.2 | :1 0.2 | :1 0.2`)
  const ui = editor(a, { beat: 1, anchor: 1, anchorBeat: 0 })
  expect(ui.field('Scope').value).toBe('beats')
  ui.input('Db', 5)
  ui.press('applyPerformance')
  expect(sound(a, { beat: 1 })).toEqual({ duration: 100, offset: 0, db: 5 })
  expect(sound(a, { bar: 1 })).toEqual(sound(a, { beat: 1 }))
  expect(sound(a, at)).toBeUndefined()
  expect(sound(a, { bar: 1, beat: 1 })).toBeUndefined()
  expect(sound(a, { voice: 1 })).toBeUndefined()
  ui.select({ bar: 1, anchor: 0 })
  expect(ui.field('Scope').value).toBe('bars')
  ui.input('Duration', 50)
  ui.press('applyPerformance')
  const copy = reopen(a)
  for (const bar of [0, 1]) {
    expect(sound(copy, { bar, beat: 1 - bar })).toEqual({ duration: 50, offset: 0, db: 5 })
    expect(sound(copy, { bar, beat: bar })).toEqual({ duration: 50, offset: 0, db: 0 })
    expect(sound(copy, { bar, voice: 1 })).toEqual({ duration: 50, offset: 0, db: 0 })
    expect(sound(copy, { bar, track: 1 })).toBeUndefined()
  }
  expect(sound(copy, { bar: 2 })).toBeUndefined()
  expect(sound(copy, { bar: 2, voice: 1 })).toBeUndefined()
  a.undo()
  expect(sound(a, { bar: 1 }).duration).toBe(100)
  expect(sound(a, { voice: 1 })).toBeUndefined()
})

it('skips linked destinations, grace notes, brushes, arpeggios and rests in a mixed range', () => {
  const a = guitar(':4 0.1 0.1 0.1 2.1 | :4 (0.1 0.2) (0.1 0.2) 0.1{gr} 0.1 r')
  a.edit(tieForward(at))
  a.edit(setMark({ ...at, beat: 2 }, 'SlideOut', '2'))
  a.edit(setMark({ ...at, bar: 1 }, 'Brush', 'Down'))
  a.edit(setMark({ ...at, bar: 1, beat: 1 }, 'Arpeggio', 'Up'))
  const ui = editor(a, { anchor: 1 })
  ui.input('Db', -3)
  ui.press('applyPerformance')
  expect(ui.failures).toEqual([])
  const copy = reopen(a)
  for (const pos of [at, { beat: 2 }, { bar: 1, beat: 3 }])
    expect(sound(copy, pos)).toEqual({ duration: 100, offset: 0, db: -3 })
  for (const pos of [{ beat: 1 }, { beat: 3 }, { bar: 1 }, { bar: 1, beat: 1 }, { bar: 1, beat: 2 }, { bar: 1, beat: 4 }]) {
    ui.select(pos)
    expect(ui.field('Duration').disabled).toBe(true)
    expect(ui.button('applyPerformance').disabled).toBe(true)
    expect(ui.button('resetPerformance').disabled).toBe(true)
    expect(sound(copy, pos)).toBeUndefined()
  }
  expect(beat(copy, at).notes[0].tieDestination).toBe(beat(copy, { beat: 1 }).notes[0])
  expect(beat(copy, { beat: 2 }).notes[0].slideTarget).toBe(beat(copy, { beat: 3 }).notes[0])
  expect(copy.current.tree.noteSound.size).toBe(3)
})

it('blocks invalid edits and keeps the draft after playback rejects a negative attack', () => {
  const a = guitar(':4 0.1 r r r'), before = a.current, ui = editor(a)
  for (const [key, value, original] of [['Duration', 24, 100], ['Duration', 1201, 100],
    ['Offset', -961, 0], ['Offset', 961, 0], ['Db', 1.5, 0], ['Db', 16, 0], ['Db', -16, 0]]) {
    ui.input(key, value)
    expect(ui.button('applyPerformance').disabled).toBe(true)
    ui.press('applyPerformance')
    ui.input(key, original)
    expect(ui.pending()).toBe(false)
  }
  ui.input('Duration', '')
  expect(ui.pending()).toBe(false)
  ui.press('resetPerformance')
  expect(ui.field('Duration').valueAsNumber).toBe(100)
  expect(a.current).toBe(before)
  ui.input('Duration', 25)
  ui.input('Db', -15)
  ui.input('Offset', -1)
  ui.press('applyPerformance')
  expect(ui.failures).toHaveLength(1)
  expect(a.current).toBe(before)
  expect(a.canUndo).toBe(false)
  expect(ui.pending()).toBe(true)
  expect(ui.field('Offset').valueAsNumber).toBe(-1)
  ui.input('Offset', 960)
  ui.press('applyPerformance')
  expect(sound(reopen(a), at)).toEqual({ duration: 25, offset: 960, db: -15 })
  expect(ui.pending()).toBe(false)
})

it('restores drafts on return and moves only changed fields after another edit reused the position', () => {
  const a = guitar(':4 0.1 0.1 r r'), ui = editor(a)
  ui.input('Db', -4)
  const stale = ui.button('applyPerformance')
  ui.select({ beat: 1 })
  stale.click()
  expect(a.canUndo).toBe(false)
  expect(ui.field('Db').valueAsNumber).toBe(0)
  ui.select(at)
  expect(ui.field('Db').valueAsNumber).toBe(-4)
  const second = id(a.current, { beat: 1 })
  a.edit(editBeat(at, 'remove'))
  expect(id(a.current, at)).toBe(second)
  ui.select(at)
  expect(ui.field('Db').valueAsNumber).toBe(0)
  expect(ui.pending()).toBe(true)
  ui.input('Duration', 60)
  ui.press('applyPerformance')
  ui.press('restorePerformanceDraft')
  expect(ui.field('Db').valueAsNumber).toBe(-4)
  expect(ui.field('Duration').valueAsNumber).toBe(60)
  expect(sound(a, at).db).toBe(0)
  ui.press('applyPerformance')
  expect(sound(reopen(a), at)).toEqual({ duration: 60, offset: 0, db: -4 })
  expect(ui.pending()).toBe(false)
  ui.input('Offset', 70)
  ui.press('discardPerformanceDraft')
  expect(ui.field('Offset').valueAsNumber).toBe(0)
  expect(ui.pending()).toBe(false)
})

it('keeps one chord draft across note cursors and isolates drafts from a newly opened archive', () => {
  const a = guitar(':4 (0.1 0.2) r r r'), ui = editor(a)
  ui.input('Scope', 'chord')
  ui.input('Duration', 55)
  ui.select({ note: 1 })
  expect(ui.field('Duration').valueAsNumber).toBe(100)
  ui.input('Scope', 'chord')
  expect(ui.field('Duration').valueAsNumber).toBe(55)
  const host = ui.field('Duration').closest('section')
  const other = reopen(a)
  expect(pendingPerformance(host, other.current.tree)).toBe(false)
  gpInspector(host, 'performance', other.current, at, change => other.edit(change), { engine, zip })
  ui.input('Scope', 'chord')
  ui.press('restorePerformanceDraft')
  expect(ui.field('Duration').valueAsNumber).toBe(100)
  expect(pendingPerformance(host, other.current.tree)).toBe(false)
  expect(a.canUndo).toBe(false)
})

it('rolls back if the encoder loses a sound and refuses a selection from another score', () => {
  const a = guitar(':1 0.1'), before = a.current
  const edit = performanceSelection({ ...before, pos: at, engine }, 'note').change({ db: 7 })
  expect(() => a.edit((...args) => {
    const verify = edit(...args)
    args[0].noteSound.clear()
    return verify
  })).toThrow()
  expect(a.current).toBe(before)
  expect(a.canUndo).toBe(false)
  const other = open(before.bytes)
  expect(() => other.edit(edit)).toThrow()
  expect(other.canUndo).toBe(false)
})
