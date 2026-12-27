// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setAutomation } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editSound, initialSound, soundPoints } from '../../../../tools/alphatex/studio-web/gp-sound-change.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { append, child, children, field, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const source = '\\track "A" \\instrument 25 :4 0.1 r r r | 1.1 r r r | r r r r '
  + '\\track "B" \\instrument 33 :4 0.4 r r r | 1.4 r r r | r r r r'
const open = (data = source) => openGpArchive(data, { engine, zip })
const reopen = editor => open(editor.current.bytes)
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const point = (bar, position, value, bank = 0) => ({ bar, position, value, bank, linear: false })
const points = (editor, index = 0) => soundPoints(editor.current.tree, editor.current.score, index)
const initial = (editor, index = 0) => initialSound(editor.current.tree, editor.current.score, index)
const part = (tree, index = 0) => tree.row('Tracks', tree.order[index])
const sounds = tree => children(one(part(tree), 'Sounds'), 'Sound')
const events = tree => children(one(part(tree), 'Automations'), 'Automation').filter(n => textOf(n, 'Type') === 'Sound')
const id = sound => ['Path', 'Name', 'Role'].map(key => textOf(sound, key)).join(';')
const cdata = (node, key, value) => child(node, key).replaceChildren(node.ownerDocument.createCDATASection(value))
const initialProgram = editor => editor.current.score.tracks[0].playbackInfo.program
const { Instrument, Bank } = engine.model.AutomationType
function decoded(editor, bar, type = Instrument) {
  return editor.current.score.tracks[0].staves[0].bars[bar].voices[0].beats[0].automations
    .filter(a => a.type === type).map(a => [a.ratioPosition, a.value])
}

it('orders multiple switches within a bar and keeps the initial program independently editable', () => {
  const editor = open(), original = editor.current, input = original.bytes.slice()
  const later = point(0, 0.75, 48), earlier = point(0, 0.125, 27), start = point(1, 0, 0)
  for (const next of [later, start, earlier]) editor.edit(editSound(0, null, next))
  const copy = reopen(editor)
  expect(initial(copy)).toEqual({ value: 25, bank: 0 })
  expect(points(copy)).toEqual([earlier, later, start])
  expect(decoded(copy, 0)).toEqual([[0, 25], [0.125, 27], [0.75, 48]])
  expect(decoded(copy, 1)).toEqual([[0, 0]])
  expect(events(copy.current.tree).every(e => one(e, 'Value').firstChild.nodeType === Node.CDATA_SECTION_NODE)).toBe(true)
  expect(initial(copy, 1)).toEqual({ value: 33, bank: 0 })
  expect(points(copy, 1)).toEqual([])
  expect(original.bytes).toEqual(input)
  expect(soundPoints(original.tree, original.score, 0)).toEqual([])
  copy.edit(setTrack(at, { program: 31 }))
  const changed = reopen(copy)
  expect(initialProgram(changed)).toBe(31)
  expect(decoded(changed, 0)).toEqual([[0, 31], [0.125, 27], [0.75, 48]])
  expect(points(changed)).toEqual([earlier, later, start])
})

it('keeps a return to the old program independent and reuses a dedicated MIDI sound at later points', () => {
  const editor = open()
  for (const next of [point(0, 0.5, 29), point(1, 0, 25), point(2, 0, 29)])
    editor.edit(editSound(0, null, next))
  const refs = events(editor.current.tree).map(e => textOf(e, 'Value'))
  expect(refs[1]).toBe(refs[3])
  expect(refs[0]).not.toBe(refs[2])
  editor.edit(setTrack(at, { program: 30 }))
  editor.edit(editSound(0, point(0, 0.5, 29), null))
  expect(initial(reopen(editor))).toEqual({ value: 30, bank: 0 })
  expect(points(reopen(editor))).toEqual([point(1, 0, 25), point(2, 0, 29)])
  editor.undo()
  expect(points(editor)[0]).toEqual(point(0, 0.5, 29))
  editor.redo()
  expect(decoded(reopen(editor), 2)).toEqual([[0, 29]])
})

function factorySound(tree) {
  const sound = sounds(tree)[0].cloneNode(true)
  cdata(sound, 'Name', 'Lead & <A>')
  cdata(sound, 'Path', 'Factory/Guitar/Lead')
  const midi = one(sound, 'MIDI')
  field(midi, 'MSB', 2)
  field(midi, 'LSB', 7)
  field(midi, 'Program', 46)
  field(append(sound, 'RSE'), 'Preset', 'Original')
  one(part(tree), 'Sounds').appendChild(sound)
  return sound
}

