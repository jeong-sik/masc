import assert from 'node:assert/strict'
import { PALETTE_EXAMPLES } from '../src/lib/palette-format.ts'
import { resizeDashboard, setContrast, waitForColours } from './theme-inspection.mjs'
import { checkStudioSetup } from './theme-studio-setup.mjs'

const dawn = { ...PALETTE_EXAMPLES.dark, id: 'dawn-sea-1', name: '첫 배가 떠난 바다', base: 'najeon' }
const sand = { ...PALETTE_EXAMPLES.light, id: 'sunlit-sand-3', name: '햇살 머문 모래' }

async function checkLivePage({ page, shelf, choose, offer, publish, size, capture }) {
  const previous = ['stitch', 'glass', 'cult', 'btop', 'lodge'].map((base, index) =>
    ({ ...dawn, base, name: '바다의 밤 ' + (index + 1), id: 'sea-night-' + base }))
  const arrival = { ...dawn, base: 'city', name: '항구의 불빛', id: 'harbour-lights' }
  const next = shelf.getByRole('button', { name: '다음', exact: true })
  await publish([...previous, sand, dawn])
  await next.waitFor()
  const full = await shelf.evaluate(el => el.closest('.dl-gallery-body').clientWidth)
  await next.click()
  await choose.waitFor()
  await publish([arrival, ...previous, sand, dawn])
  const reveal = shelf.getByRole('button', { name: '새 팔레트 1개 보기' })
  await reveal.waitFor()
  assert(await choose.isVisible())
  assert.equal(await offer(arrival).count(), 0)
  const last = await inspectShelf(page, shelf, reveal, capture, size + '-palette-arrival')
  assert.equal(last, full, 'Changing pages and receiving a new offer must keep the list width')
  if (size === 'phone') await reveal.tap()
  else await reveal.click()
  await offer(arrival).waitFor()
  assert.equal(await reveal.count(), 0)
  await next.click()
  await choose.waitFor()
  assert.deepEqual(await library(page), [])
}

async function library(page) {
  return page.evaluate(() => Object.keys(localStorage).filter(key => key.startsWith('masc:palette:v1:'))
    .map(key => JSON.parse(localStorage.getItem(key))))
}

async function appearance(page) {
  await waitForColours(page.locator('html'))
  return page.evaluate(() => {
    const root = document.documentElement
    const styles = getComputedStyle(root)
    return {
      id: root.dataset.localPalette ?? null, base: root.dataset.dashboardLook,
      surface: styles.getPropertyValue('--bg-0').trim(), action: styles.getPropertyValue('--cta-bg').trim(),
    }
  })
}

async function inspectShelf(page, shelf, button, capture, name) {
  await button.scrollIntoViewIfNeeded()
  await waitForColours(shelf)
  const layout = await shelf.evaluate(async shelf => {
    await document.fonts.ready
    const body = shelf.closest('.dl-gallery-body')
    const view = body.getBoundingClientRect()
    const left = view.left + body.clientLeft
    const buttons = Array.from(shelf.querySelectorAll('button'), control => {
      const r = control.getBoundingClientRect()
      return r.left >= Math.max(0, left) && r.right <= Math.min(innerWidth, left + body.clientWidth)
        && r.width > 0 && r.height > 0
    })
    const panel = body.closest('[role=dialog]')
    const hits = []
    for (const sample of shelf.querySelectorAll('[data-palette-sample], button')) {
      const r = sample.getBoundingClientRect()
      const top = Math.max(r.top, view.top), bottom = Math.min(r.bottom, view.bottom)
      if (bottom <= top) continue
      for (const part of [0.25, 0.5, 0.75]) {
        hits.push(panel.contains(document.elementFromPoint(r.left + r.width * part, (top + bottom) / 2)))
      }
    }
    return { width: innerWidth, list: body.clientWidth, gutter: body.offsetWidth - body.clientWidth,
      content: shelf.closest('.dl-gallery-content').offsetWidth,
      overflow: body.scrollWidth - body.clientWidth, buttons, hits }
  })
  console.info(name, layout)
  assert.equal(layout.overflow, 0)
  assert.equal(layout.content, layout.list, 'The list and its padding must fit beside the scroll track')
  assert(layout.buttons.length > 0 && layout.buttons.every(Boolean))
  assert(layout.hits.length && layout.hits.every(Boolean), 'Keep the visible samples and controls above the workspace')
  assert(await button.evaluate(control => {
    const r = control.getBoundingClientRect()
    return control.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
  }), 'The selected palette can be reached through the open gallery')
  await capture(page, name)
  return layout.list
}

