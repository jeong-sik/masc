// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { pendingDiagrams } from '../../../../tools/alphatex/studio-web/gp-diagram-drafts.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { atDiagram } from '../../../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { gpPlace, one, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0, anchor: 0 }
const next = { ...at, beat: 1 }
const open = (source = '\\track "Test" \\instrument 25 :4 0.1 1.1 r r | :4 0.2 r r r') =>
  openGpArchive(source, { engine, zip })
const chordAt = a => a.current.score.tracks[0].staves[0].bars[0].voices[0].beats[0].chord
const scaleAt = a => atDiagram(a.current.tree, a.current.score, at)
function input(control, value, event = 'input') {
  control.value = value
  control.dispatchEvent(new Event(event, { bubbles: true }))
}
const choose = (control, value) => input(control, value, 'change')

function inspector(archive) {
  const host = document.createElement('section')
  document.body.append(host)
  onTestFinished(() => host.remove())
  let page, pos, problem, refuse = false
  function visit(tab, address = at, source = archive) {
    archive = source
    page = tab
    pos = address
    gpInspector(host, page, archive.current, pos, (edit, move, afterWrite) => {
      if (refuse) {
        refuse = false
        visit(page, pos)
        return false
      }
      try { archive.edit(edit) }
      catch (error) {
        problem = error
        visit(page, pos)
        return false
      }
      afterWrite?.()
      visit(page, { ...pos, ...move })
      return true
    }, { engine, zip })
  }
  const get = key => value => host.querySelector('[data-' + key + '="' + value + '"]')
  const action = get('gp-action')
  const pending = () => pendingDiagrams(host, archive.current.tree)
  return {
    visit, pending, host, failure: () => problem, rejectNext: () => { refuse = true },
    chord: get('gp-chord'), cell: get('location'), finger: get('gp-finger'), scale: get('scale'), point: get('point'),
    discard: () => action('discardDiagramDraft'), restore: () => action('restoreDiagramDraft'),
    drafts: () => get('gp-field')('diagramDraft'),
  }
}

it('restores an invalid fret window, custom hand and display flags through navigation and a rejected write', () => {
  const a = open(), before = a.current
  const { visit, pending, chord, cell, finger, rejectNext } = inspector(a)
  visit('chord')
  input(chord('name'), 'C/G')
  for (const pos of ['1:0', '2:1', '3:0']) cell(pos).click()
  chord('hand').open = true
  choose(finger(2), 'Middle')
  chord('showFingering').click()
  choose(chord('first'), '4')
  expect(chord('save').disabled).toBe(true)
  visit('chord', next)
  expect(chord('name').value).toBe('')
  expect(cell('2:1').getAttribute('aria-pressed')).toBe('false')
  expect(pending()).toBe(true)
  visit('notes')
  visit('chord')
  expect(chord('first').value).toBe('4')
  expect(chord('save').disabled).toBe(true)
  choose(chord('first'), '1')
  expect(chord('hand').open).toBe(true)
  expect(finger(2).value).toBe('Middle')
  rejectNext()
  chord('save').click()
  expect(a.current).toBe(before)
  expect(a.canUndo).toBe(false)
  expect(pending()).toBe(true)
  expect(chord('name').value).toBe('C/G')
  expect(chord('showFingering').checked).toBe(false)
  expect(cell('2:1').getAttribute('aria-pressed')).toBe('true')
  chord('save').click()
  expect(pending()).toBe(false)
  expect(chordAt(open(a.current.bytes))).toMatchObject({
    name: 'C/G', strings: [0, 1, 0, -1, -1, -1], showFingering: false,
  })
  expect(finger(2).value).toBe('Middle')
  a.undo()
  visit('chord')
  expect(chord('name').value).toBe('')
  expect(pending()).toBe(false)
})

it('restores chord search and scale drafts independently, and keeps the latter after saving the song', () => {
  const a = open()
  const { visit, pending, chord, scale, restore } = inspector(a)
  visit('chord')
  input(chord('name'), 'C')
  chord('search').click()
  choose(chord('bass'), 'E')
  choose(chord('choices'), '1')
  const selected = chord('choices').selectedOptions[0].textContent
  visit('scale')
  input(scale('name'), '연습 도표')
  visit('chord')
  expect(chord('choices').value).toBe('1')
  expect(chord('choices').selectedOptions[0].textContent).toBe(selected)
  expect(chord('name').value).toBe('C/E')
  chord('save').click()
  a.saved(a.current.id)
  expect(a.dirty).toBe(false)
  expect(pending()).toBe(true)
  const source = a.current
  expect(scaleAt(open(source.bytes))).toBeUndefined()
  visit('scale')
  expect(scale('name').value).not.toBe('연습 도표')
  restore().click()
  expect(scale('name').value).toBe('연습 도표')
  expect(a.current).toBe(source)
  scale('save').click()
  expect(pending()).toBe(false)
  const result = open(a.current.bytes)
  expect(scaleAt(result).name).toBe('연습 도표')
  expect(chordAt(result).name).toBe('C/E')
})

it('recovers an actual GP validation failure and ignores controls detached before moving the draft', () => {
  const a = open(), before = a.current
  const { visit, pending, chord, restore, discard, failure } = inspector(a)
  visit('chord')
  input(chord('name'), 'C\u0001')
  chord('save').click()
  expect(failure()).toBeInstanceOf(Error)
  expect(chord('name').value).toBe('C\u0001')
  input(chord('name'), 'C')
  const staleSave = chord('save'), staleDiscard = discard()
  visit('chord', next)
  staleSave.click()
  staleDiscard.click()
  expect(pending()).toBe(true)
  restore().click()
  expect(chord('name').value).toBe('C')
  expect(a.current).toBe(before)
  chord('save').click()
  const beats = open(a.current.bytes).current.score.tracks[0].staves[0].bars[0].voices[0].beats
  expect(beats[0].chord).toBeNull()
  expect(beats[1].chord.name).toBe('C')
  expect(pending()).toBe(false)
})

