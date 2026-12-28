import assert from 'node:assert/strict'
import { keeperPath } from '../src/routes/paths.ts'

// These are search results, so an issue number is only unique inside its repository.
const items = ['alpha', 'beta'].map((repo, index) => ({
  number: 12,
  title: '프로젝트에서 같은 번호로 열린 이슈의 상태와 상세 링크 확인하기',
  state: index === 0 ? 'open' : 'closed',
  html_url: 'https://github.com/example/' + repo + '/issues/12',
}))

export async function checkIssueTargets({ page, origin, mobile, capture }) {
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/dawn/chat/history/page', route => {
    const now = Math.floor(Date.now() / 1000)
    const result = { items, total_count: items.length }
    return route.fulfill({ json: { has_more: false, next_cursor: null, messages: [
      { id: 'ask', role: 'user', ts: now - 15, speaker_authority: 'owner', content: '이슈를 찾아 주세요.' },
      { id: 'hits', role: 'tool', ts: now - 10, tool_call_name: 'github_search_issues',
        status: 'ok', tool_output: result, content: JSON.stringify(result) },
      { id: 'answer', role: 'assistant', ts: now - 5, content: '담당 이슈를 모았어요.' },
    ] } })
  })
  await page.evaluate(path => { location.hash = path }, keeperPath('dawn', 'chat'))
  const list = page.locator('.kp-chat-main .cr-scan-card')
  const first = list.getByRole('button', { name: /alpha/ })
  const second = list.getByRole('button', { name: /beta/ })
  const link = list.getByRole('link')
  await first.waitFor()
  await page.evaluate(() => document.fonts.ready)
  for (const button of [first, second]) {
    const name = button.locator('.cr-scan-scope')
    const readable = await name.evaluate(el => {
      const range = document.createRange()
      range.selectNodeContents(el.querySelector('bdi'))
      const box = el.getBoundingClientRect()
      const lines = Array.from(range.getClientRects())
      return lines.length > 0 && lines.every(line => line.width > 0 &&
        line.left >= box.left && line.right <= box.right && line.top >= box.top && line.bottom <= box.bottom)
    })
    assert.ok(readable, 'Read the repository name before choosing between two identical issues')
  }
  if (mobile) {
    // Tap the first line of text just below the old filter position. A tap in
    // the middle of the disclosure button missed the filter's extended hit area.
    const title = first.locator('.cr-scan-title')
    const { x, y } = await title.evaluate(el => {
      el.scrollIntoView({ block: 'center', behavior: 'instant' })
      const box = el.getBoundingClientRect()
      const text = document.createRange()
      text.selectNodeContents(el.querySelector('bdi'))
      const line = text.getClientRects()[0]
      return {
        x: Math.floor(Math.min(line.right, box.right)) - 2,
        y: Math.ceil(Math.max(line.top, box.top)) + 1,
      }
    })
    await page.touchscreen.tap(x, y)
  } else {
    await first.press('Enter')
  }
  assert.equal(await page.locator('.cr-scan-filter').count(), 0, 'Tapping the title must not filter the list')
  assert.equal(await link.getAttribute('href'), items[0].html_url)
  await capture(page, (mobile ? 'phone' : 'desktop') + '-issue-target')
  const closed = list.getByRole('button', { name: 'closed', exact: true })
  if (mobile) await closed.tap()
  else await closed.click()
  await first.waitFor({ state: 'detached' })
  assert.equal(await link.count(), 0)
  if (mobile) await second.tap()
  else await second.press('Enter')
  assert.equal(await link.getAttribute('href'), items[1].html_url)
}
