import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { waitForColours } from './theme-inspection.mjs'

const gallery = page => page.getByRole('dialog', { name: '대화 그림' })
const tile = (dialog, id) => dialog.locator(`button[data-theme-option="${id}"]`)

const pictureFromHash = hash => new URLSearchParams(hash.split('?')[1]).get('chatPicture') ?? ''

export const linkedPicture = page => pictureFromHash(new URL(page.url()).hash)

// The dashboard may provide a picture too. Reopening the gallery should
// distinguish that case from a picture in the address, even with the same art.
async function openGallery(page, opener, mobile) {
  const selected = linkedPicture(page)
  if (mobile) await opener.tap()
  else await opener.click()
  const dialog = gallery(page)
  await tile(dialog, selected).and(page.locator('[aria-pressed=true]:focus')).waitFor()
  return dialog
}

export async function choosePicture(page, opener, id, mobile = false) {
  const dialog = await openGallery(page, opener, mobile)
  const option = tile(dialog, id)
  const available = await option.locator('[data-available=true]').count() > 0
  const sample = option.locator('.kp-chat-sample')
  const art = await sample.count() ? await sample.evaluate(el => getComputedStyle(el).backgroundImage) : null
  if (mobile) await option.tap()
  else await option.click()
  await dialog.waitFor({ state: 'detached' })
  await opener.and(page.locator(':focus')).waitFor()
  await page.waitForURL(url => pictureFromHash(url.hash) === id)
  if (!id) return
  const chat = page.locator('.kp-chat-main')
  if (art !== null) {
    await chat.and(page.locator(`[data-illustration="${id}"]`)).waitFor()
    const actual = await chat.locator('.kp-chat-stage').evaluate(el => getComputedStyle(el, '::before').backgroundImage)
    assert(art !== 'none' && art === actual, 'The sample and the selected chat must use the same picture')
  }
  assert.equal(await chat.locator('.kp-chat-jump').isVisible(), available, 'Bookmark in ' + id)
  assert.equal(await chat.locator('[data-chat-landmark]').isVisible(), available, 'Target in ' + id)
}

export async function checkPictureGallery({ page, opener, mobile, name, capture, contrast = false }) {
  const address = page.url()
  const dialog = await openGallery(page, opener, mobile)
  await waitForColours(dialog)
  const state = await dialog.evaluate(async root => {
    await document.fonts.ready
    const body = root.querySelector('.dl-gallery-body')
    const all = [...root.querySelectorAll('button[data-theme-option]')]
    const clipped = all.filter(node => node.scrollWidth > node.clientWidth || node.scrollHeight > node.clientHeight)
    const samples = all.flatMap(node => [...node.querySelectorAll('.kp-chat-sample')])
    const marked = all.filter(node => node.querySelector('[data-available=true]')).map(node => node.dataset.themeOption)
    const focused = document.activeElement
    const rect = focused.getBoundingClientRect()
    const inside = body.getBoundingClientRect()
    return {
      overflow: Math.max(root.scrollWidth - root.clientWidth, body.scrollWidth - body.clientWidth),
      clipped: clipped.map(n => n.dataset.themeOption),
      visible: rect.top >= inside.top && rect.bottom <= inside.bottom
        && focused.contains(document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2)),
      samples: samples.filter(el => el.clientHeight > 0 && getComputedStyle(el).backgroundImage !== 'none').length,
      minHeight: Math.min(...all.map(node => node.offsetHeight)),
      marked,
    }
  })
  console.info('Picture gallery', name, JSON.stringify(state))
  assert(!state.overflow && !state.clipped.length && state.visible)
  assert.equal(state.samples, contrast ? 0 : PICTURE_IDS.length)
  if (mobile) assert(state.minHeight >= 44)
  await capture(page, name)
  const last = PICTURE_IDS.at(-1)
  await page.keyboard.press('End')
  await tile(dialog, last).and(page.locator(':focus')).waitFor()
  await page.keyboard.press('Home')
  await tile(dialog, '').and(page.locator(':focus')).waitFor()
  await page.keyboard.press('ArrowRight')
  await tile(dialog, PICTURE_IDS[0]).and(page.locator(':focus')).waitFor()
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await opener.and(page.locator(':focus')).waitFor()
  assert.equal(page.url(), address)
  return state.marked
}
