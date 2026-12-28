import assert from 'node:assert/strict'
import { raw, themes } from '../design-system/tokens/source.ts'
import { COLOR_THEMES, PICTURE_THEMES, THEME_PRESETS, THEMES, isPictureTheme } from '../src/lib/appearance-names.ts'
import { checkLanesControls, waitForColours } from './theme-inspection.mjs'

const focusedChoice = dialog => dialog.locator('button[data-theme-option]:focus')

// Home and End can move focus before the list scrolls. Keep the original
// target and wait for its bounds and hit test without scrolling it in code.
async function checkFocus(dialog, id) {
  const target = await focusedChoice(dialog).elementHandle()
  try {
    assert.equal(await target.getAttribute('data-theme-option'), id)
    const ready = await dialog.page().waitForFunction(button => {
      if (document.activeElement !== button) throw new Error('Focus left ' + button.dataset.themeOption)
      const rect = button.getBoundingClientRect()
      const heading = button.closest('[role=dialog]').querySelector('.dl-heading').getBoundingClientRect()
      const list = button.closest('.dl-gallery-body').getBoundingClientRect()
      const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2)
      return rect.top >= Math.max(heading.bottom, list.top) && rect.bottom <= list.bottom
        && rect.left >= list.left && rect.right <= list.right && button.contains(hit)
    }, target)
    await ready.dispose()
  } finally {
    await target.dispose()
  }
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

async function readCard(page, card) {
  // The choice under the pointer disappears on selection. Move away
  // from the card under it before comparing its resting colour.
  await page.locator('.dl-trigger').hover()
  await waitForColours(page.locator('.ap-topbar'))
  await waitForColours(card)
  return card.evaluate(el => {
    if (el.matches(':hover')) throw new Error('The saved card is still hovered')
    const root = document.documentElement
    const style = getComputedStyle(el)
    const illustrated = [style, getComputedStyle(document.querySelector('.ap-stage'), '::before'),
      getComputedStyle(document.querySelector('.ap-topbar-left'), '::after')].some(surface =>
      surface.display !== 'none' && surface.backgroundImage && surface.backgroundImage !== 'none')
    return {
      preset: root.dataset.themePreset, picture: root.dataset.dashboardLook ?? null, illustrated,
      text: style.color, panel: style.backgroundColor,
      header: getComputedStyle(document.querySelector('.ap-topbar')).backgroundColor,
    }
  })
}

// Compare the rendered colours to the design source. Reading the page's
// own CSS variables as the reference would also accept a stale palette.
async function checkUnillustrated(page, current, tokens) {
  const text = tokens.find(t => t.name === 'fg-1').value
  const panel = tokens.find(t => t.name === 'bg-1').value
  const reference = await page.evaluate(({ text, panel }) => {
    const probe = document.createElement('span')
    probe.style.color = text
    probe.style.backgroundColor = panel
    document.body.append(probe)
    try {
      const style = getComputedStyle(probe)
      return { text: style.color, panel: style.backgroundColor }
    } finally { probe.remove() }
  }, { text, panel })
  assert.equal(current.picture, null)
  assert.equal(current.illustrated, false)
  assert.equal(current.text, reference.text)
  assert.equal(current.panel, reference.panel)
  assert.equal(current.header, reference.panel)
}

export async function checkDefaultCard(page) {
  const current = await readCard(page, page.getByTestId('lanes-spotlight-card-dawn'))
  assert.equal(current.preset, 'dark')
  await checkUnillustrated(page, current, raw)
  return current
}

function checkPalettes(results) {
  const colours = id => {
    const { text, panel, header } = results.find(row => row.id === id)
    return { text, panel, header }
  }
  assert.deepEqual(colours('system'), colours('light'), 'System follows the last simulated brightness')
  const fixed = COLOR_THEMES.filter(id => id !== 'system')
  const distinct = new Set(fixed.map(id => JSON.stringify(colours(id))))
  assert.equal(distinct.size, fixed.length, 'Each fixed palette must paint different colours')
}

