import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'

const fields = new Map([
  [ROUTE.workTasks, '.wk-filter-search'],
  [ROUTE.workSchedules, '.wk-filter-search'],
  [ROUTE.settings, '.set-search'],
  [ROUTE.settingsPrompts, '.set-search'],
  [ROUTE.settingsRepositories, '.rp-field input[required]'],
])

export async function checkLegibility(main, path) {
  const selected = main.locator('.ap-l2-bar [role=radio][aria-checked=true]:visible')
  const visible = await selected.evaluateAll(items => items.every(item => {
    const row = item.closest('[role=radiogroup]').getBoundingClientRect()
    const rect = item.getBoundingClientRect()
    // scrollLeft can round fractional advances to a CSS pixel.
    return rect.left >= Math.max(row.left, 0) - 1 && rect.right <= Math.min(row.right, innerWidth) + 1
  }))
  assert(visible, 'The current tab is clipped on ' + path)
  if (path === ROUTE.accountChanges) assert.equal(await selected.count(), 1)
  if (path === ROUTE.knowledgeWiki) {
    const lines = await main.locator('.kn-search-row button[type=submit]').evaluate(button => {
      const range = document.createRange()
      range.selectNodeContents(button)
      return new Set([...range.getClientRects()].map(rect => rect.top)).size
    })
    assert.equal(lines, 1, 'Keep the search button on one line')
  }
  const selector = fields.get(path)
  if (!selector) return
  const reading = await main.locator(selector + ':visible').first().evaluate(async input => {
    await Promise.all(input.getAnimations().filter(effect => effect instanceof CSSTransition)
      .map(effect => effect.finished))
    const field = getComputedStyle(input)
    const hint = getComputedStyle(input, '::placeholder')
    const context = document.createElement('canvas').getContext('2d')
    const draw = (color, alpha) => {
      context.fillStyle = color
      context.globalAlpha = alpha
      context.fillRect(0, 0, 1, 1)
      const [red, green, blue, opacity] = context.getImageData(0, 0, 1, 1).data
      const linear = byte => {
        const t = byte / 255
        return t <= 0.04045 ? t / 12.92 : ((t + 0.055) / 1.055) ** 2.4
      }
      return { opacity, light: linear(red) * 0.2126 + linear(green) * 0.7152 + linear(blue) * 0.0722 }
    }
    const base = draw(field.backgroundColor, 1)
    const text = draw(hint.color, Number(hint.opacity))
    const ratio = (Math.max(base.light, text.light) + 0.05) / (Math.min(base.light, text.light) + 0.05)
    return { opaque: base.opacity === 255, ratio }
  })
  assert(reading.opaque, selector + ' shows the backdrop behind placeholder text')
  assert(reading.ratio >= 4.5, selector + ' has placeholder contrast ' + reading.ratio)
  return reading.ratio
}