it('keeps hidden scale points and the raw unfinished label, while selection alone stays clean', () => {
  const a = open(), before = a.current
  const { visit, scale, point, pending, rejectNext } = inspector(a)
  const enter = id => point(id).dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
  visit('scale')
  enter('1:0')
  expect(pending()).toBe(false)
  choose(scale('tonic'), 'F')
  scale('populate').click()
  enter('1:6')
  input(scale('fill'), '#223344')
  input(scale('ink'), '#ffffee')
  input(scale('symbol'), 'square')
  input(scale('text'), 'long')
  scale('vertical').click()
  scale('markers').click()
  choose(scale('first'), '1')
  visit('scale', next)
  expect(scale('vertical').checked).toBe(false)
  visit('scale')
  expect(scale('first').value).toBe('1')
  expect(scale('tonic').value).toBe('F')
  expect(scale('text').value).toBe('long')
  expect(scale('vertical').checked).toBe(true)
  expect(scale('markers').checked).toBe(false)
  expect(scale('trim').hidden).toBe(false)
  scale('save').click()
  expect(a.current).toBe(before)
  input(scale('text'), 'Bb')
  scale('save').click()
  expect(a.current).toBe(before)
  choose(scale('first'), '0')
  expect(point('1:0').getAttribute('aria-pressed')).toBe('true')
  rejectNext()
  scale('save').click()
  expect(pending()).toBe(true)
  expect(scale('text').value).toBe('Bb')
  scale('save').click()
  expect(pending()).toBe(false)
  const result = scaleAt(open(a.current.bytes))
  expect(result.points.find(p => p.string === 1 && p.fret === 6)).toMatchObject({
    text: 'Bb', symbol: 'square', fill: '#223344', ink: '#ffffee',
  })
  expect(result.points.some(p => p.fret === 0)).toBe(true)
})

it('keeps separate writing at shared beat occurrences and different voices without changing undo', () => {
  const a = open(':4 0.1')
  a.edit(editBeat(at, 'duplicate'))
  a.edit(editBeat(at, 'voice', { duration: 'Half' }))
  const { tree, score } = a.current
  const voice = { ...at, voice: 1 }
  expect(gpPlace(tree, score, at).pulse).toBe(gpPlace(tree, score, next).pulse)
  const { visit, pending, chord, discard } = inspector(a)
  for (const [where, name] of [[at, 'F'], [next, 'Am'], [voice, 'Dm']]) {
    visit('chord', where)
    expect(chord('name').value).toBe('')
    input(chord('name'), name)
  }
  for (const [where, name] of [[next, 'Am'], [voice, 'Dm'], [at, 'F']]) {
    visit('chord', where)
    expect(chord('name').value).toBe(name)
    discard().click()
    expect(chord('name').value).toBe('')
  }
  expect(pending()).toBe(false)
  expect(a.current.tree).toBe(tree)
  expect(a.canRedo).toBe(false)
})

it('protects a newer draft from an older revision and requires an explicit move before overwriting the score', () => {
  const a = open()
  const { visit, pending, chord, drafts, restore, discard } = inspector(a)
  visit('chord')
  input(chord('name'), 'C')
  a.edit(setChord(at, { name: 'D' }))
  visit('chord')
  expect(chord('name').value).toBe('D')
  const older = drafts().value
  input(chord('name'), 'E')
  const newer = drafts().value
  expect(newer).not.toBe(older)
  choose(drafts(), older)
  expect(restore().disabled).toBe(true)
  restore().click()
  expect(chord('name').value).toBe('E')
  choose(drafts(), newer)
  discard().click()
  expect(chord('name').value).toBe('D')
  expect(pending()).toBe(true)
  restore().click()
  expect(chord('name').value).toBe('C')
  expect(chordAt(a).name).toBe('D')
  chord('save').click()
  expect(pending()).toBe(false)
  expect(chordAt(open(a.current.bytes)).name).toBe('C')
})

it('isolates archives and windows, including a recycled track id, retuning and an exact undo', () => {
  const a = open(), other = open()
  a.edit(copyTrack(at, { name: 'B', empty: false }))
  const pos = { ...at, track: 1 }
  const { visit, pending, chord, host, restore, discard } = inspector(a)
  visit('chord', pos)
  input(chord('name'), 'G')
  const second = inspector(a)
  second.visit('chord', pos)
  expect(second.chord('name').value).toBe('')
  expect(second.pending()).toBe(false)
  expect(pendingDiagrams(host, other.current.tree)).toBe(false)
  a.edit(removeTrack(pos))
  a.edit(copyTrack(at, { name: 'B', empty: false }))
  visit('chord', pos)
  expect(chord('name').value).toBe('')
  a.undo()
  a.undo()
  visit('chord', pos)
  expect(chord('name').value).toBe('G')
  a.edit(tree => {
    const part = tree.row('Tracks', tree.order[1])
    setProperty(one(one(part, 'Staves'), 'Staff'), 'CapoFret', 'Fret', 2)
  })
  visit('chord', pos)
  expect(chord('name').value).toBe('')
  expect(restore().disabled).toBe(true)
  discard().click()
  expect(pending()).toBe(false)
  input(chord('name'), 'Dm')
  visit('chord', at, other)
  expect(pending()).toBe(false)
  expect(chord('name').value).toBe('')
})
