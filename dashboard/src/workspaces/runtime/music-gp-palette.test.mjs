// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { beatIn } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { writtenEntry } from '../../../../tools/alphatex/studio-web/gp-entry.mjs'
import { editingPalette } from '../../../../tools/alphatex/studio-web/gp-palette.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { append, gpPlace, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0, anchor: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open(String.raw`\track "A" \instrument 25 ` + body)
const reopen = a => open(a.current.bytes)
const beat = (a, pos) => beatIn(a.current.score, { ...at, ...pos })
const heard = a => midiSourcePattern(importMidiSource(a.performance().bytes)).notes
const key = (target, key) => target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))

function editor(archive, start = {}, commit) {
  const host = document.createElement('section'), paper = document.createElement('div')
  paper.tabIndex = 0
  paper.dataset.gp = 'paper'
  const inspector = document.createElement('input'), panels = [], failures = []
  document.body.append(host, paper, inspector)
  let pos = { ...at, ...start }
  const position = () => pos
  const fail = error => failures.push(error)
  const focus = () => paper.focus()
  const openPanel = name => { panels.push(name); inspector.focus() }
  function select(move = {}) {
    pos = { ...pos, ...move, anchor: move.anchor ?? move.bar ?? pos.anchor }
    entry.cancel(true, move.inputString)
    palette.update(archive.current, pos)
  }
  function apply(change, move) {
    archive.edit(change)
    select(move)
    return true
  }
  const entry = writtenEntry({ archive, position, select, apply, report() {}, changed() {}, fail })
  paper.onkeydown = e => entry.handle(e)
  const palette = editingPalette(host, {
    engine, select, apply, openPanel, focus, commit: commit ?? entry.commit, fail, string: () => entry.state().string,
  })
  select()
  onTestFinished(() => {
    entry.cancel()
    palette.destroy()
    host.remove()
    paper.remove()
    inspector.remove()
  })
  const button = id => host.querySelector('[data-palette="' + id + '"]')
  const press = id => button(id).click()
  const active = id => button(id).getAttribute('aria-pressed')
  return { host, paper, inspector, panels, position, select, failures, button, press, active, destroy: palette.destroy }
}

it('finishes a pending fret, then edits the new chord and its newly selected string', () => {
  const a = guitar(':4 0.1 r r r'), before = a.current.bytes.slice(), ui = editor(a)
  ui.paper.focus()
  key(ui.paper, 'ArrowDown')
  expect(ui.button('PalmMuted').disabled).toBe(true)
  key(ui.paper, '3')
  expect(a.canUndo).toBe(false)
  const down = new MouseEvent('mousedown', { bubbles: true, cancelable: true })
  ui.button('durationEighth').dispatchEvent(down)
  expect(down.defaultPrevented).toBe(true)
  ui.press('durationEighth')
  expect(ui.position().note).toBe(1)
  expect(ui.active('durationEighth')).toBe('true')
  expect(document.activeElement).toBe(ui.paper)
  ui.press('PalmMuted')
  const played = reopen(a)
  expect(beat(played).duration).toBe(8)
  expect(beat(played).notes.map(n => [n.string, n.fret, n.isPalmMute])).toEqual([[6, 0, false], [5, 3, true]])
  expect(heard(played).map(note => note.pitch).sort()).toEqual([62, 64])
  expect(ui.active('PalmMuted')).toBe('true')
  a.undo()
  ui.select()
  expect(ui.active('PalmMuted')).toBe('false')
  a.undo()
  expect(beat(a).duration).toBe(4)
  expect(beat(a).notes[1].fret).toBe(3)
  a.undo()
  expect(a.current.bytes).toEqual(before)
  expect(ui.failures).toEqual([])
})

