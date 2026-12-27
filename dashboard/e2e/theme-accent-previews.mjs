import assert from 'node:assert/strict'
import { COLOR_THEMES, THEME_PRESETS } from '../src/lib/appearance-names.ts'
import { ACCENT_IDS, DEFAULT_USER_PREFS } from '../src/lib/user-prefs.ts'

// The applied colour, the sample shown before choosing it, and an actual
// consumer of the accent must render the same pixels, including on light paper.
async function readAccents(panel) {
  return panel.evaluate(root => {
    const context = document.createElement('canvas').getContext('2d')
    const pixel = colour => {
      if (!CSS.supports('color', colour)) throw new Error('Invalid accent ' + colour)
      context.fillStyle = colour
      context.fillRect(0, 0, 1, 1)
      return [...context.getImageData(0, 0, 1, 1).data]
    }
    const previews = [...root.querySelectorAll('button[data-accent-option]')].map(button => {
      const dot = button.querySelector('.up-accent-dot')
      if (!dot?.getClientRects().length) throw new Error('Missing preview')
      return [button.dataset.accentOption, pixel(getComputedStyle(dot).backgroundColor)]
    })
    const token = (el, name) => pixel(getComputedStyle(el).getPropertyValue(name))
    const samples = [...root.querySelectorAll('button[data-theme-option] [data-sample-scheme]')].map(tile => {
      const id = tile.closest('button').dataset.themeOption
      if (id === 'dark') {
        // The slate miniature uses a gradient for its rail, type and accent.
        return [id, [token(tile, '--slate'), token(tile, '--type'), token(tile, '--accent')]]
      }
      return [id, [tile, ...tile.querySelectorAll('.up-swatch-bar')].map(el =>
        pixel(getComputedStyle(el).backgroundColor))]
    })
    const html = document.documentElement
    return {
      previews: Object.fromEntries(previews),
      samples: Object.fromEntries(samples),
      page: token(html, '--bg-0'), text: token(html, '--fg-1'), secondary: token(html, '--fg-2'),
      active: token(html, '--brass-1'),
      displayed: pixel(getComputedStyle(root.querySelector('.up-slider-value')).color),
    }
  })
}

export async function checkAccentPreviews(page, panel, choose, capture, palette) {
  const row = panel.locator('.up-accent-row')
  const initial = await row.locator('[aria-pressed=true]').getAttribute('data-accent-option')
  assert.equal(initial, DEFAULT_USER_PREFS.accent)
  const order = ACCENT_IDS.filter(id => id !== initial).concat(initial)
  const expected = (theme, state) => [state.page, theme === 'dark' ? state.secondary : state.text, state.active]
  const colours = [palette, ...COLOR_THEMES]
  await choose('dark')
  for (const theme of [palette, ...THEME_PRESETS]) {
    const advertised = (await readAccents(panel)).samples[theme]
    await choose(theme)
    let before = await readAccents(panel)
    if (colours.includes(theme)) assert.deepEqual(advertised, expected(theme, before), 'Before choosing ' + theme)
    const pixels = {}
    for (const id of order) {
      const button = row.locator(`[data-accent-option="${id}"]`)
      await button.tap()
      await button.and(page.locator('[aria-pressed=true]')).waitFor()
      const actual = await readAccents(panel)
      assert.deepEqual(before.previews[id], actual.active, theme + ' preview of ' + id)
      assert.deepEqual(actual.previews, before.previews, 'Keep the whole palette stable')
      assert.deepEqual(actual.displayed, actual.active, 'Show the colour in use')
      if (colours.includes(theme)) {
        assert.deepEqual(actual.samples[theme], expected(theme, actual), theme + ' with ' + id)
      }
      pixels[id] = actual.active
      before = actual
    }
    console.info('Accent previews', theme, JSON.stringify(pixels))
    if (theme === palette || theme === 'quiet' || theme === 'lodge') {
      await row.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
      await capture(page, 'accent-' + (theme === palette ? 'local' : theme))
    }
  }
  console.info('Colour samples', JSON.stringify({ colours, order }))
  await choose(palette)
}

export async function checkLargePreferences(page, panel, capture) {
  const row = panel.getByRole('group', { name: 'Accent colour' })
  await row.getByRole('button', { name: 'Green' }).tap()
  await row.getByRole('button', { name: 'Green', pressed: true }).waitFor()
  await row.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, 'accent-large-en')
  await page.emulateMedia({ forcedColors: 'active' })
  await row.locator('.up-accent-dot').first().waitFor({ state: 'detached' })
  const selected = row.getByRole('button', { name: 'Green', pressed: true })
  assert(await selected.locator('.up-accent-name').evaluate(el =>
    getComputedStyle(el).textDecorationLine === 'underline' && el.getClientRects().length > 0))
  await capture(page, 'accent-large-forced')
  await page.emulateMedia({ forcedColors: 'none' })
  await selected.locator('.up-accent-dot').waitFor()
  await row.getByRole('button', { name: 'Theme default' }).tap()
  await row.getByRole('button', { name: 'Theme default', pressed: true }).waitFor()
  await panel.getByRole('radiogroup', { name: 'Language' }).scrollIntoViewIfNeeded()
  await capture(page, 'appearance-large-en')
  const layout = await panel.evaluate(async root => {
    await document.fonts.ready
    const rows = [...root.querySelectorAll('.up-row, .up-choices, .up-accent-row')]
    const buttons = [...root.querySelectorAll('.up-choices button, .up-accent-row button')]
    return {
      overflow: Math.max(...rows.map(row => row.scrollWidth - row.clientWidth)),
      height: Math.min(...buttons.map(button => button.getBoundingClientRect().height)),
      clipped: buttons.some(button => button.scrollWidth > button.clientWidth),
    }
  })
  console.info('Appearance controls', JSON.stringify(layout))
  assert(!layout.overflow && layout.height >= 44 && !layout.clipped)
}