it('moves the exact factory sound, then changes one occurrence without rewriting its bank, RSE or siblings', () => {
  const editor = open()
  editor.edit(setAutomation(at, 'SustainPedal', 0.25, 'down'))
  editor.edit(tree => {
    const sound = factorySound(tree)
    for (const bar of [0, 2]) {
      const change = events(tree)[0].cloneNode(true)
      field(change, 'Bar', bar)
      field(change, 'Position', 0.5)
      field(change, 'Visible', 'false')
      field(change, 'Text', 'bring in lead')
      cdata(change, 'Value', id(sound))
      one(part(tree), 'Automations').appendChild(change)
    }
  })
  const before = editor.current, bank = 2 * 128 + 7
  const moved = point(1, 0.375, 46, bank)
  editor.edit(editSound(0, points(editor)[0], moved))
  const saved = reopen(editor)
  expect(decoded(saved, 0)).toEqual([[0, 25]])
  expect(decoded(saved, 1)).toEqual([[0.375, 46]])
  expect(decoded(saved, 1, Bank)).toEqual([[0.375, bank]])
  const event = events(saved.current.tree)[1]
  expect(textOf(event, 'Value')).toBe(id(sounds(before.tree)[1]))
  expect(textOf(event, 'Visible')).toBe('false')
  expect(textOf(event, 'Text')).toBe('bring in lead')
  editor.edit(editSound(0, moved, { bar: 1, position: 0.125, value: 80 }))
  editor.edit(editSound(0, null, { bar: 1, position: 0.875, value: 81 }))
  const edited = reopen(editor)
  expect(points(edited)).toEqual([point(1, 0.125, 80, bank), point(1, 0.875, 81, bank), point(2, 0.5, 46, bank)])
  expect(decoded(edited, 1, Bank)).toEqual([[0.125, bank], [0.875, bank]])
  expect(decoded(edited, 2)).toEqual([[0.5, 46]])
  expect(sounds(edited.current.tree)[1].isEqualNode(sounds(before.tree)[1])).toBe(true)
  expect(one(part(edited.current.tree), 'RSE').isEqualNode(one(part(before.tree), 'RSE'))).toBe(true)
  expect(edited.current.score.tracks[0].staves[0].bars[0].sustainPedals[0].ratioPosition).toBe(0.25)
})

it('uses a written override on the first beat without offering to move or delete the start', () => {
  const editor = open()
  editor.edit(tree => {
    const other = factorySound(tree)
    cdata(events(tree)[0], 'Value', id(other))
  })
  const before = editor.current, bank = 2 * 128 + 7
  expect(initialProgram(editor)).toBe(25)
  expect(initial(editor)).toEqual({ value: 46, bank })
  expect(points(editor)).toEqual([])
  expect(() => editor.edit(setTrack(at, { program: 20 }))).toThrow(/첫 박/)
  expect(() => editor.edit(editSound(0, point(0, 0, 46, bank), null))).toThrow(/시작/)
  expect(editor.current).toBe(before)
  editor.edit(editSound(0, null, { bar: 0, position: 0.25, value: 7 }))
  expect(decoded(reopen(editor), 0)).toEqual([[0, 46], [0.25, 7]])
  expect(decoded(reopen(editor), 0, Bank)).toEqual([[0, bank], [0.25, bank]])
})

it('restores an implicit initial instrument when a retained cue starts partway through bar one', () => {
  const editor = open()
  editor.edit(tree => {
    const first = events(tree)[0], later = first.cloneNode(true)
    cdata(first, 'Value', id(factorySound(tree)))
    field(first, 'Position', 0.5)
    field(later, 'Bar', 1)
    one(part(tree), 'Automations').appendChild(later)
  })
  expect(initial(editor)).toEqual({ value: 25, bank: 0 })
  editor.edit(editSound(0, null, { bar: 0, position: 0.75, value: 12 }))
  expect(points(reopen(editor))[1]).toEqual(point(0, 0.75, 12, 2 * 128 + 7))
  editor.undo()
  editor.edit(editSound(0, point(1, 0, 25), null))
  const copy = reopen(editor)
  expect(decoded(copy, 0)).toEqual([[0, 25], [0.5, 46]])
  expect(points(copy)).toEqual([point(0, 0.5, 46, 2 * 128 + 7)])
})

it('materializes a MIDI-only baseline before its first mid-bar change and leaves the other controls in place', () => {
  const editor = open()
  editor.edit(tree => {
    one(part(tree), 'Sounds').remove()
    one(part(tree), 'Automations').remove()
    field(append(part(tree), 'GeneralMidi'), 'Program', 41)
  })
  editor.edit(setAutomation(at, 'SustainPedal', 0.625, 'down'))
  const original = editor.current
  editor.edit(editSound(0, null, point(0, 1 / 3, 126)))
  const copy = reopen(editor)
  expect(initialProgram(copy)).toBe(41)
  expect(decoded(copy, 0)).toEqual([[0, 41], [1 / 3, 126]])
  expect(points(copy)).toEqual([point(0, 1 / 3, 126)])
  expect(copy.current.score.tracks[0].staves[0].bars[0].sustainPedals[0].ratioPosition).toBe(0.625)
  editor.undo()
  expect(one(part(editor.current.tree), 'Sounds')).toBeUndefined()
  expect(points(editor)).toEqual([])
  expect(initialProgram(editor)).toBe(original.score.tracks[0].playbackInfo.program)
})

