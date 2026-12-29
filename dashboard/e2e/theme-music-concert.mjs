import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer, model } from '@coderline/alphatab'
import { openTab } from './theme-music-tabs.mjs'

const flat = String.fromCodePoint(model.MusicFontSymbol.AccidentalFlat)
async function flats(container) {
  await container.locator('svg').first().waitFor({ state: 'attached' })
  return container.locator('svg text').evaluateAll((texts, symbol) =>
    texts.flatMap(t => [...t.textContent]).filter(c => c === symbol).length, flat)
}

export async function checkConcert(page, studio, dialog, pick, action, control, download, directory, size) {
  const read = async () => new Uint8Array(await download(page, pick('download'), 'gp'))
  const paper = pick('paper')
  const toggle = dialog.locator('[data-view="concert"]')
  await pick('format').selectOption('gp')
  await pick('bar').fill('1')
  await pick('bar').press('Tab')
  await pick('profile').selectOption('score')
  await pick('beat').selectOption({ value: '1' })
  const initial = await read()
  await openTab(dialog, 'measures')
  await control('key').selectOption('-2')
  await action('meter').click()
  await openTab(dialog, 'track')
  await control('trackPitch').selectOption({ value: '10' })
  await control('trackOctave').selectOption({ value: '3' })
  await action('setTrack').click()
  const saved = await read()
  const staff = importer.ScoreLoader.loadScoreFromBytes(saved).tracks[0].staves[0]
  const bar = staff.bars[0], note = bar.voices[0].beats[1].notes[0]
  assert.deepEqual([staff.displayTranspositionPitch, bar.keySignature, note.realValue,
    note.displayValueWithoutBend, note.fret], [-2, 0, 64, 66, 0])
  await openTab(dialog, 'view')
  assert.equal(await flats(paper), 0)
  assert.equal(await pick('beat').inputValue(), '1')
  await toggle.check()
  assert.equal(await flats(paper), 2)
  assert.equal(await pick('beat').inputValue(), '1')
  await paper.locator('.ms-gp-selected-note').waitFor()
  await dialog.screenshot({ path: join(directory, size + '-gp-concert.png') })
  await pick('print').click()
  const print = studio.locator('.ms-gp-print[open]')
  const output = key => print.locator('[data-gp-print="' + key + '"]')
  if (!await output('concert').isVisible()) await output('toggle').click()
  assert(await output('concert').isChecked())
  await output('last').fill('1')
  const preview = output('preview')
  await preview.locator('svg g[data-last-bar="1"]').waitFor({ state: 'attached' })
  assert.equal(await flats(preview), 2)
  await output('concert').uncheck()
  assert.equal(await flats(preview), 0)
  await output('close').click()
  assert(await toggle.isChecked())
  assert.equal(await flats(paper), 2)
  for (const ext of ['musicxml', 'mxl']) {
    await pick('format').selectOption(ext)
    const file = await download(page, pick('download'), ext)
    const copy = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(file)).tracks[0].staves[0]
    const tone = copy.bars[0].voices[0].beats[1].notes[0]
    assert.deepEqual([copy.displayTranspositionPitch, copy.bars[0].keySignature, tone.realValue,
      tone.displayValueWithoutBend, tone.fret], [-2, 0, 64, 66, 0])
  }
  await pick('format').selectOption('gp')
  assert(await toggle.isChecked())
  console.info(size, 'Concert view exports the written B-flat part in XML and MXL, sounding 64, written 66')
  await pick('written').click()
  assert.equal(await flats(paper), 0)
  assert.equal(await pick('beat').inputValue(), '1')
  assert.deepEqual(await read(), saved)
  await pick('undo').click()
  await pick('undo').click()
  assert(await pick('undo').isDisabled())
  assert.deepEqual(await read(), initial)
  // A B instrument writes a concert E as F. Check the actual key glyphs
  // in both views as well as the pitches after downloading the GP copy.
  await openTab(dialog, 'track')
  await control('trackPitch').selectOption({ value: '11' })
  await control('trackOctave').selectOption({ value: '3' })
  await action('setTrack').click()
  await openTab(dialog, 'view')
  await pick('profile').selectOption('score')
  await dialog.locator('[data-view=flow]').selectOption('row')
  assert.equal(await flats(paper), 5)
  const bPart = importer.ScoreLoader.loadScoreFromBytes(await read()).tracks[0].staves[0]
  const bNote = bPart.bars[0].voices[0].beats[0].notes[0]
  assert.deepEqual([bPart.displayTranspositionPitch, bPart.bars[0].keySignature, bNote.realValue,
    bNote.displayValueWithoutBend, bNote.fret], [-1, -5, 64, 65, 0])
  await toggle.check()
  assert.equal(await flats(paper), 0)
  await pick('print').click()
  if (!await output('concert').isVisible()) await output('toggle').click()
  await output('last').fill('1')
  await preview.locator('svg g[data-last-bar="1"]').waitFor({ state: 'attached' })
  assert.equal(await flats(preview), 0)
  await output('concert').uncheck()
  assert.equal(await flats(preview), 5)
  await output('close').click()
  await toggle.uncheck()
  await dialog.locator('[data-view=flow]').selectOption('page')
  await pick('undo').click()
  assert(await pick('undo').isDisabled())
  assert.deepEqual(await read(), initial)
  await pick('profile').selectOption('score-tab')
  await pick('beat').selectOption({ value: '0' })
  console.info(size, 'GP concert and written keys on screen and in print, including a B part in five flats')
}
