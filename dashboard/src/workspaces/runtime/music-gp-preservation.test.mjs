// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { child, field, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { setAutomation, tempoAt } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'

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