it('refuses invalid, stale, overlapping and percussion edits and retains the redo chain', () => {
  const editor = open(), first = point(0, 0.5, 42), second = point(1, 0.5, 47)
  editor.edit(editSound(0, null, first))
  editor.edit(editSound(0, null, second))
  editor.edit(editSound(0, second, null))
  editor.undo()
  const before = editor.current
  for (const [prior, next] of [[null, null], [first, second], [null, first], [null, point(0, 0, 1)],
    [point(1, 0.5, 48), null], [point(2, 0, 35), first], [first, { ...first, bank: 1 }],
    [{ ...first, bank: 1 }, null], [null, point(0, 0.500001, 22)], [null, point(0, 0.000001, 60)],
    [null, point(1, 1, 56)], [null, point(1, -0.5, 1)], [null, point(1, NaN, 1)], [null, point(3, 0, 1)],
    [null, point(0, 0.25, 128)], [null, point(0, 0.25, 1.5)], [null, { ...second, linear: true }]])
    expect(() => editor.edit(editSound(0, prior, next))).toThrow()
  expect(() => editor.edit(editSound(2, null, first))).toThrow()
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(points(editor)).toEqual([first])
  const kit = open('\\track "Kit" \\instrument percussion :4 38 r r r')
  expect(() => kit.edit(editSound(0, null, first))).toThrow(/타악기/)
  expect(kit.dirty).toBe(false)
})

it('does not reuse a MIDI definition modified by another editor', () => {
  const editor = open()
  editor.edit(editSound(0, null, point(1, 0, 44)))
  editor.edit(tree => { field(append(sounds(tree).at(-1), 'RSE'), 'Preset', 'Custom') })
  const before = editor.current
  expect(() => editor.edit(editSound(0, null, point(2, 0, 44)))).toThrow(/겹칩니다/)
  expect(editor.current).toBe(before)
  expect(points(reopen(editor))).toEqual([point(1, 0, 44)])
})

it.each([
  ['unknown sound ID', tree => cdata(events(tree)[0], 'Value', 'Missing;Sound;User')],
  ['untyped plain text', tree => field(events(tree)[0], 'Value', id(sounds(tree)[0]))],
  ['duplicate definition', tree => one(part(tree), 'Sounds').appendChild(sounds(tree)[0].cloneNode(true))],
  ['duplicate time', tree => one(part(tree), 'Automations').appendChild(events(tree)[0].cloneNode(true))],
  ['malformed decimal', tree => field(events(tree)[0], 'Position', '0.5x')],
  ['masked bank byte', tree => field(one(sounds(tree)[0], 'MIDI'), 'MSB', 128)],
  ['late definitions', tree => part(tree).appendChild(one(part(tree), 'Sounds'))],
])('keeps an unresolvable GP intact for %s', (_, breakLink) => {
  const editor = open()
  editor.edit(tree => { breakLink(tree) })
  const before = editor.current
  expect(() => points(editor)).toThrow()
  expect(() => editor.edit(editSound(0, null, point(1, 0.25, 60)))).toThrow()
  expect(editor.current).toBe(before)
})

it.each([Instrument, Bank])('rejects the decoded automation %s if its written ratio did not survive', type => {
  const editor = open(), before = editor.current
  const change = editSound(0, null, point(1, 0.625, 72))
  expect(() => editor.edit((tree, ...args) => {
    const check = change(tree, ...args)
    return next => {
      const beat = next.score.tracks[0].staves[0].bars[1].voices[0].beats[0]
      beat.automations.find(a => a.type === type).ratioPosition = 0
      check(next)
    }
  })).toThrow(/전환 위치/)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
})

it('rejects a deletion if the decoder would still play the removed event', () => {
  const editor = open(), cue = point(1, 0.25, 72)
  editor.edit(editSound(0, null, cue))
  const before = editor.current
  const beat = state => state.score.tracks[0].staves[0].bars[1].voices[0].beats[0]
  const remove = editSound(0, cue, null)
  expect(() => editor.edit((tree, ...args) => {
    const check = remove(tree, ...args)
    return next => {
      beat(next).automations.push(...beat(before).automations)
      check(next)
    }
  })).toThrow(/전환 위치/)
  expect(editor.current).toBe(before)
  expect(points(reopen(editor))).toEqual([cue])
})
