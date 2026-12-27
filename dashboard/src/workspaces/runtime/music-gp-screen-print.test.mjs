// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { controls } from '../../../../tools/alphatex/studio-web/gp-print-controls.mjs'
import { gpPrintLayout, gpPrintPage } from '../../../../tools/alphatex/studio-web/gp-print-layout.mjs'
import { screenView } from '../../../../tools/alphatex/studio-web/gp-screen.mjs'

function printedHeads(score, options) {
  const book = gpPrintLayout(engine, score, options)
  const page = gpPrintPage(book, options, 0)
  expect(page.querySelector('[data-first-bar="1"]')).not.toBeNull()
  const head = String.fromCodePoint(engine.model.MusicFontSymbol.NoteheadBlack)
  return [...page.querySelectorAll('g[font-family="MASC Bravura"] > text')]
    .flatMap(text => [...text.textContent]).filter(glyph => glyph === head).length
}

it.each(['numbered', 'slash', 'numbered slash'])('keeps the %s editing guide off the page until a print staff is chosen', notation => {
  const archive = openGpArchive('\\track "Study" \\staff {' + notation + '} \\instrument 25 :4 (0.1 0.2) r r r',
    { engine, zip })
  const { score, bytes } = archive.current, before = bytes.slice()
  const view = screenView(engine, archive.current, 0, 'score-tab', { parts: 'active' })
  expect(view.score.tracks[0].staves[0].showStandardNotation).toBe(true)
  const dialog = document.createElement('dialog')
  const { ui, options } = controls(dialog, { score, track: 0, tracks: view.tracks }, () => {})
  expect(options().profiles).toEqual(['source'])
  expect(printedHeads(score, options())).toBe(0)
  ui.profile.value = 'score'
  expect(printedHeads(score, options())).toBe(2)
  const part = dialog.querySelector('[data-gp-print-profile="0"]')
  part.value = 'source'
  expect(printedHeads(score, options())).toBe(0)
  part.value = ''
  expect(printedHeads(score, options())).toBe(2)
  const next = controls(document.createElement('dialog'), { score, track: 0 }, () => {})
  expect(next.options().profiles).toEqual(['source'])
  expect(score.tracks[0].staves[0].showStandardNotation).toBe(false)
  expect(archive.current.bytes).toEqual(before)
  expect(archive.dirty).toBe(false)
})
