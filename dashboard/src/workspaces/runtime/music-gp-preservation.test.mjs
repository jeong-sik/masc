// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { child, children, field, gpPlace, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { setAutomation, tempoAt } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const reopen = editor => openGpArchive(editor.current.bytes, { engine, zip })
function start() {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(String.raw`\track "Test" \instrument 25 :4 0.1 0.1 0.1 0.1 | 0.1 0.1 r r | 0.1 r r r`,
    new engine.Settings())
  return openGpArchive(new engine.exporter.Gp7Exporter().export(input.readScore()), { engine, zip })
}
function panel(editor, tab) {
  const host = document.createElement('section')
  gpInspector(host, tab, editor.current, at, change => editor.edit(change))
  return {
    input: key => host.querySelector('[data-gp-field="' + key + '"]'),
    apply: key => host.querySelector('[data-gp-action="' + key + '"]').click(),
  }
}

function effects(editor) {
  const host = document.createElement('section')
  document.body.append(host)
  onTestFinished(() => host.remove())
  function show(position) {
    gpInspector(host, 'effects', editor.current, position, change => {
      editor.edit(change)
      show(position)
    })
  }
  show(at)
  return {
    host, show,
    input: key => host.querySelector('[data-gp-field="' + key + '"]'),
    button: key => host.querySelector('[data-gp-action="' + key + '"]'),
  }
}

it('keeps the technique controls and edits only the new beat after changing the selection', () => {
  const editor = start()
  const { host, show, input, button } = effects(editor)
  const next = { ...at, beat: 1 }
  const palm = button('PalmMuted')
  const accent = input('Accent')
  const dynamics = input('Dynamic')
  palm.click()
  expect(palm.getAttribute('aria-pressed')).toBe('true')
  input('bend-peak').value = '8'
  input('trill').value = '70'
  dynamics.focus()
  const observer = new MutationObserver(() => {})
  observer.observe(host, { childList: true, subtree: true })
  show(next)
  expect(observer.takeRecords()).toHaveLength(0)
  observer.disconnect()
  expect(document.activeElement).toBe(dynamics)
  expect(button('PalmMuted')).toBe(palm)
  expect(palm.getAttribute('aria-pressed')).toBe('false')
  expect(input('bend-peak').value).toBe('4')
  expect(input('trill').value).toBe('')
  accent.value = '4'
  accent.dispatchEvent(new Event('change'))
  dynamics.value = 'FF'
  dynamics.dispatchEvent(new Event('change'))
  button('bend').click()
  const [first, second] = reopen(editor).current.score.tracks[0].staves[0].bars[0].voices[0].beats
  expect(first.notes[0]).toMatchObject({ isPalmMute: true, hasBend: false })
  expect(first.dynamics).not.toBe(engine.model.DynamicValue.FF)
  expect(second.notes[0]).toMatchObject({ isPalmMute: false, accentuated: engine.model.AccentuationType.Heavy })
  expect(second.notes[0].bendPoints.map(p => p.value)).toContain(4)
  expect(second.dynamics).toBe(engine.model.DynamicValue.FF)
  show(at)
  expect(accent.value).toBe('')
  expect(button('bend-clear').disabled).toBe(true)
  editor.undo()
  show(next)
  expect(button('bend-clear').disabled).toBe(true)
  expect(dynamics.value).toBe('FF')
  editor.redo()
  show(next)
  expect(button('bend-clear').disabled).toBe(false)
})

it('offers an unfamiliar combined accent only on its own note and uses the new archive on reuse', () => {
  const source = start()
  source.edit((tree, score) => { field(gpPlace(tree, score, at, 'note').head, 'Accent', 12) })
  const { host, input, show, button } = effects(source)
  const accent = input('Accent')
  expect(accent.value).toBe('12')
  show({ ...at, beat: 1 })
  expect(accent.value).toBe('')
  expect([...accent.options].some(item => item.value === '12')).toBe(false)
  show(at)
  expect(accent.value).toBe('12')
  const flag = button('PalmMuted')
  const other = start()
  const target = { ...at, bar: 1 }
  const saved = source.current
  gpInspector(host, 'effects', other.current, target, change => other.edit(change))
  flag.click()
  expect(source.current).toBe(saved)
  expect(noteAt(reopen(other).current.score, target).isPalmMute).toBe(true)
})

