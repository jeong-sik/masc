import assert from 'node:assert/strict'
import { join } from 'node:path'

// Use the browser's clock for key dispatch and the next frame callback.
// Each round checks the actual selection or written fret at both ends.
async function measureSwitches(paper, label, switchBackAndForth) {
  const sample = await paper.evaluateHandle(node => {
    const events = new AbortController(), { signal } = events
    const costs = [], frames = []
    let start
    window.addEventListener('keydown', event => {
      if (event.target === node && event.isTrusted) start = performance.now()
    }, { capture: true, signal })
    window.addEventListener('keydown', event => {
      if (event.target !== node || !event.isTrusted) return
      const pressed = start
      costs.push(performance.now() - pressed)
      requestAnimationFrame(() => frames.push(performance.now() - pressed))
    }, { signal })
    return () => {
      events.abort()
      // Preserve the pace of the key sequence. Several keys can share a frame.
      return new Promise(resolve => requestAnimationFrame(() => resolve({ costs, frames })))
    }
  })
  try {
    for (let n = 0; n < 6; n++) await switchBackAndForth()
  } finally {
    const { costs, frames } = await sample.evaluate(stop => stop())
    await sample.dispose()
    console.info(label, JSON.stringify(costs))
    console.info(label + '_FRAME', JSON.stringify(frames))
  }
}

