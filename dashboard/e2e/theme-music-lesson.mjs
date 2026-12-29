import assert from 'node:assert/strict'
import { join } from 'node:path'

// Follow the whole lesson with a real pointer and keyboard. It reaches note
// entry, dragging a length, ties, bars, meter, keys, playback and the scales.
export async function checkLesson(page, app, directory) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const edit = key => app.locator('[data-edit="' + key + '"]')
  const lesson = key => app.locator('[data-lesson="' + key + '"]')
  const tool = key => app.locator('[data-tool="' + key + '"]')
  const shot = name => app.screenshot({ path: join(directory, 'desktop-music-' + name + '.png'), animations: 'disabled' })
  const reach = number => lesson('title').filter({ hasText: number + '/10' }).waitFor()
  const note = index => el('paper').locator('[data-note-id]').nth(index)
  // The browser reports an opened menu a moment later, and only then does the menu
  // fill its fields from the score. What is typed before that is lost.
  const open = async menu => {
    const filled = menu.evaluate(el => new Promise(resolve => el.addEventListener('toggle', function opened() {
      if (!el.open) return
      el.removeEventListener('toggle', opened)
      resolve()
    })))
    await menu.locator('summary').click()
    await filled
  }
  const bar = async number => {
    await open(tool('jump'))
    await tool('from').fill(String(number))
    await tool('until').fill('')
    await tool('chooseBars').locator('button[type=submit]').click()
    await tool('scope').filter({ hasText: number + '마디' }).waitFor()
    assert(!await tool('jump').evaluate(menu => menu.open))
  }
  await el('startLesson').click()
  await reach(1)
  for (const key of ['3', 'Enter', '5', 'Enter']) await page.keyboard.press(key)
  await reach(2)
  await note(0).click()
  await edit('longer').waitFor()
  assert(await edit('longer').evaluate(button => button.classList.contains('is-lesson-target')))
  await shot('note-picked')
  const grip = await el('paper').locator('[data-grip]').first().boundingBox()
  await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2)
  await page.mouse.down()
  await page.mouse.move(grip.x + 40, grip.y + grip.height / 2, { steps: 5 })
  await page.mouse.move(grip.x + 90, grip.y + grip.height / 2, { steps: 5 })
  await page.mouse.up()
  await reach(3)
  await page.keyboard.press('Control+z')
  await reach(4)
  await note(0).click()
  // Pressing the same button again must hit the same button, also once a message is shown.
  const still = await edit('hold').boundingBox()
  for (let presses = 0; presses < 8 && (await lesson('title').textContent()).includes('4/10'); presses++) await edit('hold').click()
  await reach(5)
  assert(await el('message').isVisible())
  assert.deepEqual(await edit('hold').boundingBox(), still)
  await shot('tied-over-the-bar')
  await bar(1)
  await edit('after').click()
  await reach(6)
  await bar(1)
  await el('copyNotes').click()
  await bar(2)
  await el('pasteNotes').click()
  await reach(7)
  await open(edit('meterMenu'))
  await edit('meterChoices').getByRole('button', { name: '3/4', exact: true }).click()
  await shot('meter')
  await edit('meterOn').click()
  await reach(8)
  await bar(1)
  await open(edit('signMenu'))
  await edit('sign').selectOption('G major')
  await edit('signOn').click()
  await reach(9)
  assert(await el('paper').locator('[data-key-sign]').count() > 0)
  await shot('key-and-meter')
  await el('play').click()
  await reach(10)
  await el('stop').click()
  await el('scales').click()
  // The page moves as the panel opens. Playwright misses a button that moves under
  // the pointer, and then scrolls the page to another place to press it again.
  await page.waitForFunction(() => {
    const panel = document.querySelector('[data-el=scalePractice]'), view = panel.closest('[data-el=document]')
    return panel.open && panel.getBoundingClientRect().bottom <= view.getBoundingClientRect().bottom + 1
  })
  await app.locator('[data-scale=run]').click()
  const lit = app.locator('[data-el=scalePractice] .is-sounding').first()
  await lit.waitFor()
  // The neck has to be in sight, clear of the lesson that lies under it.
  const [place, coach] = [await lit.boundingBox(), await el('lesson').boundingBox()]
  assert.ok(place.y >= 0 && place.y + place.height <= coach.y, 'the place to play is in sight')
  await lesson('skip').waitFor({ state: 'hidden' })
  await shot('scale-practice')
  await app.locator('[data-scale=run]').click()
  await app.locator('[data-el=scalePractice] .is-sounding').waitFor({ state: 'detached' })
  await page.setViewportSize({ width: 390, height: 844 })
  await tool('clear').click()
  // Between the row above the score and the lesson below it.
  await note(0).evaluate(el => el.scrollIntoView({ block: 'center' }))
  // The row above the score takes more lines now. A click must not move the note.
  const pressed = await note(0).boundingBox()
  await page.mouse.click(pressed.x + pressed.width / 2, pressed.y + pressed.height / 2)
  await edit('longer').waitFor()
  const held = await note(0).boundingBox()
  assert(Math.abs(held.y - pressed.y) < 2, JSON.stringify({ pressed, held }))
  await app.screenshot({ path: join(directory, 'phone-music-note-picked.png'), animations: 'disabled' })
  await lesson('close').click()
  await el('lesson').waitFor({ state: 'hidden' })
  // The manual fits the screen of a phone, and one task of it can be tried.
  await el('manualMenu').locator('summary').click()
  const sheet = await el('manualMenu').locator(':scope > div').boundingBox()
  assert(sheet.x >= 0 && sheet.x + sheet.width <= 390 && sheet.y + sheet.height <= 844, JSON.stringify(sheet))
  await app.screenshot({ path: join(directory, 'phone-music-manual.png'), animations: 'disabled' })
  await page.setViewportSize({ width: 1440, height: 900 })
  await shot('manual')
  await app.locator('[data-step=hold]').click()
  await reach(4)
  await lesson('close').click()
  await el('lesson').waitFor({ state: 'hidden' })
}