it('keeps an empty string selected while changing the duration before typing a fret', () => {
  const a = guitar(':4 0.1 r r r'), ui = editor(a)
  key(ui.paper, 'ArrowDown')
  key(ui.paper, 'ArrowDown')
  ui.press('durationEighth')
  key(ui.paper, '3')
  key(ui.paper, 'Enter')
  const chord = beat(reopen(a))
  expect(chord.duration).toBe(8)
  expect(chord.notes.map(note => [note.string, note.fret])).toEqual([[6, 0], [4, 3]])
  expect(ui.failures).toEqual([])
})

it('stops a second action when a pending fret cannot replace a tied note, and respects the save lock', () => {
  const a = guitar(':4 0.1 0.1 r r')
  a.edit(tieForward(at))
  const before = a.current, ui = editor(a)
  expect(ui.active('tie')).toBe('true')
  expect(ui.button('rest').disabled).toBe(true)
  expect(ui.button('deleteBeat').disabled).toBe(true)
  key(ui.paper, '3')
  ui.press('durationHalf')
  expect(ui.failures).toHaveLength(1)
  expect(a.current).toBe(before)
  ui.host.inert = true
  ui.press('tie')
  ui.press('panelText')
  expect(ui.panels).toEqual([])
  expect(a.current).toBe(before)
  ui.host.inert = false
  ui.press('tie')
  expect(ui.button('rest').disabled).toBe(false)
  ui.press('rest')
  expect(beat(reopen(a)).isRest).toBe(true)
  expect(beat(a, { beat: 1 }).notes[0].isTieDestination).toBe(false)
})

it('materializes the selected empty voice and protects the last beat and other voices', () => {
  const a = guitar(':1 0.1'), ui = editor(a, { anchorBeat: 0 })
  ui.press('voice4')
  expect(a.canUndo).toBe(false)
  expect(ui.active('voice4')).toBe('true')
  expect(ui.button('Staccato').disabled).toBe(true)
  expect(ui.button('dynamicFF').disabled).toBe(true)
  ui.press('durationHalf')
  expect(beat(a, { voice: 3 })).toMatchObject({ duration: 2, isRest: true })
  expect(ui.active('rest')).toBe('true')
  ui.press('addBeat')
  expect(ui.position()).toMatchObject({ voice: 3, beat: 1 })
  expect(beat(reopen(a), { voice: 3, beat: 1 }).duration).toBe(2)
  ui.press('deleteBeat')
  expect(ui.position().beat).toBe(0)
  expect(ui.button('deleteBeat').disabled).toBe(true)
  ui.press('voice1')
  ui.press('copyBeat')
  ui.press('deleteNote')
  const copy = reopen(a)
  expect(beat(copy).notes[0].realValue).toBe(64)
  expect(beat(copy, { beat: 1 }).isRest).toBe(true)
  expect(beat(copy, { voice: 3 }).duration).toBe(2)
  expect(ui.failures).toEqual([])
})

it('edits a backward beat range atomically and preserves its tie, shared beats, other voices and other tracks', () => {
  const a = guitar(String.raw`\voice :2 0.1 0.1 \voice :1 0.2 \track "B" \instrument 25 :1 0.3`)
  a.edit(editMeasure(0, 'duplicate'))
  a.edit(tieForward({ ...at, beat: 1 }))
  const span = { beat: 1, anchor: 1, anchorBeat: 0 }, ui = editor(a, span)
  ui.press('durationEighth')
  const firstChange = a.current
  ui.press('durationEighth')
  expect(a.current).toBe(firstChange)
  ui.press('dot')
  ui.press('triplet')
  ui.press('dynamicFF')
  const copy = reopen(a)
  const first = beat(copy, span), last = beat(copy, { bar: 1 })
  for (const b of [first, last]) expect(b).toMatchObject({ duration: 8, dots: 1, tupletNumerator: 3,
    tupletDenominator: 2, dynamics: engine.model.DynamicValue.FF })
  expect(first.notes[0].tieDestination).toBe(last.notes[0])
  for (const pos of [at, { bar: 1, beat: 1 }]) {
    expect(beat(copy, pos)).toMatchObject({ duration: 2, dots: 0, hasTuplet: false })
    expect(beat(copy, { bar: pos.bar, voice: 1 }).duration).toBe(1)
    expect(beat(copy, { bar: pos.bar, track: 1 }).duration).toBe(1)
  }
  ui.select({ beat: 0, anchorBeat: 1 })
  expect(ui.active('durationEighth')).toBe('mixed')
  expect(ui.active('dynamicFF')).toBe('mixed')
  ui.press('dynamicPPP')
  for (const bar of [0, 1]) for (const index of [0, 1])
    expect(beat(a, { bar, beat: index }).dynamics).toBe(engine.model.DynamicValue.PPP)
  a.undo()
  ui.select()
  expect(ui.active('dynamicFF')).toBe('mixed')
  expect(ui.failures).toEqual([])
})

