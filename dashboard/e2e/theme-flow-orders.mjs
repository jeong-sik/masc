import assert from 'node:assert/strict'
import { HALF_HOUR_SEC } from '../src/flow-views/scene.ts'
import { FLOW_VIEW_IDS } from '../src/lib/flow-view-ids.ts'
import { inJack, moduleAddrKey, outJack } from '../src/lib/patchbay-address.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { resizeDashboard } from './theme-inspection.mjs'

// One read-only flow. Its configured, latest, waiting and failed destinations
// are four different Keepers. Only the selected picture changes between views.
export async function withFlowReadings(page, origin) {
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const request = route.request()
    if (graphqlOperation(request.url(), { body: request.postData() }) !== 'PatchbayRelayQuery') return route.fallback()
    const response = await route.fetch()
    const payload = await response.json()
    const now = Math.floor(Date.now() / 1000)
    const fromJack = outJack(moduleAddrKey({ kind: 'addon', runId: 'desk', installationId: 'atlas' }), 'filed')
    const cable = (name, ago, deliveredCount, rowCount = 0, { failed = false, taken = false } = {}) => ({
      id: name, fromJack, fromJackProduced: true, toJack: inJack(moduleAddrKey({ kind: 'keeper', name }), 'inbox'),
      gate: null, judge: null, review: null, excludeActor: false, whenFilter: '', wake: 'NOW',
      lastFiredAt: now - ago, lastSubjectKey: null,
      passage: {
        recentDeliveries: [{ startsAt: Math.floor((now - ago) / HALF_HOUR_SEC) * HALF_HOUR_SEC, deliveredCount }],
        undelivered: failed ? [{ lastAt: now - 1, reason: 'RECEIVER_REFUSED' }] : [],
        waiting: { rowCount, oldestAt: rowCount ? now - ago : null,
          turns: taken ? [{ keeperName: name, startedAt: now - 5 }] : [] },
      },
    })
    payload.data.patchbay.patches = [{
      id: 'preview', name: 'album', description: '', enabled: true, revision: 'preview-1', toml: '',
      archetype: null, cover: null, bays: [], layout: null, judges: [], selfRunningLoop: null,
      mounted: [], outsideText: [], utilities: [], walks: [],
      authority: { __typename: 'PatchbaySharedPatch', editable: false, deletable: false },
      cables: [cable('moon', 60, 2, 1), cable('rain', 10, 1),
        cable('mist', 30, 4, 3, { taken: true }), cable('tide', 90, 2, 0, { failed: true })],
    }]
    await route.fulfill({ response, json: payload })
  })
}

async function measurePicker(page, picker) {
  await picker.waitFor()
  await page.evaluate(() => document.fonts.ready)
  // Reopening at a new width creates fresh lazy images. Let layout start
  // every request before decode(), even when the file is already cached.
  await page.waitForFunction(count => {
    const images = [...document.querySelectorAll('.lk-looks img')]
    return images.length === count && images.every(image => image.complete)
  }, FLOW_VIEW_IDS.length)
  await picker.evaluate(async root => {
    await Promise.all(root.getAnimations().map(animation => animation.finished))
    await Promise.all([...root.querySelectorAll('img')].map(async image => {
      if (!image.naturalWidth || !image.naturalHeight) throw new Error('Missing flow thumbnail ' + image.src)
      await image.decode()
    }))
  })
  const captions = await picker.evaluate(root => {
    const tiles = [...root.querySelectorAll('button')]
    const clipped = tiles.filter(tile => {
      const note = document.getElementById(tile.getAttribute('aria-describedby'))
      if (!note || !tile.contains(note)) return true
      const box = tile.getBoundingClientRect()
      const text = note.getBoundingClientRect()
      return tile.scrollWidth > tile.clientWidth || tile.scrollHeight > tile.clientHeight
        || text.height === 0 || text.bottom > box.bottom || text.left < box.left || text.right > box.right
    })
    return { tiles: tiles.length, clipped: clipped.length, overflow: root.scrollWidth - root.clientWidth }
  })
  console.info('Flow picker', page.viewportSize(), captions)
  assert.deepEqual(captions, { tiles: FLOW_VIEW_IDS.length, clipped: 0, overflow: 0 })
}

