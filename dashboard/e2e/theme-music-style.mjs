import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'
import { unzipSync } from 'fflate'

export async function checkStylesheet(page, studio, dialog, pick, download, directory, size) {
  const panel = dialog.locator('.ms-gp-stylesheet')
  const item = name => panel.locator('[data-gp-style="' + name + '"]')
  const numbers = dialog.locator('[data-view=numbers]')
  await pick('profile').selectOption('score')
  await dialog.locator('[data-panel=view]').click()
  await panel.locator('summary').click()
  await pick('format').selectOption('gp')
  const read = async () => new Uint8Array(await download(page, pick('download'), 'gp'))
  const initial = await read()
  const preset = async () => download(page, item('save'), 'json')
  const original = JSON.parse(await preset())
  const hidden = 2
  const changed = {
    ...original, barNumber: hidden, hideDynamics: !original.hideDynamics,
    singleTrackTrackNamePolicy: 2, firstSystemTrackNameMode: 0, firstSystemTrackNameOrientation: 0,
  }
  const load = async content => {
    await item('file').setInputFiles({ name: 'local.json', mimeType: 'application/json', buffer: Buffer.from(content) })
    await item('apply').waitFor()
  }
  await load(JSON.stringify({ ...changed, text: 'lyrics' }))
  await panel.locator('[role=status].is-error').waitFor()
  assert(await item('apply').isDisabled())
  await load(JSON.stringify(changed))
  await panel.locator('[data-gp-style=apply]:enabled').waitFor()
  assert.deepEqual(JSON.parse(await preset()), changed)
  assert(!('title' in original || 'notes' in original || 'tracks' in original))
  assert.deepEqual(await read(), initial)
  await dialog.locator('[data-panel=effects]').click()
  assert.equal(await panel.count(), 0)
  const dismiss = page.waitForEvent('dialog').then(async prompt => {
    const kind = prompt.type()
    await prompt.dismiss()
    return kind
  })
  await pick('close').click()
  assert.equal(await dismiss, 'confirm')
  assert(await dialog.isVisible())
  await dialog.locator('[data-panel=view]').click()
  assert.deepEqual(JSON.parse(await preset()), changed)
  assert.deepEqual(await read(), initial)
  assert(await pick('undo').isDisabled())
  console.info(size, 'GP unapplied style survived panel switch and cancelled close, original download unchanged')
  await item('apply').click()
  const saved = await read()
  assert.deepEqual(unzipSync(saved)['Content/score.gpif'], unzipSync(initial)['Content/score.gpif'])
  const style = importer.ScoreLoader.loadScoreFromBytes(saved).stylesheet
  assert.equal(style.scoreConfig.barNumber, hidden)
  assert.equal(style.hideDynamics, changed.hideDynamics)
  const paper = pick('paper')
  const second = view => view.locator('svg text').evaluateAll(texts =>
    texts.filter(el => el.textContent.trim() === '2').length)
  const preview = async () => {
    await pick('print').click()
    const print = studio.locator('.ms-gp-print[open]')
    const output = key => print.locator('[data-gp-print="' + key + '"]')
    const view = output('preview')
    await view.locator('g[data-last-bar="2"]').first().waitFor({ state: 'attached' })
    const count = await second(view)
    await output('close').click()
    return count
  }
  const off = { screen: await second(paper), print: await preview() }
  await item('barNumber').selectOption({ value: '0' })
  await item('apply').click()
  const on = { screen: await second(paper), print: await preview() }
  console.info('GP_STYLE', { size, off, on })
  assert.equal(on.screen, off.screen + 1)
  assert.equal(on.print, off.print + 1)
  await numbers.uncheck()
  assert.equal(await second(paper), off.screen)
  assert.equal(await item('barNumber').inputValue(), '0')
  await numbers.check()
  await item('barNumber').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-stylesheet.png') })
  await pick('undo').click()
  assert.deepEqual(await read(), saved)
  await pick('undo').click()
  assert(await pick('undo').isDisabled())
  assert.deepEqual(await read(), initial)
  await panel.locator('summary').click()
  await pick('profile').selectOption('score-tab')
}
