// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenCapacity } from '../../../../tools/alphatex/studio-web/gp-capacity.mjs'
import { writtenEntry } from '../../../../tools/alphatex/studio-web/gp-entry.mjs'
import { putFret } from '../../../../tools/alphatex/studio-web/gp-entry-edit.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { gpPlace, one, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }

function editor(source = ':4 r r r r', options = {}) {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  onTestFinished(() => vi.useRealTimers())
  const archive = openGpArchive(String.raw`\track "Input" \instrument 25 ` + source, { engine, zip })
  const errors = []
  let pos = { ...at }
  const position = () => pos
  function select(move) {
    pos = { ...pos, ...move }
    entry.cancel(true, move.inputString)
  }
  const fail = error => errors.push(error)
  const entry = writtenEntry({
    archive, position, select, changed() {}, report() {}, fail,
    apply(change, move) {
      try { archive.edit(change) }
      catch (error) { fail(error); return false }
      select(move)
      return true
    },
    ...options,
  })
  onTestFinished(() => entry.cancel())
  const paper = document.createElement('div')
  paper.dataset.gp = 'paper'
  const key = (name, details, target = paper) => {
    const event = new KeyboardEvent('keydown', { key: name, cancelable: true, ...details })
    let handled
    target.addEventListener('keydown', e => { handled = entry.handle(e) }, { once: true })
    target.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(handled)
    return handled
  }
  const reopen = () => openGpArchive(archive.current.bytes, { engine, zip })
  const beats = (bar = 0, voice = 0) => reopen().current.score.tracks[0].staves[0].bars[bar].voices[voice].beats
  const sounding = () => midiSourcePattern(importMidiSource(reopen().performance().bytes)).notes
  const heard = () => sounding().map(n => n.pitch)
  return { archive, select, position, errors, entry, key, paper, beats, heard, sounding }
}

it('writes one two-digit fret in one revision and undoes the whole edit', () => {
  const cursor = []
  const { archive, key, entry, beats, heard, errors } =
    editor(':4 0.1 r r r', { changed: value => cursor.push(value) })
  const before = archive.current
  key('1')
  expect(entry.state()).toMatchObject({ string: 1, fret: 0, digits: '1', strings: 6 })
  expect(cursor.at(-1)).toEqual(entry.state())
  expect(archive.current).toBe(before)
  key('2')
  vi.runOnlyPendingTimers()
  expect(entry.state()).toMatchObject({ string: 1, fret: 12, digits: '' })
  expect(cursor.at(-1)).toEqual(entry.state())
  expect(beats()[0].notes[0]).toMatchObject({ string: 6, fret: 12 })
  expect(heard()).toEqual([76])
  archive.undo()
  expect(archive.dirty).toBe(false)
  expect(heard()).toEqual([64])
  archive.redo()
  expect(heard()).toEqual([76])
  expect(errors).toEqual([])
})

it('rejects a GP round trip that preserves pitch on the wrong string', () => {
  const { archive, heard } = editor(':4 3.1 r r r')
  const before = archive.current
  const write = putFret(before, at, 1, 0)
  expect(() => archive.edit((tree, score) => {
    const verify = write.change(tree, score)
    const { head } = gpPlace(tree, score, at, 'note')
    // The open high E also sounds at fret five on the second string.
    setProperty(head, 'String', 'String', 4)
    setProperty(head, 'Fret', 'Fret', 5)
    return verify
  })).toThrow(/줄이나 프렛/)
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
  expect(heard()).toEqual([67])
})

