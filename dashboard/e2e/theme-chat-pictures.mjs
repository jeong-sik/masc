import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { waitForColours } from './theme-inspection.mjs'

const gallery = page => page.getByRole('dialog').filter({ has: page.locator('.kp-chat-samples') })
const tile = (dialog, id) => dialog.locator(`button[data-theme-option="${id}"]`)

const pictureFromHash = hash => new URLSearchParams(hash.split('?')[1]).get('chatPicture') ?? ''

export const linkedPicture = page => pictureFromHash(new URL(page.url()).hash)

// The dashboard may provide a picture too. Reopening the gallery should
// distinguish that case from a picture in the address, even with the same art.
export async function openPictureGallery(page, opener, mobile) {
  const selected = linkedPicture(page)
  if (mobile) await opener.tap()
  else await opener.click()
  const dialog = gallery(page)
  await tile(dialog, selected).and(page.locator('[aria-pressed=true]:focus')).waitFor()
  return dialog
}

export async function choosePicture(page, opener, id, mobile = false) {
  const dialog = await openPictureGallery(page, opener, mobile)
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
  const dialog = await openPictureGallery(page, opener, mobile)
  await waitForColours(dialog)
  const state = await dialog.evaluate(async root => {
    await document.fonts.ready
    const body = root.querySelector('.dl-gallery-body')
    const all = [...root.querySelectorAll('button[data-theme-option]')]
    const clipped = all.filter(node => node.scrollWidth > node.clientWidth || node.scrollHeight > node.clientHeight)
    const samples = all.flatMap(node => [...node.querySelectorAll('.kp-chat-sample')])
    const marked = all.filter(node => node.querySelector('[data-available=true]')).map(node => node.dataset.themeOption)
    const focused = document.activeElement
    const inside = body.getBoundingClientRect()
    const reachable = el => {
      const box = el.getBoundingClientRect()
      return box.top >= inside.top && box.bottom <= inside.bottom
        && el.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    }
    return {
      overflow: Math.max(root.scrollWidth - root.clientWidth, body.scrollWidth - body.clientWidth),
      scroll: body.scrollHeight - body.clientHeight,
      inView: all.filter(reachable).map(el => el.dataset.themeOption).filter(Boolean),
      clipped: clipped.map(n => n.dataset.themeOption),
      visible: reachable(focused),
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
  // Personal chats group subjects their protocol reports above pictures
  // without a destination. End and arrow navigation follow the rendered grid.
  const grid = dialog.locator('.dl-pictures button[data-theme-option]')
  const last = await grid.last().getAttribute('data-theme-option')
  const first = await grid.first().getAttribute('data-theme-option')
  await page.keyboard.press('End')
  await tile(dialog, last).and(page.locator(':focus')).waitFor()
  await page.keyboard.press('Home')
  await tile(dialog, '').and(page.locator(':focus')).waitFor()
  await page.keyboard.press('ArrowRight')
  await tile(dialog, first).and(page.locator(':focus')).waitFor()
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await opener.and(page.locator(':focus')).waitFor()
  assert.equal(page.url(), address)
  return state.marked
}

// Hiding a tool should remove both the bookmark and the destination, while
// keeping the active picture. The recorded call comes back in summary mode.
export async function checkToolBookmark(page, opener, mobile) {
  await choosePicture(page, opener, 'btop', mobile)
  const call = page.getByTestId('chat-tool-single')
  const shortcut = page.locator('.kp-chat-jump')
  const menu = page.getByTestId('chat-display-menu')
  const tools = page.getByTestId('chat-toggle-tools')
  await call.and(page.locator('[data-chat-landmark]')).waitFor()
  await menu.click()
  await tools.click() // summary → full
  await tools.click() // full → hidden
  await page.keyboard.press('Escape')
  await call.waitFor({ state: 'detached' })
  await shortcut.waitFor({ state: 'detached' })
  const dialog = await openPictureGallery(page, opener, mobile)
  const picture = tile(dialog, 'btop')
  assert.equal(await picture.getAttribute('aria-pressed'), 'true')
  assert.equal(await picture.locator('[data-available=true]').count(), 0)
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await menu.click()
  await tools.click() // hidden → summary
  await page.keyboard.press('Escape')
  await shortcut.press('Enter')
  await call.and(page.locator('[data-chat-landmark]:focus')).waitFor()
  console.info('Tool bookmark restored', mobile ? 'phone' : 'desktop', linkedPicture(page))
  await choosePicture(page, opener, '', mobile)
}
