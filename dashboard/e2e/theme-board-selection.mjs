import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import boardRead from '../src/__generated__/BoardPostQuery.graphql.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { boardSearch } from './theme-fixtures.mjs'

export async function checkBoardSelection({ page, origin, size, directory, capture }) {
  const { match, other } = boardSearch
  const reads = []
  page.on('request', request => {
    const url = new URL(request.url())
    if (url.origin !== origin || url.pathname !== '/graphql') return
    const parsed = parseGraphqlRequest(request.url(), { body: request.postData() })
    if (parsed?.op === boardRead.params.name) reads.push(parsed.vars.postId)
  })
  // Pick the second row on its insertion. The Profiler test controls the exact
  // commit/effect ordering. Here we measure the actual pane and its selection.
  await page.addInitScript(({ title }) => {
    const observer = new MutationObserver(() => {
      const rows = [...document.querySelectorAll('button.kn-board-row')]
      const picked = rows.find(row => row.querySelector('.kn-row-title')?.textContent === title)
      if (!picked) return
      observer.disconnect()
      window.boardAtClick = { index: rows.indexOf(picked), selection: picked.dataset.selected,
        detail: document.querySelector('.md-detail article')?.textContent ?? null }
      picked.click()
    })
    observer.observe(document, { childList: true, subtree: true })
  }, { title: other.title })
  const measured = { size, viewport: page.viewportSize(), reads }
  try {
    await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeBoard)
    const selected = page.locator('button.kn-board-row[data-selected=true] .kn-row-title')
    const article = page.locator('.md-detail article').filter({ hasText: other.body })
    await article.waitFor()
    await selected.waitFor({ state: 'attached' })
    await capture(page, size + '-board-chosen')
    measured.atClick = await page.evaluate(() => window.boardAtClick)
    measured.selected = await selected.textContent()
    measured.pane = await article.evaluate(el => {
      const rect = el.getBoundingClientRect()
      return { body: el.innerText, x: rect.x, width: rect.width, height: rect.height,
        overflow: el.scrollWidth - el.clientWidth, pageOverflow: document.documentElement.scrollWidth - innerWidth }
    })
    assert.equal(measured.atClick.index, 1)
    assert.equal(measured.selected, other.title)
    assert.equal(reads.at(-1), other.postId)
    assert(!measured.pane.body.includes(match.body))
    assert(measured.pane.width > 0 && measured.pane.height > 0)
    assert.equal(measured.pane.overflow, 0)
    assert.equal(measured.pane.pageOverflow, 0)
    console.info('Measured Board choice', JSON.stringify(measured))
  } finally {
    await writeFile(join(directory, size + '-board-choice.json'), JSON.stringify(measured, null, 2))
  }
}
