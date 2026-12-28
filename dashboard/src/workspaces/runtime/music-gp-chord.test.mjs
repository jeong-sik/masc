// @vitest-environment jsdom
import { afterEach, expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { linkChord, setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { chordTools } from '../../../../tools/alphatex/studio-web/gp-chord-panel.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { append, attr, children, gpPlace, one, property, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const second = { ...at, beat: 1 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = tex => open('\\track "Guitar" \\instrument 25 ' + tex)
const reopen = editor => open(editor.current.bytes)
const stave = (editor, track = 0) => editor.current.score.tracks[track].staves[0]
const beat = (editor, i = 0, track = 0) => stave(editor, track).bars[0].voices[0].beats[i]
const performanceOf = editor => midiSourcePattern(importMidiSource(editor.performance().bytes))
  .notes.map(n => [n.start, n.pitch, n.duration, n.velocity])
const f = { name: 'F', strings: [1, 1, 2, 3, 3, 1], firstFret: 1,
  fingers: ['Index', 'Index', 'Middle', 'Pinky', 'Ring', 'Index'] }
const staffNode = (tree, track = 0) => one(one(tree.row('Tracks', tree.order[track]), 'Staves'), 'Staff')
const items = (node, key = 'DiagramCollection') => children(one(property(node, key), 'Items'), 'Item')
const ids = (editor, key) => items(staffNode(editor.current.tree), key).map(item => attr(item, 'id'))

afterEach(() => document.body.replaceChildren())

it('round-trips an offset diagram, open string, skipped strings, display settings and barre without touching the performance', () => {
  const editor = guitar(':2 0.1 r')
  const initial = performanceOf(editor)
  const offset = { name: 'Em', strings: [0, 8, 9, 9, 7, -1], firstFret: 7,
    fingers: ['', 'Middle', 'Pinky', 'Ring', 'Index', ''], showFingering: false, showName: false }
  editor.edit(setChord(at, offset))
  editor.edit(setChord(second, f))
  const next = reopen(editor)
  expect(beat(next).chord).toMatchObject({ name: offset.name, firstFret: 7, strings: offset.strings,
    showName: false, showDiagram: true, showFingering: false })
  expect(beat(next, 1).isRest).toBe(true)
  expect(beat(next, 1).chord).toMatchObject({ name: f.name, strings: f.strings })
  expect(new Set(beat(next, 1).chord.barreFrets)).toEqual(new Set([1]))
  expect(performanceOf(next)).toEqual(initial)
  expect(ids(next, 'DiagramWorkingSet')).toEqual(ids(next))
  expect(ids(next)).toEqual([beat(next).chordId, beat(next, 1).chordId])
})

it('detaches one occurrence of a shared beat, removes only its own unused shape and supports undo and redo', () => {
  const editor = guitar(':4 0.1')
  editor.edit(setChord(at, f))
  editor.edit(editBeat(at, 'duplicate'))
  const old = beat(editor).chordId
  expect(beat(editor, 1).chordId).toBe(old)
  editor.edit(setChord(second, { name: 'F/A' }))
  const alternate = beat(editor, 1).chordId
  expect(alternate).not.toBe(old)
  expect(beat(editor).chord.strings).toEqual(f.strings)
  expect(beat(reopen(editor), 1).chord).toMatchObject({ name: 'F/A', strings: [], showDiagram: false })
  editor.edit(linkChord(second, old))
  expect(beat(editor, 1).chord).toBe(beat(editor).chord)
  expect(stave(editor).getChord(alternate)).toBeNull()
  editor.edit(setChord(second, null))
  expect(beat(editor, 1).chord).toBeNull()
  expect(beat(editor).chordId).toBe(old)
  editor.edit(setChord(at, null))
  expect(ids(editor)).toEqual([])
  expect(ids(editor, 'DiagramWorkingSet')).toEqual([])
  editor.undo()
  expect(beat(editor).chord.strings).toEqual(f.strings)
  editor.redo()
  expect(beat(reopen(editor)).chord).toBeNull()
})

it('keeps imported library entries, custom fingering and unrelated staves with the same diagram id intact', () => {
  const original = guitar(':1 0.1 \\track "Second" \\instrument 25 :1 0.1')
  original.edit(setChord(at, f))
  const sharedId = beat(original).chordId
  original.edit((tree, score) => {
    const first = items(staffNode(tree))[0]
    append(one(first, 'Diagram'), 'PrivateProperty', 'keep')
    const library = one(property(staffNode(tree, 1), 'DiagramCollection'), 'Items')
    const other = first.cloneNode(true)
    other.setAttribute('name', 'Elsewhere')
    library.append(other)
    append(gpPlace(tree, score, { ...at, track: 1 }, 'beat').pulse, 'Chord', sharedId)
  })
  const editor = reopen(original)
  editor.edit(setChord(at, { name: 'Fmaj7' }))
  const saved = reopen(editor)
  expect(beat(saved).chord.name).toBe('Fmaj7')
  expect(beat(saved, 0, 1).chord.name).toBe('Elsewhere')
  expect(stave(saved).getChord(sharedId).strings).toEqual(f.strings)
  const imported = items(staffNode(saved.current.tree)).find(item => attr(item, 'id') === sharedId)
  expect(one(one(imported, 'Diagram'), 'PrivateProperty').textContent).toBe('keep')
  saved.edit(linkChord(at, sharedId))
  expect(beat(reopen(saved)).chord.strings).toEqual(f.strings)
})

it('rejects invalid positions, barres, visibility, links and empty slots without consuming redo', () => {
  const editor = guitar(':1 0.1')
  editor.edit(setChord(at, f))
  editor.undo()
  const current = editor.current
  for (const change of [
    setChord(at, { name: '  ' }),
    setChord(at, { name: 'F', strings: [1] }),
    setChord(at, { ...f, strings: [99, 1, 2, 3, 3, 1] }),
    setChord(at, { ...f, strings: [1, 1, 2, 3, 3, 6] }),
    setChord(at, { ...f, fingers: ['Index', 'Index', 'Index', '', '', ''] }),
    setChord(at, { ...f, showName: false, showDiagram: false }),
    setChord({ ...at, voice: 3 }, f),
    linkChord(at, 'absent'),
    setChord(at, null),
  ]) {
    expect(() => editor.edit(change)).toThrow()
    expect(editor.current).toBe(current)
    expect(editor.canRedo).toBe(true)
  }
  editor.redo()
  expect(beat(editor).chord.name).toBe('F')
})

function panel(editor, pos = at, previewVoicing) {
  const host = document.createElement('div')
  document.body.append(host)
  function render() {
    const { tree, score } = editor.current
    host.replaceChildren()
    chordTools({ host, tree, score, pos, place: gpPlace(tree, score, pos), engine, previewVoicing,
      apply(change) { editor.edit(change); render() } })
  }
  render()
  const get = key => host.querySelector('[data-gp-chord="' + key + '"]')
  const cell = key => host.querySelector('[data-location="' + key + '"]')
  const finger = string => host.querySelector('[data-gp-finger="' + string + '"]')
  const change = (control, value, event = 'change') => {
    control.value = value
    control.dispatchEvent(new Event(event, { bubbles: true }))
  }
  return { get, cell, finger, change }
}

it('auditions the actual frets of an altered chord before committing only the diagram', () => {
  const editor = guitar(':1 0.1')
  const before = editor.current, played = []
  const { get, change } = panel(editor, at, pitches => played.push(pitches))
  change(get('name'), 'C7/E', 'input')
  get('search').click()
  const ninth = () => get('degrees').querySelector('[data-chord-degree="9"]')
  change(ninth(), 'b')
  expect(get('name').value).toBe('C7(b9)/E')
  change(get('root'), 'F')
  expect(get('name').value).toBe('F7(b9)')
  change(get('root'), 'C')
  change(get('bass'), 'E')
  expect(get('name').value).toBe('C7(b9)/E')
  expect(get('preview').disabled).toBe(false)
  get('preview').click()
  expect(played).toHaveLength(1)
  expect(Math.min(...played[0]) % 12).toBe(4)
  expect(new Set(played[0].map(p => p % 12))).toEqual(new Set([0, 4, 7, 10, 1]))
  expect(editor.current).toBe(before)
  get('save').click()
  expect(ninth().value).toBe('b')
  const copy = reopen(editor)
  const { name, strings } = beat(copy).chord
  expect(name).toBe('C7(b9)/E')
  const fretted = strings.flatMap((fret, i) => fret < 0 ? [] : [stave(copy).tuning[i] + fret])
  expect(fretted.sort((a, b) => a - b)).toEqual(played[0].toSorted((a, b) => a - b))
  editor.undo()
  expect(beat(editor).chord).toBeNull()
})

it('reads frets using drop D and a capo, finds alternate bass positions, and commits just the chosen diagram', () => {
  const editor = guitar(':2 (0.6 2.3 2.1) r')
  editor.edit(tree => {
    setProperty(staffNode(tree), 'Tuning', 'Pitches', '38 45 50 55 59 64')
    setProperty(staffNode(tree), 'CapoFret', 'Fret', 2)
  })
  const prior = editor.current, initial = performanceOf(editor)
  const { get, cell, change } = panel(editor)
  get('read').click()
  expect(get('name').value).toBe('E')
  for (const key of ['1:2', '3:2', '6:0']) expect(cell(key).getAttribute('aria-pressed')).toBe('true')
  expect(editor.current).toBe(prior)
  get('save').click()
  expect(beat(reopen(editor)).chord.strings).toEqual([2, -1, 2, -1, -1, 0])
  change(get('name'), 'C', 'input')
  get('search').click()
  change(get('bass'), 'E')
  expect(get('name').value).toBe('C/E')
  expect(get('choices').options.length).toBeGreaterThan(2)
  change(get('choices'), '1')
  expect(beat(editor).chord.name).toBe('E')
  get('save').click()
  const next = reopen(editor), staff = stave(next)
  const pitches = beat(next).chord.strings.flatMap((fret, i) => fret < 0 ? [] : [staff.tuning[i] + staff.capo + fret])
  expect(beat(next).chord.name).toBe('C/E')
  expect(Math.min(...pitches) % 12).toBe(4)
  expect(new Set(pitches.map(n => n % 12))).toEqual(new Set([0, 4, 7]))
  expect(performanceOf(next)).toEqual(initial)
})

it('edits the board directly, restores a chosen finger, attaches the same shape to a rest, and removes one reference', () => {
  const editor = guitar(':2 0.1 r')
  const { get, cell, finger, change } = panel(editor)
  cell('2:0').focus()
  cell('2:0').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true }))
  expect(document.activeElement).toBe(cell('2:1'))
  cell('2:1').click()
  expect(document.activeElement).toBe(cell('2:1'))
  for (const key of ['1:0', '3:0']) cell(key).click()
  get('adopt').click()
  expect(get('name').value).toBe('C/G')
  change(finger(2), 'Middle')
  change(get('first'), '4')
  expect(get('save').disabled).toBe(true)
  change(get('first'), '1')
  get('save').click()
  expect(beat(editor).chord.strings).toEqual([0, 1, 0, -1, -1, -1])
  expect(panel(reopen(editor)).finger(2).value).toBe('Middle')
  const other = panel(editor, second)
  other.get('link').click()
  expect(beat(editor, 1).chordId).toBe(beat(editor).chordId)
  expect(beat(editor, 1).isRest).toBe(true)
  other.get('remove').click()
  expect(beat(editor, 1).chord).toBeNull()
  expect(beat(editor).chord.name).toBe('C/G')
})

