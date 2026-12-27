import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'

const notation = staff => [staff.showStandardNotation, staff.showTablature, staff.showSlash, staff.showNumbered]
const firstBeat = staff => staff.bars[0].voices[0].beats[0]
const notes = staff => firstBeat(staff).notes.map(n => [n.string, n.fret, n.realValue])

export async function checkTrackNotation(page, app, studio, dialog, pick, action, control, download, directory, size) {
  const tab = key => dialog.locator('[data-panel="' + key + '"]')
  const read = async () => {
    const bytes = new Uint8Array(await download(page, pick('download'), 'gp'))
    return importer.ScoreLoader.loadScoreFromBytes(bytes).tracks[0].staves[0]
  }
  await pick('format').selectOption('gp')
  await pick('bar').fill('1')
  await pick('bar').press('Tab')
  await pick('beat').selectOption({ value: '0' })
  const initial = await read()
  assert.deepEqual(notation(initial), [true, true, false, false])

  await pick('profile').selectOption('tab')
  await tab('track').click()
  await control('trackSlash').check()
  await control('trackNumbered').check()
  await action('setTrack').click()
  // TAB is still usable. Applying new flags should nevertheless reveal them.
  assert.equal(await pick('profile').inputValue(), 'score-tab')
  assert.deepEqual(notation(await read()), [true, true, true, true])
  await control('trackTab').uncheck()
  await control('trackStandard').uncheck()
  await action('setTrack').click()
  assert(await pick('entry').isHidden())
  assert(await pick('unit').locator('[value=string]').isDisabled())
  await pick('paper').press('5')
  await pick('paper').press('Enter')
  const saved = await read()
  assert.deepEqual(notation(saved), [false, false, true, true])
  assert.deepEqual(notes(saved), notes(initial))
  await pick('undo').click()
  assert(await control('trackTab').isChecked())
  await pick('redo').click()
  assert(!(await control('trackTab').isChecked()))

  await tab('notes').click()
  await control('string').selectOption({ value: '3' })
  await control('fret').fill('2')
  await action('addNote').click()
  assert.equal(await pick('note').locator('option').count(), 2)
  const cursor = dialog.locator('.ms-gp-selected-note')
  const glyph = await app.evaluate(({ blackHead }) => blackHead)
  const heads = pick('paper').locator('g.at > text').filter({ hasText: glyph })
  await heads.first().waitFor()
  await pick('note').selectOption({ value: '1' })
  await cursor.scrollIntoViewIfNeeded()
  const selected = await cursor.boundingBox()
  const inside = await heads.evaluateAll((nodes, box) => nodes.some(node => {
    const { x, y, width, height } = node.getBoundingClientRect()
    return x + width > box.x && x < box.x + box.width && y + height > box.y && y < box.y + box.height
  }), selected)
  assert(inside, 'the temporary staff must expose the second note')
  const withChord = await read()
  assert.deepEqual(notation(withChord), [false, false, true, true])
  assert.equal(notes(withChord).length, 2)
  await dialog.screenshot({ path: join(directory, size + '-gp-track-notation.png') })

  await pick('print').click()
  const print = studio.locator('.ms-gp-print[open]')
  await print.locator('[data-gp-print=preview] svg').first().waitFor()
  assert.equal(await print.locator('[data-gp-print=profile]').inputValue(), 'source')
  await print.locator('[data-gp-print=close]').click()
  for (let i = 0; i < 3; i++) await pick('undo').click()
  assert(await pick('undo').isDisabled())
  const after = await read()
  assert.deepEqual(notes(after), notes(initial))
  assert.deepEqual(notation(after), notation(initial))
  console.info(size, 'GP track notation, hidden TAB, second chord head and printed source flags passed')
}
