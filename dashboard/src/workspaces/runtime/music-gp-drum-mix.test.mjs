// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { pendingDrumMix } from '../../../../tools/alphatex/studio-web/gp-drum-mix.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { editMix } from '../../../../tools/alphatex/studio-web/gp-mix-edit.mjs'
import { performanceSelection } from '../../../../tools/alphatex/studio-web/gp-performance-edit.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { field, gpPlace, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const deps = { engine, zip }
const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0, anchor: 0 }
const kit = '\\track "Kit" \\instrument percussion :4 36 38 42 36'
const open = (source = kit) => openGpArchive(source, deps)
const saved = editor => open(editor.current.bytes)
const mix = editor => editor.current.tree.drumMix.get(editor.current.tree.order[0])
const heard = (editor, listen = false) => midiSourcePattern(importMidiSource(editor.performance({ listen }).bytes))
const ports = song => new Set(song.notes.map(hit => hit.port))
const pitches = song => song.notes.map(hit => hit.pitch)
const channels = (song, port) => song.events.filter(e => e.kind === 'channel' && e.port === port)
const cc = (song, port, number) => channels(song, port).filter(e => e.bytes[0] === 0xb9 && e.bytes[1] === number)
  .map(e => [e.tick, e.bytes[2]])

function mount(editor = open()) {
  const host = document.createElement('section')
  document.body.append(host)
  onTestFinished(() => host.remove())
  let pos = at
  const apply = vi.fn(change => {
    editor.edit(change)
    draw()
    return true
  })
  function draw(move = {}) {
    pos = { ...pos, ...move }
    gpInspector(host, 'drums', editor.current, pos, apply, deps)
  }
  const input = key => host.querySelector('[data-gp-field="' + key + '"]')
  const action = key => host.querySelector('[data-gp-action="' + key + '"]')
  function change(key, value) {
    input(key).value = String(value)
    input(key).dispatchEvent(new Event('input', { bubbles: true }))
  }
  const pending = () => pendingDrumMix(host, editor.current.tree)
  draw()
  return { host, editor, apply, input, action, change, pending, draw }
}

it('mixes played MIDI keys across GP articulations and preserves automation in playback and export', () => {
  const score = open()
  const articulation = score.current.score.tracks[0].percussionArticulations.findIndex(a => a.outputMidiNumber === 38)
  score.edit(editPitch(at, 'add', { articulation }))
  // The built-in snare variation 91 is outside this small track table.
  const last = { ...at, beat: 3 }
  score.edit((tree, score) => { field(gpPlace(tree, score, last, 'note').head, 'InstrumentArticulation', 91) })
  const point = { track: 0, bar: 0, linear: false }
  score.edit(editMix(null, { ...point, kind: 'volume', position: 0.25, value: 90 }))
  score.edit(editMix(null, { ...point, kind: 'pan', position: 0.5, value: 96 }))

  const source = score.current.bytes.slice()
  const { editor, host, change, action, pending, apply } = mount(saved(score))
  const original = heard(editor)
  function checkSnare({ current: { tree, score } }) {
    const kit = score.tracks[0].percussionArticulations
    const hit = kit[noteAt(score, { ...at, beat: 1 }).percussionArticulation]
    const rim = kit[noteAt(score, last).percussionArticulation]
    expect(textOf(gpPlace(tree, score, last).head, 'InstrumentArticulation')).toBe('91')
    expect(hit).toMatchObject({ id: 38, outputMidiNumber: 38 })
    expect(rim).toMatchObject({ id: 91, outputMidiNumber: 38 })
    expect(rim.noteHeadDefault).not.toBe(hit.noteHeadDefault)
  }
  checkSnare(editor)
  expect(original.notes.find(n => n.start === 2880).pitch).toBe(38)
  expect([...host.querySelectorAll('[data-gp-drum-key]')].map(row => Number(row.dataset.gpDrumKey))).toEqual([36, 38, 42])
  change('drumVolume-36', 50)
  change('drumPan-36', -24)
  change('drumPan-38', 24)
  expect(pending()).toBe(true)
  expect(editor.canUndo).toBe(false)
  action('drumMix').focus()
  action('drumMix').click()
  expect(apply).toHaveBeenCalledOnce()
  expect(pending()).toBe(false)
  expect(document.activeElement).toBe(action('drumMix'))
  const copy = saved(editor), song = heard(copy)
  checkSnare(copy)
  expect(score.current.bytes).toEqual(source)
  expect(heard(copy, true).notes).toEqual(song.notes)
  expect(ports(song).size).toBe(3)
  expect(song.diagnostics).toEqual([])
  expect(song.notes.every(hit => hit.channel === 9)).toBe(true)
  const kick = song.notes.find(n => n.pitch === 36)
  const snares = song.notes.filter(n => n.pitch === 38)
  expect(snares.map(hit => hit.start)).toEqual([0, 960, 2880])
  expect(new Set(snares.map(hit => hit.port)).size).toBe(1)
  expect(kick.start).toBe(snares[0].start)
  expect(kick.port).not.toBe(snares[0].port)
  expect(cc(song, kick.port, 7)).toContainEqual([960, 45])
  expect(cc(song, kick.port, 10)).toContainEqual([1920, 72])
  expect(cc(song, snares[0].port, 7)).toContainEqual([960, 90])
  expect(cc(song, snares[0].port, 10)).toContainEqual([1920, 120])
  const unchanged = (song, port) => channels(song, port)
    .filter(e => e.bytes[0] === 0xc9 || e.bytes[0] === 0xb9 && ![7, 10].includes(e.bytes[1]))
    .map(event => [event.tick, event.bytes])
  for (const port of ports(song)) expect(unchanged(song, port)).toEqual(unchanged(original, 0))
  editor.undo()
  expect(heard(editor).events).toEqual(original.events)
  editor.redo()
  expect(heard(editor).events).toEqual(song.events)
})