it('keeps free-form names possible without inventing frets for unknown symbols or a partial capo', () => {
  const editor = guitar(':1 0.1')
  const { get, change } = panel(editor)
  change(get('name'), 'N.C.', 'input')
  get('search').click()
  expect(get('notice').textContent).not.toBe('')
  get('save').click()
  expect(beat(reopen(editor)).chord.strings).toEqual([])
  editor.edit(tree => { setProperty(staffNode(tree), 'PartialCapoFret', 'Fret', 2) })
  const partial = panel(editor)
  expect(partial.get('diagram').hidden).toBe(true)
  expect(partial.get('notice').textContent).not.toBe('')
  partial.change(partial.get('name'), 'A', 'input')
  partial.get('save').click()
  expect(beat(reopen(editor)).chord).toMatchObject({ name: 'A', strings: [], showDiagram: false })
  expect(panel(editor, { ...at, voice: 3 }).get('save')).toBeNull()
})

it('requires a deliberate replacement when a partial capo prevents reading a saved shape', () => {
  const editor = guitar(':1 0.1')
  editor.edit(setChord(at, f))
  editor.edit(tree => { setProperty(staffNode(tree), 'PartialCapoFret', 'Fret', 2) })
  const { get, change } = panel(editor)
  change(get('name'), 'F/G', 'input')
  get('save').click()
  expect(beat(editor).chord.strings).toEqual(f.strings)
  get('replace').click()
  get('save').click()
  expect(beat(reopen(editor)).chord).toMatchObject({ name: 'F/G', strings: [] })
})

