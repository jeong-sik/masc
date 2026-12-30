import assert from 'node:assert/strict'
import { join } from 'node:path'
import { openTab } from './theme-music-tabs.mjs'

export async function checkPassages(page, app, dialog, pick, action, control, directory, size, reopen) {
  await openTab(dialog, 'passage')
  await pick('profile').selectOption('score-tab')
  await pick('beat').selectOption('0')
  const cursor = dialog.locator('.ms-gp-string:not(.is-target)')
  await pick('unit').selectOption('string')
  await cursor.scrollIntoViewIfNeeded()
  const box = await cursor.boundingBox()
  const x = box.x + box.width / 2, y = box.y + box.height / 2
  if (size === 'desktop') {
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x, y + box.height, { steps: 3 })
    await page.mouse.up()
    assert.match(await pick('entry').textContent(), /2번 줄.*5프렛/)
    await pick('undo').click()
  }
  await cursor.scrollIntoViewIfNeeded()
  const at = await cursor.boundingBox()
  const input = size === 'desktop' ? page.mouse.click.bind(page.mouse) : page.touchscreen.tap.bind(page.touchscreen)
  await input(at.x + at.width / 2, at.y + at.height * 2.5)
  assert.match(await pick('entry').textContent(), /3번 줄.*빈 줄/)
  await pick('paper').press('2')
  await pick('paper').press('Enter')
  assert.equal(await pick('note').locator('option').count(), 2)
  await pick('undo').click()
  await pick('note').selectOption('0')
  await pick('unit').selectOption('beats')
  if (size === 'desktop') {
    const [start, end] = await app.evaluate(({ host, blackHead }) =>
      [...host.querySelectorAll('[data-gp=paper] g.at > text')].filter(el => el.textContent === blackHead)
        .slice(0, 2).map(el => {
          const x = el.getAttribute('text-anchor') === 'middle' ? 0 : el.getComputedTextLength() / 2
          const p = new DOMPoint(x, 0).matrixTransform(el.getScreenCTM())
          return { x: p.x, y: p.y }
        }))
    await page.mouse.move(end.x, end.y)
    await page.mouse.down()
    await page.mouse.move(start.x, start.y, { steps: 6 })
    await page.mouse.up()
  } else {
    await control('beatTo').fill('2')
    await action('chooseBeats').tap()
  }
  assert.equal(await control('beatFrom').inputValue(), '1')
  assert.equal(await control('beatTo').inputValue(), '2')
  await pick('repeat').click()
  await page.waitForFunction(({ results }) => results.loop?.endTick === 1920, app)
  assert.deepEqual(await app.evaluate(({ results }) => results.loop), { startTick: 0, endTick: 1920 })
  await pick('repeat').click()
  await pick('paper').press('Control+d')
  assert.equal(await pick('beat').locator('option').count(), 6)
  assert.equal(await pick('bar').getAttribute('max'), '2')
  await pick('undo').click()
  assert.equal(await control('beatFrom').inputValue(), '1')
  assert.equal(await control('beatTo').inputValue(), '2')
  await action('cutBeats').click()
  assert.equal(await pick('note').locator('option').count(), 0)
  await control('pasteMode').selectOption('replace')
  await control('beatCopies').fill('2')
  await action('pasteBeats').click()
  // The displayed numbers start at one. A bare string also matches an
  // earlier option's label, so address both fourth slots by value.
  await pick('beat').selectOption({ value: '3' })
  assert.equal(await pick('beat').inputValue(), '3')
  assert.equal(await pick('note').locator('option').count(), 1)
  await control('otherVoice').selectOption({ value: '3', label: '4' })
  assert.equal(await control('otherVoice').inputValue(), '3')
  await action('copyVoice').click()
  assert.equal(await pick('voice').inputValue(), '3')
  await pick('format').selectOption('gp')
  const saved = await reopen()
  const voices = saved.tracks[0].staves[0].bars[0].voices
  const pitches = voice => voice.beats.flatMap(beat => beat.notes.map(n => n.realValue))
  assert.deepEqual(voices.map(pitches), [[64, 64, 64, 64], [], [], [64, 64, 64, 64]])
  await dialog.screenshot({ path: join(directory, size + '-gp-voices.png') })
  for (let i = 0; i < 3; i++) await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)
  await pick('unit').selectOption('bars')
  await pick('beat').selectOption('0')
  console.info(size, 'GP blank string, selected beats, repeated replacement, fourth voice and playback passed')
}