it('toggles range notation on the eligible beam edges and keeps effects local to the current note', () => {
  const a = guitar(':16 0.1 0.1 0.1 0.1'), ui = editor(a, { anchorBeat: 2 })
  ui.press('beamJoin')
  ui.press('slash')
  ui.press('stemDown')
  ui.press('Accent')
  ui.press('Staccato')
  expect(ui.active('beamJoin')).toBe('true')
  const { ForceMergeWithNext: join, Auto: auto } = engine.model.BeatBeamingMode
  const beats = beat(reopen(a)).voice.beats
  expect(beats.map(b => b.beamingMode)).toEqual([join, join, auto, auto])
  expect(beats.map(b => b.slashed)).toEqual([true, true, true, false])
  expect(beats.map(b => b.preferredBeamDirection)).toEqual([engine.rendering.BeamDirection.Down,
    engine.rendering.BeamDirection.Down, engine.rendering.BeamDirection.Down, null])
  expect(beats.map(b => b.notes[0].isStaccato)).toEqual([true, false, false, false])
  expect(beats[0].notes[0].accentuated).toBe(engine.model.AccentuationType.Normal)
  ui.press('beamJoin')
  expect(beat(a).beamingMode).toBe(auto)
  ui.press('durationQuarter')
  expect(ui.button('beamJoin').disabled).toBe(true)
  expect(ui.failures).toEqual([])
})

it('preserves the notation of an unfamiliar rhythm and blocks changes to the full selection', () => {
  const a = guitar(':4 0.1 0.1 r r')
  a.edit((tree, score) => {
    append(gpPlace(tree, score, { ...at, beat: 1 }, 'rhythm').rhythm, 'OtherRhythm', 'keep')
  })
  const before = a.current, ui = editor(a, { anchorBeat: 1 })
  expect(ui.button('durationHalf').disabled).toBe(true)
  ui.press('durationHalf')
  expect(a.current).toBe(before)
  ui.press('dynamicP')
  const { tree, score } = reopen(a).current
  expect(textOf(gpPlace(tree, score, { ...at, beat: 1 }).rhythm, 'OtherRhythm')).toBe('keep')
  expect(beat(a).dynamics).toBe(engine.model.DynamicValue.P)
})

it('changes whole selected measures including rests but removes only the current note', () => {
  const a = guitar(':4 0.1 0.1 r r | :4 0.1 0.1 r r | :4 0.1 r r r')
  const ui = editor(a, { bar: 1, beat: 1, anchor: 0 })
  ui.press('durationEighth')
  ui.press('doubleDot')
  ui.press('deleteNote')
  const copy = reopen(a)
  for (const bar of [0, 1]) for (const b of beat(copy, { bar }).voice.beats) {
    expect(b.duration).toBe(8)
    expect(b.dots).toBe(2)
  }
  expect(beat(copy, { beat: 1 }).notes[0].fret).toBe(0)
  expect(beat(copy, { bar: 1, beat: 1 }).isRest).toBe(true)
  expect(beat(copy, { bar: 2 })).toMatchObject({ duration: 4, dots: 0 })
  expect(ui.failures).toEqual([])
})