it('edits a legacy track collection without moving its owner or erasing unrelated entries', () => {
  const editor = guitar(':2 0.1 r')
  editor.edit(setChord(at, f))
  editor.edit(tree => {
    const part = tree.row('Tracks', tree.order[0])
    const prop = property(staffNode(tree), 'DiagramCollection')
    prop.setAttribute('name', 'ChordCollection')
    const list = one(prop, 'Items')
    const unused = append(list, 'Item')
    unused.setAttribute('id', 'spare')
    unused.setAttribute('name', 'F7')
    const target = one(part, 'Properties') ?? append(part, 'Properties')
    target.append(prop)
  })
  const copy = reopen(editor)
  copy.edit(setChord(second, { name: 'Dm' }))
  const fresh = reopen(copy)
  expect(beat(fresh).chord.strings).toEqual(f.strings)
  expect(beat(fresh, 1).chord.name).toBe('Dm')
  expect(stave(fresh).getChord('spare').name).toBe('F7')
  expect(ids(fresh)).toEqual([])
})

it('rolls back a dangling beat reference detected on reread and never duplicates unchanged diagrams', () => {
  const editor = guitar(':1 0.1')
  editor.edit(setChord(at, f))
  const original = editor.current
  expect(() => editor.edit(setChord(at, f))).toThrow()
  expect(() => editor.edit((tree, score, views, archive) => {
    const check = setChord(at, { name: 'F7' })(tree, score, views, archive)
    one(gpPlace(tree, score, at).pulse, 'Chord').textContent = 'missing'
    return check
  })).toThrow()
  expect(editor.current).toBe(original)
  editor.undo()
  expect(beat(editor).chord).toBeNull()
})

it('preserves diagram metadata on a display-only edit without changing another reference', () => {
  const original = guitar(':2 0.1 r')
  original.edit(setChord(at, f))
  const shared = beat(original).chordId
  original.edit(linkChord(second, shared))
  original.edit(tree => {
    const diagram = one(items(staffNode(tree))[0], 'Diagram')
    append(diagram, 'PrivateProperty', 'keep')
    append(append(diagram, 'Chord'), 'KeyNote').setAttribute('step', 'F')
  })
  const editor = reopen(original)
  const { get } = panel(editor)
  get('showFingering').click()
  get('save').click()
  const next = reopen(editor)
  expect(beat(next).chord.showFingering).toBe(false)
  expect(beat(next, 1).chord.showFingering).toBe(true)
  expect(beat(next, 1).chordId).toBe(shared)
  expect(beat(next).chordId).not.toBe(shared)
  for (const item of items(staffNode(next.current.tree))) {
    const diagram = one(item, 'Diagram')
    expect(attr(one(one(diagram, 'Chord'), 'KeyNote'), 'step')).toBe('F')
    expect(one(diagram, 'PrivateProperty').textContent).toBe('keep')
  }
})
