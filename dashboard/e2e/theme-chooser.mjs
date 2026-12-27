import assert from 'node:assert/strict'
import { COLOR_THEMES, PICTURE_THEMES } from '../src/lib/appearance-names.ts'

const focusedChoice = dialog => dialog.locator('button[data-theme-option]:focus')

// The centre can be reachable while a label or focus ring is clipped.
async function checkFocus(dialog, id) {
  const state = await focusedChoice(dialog).evaluate(button => {
    const rect = button.getBoundingClientRect()
    const heading = button.closest('[role=dialog]').querySelector('.dl-heading').getBoundingClientRect()
    const list = button.closest('.dl-gallery-body').getBoundingClientRect()
    const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2)
    const visible = rect.top >= Math.max(heading.bottom, list.top) && rect.bottom <= list.bottom
      && rect.left >= list.left && rect.right <= list.right
    return { id: button.dataset.themeOption, reachable: button.contains(hit), visible }
  })
  assert.deepEqual(state, { id, reachable: true, visible: true })
}

async function checkClosed(page, dialog, id) {
  await dialog.waitFor({ state: 'detached' })
  await page.locator('.dl-trigger:focus').waitFor()
  assert.equal(await page.locator('html').getAttribute('data-theme-preset'), id)
}

export async function checkChooser(page, capture) {
  const dialog = page.locator('[role=dialog].dl-gallery')
  await page.locator('.dl-trigger').focus()
  await page.keyboard.press('Enter')
  await checkFocus(dialog, 'dark')
  const images = await dialog.locator('.dl-pictures [data-theme-option]:not([data-theme-option=dark])')
    .evaluateAll(async buttons => {
      await document.fonts.ready
      return Promise.all(buttons.map(async button => {
        const tile = button.querySelector('.dl-print')
        const src = getComputedStyle(tile).backgroundImage.match(/^url\("(.+)"\)$/)?.[1]
        if (!src || tile.clientHeight === 0) throw new Error('Missing sample for ' + button.dataset.themeOption)
        const image = new Image()
        image.src = src
        await image.decode()
        return { id: button.dataset.themeOption, src }
      }))
    })
  assert.deepEqual(images.map(item => item.id), PICTURE_THEMES)
  assert.equal(new Set(images.map(item => item.src)).size, images.length)
  assert(await dialog.locator('.dl-gallery-body').evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture()

  await page.keyboard.press('ArrowRight')
  await checkFocus(dialog, PICTURE_THEMES[0])
  // Follow the column the browser actually laid out in this container.
  const below = await focusedChoice(dialog).evaluate(button => {
    const origin = button.getBoundingClientRect()
    const x = origin.left + origin.width / 2
    const buttons = button.parentElement.querySelectorAll('button')
    return [...buttons].find(next => {
      const rect = next.getBoundingClientRect()
      return rect.top >= origin.bottom && rect.left <= x && x < rect.right
    })?.dataset.themeOption
  })
  assert(below)
  await page.keyboard.press('ArrowDown')
  await checkFocus(dialog, below)
  await page.keyboard.press('ArrowUp')
  await checkFocus(dialog, PICTURE_THEMES[0])
  await page.keyboard.press('End')
  await checkFocus(dialog, COLOR_THEMES.at(-1))
  await page.keyboard.press('Home')
  await checkFocus(dialog, 'dark')
  await page.keyboard.press('ArrowRight')
  await checkFocus(dialog, PICTURE_THEMES[0])
  assert.equal(await focusedChoice(dialog).getAttribute('aria-pressed'), 'false')
  assert.equal(await dialog.locator('[data-theme-option=dark]').getAttribute('aria-pressed'), 'true')
  await page.keyboard.press('Escape')
  await checkClosed(page, dialog, 'dark')

  await page.keyboard.press('Enter')
  await checkFocus(dialog, 'dark')
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('Enter')
  await checkClosed(page, dialog, PICTURE_THEMES[0])
  await page.keyboard.press('Space')
  await checkFocus(dialog, PICTURE_THEMES[0])
  await page.keyboard.press('Home')
  await page.keyboard.press('Space')
  await checkClosed(page, dialog, 'dark')
}

export async function checkNarrowChooser(page, capture) {
  const dialog = page.locator('[role=dialog].dl-gallery')
  const last = PICTURE_THEMES.at(-1)
  await page.locator('.dl-trigger').tap()
  await dialog.locator(`[data-theme-option="${last}"]`).tap()
  await dialog.waitFor({ state: 'detached' })
  await page.locator('.dl-trigger').tap()
  await checkFocus(dialog, last)
  assert.equal(await focusedChoice(dialog).getAttribute('aria-pressed'), 'true')
  assert(await dialog.locator('.dl-gallery-body').evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture()
  await page.keyboard.press('Home')
  await checkFocus(dialog, 'dark')
  await dialog.locator('[data-theme-option=machine]').tap()
  await dialog.waitFor({ state: 'detached' })
}