it('keeps the TAB line through blank chord positions, replacement, deletion and a complete rest', () => {
  const { key, position, entry, beats, errors } = editor(':4 0.1 r r r')
  key('ArrowDown')
  expect(position().note).toBe(-1)
  expect(entry.state()).toMatchObject({ string: 2, fret: null })
  key('Delete')
  expect(beats()[0].notes).toHaveLength(1)
  key('3')
  key('Enter')
  expect(beats()[0].notes.map(n => [n.string, n.fret])).toEqual([[6, 0], [5, 3]])
  key('ArrowUp')
  key('2')
  key('ArrowDown')
  expect(beats()[0].notes.map(n => n.fret)).toEqual([2, 3])
  key('Backspace')
  expect(beats()[0].notes.map(n => n.fret)).toEqual([2])
  expect(entry.state().string).toBe(2)
  key('0')
  vi.runOnlyPendingTimers()
  expect(beats()[0].notes.map(n => n.fret)).toEqual([2, 0])
  key('ㄱ', { code: 'KeyR' })
  expect(beats()[0].isRest).toBe(true)
  expect(errors).toEqual([])
})

it('cancels pending digits on Escape, blur and outside selection, and ignores stale revisions', () => {
  const { key, archive, position, select, entry, heard } = editor()
  key('1')
  expect(key('Escape')).toBe(true)
  expect(key('Escape')).toBe(false)
  key('2')
  entry.cancel(false)
  key('3')
  select({ beat: 1 })
  key('4')
  position().beat = 2
  vi.runOnlyPendingTimers()
  expect(archive.dirty).toBe(false)
  key('5')
  archive.edit(editBeat(at, 'rhythm', { duration: 'Half' }))
  const updated = archive.current
  vi.runOnlyPendingTimers()
  expect(archive.current).toBe(updated)
  expect(heard()).toEqual([])
  expect(entry.state().digits).toBe('')
})

it.each(['score', 'numbered', 'slash'])('discards the leading digit when a guitar has only %s notation', notation => {
  const { archive, key, entry, beats, position } = editor(':4 0.1 r r r ' +
    '\\track "Hidden" \\staff {' + notation + '} \\instrument 25 :4 0.1 r r r')
  const before = archive.current
  expect(before.score.tracks[1].staves[0]).toMatchObject({ isStringed: true, showTablature: false })
  expect(key('1')).toBe(true)
  // Change the focused staff without a blur or explicit cancellation.
  position().track = 1
  expect(key('6')).toBe(false)
  expect(entry.state()).toEqual({ string: null, strings: 0, fret: null, digits: '' })
  expect(key('ArrowDown')).toBe(false)
  expect(key('Enter')).toBe(false)
  position().track = 0
  expect(key('2')).toBe(true)
  expect(entry.state().digits).toBe('2')
  expect(archive.current).toBe(before)
  vi.runOnlyPendingTimers()
  expect(beats()[0].notes[0].fret).toBe(2)
  expect(archive.current.score.tracks[1].staves[0].bars[0].voices[0].beats[0].notes[0].fret).toBe(0)
  archive.undo()
  expect(archive.current.bytes).toEqual(before.bytes)
  expect(archive.dirty).toBe(false)
})

it('blocks the hidden guitar under a mixed TAB filter and drops a draft before switching back', () => {
  let profile = 'tab'
  const { archive, key, entry, position, select } = editor(
    ':4 0.1 r r r \\track "Other" \\staff {score} \\instrument 25 :4 0.2 r r r',
    { profile: () => profile })
  select({ track: 1 })
  expect(key('9')).toBe(false)
  expect(entry.state().string).toBeNull()
  select({ track: 0 })
  key('5')
  profile = 'score'
  expect(entry.state().digits).toBe('')
  profile = 'tab'
  vi.runOnlyPendingTimers()
  expect(archive.dirty).toBe(false)
  expect(position()).toEqual(at)
})

