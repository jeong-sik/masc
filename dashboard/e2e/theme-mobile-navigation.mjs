import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { boardArticleSelector } from './theme-routes.mjs'

// A tab can have enough room for a finger while its last letter lands on the
// neighbouring tab. Measure the printed lines and hit-test both edges.
export async function checkPhoneTabs(page, name) {
  const result = await page.getByTestId('mobile-nav-bar').evaluate(async bar => {
    await document.fonts.ready
    const tabs = [...bar.querySelectorAll('.ap-mobile-tab')]
    const range = document.createRange()
    const labels = tabs.map(tab => {
      const box = tab.getBoundingClientRect()
      range.selectNodeContents(tab.querySelector('.ap-mobile-label'))
      const lines = [...range.getClientRects()]
      const inside = lines.every(line => {
        const y = (line.top + line.bottom) / 2
        return line.left >= box.left && line.right <= box.right &&
          line.top >= box.top && line.bottom <= box.bottom &&
          [line.left + 1, line.right - 1].every(x => tab.contains(document.elementFromPoint(x, y)))
      })
      return { width: box.width, height: box.height, inside,
        lines: new Set(lines.map(line => line.top)).size, rect: range.getBoundingClientRect() }
    })
    return {
      widths: labels.map(label => label.width),
      height: Math.min(...labels.map(label => label.height)),
      gap: Math.min(...labels.slice(1).map((label, i) => label.rect.left - labels[i].rect.right)),
      readable: labels.every(label => label.lines === 1 && label.inside),
      overflow: bar.scrollWidth - bar.clientWidth,
    }
  })
  console.info('Phone tabs', name, JSON.stringify(result))
  assert(result.widths.length && result.widths.every(width => width >= 44) && result.height >= 44)
  assert(result.readable && result.gap > 0 && !result.overflow)
}

export async function checkLargeMenu(page, capture) {
  const bar = page.getByRole('navigation', { name: 'Mobile navigation' })
  const trigger = bar.getByTestId('mobile-more-trigger')
  const menu = page.getByRole('dialog', { name: 'More', exact: true })
  await trigger.press('Enter')
  await menu.getByRole('button', { name: 'Close', exact: true }).and(page.locator(':focus')).waitFor()
  await capture(page, 'large-more')
  const items = menu.locator('.ap-more-item')
  const count = await items.count()
  assert(count > 0)
  for (const item of await items.all()) {
    await item.scrollIntoViewIfNeeded()
    assert(await item.evaluate(el => {
      const box = el.getBoundingClientRect()
      return box.width >= 44 && box.height >= 44 && el.scrollWidth <= el.clientWidth &&
        el.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    }), 'Each item must be readable and reachable in the sheet')
  }
  assert(await menu.evaluate(el => el.scrollWidth <= el.clientWidth))
  if (await menu.evaluate(el => el.scrollHeight > el.clientHeight)) await capture(page, 'large-more-tools')
  await page.keyboard.press('Escape')
  await trigger.and(page.locator(':focus')).waitFor()
  // Tap the last letter, where the next button used to start.
  const link = bar.locator('[data-mobile-nav-id=knowledge]')
  const point = await link.locator('.ap-mobile-label').evaluate(label => {
    const text = label.firstChild
    const range = document.createRange()
    range.setStart(text, text.length - 1)
    range.setEnd(text, text.length)
    const r = range.getBoundingClientRect()
    return [(r.left + r.right) / 2, (r.top + r.bottom) / 2]
  })
  await page.touchscreen.tap(...point)
  await link.and(page.locator('[aria-current=page]')).waitFor()
  assert.equal(new URL(page.url()).hash, '#' + ROUTE.knowledgeBoard)
  // On a phone the list is visible first and the selected article is behind it.
  const board = page.locator('.ap-main:not([aria-busy])')
  await board.locator(boardArticleSelector).waitFor({ state: 'attached' })
  await board.locator('button.kn-board-row').first().waitFor()
  await checkPhoneTabs(page, 'large-active-knowledge')
  await capture(page, 'large-knowledge')
  console.info('Phone menu', JSON.stringify({ count, point, path: new URL(page.url()).hash }))
}
