import assert from 'node:assert/strict'
import { join } from 'node:path'
import { openTab } from './theme-music-tabs.mjs'

// Two new attacks in the selected GP beats have the same pitch. Compare them
// with synthetic projects at a different resolution and with the same title.
export async function checkReferences(app, dialog, compose, directory, size) {
  const pick = key => dialog.locator('[data-compare="' + key + '"]')
  const selected = id => dialog.locator('[data-compare=choose][data-project="' + id + '"]')
  const reads = () => app.evaluate(({ comparisons }) => comparisons.opened)
  await app.evaluate(({ comparisons }) => {
    for (const [id, last] of [['up', 62], ['down', 57], ['unused', 63]]) {
      const notes = [60, 60, last].map((pitch, index) => ({ pitch, tick: index * 480, duration: 480 }))
      comparisons.projects.push({ id, title: '테스트', kind: 'midi', ppq: 480, parts: [], meters: [],
        tracks: [{ id: 'piano', name: 'Piano', channel: 0, notes }] })
    }
  })
  await compose('topic').selectOption('contrast')
  await compose('genre').selectOption('rock')
  const draft = await compose('draft').textContent()
  await pick('list').click()
  for (const id of ['down', 'up']) {
    await pick('reference').selectOption({ value: id })
    await pick('add').click()
  }
  assert.deepEqual(await reads(), [])
  await pick('start').click()
  await selected('up').waitFor()
  assert.deepEqual(await reads(), ['down', 'up'])
  assert.equal(await selected('down').getAttribute('aria-pressed'), 'true')
  await selected('up').click()
  assert.equal(await selected('up').getAttribute('aria-pressed'), 'true')
  assert.equal(await selected('down').getAttribute('aria-pressed'), 'false')
  const rows = compose('ideas').locator('[data-continuation]')
  await rows.first().waitFor()
  const values = await rows.evaluateAll(items => items.map(n => [Number(n.dataset.continuation), n.textContent]))
  for (const [step, value] of values) assert(value.includes([-3, 2].includes(step) ? '1/2곡' : '0/2곡'))
  assert.equal(await compose('draft').textContent(), draft)
  const bounds = await pick('matches').evaluate(el => ({ width: el.clientWidth, scroll: el.scrollWidth }))
  assert(bounds.width && bounds.scroll <= bounds.width + 1, JSON.stringify(bounds))
  await pick('matches').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-comparison.png') })
  await compose('topic').selectOption('rhythm')
  assert.notEqual(await compose('draft').textContent(), draft)
  assert.match(await compose('draft').textContent(), /리듬|쉼/)
  await compose('advice').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-question.png') })
  await openTab(dialog, 'notes')
  await openTab(dialog, 'compose')
  assert.deepEqual(await pick('remove').evaluateAll(items => items.map(item => item.dataset.project)), ['down', 'up'])
  assert.equal(await pick('choose').count(), 0)
  assert.equal(await rows.count(), 0)
  assert(await pick('there').isHidden())
  assert.deepEqual(await reads(), ['down', 'up'])
  await pick('start').click()
  await selected('up').waitFor()
  assert.deepEqual(await reads(), ['down', 'up', 'down', 'up'])
  console.info(size, 'GP two explicit references, next intervals and local question', values)
}