it('rebuilds only when the note needs different controls and disarms detached actions', () => {
  const editor = start()
  const { host, show, input, button } = effects(editor)
  const harmonic = input('HarmonicType')
  harmonic.value = 'Artificial'
  harmonic.dispatchEvent(new Event('change'))
  const old = button('setHarmonicFret')
  input('harmonicFret').value = '7'
  show({ ...at, bar: 1, beat: 2 })
  expect(button('PalmMuted')).toBeNull()
  expect(input('harmonicFret')).toBeNull()
  const rest = input('Dynamic')
  rest.value = 'PP'
  rest.dispatchEvent(new Event('change'))
  expect(reopen(editor).current.score.tracks[0].staves[0].bars[1].voices[0].beats[2].dynamics)
    .toBe(engine.model.DynamicValue.PP)
  const active = editor.current
  old.click()
  expect(editor.current).toBe(active)
  show(at)
  expect(input('harmonicFret').value).toBe('12')
  const palm = button('PalmMuted')
  host.replaceChildren()
  palm.click()
  expect(editor.current).toBe(active)
})

it('stores CDATA-only edits even when moving a syllable leaves the combined text unchanged', () => {
  const editor = start()
  const change = (title, subtitle) => tree => {
    const meta = child(tree.root, 'Score')
    for (const [name, value] of [['Title', title], ['SubTitle', subtitle]])
      child(meta, name).replaceChildren(tree.doc.createCDATASection(value))
  }
  const headings = () => {
    const meta = one(reopen(editor).current.tree.root, 'Score')
    return [textOf(meta, 'Title'), textOf(meta, 'SubTitle')]
  }
  editor.edit(change('연습', '곡집'))
  editor.edit(change('연습곡', '집'))
  expect(headings()).toEqual(['연습곡', '집'])
  editor.undo()
  expect(headings()).toEqual(['연습', '곡집'])
  editor.redo()
  expect(headings()).toEqual(['연습곡', '집'])
})

it('retains the tempo reference and linear transition when only BPM changes', () => {
  const editor = start()
  editor.edit(setAutomation(at, 'Tempo', 0, 90, true, '3'))
  editor.edit(setAutomation(at, 'Tempo', 0.5, 80, false, '1'))
  const { input, apply } = panel(editor, 'text')
  expect(input('unit').value).toBe('3')
  expect(input('linear').checked).toBe(true)
  input('position').value = '50'
  input('position').dispatchEvent(new Event('change'))
  expect(input('unit').value).toBe('1')
  expect(input('linear').checked).toBe(false)
  input('position').value = '0'
  input('position').dispatchEvent(new Event('change'))
  apply('tempo')
  const original = reopen(editor).current.score.masterBars[0].tempoAutomations
  expect(original.find(e => e.ratioPosition === 0)).toMatchObject({ value: 135, isLinear: true })
  input('tempo').value = '100'
  apply('tempo')
  const saved = reopen(editor).current
  expect(tempoAt(saved.tree, 0)).toEqual({ bpm: '100', unit: '3', linear: true })
  expect(saved.score.masterBars[0].tempoAutomations.find(e => e.ratioPosition === 0).value).toBe(150)
})