export async function checkStudioPalettes({ page, size, capture, origin, notify }) {
  const { publish, disable } = await checkStudioSetup({ page, size, capture, origin, notify })
  const phone = size === 'phone'
  const trigger = page.locator('.dl-trigger')
  const picker = page.locator('[role=dialog].dl-gallery')
  const shelf = picker.locator('.ts-shelf')
  const offer = item => shelf.getByRole('group', { name: item.name + ' · ' + item.id })
  const choose = offer(dawn).getByRole('button', { name: '저장하고 적용' })
  const original = await appearance(page)
  assert.equal(original.id, null)
  assert.deepEqual(await library(page), [])
  // Keep the save receipt alive until the picker opens. An expired notice
  // would make a check for a covered sample pass even with the wrong stacking.
  const receipt = page.locator('.ap-toast--success').last()
  await receipt.locator('.ap-toast-close').focus()
  await trigger.click()
  if (phone) {
    await picker.waitFor()
    const point = await receipt.evaluate(notice => {
      const rect = notice.getBoundingClientRect()
      const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2
      const layers = document.elementsFromPoint(x, y)
      return { x, y, stillThere: layers.some(el => notice.contains(el)),
        pickerFirst: Boolean(layers[0]?.closest('[role=dialog].dl-gallery')) }
    })
    console.info('Theme picker over save receipt', point)
    assert(point.stillThere && point.pickerFirst, 'The open picker must take taps over a live receipt')
  }
  const closed = await picker.locator('.dl-gallery-body').evaluate(body => body.clientWidth)
  await shelf.locator('summary').click()
  await shelf.getByText(/생성이 끝나면/).waitFor()
  await publish([dawn])
  await choose.waitFor()
  await publish([sand, dawn])
  await offer(sand).waitFor()
  assert.equal(await shelf.getByRole('group').count(), 2)
  assert.deepEqual(await library(page), [])
  assert.deepEqual(await appearance(page), original)
  const sample = offer(dawn).locator('[data-palette-sample]')
  assert.equal(await sample.locator('[data-illustration]').getAttribute('data-illustration'), dawn.base)
  assert.equal(await sample.evaluate(node => getComputedStyle(node).getPropertyValue('--bg-0').trim()), dawn.background)
  const opened = await inspectShelf(page, shelf, choose, capture, size + '-palette-suggestions')
  assert.equal(opened, closed, 'Opening the offers must keep the theme grid in place')
  await setContrast(page, 'more')
  await sample.waitFor({ state: 'detached' })
  assert.equal(await shelf.getByRole('group').count(), 2)
  await setContrast(page, 'no-preference')
  await sample.waitFor()
  if (phone) {
    await resizeDashboard(page, { width: 320, height: 568 })
    await inspectShelf(page, shelf, choose, capture, 'small-palette-suggestions')
  }
  await checkLivePage({ page, shelf, choose, offer, publish, size, capture })
  assert.deepEqual(await appearance(page), original)
  if (phone) await choose.tap()
  else await choose.click()
  await picker.waitFor({ state: 'detached' })
  await page.locator('html[data-local-palette="' + dawn.id + '"]').waitFor()
  assert(await trigger.evaluate(el => el === document.activeElement))
  const selected = await appearance(page)
  assert.equal(selected.id, dawn.id)
  assert.equal(selected.base, dawn.base)
  assert.equal(selected.surface, dawn.background)
  assert.equal(selected.action, dawn.action)
  assert.deepEqual(await library(page), [dawn])
  await page.locator('.ap-toast--success').first().waitFor({ state: 'hidden' })
  await capture(page, size + '-palette-applied')
  await trigger.click()
  await shelf.waitFor()
  await disable()
  await shelf.waitFor({ state: 'detached' })
  await picker.locator('[data-theme-option="palette:' + dawn.id + '"][aria-pressed=true]').waitFor()
  assert.deepEqual(await appearance(page), selected)
  await picker.locator('[data-theme-option=dark]').click()
  await picker.waitFor({ state: 'detached' })
  assert.deepEqual(await appearance(page), original)
  assert.deepEqual(await library(page), [dawn])
  console.info('Theme Studio', size, { original, selected, savedAfterDisable: true })
}