it('keeps the stereo offsets while centered, mutes solos and clears only on explicit application', () => {
  const { editor, change, input, action } = mount()
  change('drumPan-36', -48)
  change('drumPan-38', 40)
  input('drumMono').click()
  action('drumMixEnd').click()
  const mono = saved(editor)
  expect(mix(mono).mono).toBe(true)
  expect(ports(heard(mono)).size).toBe(1)
  expect(cc(heard(mono), 0, 10)).toContainEqual([0, 64])
  input('drumMono').click()
  action('drumMix').click()
  expect(ports(heard(saved(editor))).size).toBe(3)
  expect(input('drumPan-36').valueAsNumber).toBe(-48)
  action('drumSolo-38').click()
  action('drumMix').click()
  expect(pitches(heard(saved(editor), true))).toEqual([38])
  expect(pitches(heard(editor))).toEqual([38])
  action('drumMute-38').click()
  action('drumMix').click()
  expect(heard(saved(editor)).notes).toEqual([])
  action('drumReset').click()
  expect(heard(editor).notes).toEqual([])
  action('drumMix').click()
  const restored = saved(editor)
  expect(mix(restored)).toBeUndefined()
  expect(pitches(heard(restored))).toEqual([36, 38, 42, 36])
})

it('retains drafts across selection and failed writes, rejecting stale actions and invalid levels', () => {
  const view = mount(open(kit + ' \\track "Guitar" \\instrument 25 :1 0.1'))
  const { editor, change, action, input, draw, apply, pending } = view
  change('drumVolume-36', 128)
  action('drumMix').click()
  expect(apply).not.toHaveBeenCalled()
  expect(document.activeElement).toBe(input('drumVolume-36'))
  change('drumVolume-36', 80)
  change('drumPan-42', -64.5)
  action('drumMix').click()
  expect(apply).not.toHaveBeenCalled()
  change('drumPan-42', -64)
  const stale = action('drumMix')
  draw({ track: 1 })
  expect(action('drumMix')).toBeNull()
  stale.click()
  expect(apply).not.toHaveBeenCalled()
  expect(pending()).toBe(true)
  draw({ track: 0, beat: 1 })
  expect(input('drumVolume-36').valueAsNumber).toBe(80)
  apply.mockImplementationOnce(() => { draw(); return false })
  action('drumMix').click()
  expect(pending()).toBe(true)
  expect(editor.canUndo).toBe(false)
  const oldChange = apply.mock.calls[0][0]
  editor.edit(editMix(null, { track: 0, bar: 0, position: 0, value: 80, kind: 'volume', linear: false }))
  expect(() => editor.edit(oldChange)).toThrow()
  draw()
  expect(input('drumPan-42').valueAsNumber).toBe(-64)
  action('drumRevert').click()
  expect(pending()).toBe(false)
  expect(input('drumVolume-36').valueAsNumber).toBe(100)
  action('drumMix').click()
  expect(apply).toHaveBeenCalledOnce()
})