it('rolls back the entire rhythm edit if the GP reader loses a tie endpoint', () => {
  const a = guitar(':2 0.1 0.1')
  a.edit(tieForward(at))
  const before = a.current
  const ui = editor({
    get current() { return a.current },
    edit(change) {
      a.edit((tree, score) => {
        const verify = change(tree, score)
        for (const beat of [0, 1]) one(gpPlace(tree, score, { ...at, beat }).head, 'Tie').remove()
        return verify
      })
    },
  }, { anchorBeat: 1 })
  ui.press('durationEighth')
  expect(ui.failures).toHaveLength(1)
  expect(a.current).toBe(before)
  expect(beat(a).notes[0].tieDestination).toBe(beat(a, { beat: 1 }).notes[0])
})

it('does not reapply an old palette press to another instrument after a cursor update', () => {
  const a = guitar(String.raw`:1 0.1 \track "B" \instrument 25 :1 0.2`)
  const ui = editor(a, at, () => { ui.select({ track: 1 }); return true })
  ui.press('durationQuarter')
  expect(ui.failures).toHaveLength(1)
  expect(a.canUndo).toBe(false)
  expect(beat(a, { track: 1 }).duration).toBe(1)
})

it('writes repeats and inserts, copies and removes bars in every part', () => {
  const a = guitar(String.raw`:1 0.1 \track "B" \instrument 25 :1 0.2`), ui = editor(a)
  expect(ui.button('deleteBar').disabled).toBe(true)
  ui.press('insertBeforeBar')
  expect(ui.position().bar).toBe(0)
  expect(reopen(a).current.score.tracks.every(track => track.staves[0].bars[0].isEmpty)).toBe(true)
  ui.press('deleteBar')
  expect(beat(a, { track: 1 }).notes[0].realValue).toBe(59)
  ui.press('copyBar')
  expect(ui.position().bar).toBe(1)
  expect(beat(a, { bar: 1, track: 1 }).notes[0].realValue).toBe(59)
  ui.press('insertBar')
  expect(ui.position().bar).toBe(2)
  expect(a.current.score.tracks.every(track => track.staves[0].bars[2].voices.every(v => v.isEmpty))).toBe(true)
  ui.press('deleteBar')
  ui.press('repeatEnd')
  ui.select({ bar: 0 })
  ui.press('repeatStart')
  expect(reopen(a).performance().bars.map(b => b.index)).toEqual([0, 1, 0, 1])
  expect(ui.active('repeatStart')).toBe('true')
  expect(ui.failures).toEqual([])
})

it('keeps one toolbar stop across redraws, supports the keyboard and leaves focus in an opened inspector', async () => {
  const a = open(String.raw`\staff{score} \tuning piano \instrument 0 :4 c4 r r r`), ui = editor(a)
  expect(ui.button('PalmMuted').disabled).toBe(true)
  expect(ui.button('shiftSlide').disabled).toBe(true)
  const first = ui.button('voice1'), second = ui.button('voice2')
  first.focus()
  key(first, 'ArrowRight')
  expect(document.activeElement).toBe(second)
  second.click()
  expect(ui.active('voice2')).toBe('true')
  expect(document.activeElement).toBe(second)
  expect(second.tabIndex).toBe(0)
  expect(first.tabIndex).toBe(-1)
  key(second, 'Escape')
  expect(document.activeElement).toBe(ui.paper)
  ui.host.classList.add('is-horizontal')
  await Promise.resolve()
  expect(ui.host.getAttribute('aria-orientation')).toBe('horizontal')
  ui.press('panelChord')
  expect(ui.panels).toEqual(['chord'])
  expect(document.activeElement).toBe(ui.inspector)
  const old = ui.button('insertBar')
  ui.destroy()
  old.click()
  expect(a.canUndo).toBe(false)
})