it('keeps shared writing credits and multiline notes when editing a different field', () => {
  const editor = start()
  editor.edit(tree => {
    const metadata = child(tree.root, 'Score')
    field(metadata, 'Words', '')
    field(metadata, 'Music', '')
    field(metadata, 'WordsAndMusic', '공동')
    field(metadata, 'Notices', '첫 줄\n둘째 줄')
    field(metadata, 'Instructions', '첫째\n둘째')
  })
  const { input, apply } = panel(editor, 'song')
  expect(input('Words').value).toBe('공동')
  expect(input('Music').value).toBe('공동')
  input('Title').value = '새 제목'
  apply('credits')
  const copy = reopen(editor)
  expect(copy.current.score).toMatchObject({
    title: '새 제목', notices: '첫 줄\n둘째 줄', instructions: '첫째\n둘째', words: '공동', music: '공동',
  })
  expect(textOf(one(copy.current.tree.root, 'Score'), 'WordsAndMusic')).toBe('공동')
  const split = panel(copy, 'song')
  split.input('Music').value = '새 이름'
  split.input('Instructions').value += '\n셋째'
  split.apply('credits')
  expect(reopen(copy).current.score).toMatchObject({ words: '공동', music: '새 이름', instructions: '첫째\n둘째\n셋째' })
})

it('cannot borrow the fret of an earlier attack by deleting one end of a tie', () => {
  const editor = start()
  const origin = { ...at, beat: 1 }, end = { ...at, beat: 2 }
  for (const pos of [origin, end]) editor.edit(editPitch(pos, 'move', { string: 1, fret: 3 }))
  editor.edit(tieForward(origin))
  const before = editor.current
  for (const pos of [origin, end]) for (const op of ['remove', 'rest', 'duplicate'])
    expect(() => editor.edit(editBeat(pos, op))).toThrow(/붙임줄/)
  expect(editor.current).toBe(before)
  expect(noteAt(reopen(editor).current.score, end)).toMatchObject({ fret: 3, isTieDestination: true })
  editor.edit(editMeasure(0, 'duplicate'))
  expect(noteAt(reopen(editor).current.score, { ...end, bar: 1 })).toMatchObject({ fret: 3, isTieDestination: true })
})