async function checkTemporaryList(page, picker, capture, picture) {
  const viewport = page.viewportSize()
  const list = page.getByTestId('lanes-view-flows')
  await resizeDashboard(page, { width: 820, height: 660 })
  await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
  assert.equal(await list.getAttribute('aria-pressed'), 'true')
  await page.getByTestId('lanes-looks').click()
  await measurePicker(page, picker)
  assert.equal(await picker.getByTestId('lanes-look-' + picture).getAttribute('aria-pressed'), 'true')
  await capture(page, 'narrow-flow-picker')
  await page.keyboard.press('Escape')
  await picker.waitFor({ state: 'detached' })
  await resizeDashboard(page, { width: 390, height: 844 })
  await page.locator('.lk-wardrobe').waitFor({ state: 'detached' })
  await list.click()
  assert.equal(await list.getAttribute('aria-pressed'), 'true')
  await resizeDashboard(page, viewport)
  await page.locator(`.ln-root[data-look="${picture}"] .lk-stage canvas`).first().waitFor()
  console.info('Restored picture after narrow and phone lists', picture)
}

export async function checkFlowOrders(page, capture) {
  page.on('console', message => {
    if (message.type() === 'error' || message.type() === 'warning') console.warn('Flow drawing', message.text())
  })
  const open = page.getByRole('button', { name: '그림 선택' })
  await open.click()
  const picker = page.getByRole('group', { name: '모습', exact: true })
  await measurePicker(page, picker)
  await capture(page, 'desktop-flow-picker')
  for (const [picture, keeper] of [
    ['quiet', 'moon'], ['city', 'mist'], ['cult', 'moon'], ['ink', 'rain'], ['news', 'rain'], ['lodge', 'tide'],
  ]) {
    if (!await picker.isVisible()) await open.click()
    await picker.getByTestId('lanes-look-' + picture).click()
    const frame = page.getByTestId('lanes-look')
    const canvas = frame.locator('.lk-stage canvas').first()
    const failure = page.getByTestId('lanes-look-failed')
    await canvas.or(failure).first().waitFor()
    if (await failure.isVisible()) throw new Error(picture + ': ' + await failure.innerText())
    await canvas.waitFor()
    const list = frame.getByRole('listbox')
    await list.getByRole('group', { name: '흐름' }).getByRole('option').waitFor({ state: 'attached' })
    await list.focus()
    await page.keyboard.type('album')
    await page.keyboard.press('Enter')
    const card = frame.getByRole('dialog', { name: 'album' })
    await card.and(page.locator(':focus')).waitFor()
    const first = card.locator('.lk-line-words > strong').first()
    await first.waitFor()
    const result = await first.evaluate(node => {
      const box = node.getBoundingClientRect()
      const root = node.closest('[role=dialog]')
      return { name: node.textContent, visible: node.contains(document.elementFromPoint(box.left + box.width / 2,
        box.top + box.height / 2)), width: root.clientWidth, overflow: root.scrollWidth - root.clientWidth }
    })
    console.info('Flow order', picture, result)
    assert.equal(result.name, keeper)
    assert.ok(result.visible)
    assert.equal(result.overflow, 0)
    assert.equal(await card.locator('button.lk-unplug').count(), 0)
    await capture(page, 'desktop-flow-order-' + picture)
    await page.keyboard.press('Escape')
    await card.waitFor({ state: 'detached' })
    if (picture === 'lodge') await checkTemporaryList(page, picker, capture, picture)
    await page.getByTestId('lanes-view-flows').click()
    await frame.waitFor({ state: 'detached' })
  }
}
