import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import boardList from '../src/__generated__/BoardListQuery.graphql.ts'
import boardRead from '../src/__generated__/BoardPostQuery.graphql.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { boardSearch } from './theme-fixtures.mjs'

export async function checkBoardSelection({ page, origin, size, directory, capture }) {
  const { match, other } = boardSearch
  const reads = []
  const events = []
  let resume
  const gate = new Promise(resolve => { resume = resolve })
  const isStream = url => url.origin === origin && url.pathname === '/api/v1/auth/events'
  // Finish reading the chosen row before allowing the real fixture handshake.
  // No stream notices are sent. The revision changes while no stream is live.
  await page.route(isStream, async route => {
    events.push({ kind: 'held' })
    await gate
    await route.fallback()
  })
  page.on('request', request => {
    const url = new URL(request.url())
    if (url.origin !== origin || url.pathname !== '/graphql') return
    const parsed = parseGraphqlRequest(request.url(), { body: request.postData() })
    if (parsed?.op === boardList.params.name) events.push({ kind: 'list' })
    if (parsed?.op === boardRead.params.name) {
      reads.push(parsed.vars.postId)
      events.push({ kind: 'post', id: parsed.vars.postId })
    }
  })
  page.on('response', response => {
    if (isStream(new URL(response.url()))) {
      events.push({ kind: 'handshake', replay: response.headers()['x-masc-sse-replay'] })
    }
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
  const measured = { size, viewport: page.viewportSize(), reads, events }
  try {
    await Promise.all([
      page.waitForRequest(req => isStream(new URL(req.url()))),
      page.goto(origin + '/dashboard/#' + ROUTE.knowledgeBoard, { waitUntil: 'domcontentloaded' }),
    ])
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
    measured.before = [...reads]
    assert.equal(reads.filter(id => id === other.postId).length, 1)
    assert(!events.some(e => e.kind === 'handshake'))
    const revision = '비가 그친 뒤의 산책'
    boardSearch.other = { ...other, body: revision }
    events.push({ kind: 'changed' })
    resume()
    const updated = page.locator('.md-detail article').filter({ hasText: revision })
    await updated.waitFor()
    await capture(page, size + '-board-refreshed')
    measured.after = await updated.evaluate(el => ({
      body: el.innerText, overflow: el.scrollWidth - el.clientWidth,
      pageOverflow: document.documentElement.scrollWidth - innerWidth,
    }))
    assert.equal(await selected.textContent(), other.title)
    assert(!measured.after.body.includes(other.body))
    assert.equal(measured.after.overflow, 0)
    assert.equal(measured.after.pageOverflow, 0)
    assert.deepEqual(reads.slice(measured.before.length), [other.postId])
    const connected = events.findIndex(e => e.kind === 'handshake' && e.replay === 'fresh')
    assert(connected > events.findIndex(e => e.kind === 'changed'))
    assert(events.slice(connected).some(e => e.kind === 'list'))
    assert(events.slice(connected).some(e => e.kind === 'post' && e.id === other.postId))
    console.info('Measured Board choice', JSON.stringify(measured))
  } finally {
    boardSearch.other = other
    resume()
    await writeFile(join(directory, size + '-board-choice.json'), JSON.stringify(measured, null, 2))
  }
}
