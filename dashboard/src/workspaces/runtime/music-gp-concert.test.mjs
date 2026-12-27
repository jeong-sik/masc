// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { concertPlan } from '../../../../tools/alphatex/studio-web/gp-concert.mjs'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { controls } from '../../../../tools/alphatex/studio-web/gp-print-controls.mjs'
import { gpPrintLayout, gpPrintPage } from '../../../../tools/alphatex/studio-web/gp-print-layout.mjs'
import { scoreScreen } from '../../../../tools/alphatex/studio-web/gp-screen.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { one } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const pos = { track: 0, staff: 0, bar: 0, beat: 0, voice: 0, note: 0 }
const model = engine.model.JsonConverter
const copy = score => model.jsObjectToScore(model.scoreToJsObject(score), new engine.Settings())

function ensemble() {
  const editor = openGpArchive('\\track "Wind" \\staff {score} \\tuning piano \\instrument 0 :4 c4 r r r | :1 d4 ' +
    '\\track "Guitar" \\instrument 25 :1 0.1 | :1 1.1 ' +
    '\\track "Kit" \\instrument percussion :1 38 | :1 38', { engine, zip })
  editor.edit(setMeasure(pos, { key: -2, minor: false }))
  editor.edit(setMeasure({ ...pos, bar: 1 }, { key: -3, minor: true }))
  editor.edit(setTrack(pos, { transpose: -2 }))
  return editor
}

it('restores the master signatures and concert octaves only on a separate projection of the chosen parts', () => {
  const editor = ensemble()
  const { score } = editor.current
  const before = model.scoreToJson(score)
  const written = track => track.staves[0].bars.map(b => b.voices[0].beats[0].notes[0])
  const projection = concertPlan(editor.current, [0, 1, 2])
  expect(() => projection(score, engine)).toThrow(/사본/)
  const view = copy(score)
  projection(view, engine)
  expect(view.tracks[0].staves[0].bars.map(b => [b.keySignature, b.keySignatureType])).toEqual([[-2, 0], [-3, 1]])
  for (const i of [0, 1]) {
    const sounded = written(score.tracks[i]).map(n => n.realValue)
    expect(written(view.tracks[i]).map(n => n.displayValueWithoutBend)).toEqual(sounded)
    expect(written(view.tracks[i]).map(n => n.realValue)).toEqual(sounded)
  }
  expect(written(view.tracks[1]).map(n => [n.string, n.fret])).toEqual([[6, 0], [6, 1]])
  expect(written(view.tracks[2]).map(n => n.percussionArticulation))
    .toEqual(written(score.tracks[2]).map(n => n.percussionArticulation))
  expect(concertPlan(editor.current, [2])).toBeNull()
  const single = copy(score)
  concertPlan(editor.current, [0])(single, engine)
  expect(single.tracks[1].staves[0].displayTranspositionPitch).toBe(-12)
  expect(model.scoreToJson(score)).toBe(before)
})

it('prints flats in concert pitch and restores the written staff when the print checkbox is cleared', () => {
  const editor = ensemble()
  const { tree, score } = editor.current
  const bytes = editor.current.bytes.slice(), heard = editor.performance().bytes
  const dialog = document.createElement('dialog')
  const { ui, options } = controls(dialog, { tree, score, track: 0, concert: true, selection: { first: 0, last: 0 } }, () => {})
  function flats() {
    const opt = options(), book = gpPrintLayout(engine, score, opt, tree)
    const page = gpPrintPage(book, opt, 0)
    const glyph = String.fromCodePoint(engine.model.MusicFontSymbol.AccidentalFlat)
    return [...page.querySelectorAll('g[data-first-bar] text')].flatMap(text => [...text.textContent])
      .filter(char => char === glyph).length
  }
  expect(options().concert).toBe(true)
  expect(flats()).toBe(2)
  ui.concert.checked = false
  expect(flats()).toBe(0)
  expect(score.tracks[0].staves[0].bars[0].keySignature).toBe(0)
  expect(editor.current.bytes).toEqual(bytes)
  expect(editor.performance().bytes).toEqual(heard)
})

it('reports an unreadable master instead of treating its written key as sounding, and can print an unaffected excerpt', () => {
  const editor = ensemble()
  const { score, tree } = editor.current
  one(tree.masters[1], 'Key').remove()
  expect(() => concertPlan(editor.current, [0])).toThrow(/1번 트랙 1번 보표 2마디/)
  const { options } = controls(document.createElement('dialog'), {
    tree, score, track: 0, concert: true, selection: { first: 0, last: 0 },
  }, () => {})
  const ok = options()
  expect(gpPrintLayout(engine, score, ok, tree).scorePages).toBe(1)
  expect(() => gpPrintLayout(engine, score, { ...ok, last: 2 }, tree)).toThrow(/2마디/)
  expect(gpPrintLayout(engine, score, { ...ok, last: 2, concert: false }, tree).scorePages).toBe(1)
})

it('uses the same concert staff at different zooms and restores the written view without an edit', () => {
  const editor = ensemble(), snapshot = editor.current
  const host = document.createElement('div')
  document.body.append(host)
  onTestFinished(() => host.remove())
  const { dialog, ui } = shell(host)
  let view
  function draw() {
    view = screen.plan(pos, ui.profile.value)
    screen.draw(ui.tools)
  }
  const errors = []
  const screen = scoreScreen(ui, dialog, { engine, current: () => editor.current, position: () => pos,
    fail: error => errors.push(error.message), commit: () => true, redraw: draw })
  const toggle = () => {
    const input = ui.tools.querySelector('[data-view=concert]')
    expect(input.isConnected).toBe(true)
    input.click()
  }
  const first = () => view.score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]
  draw()
  expect(first().displayValueWithoutBend).toBe(62)
  toggle()
  const concert = view.score
  expect(screen.concert).toBe(true)
  expect(ui.written.hidden).toBe(false)
  expect(first().displayValueWithoutBend).toBe(60)
  ui.zoom.value = '150'
  ui.zoom.dispatchEvent(new Event('change'))
  expect(view.score === concert).toBe(true)
  ui.written.click()
  expect(screen.concert).toBe(false)
  expect(first().displayValueWithoutBend).toBe(62)
  expect(errors).toHaveLength(0)
  expect(editor.current === snapshot).toBe(true)
  one(snapshot.tree.masters[0], 'Key').remove()
  toggle()
  expect(errors[0]).toMatch(/1번 트랙 1번 보표 1마디/)
  expect(screen.concert).toBe(false)
  expect(first().displayValueWithoutBend).toBe(62)
  expect(ui.written.hidden).toBe(true)
})