it('inserts after a complete tie but never between its two attacks', () => {
  const editor = start()
  const origin = { ...at, beat: 1 }, end = { ...at, beat: 2 }
  for (const pos of [origin, end]) editor.edit(editPitch(pos, 'move', { string: 1, fret: 3 }))
  editor.edit(tieForward(origin))
  const before = editor.current
  expect(() => editor.edit(editBeat(origin, 'insert', { duration: 'Quarter' }))).toThrow(/붙임줄/)
  expect(editor.current).toBe(before)
  editor.edit(editBeat(end, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch({ ...at, beat: 3 }, 'add', { string: 1, fret: 0 }))
  const score = reopen(editor).current.score
  expect(noteAt(score, end)).toMatchObject({ fret: 3, isTieDestination: true })
  expect(noteAt(score, { ...at, beat: 3 })).toMatchObject({ fret: 0, isTieOrigin: false })
})

it('does not let a new attack steal a tie across a rest in an imported GP', () => {
  const editor = start()
  const origin = { ...at, beat: 1 }, end = { ...at, beat: 3 }
  editor.edit(editBeat({ ...at, beat: 2 }, 'rest'))
  for (const pos of [origin, end]) editor.edit(editPitch(pos, 'move', { string: 1, fret: 3 }))
  editor.edit((tree, score) => {
    for (const [pos, side] of [[origin, 'origin'], [end, 'destination']]) {
      const { head } = gpPlace(tree, score, pos, 'note')
      const tie = child(head, 'Tie')
      tie.setAttribute('origin', String(side === 'origin'))
      tie.setAttribute('destination', String(side === 'destination'))
    }
  })
  const imported = reopen(editor), middle = { ...at, beat: 2 }
  const before = imported.current
  expect(noteAt(before.score, end).tieOrigin).toBe(noteAt(before.score, origin))
  expect(() => imported.edit(editBeat(middle, 'insert', { duration: 'Quarter' }))).toThrow(/붙임줄/)
  expect(() => imported.edit(editPitch(middle, 'add', { string: 1, fret: 0 }))).toThrow(/붙임줄/)
  expect(imported.current).toBe(before)
  imported.edit(editPitch(middle, 'add', { string: 2, fret: 0 }))
  expect(noteAt(imported.current.score, end).tieOrigin).toBe(noteAt(imported.current.score, origin))
  imported.edit(tieForward(origin))
  imported.edit(editPitch(middle, 'add', { string: 1, fret: 0 }))
  expect(noteAt(reopen(imported).current.score, end)).toMatchObject({ fret: 3, isTieDestination: false })
})

it('keeps tied measures together and keeps all voice slots through a blank measure', () => {
  const editor = start()
  editor.edit(tieForward({ ...at, beat: 3 }))
  editor.edit(editBeat(at, 'voice', { duration: 'Quarter' }))
  for (const i of [0, 1]) for (const op of ['remove', 'duplicate'])
    expect(() => editor.edit(editMeasure(i, op))).toThrow(/붙임줄/)
  expect(() => editor.edit(editBeat(at, 'dropVoice'))).toThrow(/붙임줄/)
  expect(() => editor.edit(editMeasure(0, 'insert'))).toThrow(/붙임줄/)
  expect(() => editor.edit(editBeat({ ...at, beat: 3 }, 'insert', { duration: 'Half' }))).toThrow(/붙임줄/)
  editor.edit(editMeasure(1, 'insert'))
  const bars = reopen(editor).current.score.tracks[0].staves[0].bars
  expect(bars.map(b => b.voices.length)).toEqual([2, 2, 2, 2])
  expect(bars[2].isEmpty).toBe(true)
  expect(bars[1].voices[0].beats[0].notes[0].isTieDestination).toBe(true)
})

it('carries the final tempo, release and instrument to the next measure without replacing its own changes', () => {
  const editor = start(), middle = { ...at, bar: 1 }
  editor.edit(setAutomation(at, 'SustainPedal', 0, 'down'))
  editor.edit(setAutomation(middle, 'SustainPedal', 0.75, 'up'))
  editor.edit(setAutomation(middle, 'Tempo', 0.75, 90, false, '3'))
  editor.edit(setAutomation(middle, 'Tempo', 0, 100))
  editor.edit(tree => {
    const track = tree.row('Tracks', tree.order[0])
    const sounds = one(track, 'Sounds'), events = one(track, 'Automations')
    const change = one(sounds, 'Sound').cloneNode(true)
    field(change, 'Name', 'Second')
    field(one(change, 'MIDI'), 'Program', 33)
    sounds.append(change)
    const entry = children(events, 'Automation').find(item => textOf(item, 'Type') === 'Sound').cloneNode(true)
    field(entry, 'Bar', 1)
    const id = ['Path', 'Name', 'Role'].map(key => textOf(change, key)).join(';')
    one(entry, 'Value').replaceChildren(tree.doc.createCDATASection(id))
    events.append(entry)
  })
  editor.edit(editMeasure(1, 'remove'))
  const { score } = reopen(editor).current
  const bar = score.tracks[0].staves[0].bars[1]
  expect(score.masterBars[1].tempoAutomations.map(a => a.value)).toEqual([135])
  expect(bar.sustainPedals[0]).toMatchObject({ ratioPosition: 0, pedalType: engine.model.SustainPedalMarkerType.Up })
  expect(bar.voices[0].beats[0].automations.some(a => a.type === engine.model.AutomationType.Instrument && a.value === 33)).toBe(true)
  editor.undo()
  editor.edit(setAutomation({ ...at, bar: 2 }, 'Tempo', 0, 118))
  editor.edit(editMeasure(1, 'remove'))
  expect(reopen(editor).current.score.masterBars[1].tempoAutomations.map(a => a.value)).toEqual([118])
})