it('uses the guitar capo and last fret, rejecting invalid changes without consuming redo', () => {
  const { archive, key, entry, heard, errors } = editor()
  archive.edit((tree, score) => {
    const { part } = gpPlace(tree, score, at)
    const staff = one(one(part, 'Staves'), 'Staff')
    setProperty(staff, 'CapoFret', 'Fret', 2)
    setProperty(staff, 'FretCount', 'Fret', 20)
  })
  key('1')
  key('8')
  expect(heard()).toEqual([84])
  archive.undo()
  entry.cancel()
  const original = archive.current
  key('1')
  key('9')
  expect(errors).toHaveLength(1)
  expect(() => archive.edit(editPitch(at, 'add', { string: 1, fret: 19 }))).toThrow(/프렛/)
  expect(archive.current).toBe(original)
  expect(archive.canRedo).toBe(true)
  expect(entry.state().digits).toBe('')
  archive.redo()
  expect(heard()).toEqual([84])
})

it('preserves the input string across rests and bar lines, adding only at the end', () => {
  const { key, archive, entry, beats, position, errors } = editor(':4 r r r r | r r r r')
  key('ArrowDown')
  key('ArrowDown')
  for (let i = 0; i < 4; i++) key('ArrowRight')
  expect(position()).toMatchObject({ bar: 1, beat: 0 })
  expect(archive.dirty).toBe(false)
  key('ArrowLeft')
  key('0')
  key('ArrowRight')
  expect(beats()[3].notes[0]).toMatchObject({ string: 4, fret: 0 })
  expect(entry.state().string).toBe(3)
  for (let i = 0; i < 3; i++) key('ArrowRight')
  key('ArrowRight', { repeat: true })
  expect(archive.current.score.masterBars).toHaveLength(2)
  key('ArrowRight')
  expect(position()).toMatchObject({ bar: 2, beat: 0 })
  expect(archive.current.score.masterBars).toHaveLength(3)
  key('4')
  key('Enter')
  expect(beats(2)[0].notes[0]).toMatchObject({ string: 4, fret: 4 })
  archive.undo()
  expect(beats(2)[0].isEmpty).toBe(true)
  archive.undo()
  expect(archive.current.score.masterBars).toHaveLength(2)
  expect(errors).toEqual([])
})

it('creates a missing second voice and its first note as a single edit', () => {
  const { key, archive, select, beats, errors } = editor(':4 0.1 r r r')
  archive.edit(editBeat(at, 'voice', { duration: 'Quarter' }))
  archive.edit(editMeasure(0, 'insert'))
  select({ bar: 1, voice: 1 })
  key('ArrowDown')
  key('7')
  key('Enter')
  expect(beats(1, 0)[0].isEmpty).toBe(true)
  expect(beats(1, 1)[0].notes[0]).toMatchObject({ string: 5, fret: 7 })
  expect(beats(0, 0)[0].notes[0].fret).toBe(0)
  archive.undo()
  expect(beats(1, 1)[0].isEmpty).toBe(true)
  expect(errors).toEqual([])
})

it('carries the current rhythm and closes a short bar without overflowing it', () => {
  const { key, position, archive, beats, errors } = editor(':2 0.1')
  key('.')
  key('ArrowRight')
  expect(position().beat).toBe(1)
  expect(beats()[1]).toMatchObject({ isRest: true, duration: engine.model.Duration.Quarter, dots: 0 })
  expect(writtenCapacity(archive.current.score, at).status).toBe('full')
  key('+')
  expect(beats()[1].duration).toBe(engine.model.Duration.Eighth)
  key('Insert')
  expect(beats().map(b => b.duration)).toEqual([2, 8, 8])
  key('Delete', { shiftKey: true })
  expect(beats()).toHaveLength(2)
  key('-')
  expect(writtenCapacity(archive.current.score, at).status).toBe('full')
  expect(errors).toEqual([])
})

