import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { waitForColours } from './theme-inspection.mjs'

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
  const inputField = main.locator(selector + ':visible').first()
  await waitForColours(inputField)
  const reading = await contrastOn(inputField, { pseudo: '::placeholder', property: 'color' })
  assert(reading.opaque, selector + ' shows the backdrop behind placeholder text')
  assert(reading.ratio >= 4.5, selector + ' has placeholder contrast ' + reading.ratio)
  return reading.ratio
}

// Resolve the browser's colour space and composite the foreground's opacity
// on the base fill. The texture and antialiasing remain visible in the captures.
export async function contrastOn(surface, foreground) {
  return surface.evaluate((root, { selector, pseudo, property }) => {
    const field = getComputedStyle(root)
    const ink = getComputedStyle(selector ? root.querySelector(selector) : root, pseudo)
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
    const mark = draw(ink.getPropertyValue(property), Number(ink.opacity))
    const ratio = (Math.max(base.light, mark.light) + 0.05) / (Math.min(base.light, mark.light) + 0.05)
    return { opaque: base.opacity === 255, ratio }
  }, foreground)
}

// The short words of the fixture judge IDs each fit the card. The whole
// ID can span two lines, so measure each word separately from the icon.
export async function checkJudgeNames(preview) {
  const labels = await preview.locator('.pb-split-path > strong').evaluateAll(cards => cards.map(card => {
    const text = card.lastChild
    const range = document.createRange()
    const words = [...text.data.matchAll(/[a-z]+/g)]
    const split = words.filter(match => {
      range.setStart(text, match.index)
      range.setEnd(text, match.index + match[0].length)
      const boxes = [...range.getClientRects()].filter(box => box.width > 0)
      return !boxes.length || boxes.some(box => box.top !== boxes[0].top)
    })
    return { id: text.data, count: words.length, broken: split.map(match => match[0]) }
  }))
  assert.equal(labels.length, 2)
  for (const label of labels) {
    assert.equal(label.count, 2, label.id)
    assert.deepEqual(label.broken, [], 'A short name broke inside a word in ' + label.id)
  }
}