it('carries only changed drum controls over a revision undo and redo', () => {
  const { editor, change, action, input, draw, pending } = mount()
  change('drumVolume-36', 55)
  action('drumMute-42').click()
  action('drumMix').click()
  change('drumPan-36', 27)
  change('drumVolume-38', 90)
  editor.undo()
  draw()
  expect(input('drumVolume-36').valueAsNumber).toBe(100)
  expect(action('drumMute-42').getAttribute('aria-pressed')).toBe('false')
  expect(input('drumPan-36').valueAsNumber).toBe(27)
  expect(input('drumVolume-38').valueAsNumber).toBe(90)
  editor.redo()
  draw()
  expect(input('drumVolume-36').valueAsNumber).toBe(55)
  expect(action('drumMute-42').getAttribute('aria-pressed')).toBe('true')
  editor.undo()
  draw()
  action('drumMix').click()
  expect(pending()).toBe(false)
  expect(mix(saved(editor)).rows).toEqual([
    { key: 36, volume: 100, pan: 27, mute: false, solo: false },
    { key: 38, volume: 90, pan: 0, mute: false, solo: false },
  ])
})

it('offers a way to clear a solo even after removing its last written hit', () => {
  const { editor, action, draw } = mount()
  action('drumSolo-38').click()
  action('drumMix').click()
  editor.edit(editPitch({ ...at, beat: 1 }, 'remove'))
  draw()
  expect(heard(editor).notes).toEqual([])
  action('drumReset-38').click()
  action('drumMix').click()
  expect(action('drumSolo-38')).toBeNull()
  expect(pitches(heard(saved(editor)))).toEqual([36, 42, 36])
})

it('copies and moves independent kits without transferring unfinished levels to a replacement track', () => {
  const { editor, action, draw, pending, change, input } = mount()
  action('drumSolo-38').click()
  action('drumMix').click()
  editor.edit(copyTrack(at, { name: 'Second', empty: false }))
  draw({ track: 1 })
  expect(action('drumSolo-38').getAttribute('aria-pressed')).toBe('true')
  action('drumReset-38').click()
  action('drumMute-36').click()
  action('drumMix').click()
  editor.edit(moveTrack({ ...at, track: 1 }, 0))
  draw({ track: 0 })
  const { notes } = heard(saved(editor))
  const part = track => notes.filter(hit => hit.track === track)
  expect(part(0).map(hit => hit.pitch)).toEqual([38, 42])
  expect(part(1).map(hit => hit.pitch)).toEqual([38])
  expect(part(0)[0].port).not.toBe(part(1)[0].port)
  change('drumVolume-36', 31)
  expect(pending()).toBe(true)
  editor.edit(removeTrack(at))
  expect(pending()).toBe(false)
  editor.edit(copyTrack(at, { name: 'New', empty: false }))
  draw({ track: 1 })
  expect(input('drumVolume-36').valueAsNumber).toBe(100)
  expect(pending()).toBe(false)
})

it('routes a lengthened hit separately from a repeated key before any drum mix is set', () => {
  const editor = open('\\instrument percussion :4 38 38 38 42')
  const selection = performanceSelection({ ...editor.current, pos: at, engine }, 'note')
  editor.edit(selection.change({ duration: 200 }))
  const song = heard(saved(editor))
  expect(song.diagnostics).toEqual([])
  const hits = song.notes.filter(n => n.pitch === 38).sort((a, b) => a.start - b.start)
  expect(hits.map(hit => [hit.start, hit.duration])).toEqual([[0, 1920], [960, 960], [1920, 960]])
  expect(hits[0].port).not.toBe(hits[1].port)
  expect(hits[0].port).toBe(hits[2].port)
})