it('spells a full-bar rest in 3/4 and 5/8 while keeping the next attack at its original tick', () => {
  const { key, select, archive, beats, sounding, errors } =
    editor(String.raw`\ts 3 4 :1 r | \ts 5 8 :1 r | :4 1.1`)
  const last = sounding()[0]
  key('2')
  key('Enter')
  expect(beats()[0]).toMatchObject({ duration: engine.model.Duration.Half, dots: 1, isRest: false })
  select({ bar: 1 })
  key('3')
  key('Enter')
  expect(beats(1).map(b => [b.duration, b.isRest])).toEqual([[2, false], [8, true]])
  expect(sounding().map(n => [n.pitch, n.start])).toEqual([
    [66, 0], [67, 3 * ticksPerQuarter], [last.pitch, last.start],
  ])
  expect(writtenCapacity(archive.current.score, { ...at, bar: 1 }).status).toBe('full')
  archive.undo()
  expect(beats(1)[0].isFullBarRest).toBe(true)
  expect(beats()[0].notes[0].fret).toBe(2)
  expect(errors).toEqual([])
})

it('finishes a triplet on the same pulse grid and refuses an automatic insertion into an overfull bar', () => {
  const { key, archive, beats, position, errors } = editor(String.raw`\ts 1 4 :8 0.1{tu 3 2}*2`)
  key('ArrowRight')
  key('ArrowRight')
  expect(beats()[2]).toMatchObject({ duration: engine.model.Duration.Eighth,
    tupletNumerator: 3, tupletDenominator: 2, isRest: true })
  expect(writtenCapacity(archive.current.score, at).status).toBe('full')
  key('_', { shiftKey: true })
  expect(writtenCapacity(archive.current.score, at).status).toBe('over')
  const before = archive.current
  key('ArrowRight')
  expect(errors).toHaveLength(1)
  expect(archive.current).toBe(before)
  expect(position().beat).toBe(2)
  key('=')
  expect(writtenCapacity(archive.current.score, at).status).toBe('full')
})

it('restores the exact blank string on undo and keeps redo after cancelled or unchanged input', () => {
  const { key, select, entry, archive, position, errors } = editor(':4 0.1 r r r')
  for (let i = 0; i < 6; i++) key('ArrowDown')
  expect(entry.state().string).toBe(6)
  const previous = { ...position(), inputString: entry.state().string }
  key('8')
  expect(entry.commit()).toBe(true)
  expect(entry.state().fret).toBe(8)
  key('ArrowUp')
  archive.undo()
  select(previous)
  expect(entry.state()).toMatchObject({ string: 6, fret: null })
  key('9')
  key('Backspace')
  select({ note: 0 })
  key('0')
  expect(entry.commit()).toBe(true)
  vi.runOnlyPendingTimers()
  expect(archive.canRedo).toBe(true)
  expect(archive.dirty).toBe(false)
  expect(errors).toEqual([])
})

it('never breaks ties or moves after an unsuccessful fret edit', () => {
  const { key, position, archive, beats, errors } = editor(':4 0.1 0.1 r r')
  archive.edit(tieForward(at))
  const before = archive.current
  key('4')
  key('ArrowRight')
  expect(position().beat).toBe(0)
  key('Insert')
  key('r')
  key('Delete')
  expect(errors).toHaveLength(4)
  expect(archive.current).toBe(before)
  expect(beats()[1].notes[0].isTieDestination).toBe(true)
})

it('leaves shortcuts, text fields, range selection, repeated input and score-only digits to their owners', () => {
  let profile = 'score-tab'
  const { key, paper, archive } = editor(':4 r', { profile: () => profile })
  expect(key('3', { repeat: true })).toBe(true)
  expect(key('1', { isComposing: true })).toBe(false)
  expect(key('2', { ctrlKey: true })).toBe(false)
  expect(key('3', { metaKey: true })).toBe(false)
  expect(key('4', { altKey: true })).toBe(false)
  expect(key('ArrowRight', { shiftKey: true })).toBe(false)
  expect(key('Tab')).toBe(false)
  const input = document.createElement('input')
  paper.append(input)
  expect(key('8', {}, input)).toBe(false)
  expect(key('7', {}, document.createElement('div'))).toBe(false)
  key('6')
  profile = 'score'
  expect(key('5')).toBe(false)
  vi.runOnlyPendingTimers()
  expect(archive.dirty).toBe(false)
})