// Compose and open a question without leaving the keyboard. The button
// must then reopen the same passage without replacing the draft.
export async function checkGuitarKeys(page, app, directory) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const paper = el('paper')
  const picked = paper.locator('[data-part=tab].is-picked')
  const keys = async (...names) => {
    for (const name of names) await page.keyboard.press(name)
  }
  await el('startGuitar').click()
  await app.locator('[data-el=paper]:focus').waitFor()
  await keys('0', 'ArrowDown', '3', 'ArrowRight', '1', '2', 'Shift+ArrowLeft')
  assert.equal(await picked.count(), 3)
  const desktop = page.viewportSize()
  await page.setViewportSize({ width: 390, height: 844 })
  const selectBar = app.locator('[data-edit=toBars]')
  await selectBar.waitFor()
  assert(await selectBar.evaluate(button => {
    const box = button.getBoundingClientRect()
    return [box.left + 2, box.right - 2].every(x => button.contains(document.elementFromPoint(x, box.top + box.height / 2)))
  }), 'The whole-bar action must be reachable without scrolling the edit row')
  await app.screenshot({ path: join(directory, 'phone-music-guitar-beats.png'), animations: 'disabled' })
  await page.setViewportSize(desktop)
  await keys('Shift+ArrowRight')
  assert.equal(await picked.count(), 1)
  await keys('Shift+ArrowLeft', 'm', 'ControlOrMeta+c', 'ArrowRight')
  assert.equal(await picked.count(), 0)
  assert.equal(await el('seek').getAttribute('max'), '3840')
  // A jump works before there is anything to undo at the destination.
  // The narrow toolbar must leave the return control reachable.
  const jump = app.locator('[data-edit=jumpCopy]')
  const chosen = () => paper.locator('[data-bar].is-selected').evaluateAll(bars => bars.map(n => n.dataset.bar))
  await page.setViewportSize({ width: 390, height: 844 })
  await jump.waitFor()
  assert(await jump.evaluate(button => {
    const r = button.getBoundingClientRect()
    return button.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2))
  }))
  await jump.click()
  assert(await paper.evaluate(node => node === document.activeElement))
  assert.deepEqual(await chosen(), ['1'])
  await keys('j')
  assert.deepEqual(await chosen(), ['2'])
  assert.equal(await el('seek').getAttribute('max'), '3840')
  await page.setViewportSize(desktop)
  await keys('ControlOrMeta+v')
  assert.equal(await el('seek').getAttribute('max'), '7680')
  assert.equal(await paper.locator('.ms-sheet-cell').count(), 0)
  await app.screenshot({ path: join(directory, 'desktop-music-guitar-return.png'), animations: 'disabled' })
  await measureSwitches(paper, 'MUSIC_GUITAR_JUMPS', async () => {
    await keys('j')
    assert.deepEqual(await chosen(), ['1'])
    await keys('j')
    assert.deepEqual(await chosen(), ['2'])
  })
  await keys('ControlOrMeta+z')
  assert.equal(await el('seek').getAttribute('max'), '3840')
  await keys('ControlOrMeta+Shift+z', 'Shift+ArrowLeft')
  assert.equal(await el('seek').getAttribute('max'), '7680')
  await app.screenshot({ path: join(directory, 'desktop-music-guitar-bars.png'), animations: 'disabled' })
  const coach = key => el('coach').locator('[data-coach="' + key + '"]')
  const question = coach('input')
  const draft = '두 마디에서 손을 덜 옮기려면?'
  const sent = () => page.evaluate(() => window.studioQuestions)
  await keys('k')
  await el('coach').locator('textarea:focus').waitFor()
  await question.fill(draft)
  await keys('ControlOrMeta+Enter')
  assert(await coach('send').isDisabled())
  await coach('manage').click()
  await el('keeperMenu').locator('input:focus').waitFor()
  await el('keeperMenu').locator('summary').click()
  await coach('manage').focus()
  await keys('Escape')
  await app.locator('[data-el=paper]:focus').waitFor()
  await app.locator('[data-edit=ask]').click()
  assert.equal(await question.inputValue(), draft)
  const save = page.waitForRequest(r => r.url().endsWith('/api/v1/music/command') && r.postDataJSON().op === 'save')
  // Saving queues a second command after the write is acknowledged.
  // Do not close the context while that receipt is still in flight.
  const recorded = page.waitForResponse(response => response.url().endsWith('/api/v1/music/command') &&
    response.request().postDataJSON().op === 'record-diagnostic')
  await keys('ControlOrMeta+s')
  const { parts, sheet } = (await save).postDataJSON()
  assert((await recorded).ok())
  const strings = new Map(sheet.staves[0].positions.map(p => [p.id, p.string]))
  assert.deepEqual(parts[0].notes.map(n => [n.tick, n.pitch, n.duration, strings.get(n.id)]),
    [0, 3840].flatMap(at => [[at, 64, 480, 1], [at, 62, 480, 2], [at + 480, 71, 480, 2]]))
  await el('coach').locator('[data-coach=send]:enabled').waitFor()
  assert.deepEqual(await sent(), [])
  assert.equal(await question.inputValue(), draft)
  const receipt = el('notice').locator('div')
  await receipt.waitFor()
  const notice = await receipt.boundingBox()
  for (const field of [question, coach('send')]) {
    const box = await field.boundingBox()
    assert(box && notice && box.y + box.height <= notice.y, 'The save receipt must leave the whole question usable')
  }
  await app.screenshot({ path: join(directory, 'desktop-music-guitar-question.png'), animations: 'disabled' })
  await keys('ControlOrMeta+Enter')
  await coach('log').locator('li p + p').waitFor()
  const requests = await sent()
  assert.equal(requests.length, 1)
  assert.equal(requests[0].name, 'music-sensei')
  assert.equal(requests[0].message, draft)
  assert.deepEqual(requests[0].surface_context.fields.music_read_notes, {
    project_id: 'new-guitar', revision: 'd'.repeat(64), part_id: 'guitar', start_tick: 0, end_tick: 7680,
  })
  await coach('back').click()
  await app.locator('[data-el=paper]:focus').waitFor()
  assert.equal(await el('seek').getAttribute('max'), '7680')

  // The timeline spans at least four measures, even for this two-bar draft.
  if (await el('tracks').isHidden()) await el('toggleTracks').click()
  const ruler = el('ruler').locator('canvas')
  // After the phone resize and the paste, read the area above the tick
  // mark that contains the second bar number. Click that number to seek.
  const label = await ruler.evaluate(canvas => {
    const { width, height } = canvas.getBoundingClientRect()
    const x = width / 4, ratio = canvas.width / width
    const ink = canvas.getContext('2d').getImageData(
      (x + 2) * ratio, (height - 20) * ratio, 12 * ratio, 12 * ratio,
    )
    return { x: x + 6, y: height - 13, drawn: ink.data.some(value => value !== 0) }
  })
  assert(label.drawn, 'The ruler should show the bar number after the timeline grows')
  await ruler.click({ position: { x: label.x, y: label.y } })
  const at = Number(await el('seek').inputValue())
  assert(at >= 3840 && at < 4320, 'The number should seek into the first eighth of bar 2')
  const lane = el('tracks').locator('canvas[data-range]')
  await lane.scrollIntoViewIfNeeded()
  const { x, y, width, height } = await lane.boundingBox()
  await page.mouse.move(x + width * 3 / 8, y + height / 2)
  await page.mouse.down()
  assert.equal(await el('noteName').textContent(), '2마디')
  await page.mouse.move(x + width / 8, y + height / 2, { steps: 4 })
  assert.equal(await el('noteName').textContent(), '1–2마디')
  await page.mouse.up()
  assert.equal(await app.locator('[data-edit=scope]').textContent(), '1–2마디')
  await lane.press('k')
  await el('coach').locator('textarea:focus').waitFor()
  assert.match(await coach('scope').textContent(), /1–2마디/)
  await keys('Escape')
  assert.equal((await sent()).length, 1)

  // Grab the left edge of the length handle on the saved eighth note.
  // Moving down a string must not shorten it or dirty the saved score.
  await app.locator('[data-tool=palette] button[title="32분음표"]').click()
  const third = paper.locator('[data-part=tab]').nth(2)
  await third.locator('.ms-sheet-hit').click()
  assert.equal(await picked.count(), 1)
  assert.equal(await el('snap').inputValue(), '32')
  assert(await el('save').isDisabled())
  const grip = paper.locator('[data-grip] .ms-sheet-hit')
  await grip.scrollIntoViewIfNeeded()
  const from = await grip.boundingBox()
  const gx = from.x + 2, gy = from.y + from.height / 2
  await page.mouse.move(gx, gy)
  await page.mouse.down()
  try {
    await page.mouse.move(gx, gy + 16, { steps: 3 })
    assert.equal(await paper.locator('.ms-sheet-length .ms-sheet-entry-name').textContent(), '0.5박')
    assert.equal((await grip.boundingBox()).x, from.x)
  } finally {
    await page.mouse.up()
  }
  assert(await el('save').isDisabled())
  assert.equal(await paper.locator('.ms-sheet-length .ms-sheet-entry-name').count(), 0)

  // Ask from the selected note itself and start a follow-up. B needs
  // its own recipient and draft, even on the very same saved passage.
  const version = name => app.locator('[data-take=' + name + ']')
  const fret = () => third.locator('.ms-sheet-number').textContent()
  const original = await fret()
  assert.equal(original, '12')
  const a = '처음 운지는 어때?', b = '14프렛까지 갈 때 손을 덜 옮기려면?'
  await page.evaluate(() => window.invitedStudioKeepers.push('guitar-coach'))
  await app.locator('[data-edit=ask]').click()
  await question.fill('12프렛을 짚는 손가락은?')
  await el('coach').locator('[data-coach=send]:enabled').waitFor()
  await keys('ControlOrMeta+Enter')
  await coach('log').locator('[data-follow]').click()
  await question.fill(a)
  await keys('Escape', 'b')
  assert.equal(await version('B').getAttribute('aria-pressed'), 'true')
  assert(await paper.evaluate(node => document.activeElement === node))
  await keys('1', '4', 'Enter', 'm')
  const changed = await fret()
  assert.equal(changed, '14')
  await keys('k')
  assert.equal(await question.inputValue(), '')
  assert.match(await coach('scope').textContent(), /1마디 · B안/)
  assert(await coach('quote').isHidden())
  await el('coach').locator('[data-coach=keeper]:enabled option[value="guitar-coach"]').waitFor({ state: 'attached' })
  assert.equal(await coach('keeper').inputValue(), '')
  await question.fill(b)
  assert(await coach('send').isDisabled())
  await coach('keeper').selectOption('guitar-coach')
  assert.equal(await question.inputValue(), b)
  await keys('Escape', 'a')
  assert.equal(await fret(), original)
  await keys('k')
  assert.equal(await question.inputValue(), a)
  assert.equal(await coach('keeper').inputValue(), 'music-sensei')
  assert(await coach('quote').isVisible())
  await keys('Escape')
  await version('B').click()
  assert(await paper.evaluate(node => document.activeElement === node))
  assert.equal(await fret(), changed)

  await measureSwitches(paper, 'MUSIC_GUITAR_TAKES', async () => {
    await keys('a')
    assert.equal(await fret(), original)
    await keys('b')
    assert.equal(await fret(), changed)
  })

  // Borrow the second bar and press B to go back to the first. Undo
  // restores the local change, including its unsent question.
  await keys('ArrowRight', 'ControlOrMeta+c', 'b', 'ControlOrMeta+v')
  assert.equal(await fret(), original)
  await keys('ControlOrMeta+z')
  assert.equal(await fret(), changed)
  await el('stop').click()
  await paper.press('k')
  assert.equal(await question.inputValue(), b)
  assert.equal(await coach('keeper').inputValue(), 'guitar-coach')
  await app.screenshot({ path: join(directory, 'desktop-music-guitar-take-question.png'), animations: 'disabled' })
  const savedB = page.waitForRequest(r => r.url().endsWith('/api/v1/music/command') && r.postDataJSON().op === 'save')
  const receiptB = page.waitForResponse(response => response.url().endsWith('/api/v1/music/command') &&
    response.request().postDataJSON().op === 'record-diagnostic')
  await keys('ControlOrMeta+s')
  const written = (await savedB).postDataJSON().parts[0].notes
  assert.deepEqual(written.filter(n => n.tick % 3840 === 480).sort((x, y) => x.tick - y.tick)
    .map(n => [n.tick, n.pitch]), [[480, 73], [4320, 71]])
  assert((await receiptB).ok())
  await el('coach').locator('[data-coach=send]:enabled').waitFor()
  assert.equal((await sent()).length, 2)
  await keys('ControlOrMeta+Enter')
  await coach('log').locator('li p + p').waitFor()
  const latest = await sent()
  assert.equal(latest.length, 3)
  assert.equal(latest[2].name, 'guitar-coach')
  assert.equal(latest[2].message, b)
  assert.deepEqual(latest[2].surface_context.fields.music_read_notes, {
    project_id: 'new-guitar', revision: 'e'.repeat(64), part_id: 'guitar', start_tick: 0, end_tick: 3840,
  })
  await keys('Escape', 'a', 'k')
  assert.equal(await coach('keeper').inputValue(), 'music-sensei')
  assert.equal(await question.inputValue(), a)
  assert(await coach('quote').isHidden())
  assert.equal(await coach('log').locator('li').count(), 0)
  await coach('historyLabel').click()
  assert.equal(await coach('archived').locator('li p').first().textContent(), latest[1].message)
  assert.equal(await coach('archived').locator('button').count(), 0)
  assert(await coach('send').isDisabled())
  await page.waitForFunction(() => {
    const input = document.querySelector('[data-el=coach][open] [data-coach=input]')
    if (!input) return false
    const box = input.getBoundingClientRect()
    return document.elementFromPoint(box.left + box.width / 2, box.bottom - 5) === input
  })
  await app.screenshot({ path: join(directory, 'desktop-music-guitar-take-history.png'), animations: 'disabled' })

  // Visiting the borrowed bar while A is active must open the borrowed
  // bar's question. Coming back recovers A's draft without sending it.
  await keys('Escape', 'j', 'k')
  assert.deepEqual(await chosen(), ['2'])
  assert.match(await coach('scope').textContent(), /2마디/)
  assert.equal(await question.inputValue(), '')
  await keys('Escape', 'j', 'k')
  assert.deepEqual(await chosen(), ['1'])
  assert.match(await coach('scope').textContent(), /1마디 · A안/)
  assert.equal(await question.inputValue(), a)
  assert.equal(await coach('keeper').inputValue(), 'music-sensei')
  assert.equal((await sent()).length, latest.length)

  // Hold the last attack of bar 1 into bar 2, on a free string. Pasting
  // over bar 2 cuts the note in B, although its attack belongs to bar 1.
  await keys('Escape')
  await el('stop').click()
  await el('takes').locator('[data-t=end]').click()
  await paper.press('ControlOrMeta+c')
  await third.locator('.ms-sheet-hit').click()
  await keys('Alt+ArrowDown')
  await app.locator('[data-tool=palette] button[title="온음표"]').click()
  assert.equal(Number(await el('duration').inputValue()), 4)
  await keys('Escape', 'ControlOrMeta+ArrowRight')
  assert.deepEqual(await chosen(), ['2'])
  await keys('b', 'ControlOrMeta+v')
  // Overwriting the shared first bar would remove the attack A still
  // needs. Refuse it while preserving B's shorter held note.
  await keys('ControlOrMeta+ArrowLeft', 'ControlOrMeta+v')
  assert.deepEqual(await chosen(), ['1'])
  assert(await el('notice').evaluate(node => node.classList.contains('is-error')))
  await el('closeMessage').click()
  const checkLength = async beats => {
    await third.locator('.ms-sheet-hit').click()
    assert.equal(Number(await el('duration').inputValue()), beats)
    assert.equal(await fret(), '16')
  }
  await checkLength(3.5)
  for (const [key, beats] of [['a', 4], ['b', 3.5]]) {
    await paper.press(key)
    await el('stop').click()
    await checkLength(beats)
    await paper.press('i')
    await el('duration').click()
    assert.equal(await el('timeUnit').inputValue(), 'beat')
    assert.equal(Number(await el('tick').inputValue()), 0.5)
    assert.equal(Number(await el('pitch').inputValue()), 71)
    await app.screenshot({ path: join(directory, 'desktop-music-guitar-held-' + key + '.png'), animations: 'disabled' })
    await el('duration').press('Escape')
    assert(await paper.evaluate(node => document.activeElement === node))
  }

  // B can move its shortened note up a semitone. A still holds the
  // original pitch. A new attack on string 2 would be shared by both.
  await keys('1', '7', 'Enter')
  assert.equal(await fret(), '17')
  await keys('Escape')
  await app.locator('[data-tool=palette] button[title="8분음표"]').click()
  await keys('ArrowDown', '1', '2', 'Enter')
  assert(await el('notice').evaluate(node => node.classList.contains('is-error')))
  await keys('1', '1', 'Enter')
  const writtenFrets = () => paper.locator('[data-part=tab] .ms-sheet-number').allTextContents()
  assert((await writtenFrets()).includes('11'))
  await paper.press('a')
  await el('stop').click()
  const restored = await writtenFrets()
  assert(restored.includes('11') && restored.includes('16') && !restored.includes('17'))
}