// A theme query would save the selection again on every load. Read the
// rendered card as well as the picker's own choice on an unqualified URL.
export async function checkSavedThemes(page, choose, card, mobile, captureSaved) {
  const dialog = page.locator('[role=dialog].dl-gallery')
  const results = []
  for (const id of THEME_PRESETS) {
    await choose(id)
    if (id === 'system') {
      for (const colorScheme of ['dark', 'light']) {
        await page.emulateMedia({ colorScheme })
        await page.locator('html[data-theme-preset="' + colorScheme + '"]').waitFor()
      }
    }
    const before = await readCard(page, card)
    assert.equal(before.preset, id === 'system' ? 'light' : id)
    assert.equal(before.picture, isPictureTheme(id) ? id : null)
    assert(!new URL(page.url()).searchParams.has('theme'))
    await page.reload()
    await card.waitFor()
    const restored = await readCard(page, card)
    assert.deepEqual(restored, before, 'Restore the same painted surfaces after choosing ' + id)
    assert.equal(restored.illustrated, isPictureTheme(id), 'Saved artwork for ' + id)
    if (mobile) await checkLanesControls(page, { singleRow: true })
    if (!isPictureTheme(id)) await captureSaved(id)
    await page.locator('.dl-trigger').click()
    await checkFocus(dialog, id)
    assert.equal(await focusedChoice(dialog).getAttribute('aria-pressed'), 'true')
    await page.keyboard.press('Escape')
    await checkClosed(page, dialog, before.preset)
    results.push({ id, ...restored })
  }
  checkPalettes(results)
  // Read an existing choice on a fresh document with just the system
  // contrast changed. Its stored preset must survive both reloads.
  for (const mode of ['dark', 'light']) {
    const theme = themes.find(entry => entry.id === 'high-contrast-' + mode)
    assert(theme)
    const saved = results.findLast(row => row.picture && THEMES[row.id].scheme === theme.mode)
    assert(saved)
    const { id, ...paint } = saved
    await choose(id)
    for (const contrast of ['more', 'no-preference']) {
      await page.emulateMedia({ contrast })
      await page.reload()
      await card.waitFor()
      const current = await readCard(page, card)
      const high = contrast === 'more'
      assert.equal(await page.evaluate(() => matchMedia('(prefers-contrast: more)').matches), high)
      assert.equal(current.preset, saved.preset)
      if (high) {
        await checkUnillustrated(page, current, theme.tokens)
        await captureSaved('contrast-' + mode)
      } else assert.deepEqual(current, paint)
    }
    console.info('Only system contrast changed across both reloads', theme.mode, id)
  }
  return results
}

// Move the active marker separately from the panorama. The link must still
// be reachable when the new workspace takes over the same illustration.
export async function followGlassLink(page, path) {
  const link = page.locator(`.ap-rail-item[href="#${path}"]`)
  const current = page.locator('.ap-rail-item[aria-current=page]')
  assert.notEqual(await current.getAttribute('href'), '#' + path)
  const trace = await link.evaluateHandle(node => {
    const marker = { node, ended: false }
    const finish = event => {
      if (event.target === node && event.pseudoElement === '::before' && event.elapsedTime > 0) {
        node.removeEventListener('animationend', finish)
        marker.ended = true
      }
    }
    node.addEventListener('animationend', finish)
    return marker
  })
  try {
    await link.click()
    const hit = await page.waitForFunction(({ node, ended }) => {
      if (!node.isConnected) throw new Error('The selected link was replaced')
      if (!ended || node.getAttribute('aria-current') !== 'page') return false
      const box = node.getBoundingClientRect()
      return node.contains(document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2))
    }, trace)
    await hit.dispose()
    assert.equal(await current.getAttribute('href'), '#' + path)
    assert.equal(await page.locator('html').getAttribute('data-dashboard-look'), 'glass')
    console.info('Active link after glass navigation', path)
  } finally {
    await trace.dispose()
  }
}

// A computed animation name also exists when its keyframes never ran.
// Listen before the click so even a short entrance is observed in a busy tab.
export async function chooseWithMotion(page, choose, id) {
  const trace = await page.evaluateHandle(picture => {
    const ended = {}
    const observe = event => {
      if (document.documentElement.dataset.dashboardLook !== picture || event.elapsedTime <= 0) return
      if (event.target.matches('.ap-stage') && event.pseudoElement === '::before') ended.panorama = event.animationName
      if (event.target.matches('.dl-vignette') && !event.pseudoElement) ended.vignette = event.animationName
    }
    document.addEventListener('animationend', observe)
    return { ended, stop: () => document.removeEventListener('animationend', observe) }
  }, id)
  try {
    await choose(id)
    const complete = await page.waitForFunction(({ ended }) => Boolean(ended.panorama && ended.vignette),
      trace, { timeout: 10_000 })
    await complete.dispose()
    return await trace.evaluate(({ ended }) => [ended.panorama, ended.vignette])
  } finally {
    await trace.evaluate(({ stop }) => stop())
    await trace.dispose()
  }
}
