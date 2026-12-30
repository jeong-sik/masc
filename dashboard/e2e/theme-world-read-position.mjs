// A full archive with a long Korean record, delayed added-only notices
// and a failed personal read. Compare the same DOM nodes on every frame.
import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { worldMemoryEventHref } from '../src/routes/world-memory-link.ts'
import { claimChange } from '../src/test-support/world-log-graphql.ts'
import { resizeDashboard } from './theme-inspection.mjs'

const sentence = '야간 입항을 승인하기 전에 서쪽 부두의 실제 수심과 마지막 관측 시각을 확인한다. 등대가 점검 중이면 임시 등표의 위치와 안내선의 대기 장소를 선장에게 알리고, 예정보다 조수가 빨리 빠지면 북쪽 선석으로 안내한다.'
function event(now, seq) {
  const text = [
    '남쪽 잔교에서 어선의 귀항 순서를 정했다.',
    '오전 운항을 마친 배는 동쪽 방파제 옆에서 정비한다.',
    '서쪽 계류장의 통신 장비를 교체했다.',
    '중앙 등대의 점등 시각을 항해 일지에 남겼다.',
    '수심을 재는 동안 북쪽 부두의 출입을 제한한다.',
    '안개가 짙어지면 출항 신호를 기다린다.',
    '등표가 보이지 않는 해역에 안내선을 배치했다.',
    '조수 관측표에 만조 시각을 반영했다.',
  ]
  return claimChange({
    at: new Date(Date.parse(now) - (4751 - seq) * 60_000).toISOString(),
    seq, claimId: 'harbour-' + seq, kind: 'ADDED',
    actor: seq === 4644 ? 'librarian:west-harbour-night-approach-coordinator' : ['mist', 'moon', 'tide'][seq % 3],
    claim: seq === 4644 ? sentence : text[seq % text.length],
    summary: '항만 운영 · 야간 당직 일지',
  })
}

export async function checkReadingTools({ page, desk, size, capture, search, refreshCurrent, pauseObserver, tide }) {
  const tools = desk.getByRole('navigation', { name: '기억 도구' })
  const toggle = desk.getByRole('button', { name: '안내·도구' })
  const primary = desk.getByRole('navigation', { name: '기억 보기' })
  if (size === 'desktop') {
    assert(await toggle.isHidden() && await tools.isVisible())
    return
  }
  const screen = page.viewportSize()
  const before = await search.boundingBox()
  const query = await search.inputValue()
  const help = desk.getByText(/지금 공유하는 문장입니다/)
  assert(await tools.isHidden() && await help.isHidden() && await primary.isVisible())
  await toggle.press('Enter')
  await tools.waitFor()
  assert.equal(await toggle.getAttribute('aria-expanded'), 'true')
  assert(await help.isVisible())
  assert.equal(await tools.getByRole('link').count(), 4)
  await capture(page, size + '-memory-tools')
  await resizeDashboard(page, { width: 320, height: 568 })
  await capture(page, 'phone-memory-tools-narrow')
  assert(await desk.evaluate(el => el.scrollWidth <= el.clientWidth))
  const reload = desk.getByRole('button', { name: '다시 읽기', exact: true })
  for (const control of [toggle, reload, ...await tools.getByRole('link').all(), ...await primary.getByRole('link').all()]) {
    assert(await control.evaluate(el => {
      const { x, y, width, height } = el.getBoundingClientRect()
      return el.contains(document.elementFromPoint(x + width / 2, y + height / 2))
    }), 'A compact navigation control is covered')
  }
  const clockPosition = () => desk.evaluate(el => {
    const clock = el.querySelector('.wr-head .wl-live')
    const bounds = clock.getBoundingClientRect()
    const text = document.createRange()
    text.selectNodeContents(clock.querySelector('span'))
    return {
      firstLine: text.getClientRects()[0].top,
      height: bounds.height, width: bounds.width,
      tabs: el.querySelector('.wr-bar').getBoundingClientRect().top,
      search: el.querySelector('input[type=search]').getBoundingClientRect().top,
      clipped: clock.scrollWidth > clock.clientWidth || clock.scrollHeight > clock.clientHeight,
    }
  })
  const initial = await clockPosition()
  console.info(size, '320px clock initial', JSON.stringify(initial))
  assert(!initial.clipped)
  async function sameClock(stage) {
    const now = await clockPosition()
    console.info(size, '320px clock', stage, JSON.stringify(now))
    assert(!now.clipped)
    for (const key of ['firstLine', 'height', 'width', 'tabs', 'search']) {
      assert(Math.abs(initial[key] - now[key]) <= 1, key + ' changed while reading at 320px')
    }
  }
  await refreshCurrent(async () => {
    await sameClock('pending')
    await capture(page, 'phone-memory-clock-narrow')
  }, { fail: true })
  await sameClock('failed')
  assert(await tide.isVisible())
  await capture(page, 'phone-memory-clock-failed')
  await refreshCurrent(() => sameClock('retry'), { retry: true })
  await sameClock('returned')
  // Stop the real event stream. Reconnect can have missed a restriction,
  // so keep the search but withdraw the row until the next read finishes.
  const resume = pauseObserver()
  try {
    await desk.getByText('연결 끊김', { exact: true }).waitFor()
    await sameClock('disconnected')
    await capture(page, 'phone-memory-disconnected')
    assert(await tide.isVisible())
    await refreshCurrent(async () => {
      await tide.waitFor({ state: 'detached' })
      assert.equal(await search.inputValue(), query)
      await sameClock('rechecking')
    }, { resume })
  } finally {
    resume()
  }
  await tide.waitFor()
  await sameClock('reconnected')
  await resizeDashboard(page, screen)
  await toggle.press('Enter')
  await tools.waitFor({ state: 'hidden' })
  assert.equal(await toggle.getAttribute('aria-expanded'), 'false')
  assert.equal(await search.inputValue(), query)
  assert(Math.abs((await search.boundingBox()).y - before.y) <= 1)
  console.info(size, 'Reading tools reached at 320px and closed without moving or clearing the search')

  const results = desk.getByRole('group', { name: '기록 검색 결과' })
  const focused = target => target.evaluate(node => document.activeElement === node)
  await search.press('ArrowDown')
  assert(await focused(tide))
  for (const move of [false, true]) {
    await refreshCurrent(async () => {
      await tide.waitFor({ state: 'detached' })
      assert(await focused(results))
      if (move) await search.focus()
    }, { recheck: true })
    await tide.waitFor()
    assert(await focused(move ? search : tide))
  }
  console.info(size, 'Permission recheck returned keyboard focus to the record and respected a move to search')
}

async function watchPaper(button, heading, link, badge) {
  return button.evaluateHandle(async (action, { title, more, conflict }) => {
    action.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' })
    action.focus({ preventScroll: true })
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    const targets = [title, action, more, conflict].filter(Boolean).map(node => ({ node, start: node.getBoundingClientRect() }))
    const clock = action.closest('.wr-root').querySelector('.wr-head .wl-live')
    const startClock = clock.getBoundingClientRect()
    const initial = targets[1].start
    const x = initial.left + initial.width / 2
    const y = initial.top + initial.height / 2
    const result = { frames: 0, moved: 0, detached: false, focused: true, hit: true, clock: 0, shift: null, shifted: [] }
    // Include recent-input shifts, restricted to the observed interval.
    // This is not a page-lifetime cumulative layout shift score.
    function add(entries) {
      for (const entry of entries) {
        result.shift += entry.value
        for (const source of entry.sources ?? []) {
          const node = source.node
          const target = node?.nodeType === Node.TEXT_NODE ? node.parentElement : node
          const name = target?.classList?.[0] ?? target?.nodeName
          if (name && !result.shifted.includes(name)) result.shifted.push(name)
        }
      }
    }
    const observer = globalThis.PerformanceObserver?.supportedEntryTypes?.includes('layout-shift')
      ? new PerformanceObserver(list => add(list.getEntries())) : null
    if (observer) {
      result.shift = 0
      observer.observe({ type: 'layout-shift' })
    }
    let next
    function tick() {
      for (const { node, start } of targets) {
        result.detached ||= !node.isConnected || !node.getClientRects().length
        const rect = node.getBoundingClientRect()
        result.moved = Math.max(result.moved, Math.abs(start.left - rect.left), Math.abs(start.top - rect.top))
      }
      const box = clock.getBoundingClientRect()
      result.clock = Math.max(result.clock, Math.abs(box.height - startClock.height), Math.abs(box.top - startClock.top))
      result.frames++
      result.focused &&= action === document.activeElement
      result.hit &&= action.contains(document.elementFromPoint(x, y))
      next = requestAnimationFrame(tick)
    }
    tick()
    return async () => {
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
      cancelAnimationFrame(next)
      if (observer) {
        add(observer.takeRecords())
        observer.disconnect()
      }
      return result
    }
  }, {
    title: await heading.elementHandle(), more: await link.elementHandle(),
    conflict: badge ? await badge.elementHandle() : null,
  })
}

async function listPosition(queue) {
  return queue.evaluate(rows => {
    const list = rows.closest('.wl-results')
    const frame = rows.closest('.kn-scroll-body')
    const search = frame.querySelector('input[type="search"]')
    const bounds = list.getBoundingClientRect()
    return {
      search: search.getBoundingClientRect().top,
      top: bounds.top, height: bounds.height,
      excess: frame.scrollHeight - frame.clientHeight,
      scroll: frame.scrollTop, inside: list.scrollHeight > list.clientHeight,
    }
  })
}

async function tone(button) {
  return button.evaluate(async node => {
    const style = getComputedStyle(node)
    await Promise.all(node.getAnimations().filter(a => Number.isFinite(a.effect?.getComputedTiming().endTime))
      .map(a => a.finished.catch(() => {})))
    return [style.backgroundColor, style.color, style.borderColor]
  })
}

// A row can keep keyboard focus while the reader scrolls to other
// records. A permission check may restore focus, never rewind the list.
async function checkScrolledList({ page, size, capture, queue, log, refresh }) {
  const first = queue.getByRole('button', { name: /r4750 ·/, pressed: false })
  const last = queue.getByRole('button', { name: /r4735 ·/ })
  await first.focus()
  await queue.evaluate(async rows => {
    const box = rows.closest('.wl-results')
    box.scrollTop = box.scrollHeight
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
  })
  const position = () => last.evaluate(button => {
    const box = button.closest('.wl-results').getBoundingClientRect()
    const row = button.getBoundingClientRect()
    return {
      top: row.top, visible: row.top >= box.top && row.bottom <= box.bottom + 1,
      hit: button.contains(document.elementFromPoint(row.left + row.width / 2, row.top + row.height / 2)),
    }
  })
  const before = await position()
  assert(before.visible && before.hit && await first.evaluate(el => document.activeElement === el
    && el.getBoundingClientRect().bottom < el.closest('.wl-results').getBoundingClientRect().top))
  await capture(page, size + '-memory-scrolled')
  // This new entry puts the old last row just beyond the loaded page.
  log.changes = [...log.changes, event(log.now, 4751)]
  log.observedRev = 4751
  await refresh({ additions: false, marks: true }, async () => {
    await queue.waitFor({ state: 'detached' })
  })
  await first.waitFor()
  await capture(page, size + '-memory-scrolled-return')
  const after = await position()
  console.info(size, 'Permission recheck kept a scrolled list', JSON.stringify({ before, after }))
  assert(after.visible && after.hit && Math.abs(before.top - after.top) <= 1)
  assert(await first.evaluate(el => document.activeElement === el))
}

export async function checkLongRead({ page, origin, size, capture, desk, log, refresh, writes, seedMark }) {
  const priorWrites = writes.length
  log.changes = Array.from({ length: 298 }, (_, i) => event(log.now, 4352 + i))
  log.observedRev = 4649
  seedMark(4644)
  await page.goto(origin + '/dashboard/' + worldMemoryEventHref(4649))
  await desk.getByRole('link', { name: '← 변경 이력으로' }).click()
  await desk.getByText('전체 298건', { exact: true }).waitFor()
  const queue = desk.getByRole('list', { name: '기록 목록' })
  const row = queue.getByRole('button', { name: /r4644 ·/ })
  const draft = desk.getByRole('textbox')
  const question = '이 선석의 야간 운항 조건은?'
  if (size === 'desktop') {
    await desk.getByRole('button', { name: 'AI에 질문' }).click()
    await draft.fill(question)
  }
  const initial = await listPosition(queue)
  if (size === 'phone') {
    const complete = await queue.evaluate(rows => {
      const list = rows.closest('.wl-results').getBoundingClientRect()
      return Array.from(rows.children).filter(item => {
        const box = item.getBoundingClientRect()
        return box.top >= list.top && box.bottom <= list.bottom
      }).length
    })
    console.info(size, 'Complete history rows at entry', complete)
    assert(complete >= 4, 'Leave room for four complete records before scrolling')
  }
  const sameWindow = async stage => {
    const next = await listPosition(queue)
    console.info(size, 'Archive viewport', stage, JSON.stringify(next))
    assert(next.excess <= 1 && next.scroll === 0, 'The outer reader scrolled with its list')
    for (const key of ['search', 'top', 'height']) {
      assert(Math.abs(next[key] - initial[key]) <= 1, key + ' changed at ' + stage)
    }
    return next
  }
  const more = desk.getByRole('button', { name: '기록 더 보기' })
  const nextPage = queue.getByRole('button', { name: /r4641 ·/ })
  assert.equal(await nextPage.count(), 0)
  await more.press('Enter')
  await nextPage.waitFor()
  assert(await nextPage.evaluate(node => node === document.activeElement))
  assert.equal(await queue.getByRole('button', { name: /r4649 ·/ }).getAttribute('aria-pressed'), 'true')
  assert((await sameWindow('more')).inside, 'More rows should scroll within the queue')
  if (size === 'desktop') {
    assert.equal(await draft.inputValue(), question)
    await desk.getByRole('button', { name: '질문 접기' }).click()
  }
  await row.click()
  const paper = desk.getByRole('region', { name: '기억 본문' })
  const title = paper.getByRole('heading', { name: sentence })
  const action = paper.getByRole('button', { name: '이 변경 확인' })
  const link = paper.getByRole('link', { name: '이 변경만 열기 →' })
  await title.waitFor()
  assert(await paper.evaluate(el => el.scrollWidth <= el.clientWidth))
  assert.equal(await action.getAttribute('aria-disabled'), 'false')
  assert.equal(await action.getAttribute('aria-pressed'), 'true')
  const selected = await tone(action)
  await capture(page, size + '-memory-298')
  const watch = await watchPaper(action, title, link)
  log.changes = [...log.changes, ...Array.from({ length: 100 }, (_, i) => event(log.now, 4650 + i))]
  log.observedRev = 4749
  await refresh({ additions: true, marks: false }, async () => {
    await desk.getByText(/마지막 조회 .*갱신 중/).waitFor()
    assert.equal(await action.getAttribute('aria-disabled'), 'true')
    assert.equal(await action.getAttribute('aria-pressed'), 'true')
    assert.deepEqual(await tone(action), selected, 'Rechecking a known mark must not remove its selection colours')
  })
  await paper.getByText(/내 표시를 읽지 못했습니다/).waitFor()
  assert.equal(await action.getAttribute('aria-disabled'), 'true')
  assert.equal(await action.getAttribute('aria-pressed'), null)
  await action.evaluate(button => button.click())
  await capture(page, size + '-memory-298-unavailable')
  log.changes = [...log.changes, event(log.now, 4750)]
  log.observedRev = 4750
  await refresh({ additions: true, marks: true }, async () => {
    await desk.getByText(/마지막 조회 .*갱신 중/).waitFor()
  })
  await paper.getByRole('button', { name: '이 변경 확인', pressed: true }).waitFor()
  assert.deepEqual(await tone(action), selected)
  assert.equal(await action.getAttribute('aria-disabled'), 'false')
  const result = await watch.evaluate(stop => stop())
  await watch.dispose()
  console.info(size, '298 records, 101 arrivals, unavailable then restored marks', JSON.stringify(result))
  assert(result.frames > 1 && !result.detached && result.focused && result.hit && result.moved <= 1)
  assert(result.clock <= 1, 'The refresh clock moved or wrapped')
  if (size === 'phone') {
    await desk.getByRole('button', { name: '← 목록으로' }).click()
    assert(await row.evaluate(node => document.activeElement === node))
  }
  const show = desk.getByRole('button', { name: '새 변경 101건 보기' })
  await show.waitFor()
  assert(await desk.evaluate(el => el.scrollWidth <= el.clientWidth))
  assert(await queue.evaluate(el => el.scrollWidth <= el.clientWidth))
  assert.equal(await row.getAttribute('aria-pressed'), 'true')
  await sameWindow('returned')
  assert(await row.getByText('확인함', { exact: true }).evaluate(label => {
    const box = label.getBoundingClientRect()
    const line = label.parentElement.getBoundingClientRect()
    return box.left >= line.left && box.right <= line.right + 1 && label.scrollWidth <= label.clientWidth
  }), 'A long Keeper name must leave the mark visible')
  await capture(page, size + '-memory-298-list')
  await show.click()
  await desk.getByText('전체 399건', { exact: true }).waitFor()
  await checkScrolledList({ page, size, capture, queue, log, refresh })
  await desk.getByText('전체 400건', { exact: true }).waitFor()
  const search = desk.getByRole('searchbox', { name: '변경 목록 검색' })
  // While an authorized list remains on screen, an earlier request for
  // more rows must never take focus back from someone starting a search.
  await refresh({ additions: true, marks: true }, async () => {
    await desk.getByText(/마지막 조회 .*갱신 중/).waitFor()
    await more.press('Enter')
    await search.fill('r4644')
  })
  await desk.getByText('조회 완료', { exact: true }).waitFor()
  assert(await search.evaluate(node => node === document.activeElement))
  console.info(size, 'Search kept focus after requesting another page during the delayed read')
  await row.waitFor()
  assert.equal(await queue.getByRole('button').count(), 1)
  assert.equal(await row.getAttribute('aria-pressed'), 'true')
  await sameWindow('one match')
  await row.click()
  await title.waitFor()
  // An unqualified invalidation must still remove the old text and all
  // controls before the delayed answer says this record is gone.
  log.changes = log.changes.filter(item => item.seq !== 4644)
  await refresh({ additions: false, marks: true }, async () => {
    await title.waitFor({ state: 'detached' })
    assert(!await desk.evaluate((region, words) => region.textContent.includes(words), sentence))
    assert.equal(await paper.getByRole('button', { name: '기록 링크 복사' }).count(), 0)
    assert.equal(await action.count(), 0)
  })
  await paper.getByText('선택한 기록은 지금 이 범위에서 확인할 수 없습니다.').waitFor()
  assert.equal(writes.length, priorWrites)
  assert.deepEqual(log.faults, [])
  console.info(size, 'Withdrew the selected record and actions before the fresh permission check completed')
}

// Run last in this context. The phone uses the actual preference control.
// On desktop also stress text at twice its size without changing pixels per CSS unit.
export async function checkScaledRead({
  page, origin, desk, size, capture, headline, normalFont, tide, refreshCurrent, rejectCancellation,
}) {
  const phone = size === 'phone'
  const visit = path => page.goto(origin + '/dashboard/#' + path)
  await visit(ROUTE.accountProfile)
  const slider = page.getByTestId('account-appearance').getByRole('slider', { name: '전체 크기' })
  await slider.waitFor()
  const scale = phone ? await slider.evaluate(node => Number(node.max)) : 2
  if (phone) {
    await slider.press('End')
    await resizeDashboard(page, { width: 320, height: 568 })
  }
  await visit(ROUTE.knowledgeMemory)
  const search = desk.getByRole('searchbox', { name: '현재 기억 검색' })
  await search.waitFor()
  if (!phone) await page.evaluate(value => document.documentElement.style.setProperty('--ui-scale', String(value)), scale)
  await page.waitForFunction(value => Number(getComputedStyle(document.documentElement).getPropertyValue('--ui-scale')) === value, scale)
  await search.fill('mist')
  await tide.waitFor()
  await desk.getByRole('heading', { level: 1 }).scrollIntoViewIfNeeded()
  await capture(page, size + '-memory-large-list')
  assert(await desk.evaluate(el => el.scrollWidth <= el.clientWidth))
  const first = await tide.evaluate(button => {
    const row = button.getBoundingClientRect()
    const frame = button.closest('.kn-scroll-body').getBoundingClientRect()
    const list = button.closest('.wl-results').getBoundingClientRect()
    return {
      start: Math.max(frame.top, list.top, 0), end: Math.min(frame.bottom, list.bottom, innerHeight),
      top: row.top, bottom: row.bottom,
      hit: button.contains(document.elementFromPoint(row.left + row.width / 2, row.top + row.height / 2)),
    }
  })
  console.info(size, 'First scaled result', JSON.stringify(first))
  assert(first.hit && first.top >= first.start - 1 && first.bottom <= first.end + 1,
    'Show the entire first search result above the bottom navigation')
  if (phone) {
    for (const button of await desk.locator('.wr-head button').all()) {
      assert(await button.evaluate(el => {
        const { x, y, width, height } = el.getBoundingClientRect()
        const min = parseFloat(getComputedStyle(el).getPropertyValue('--mobile-touch-target-min'))
        return width >= min && height >= min && el.scrollWidth <= el.clientWidth
          && el.contains(document.elementFromPoint(x + width / 2, y + height / 2))
      }), 'Keep the enlarged heading controls readable and reachable')
    }
  }
  const conflict = tide.getByText('충돌', { exact: true })
  assert(await conflict.isVisible())
  const baseline = await desk.locator('.wr-head .wl-live').boundingBox()
  await refreshCurrent(async () => {
    await capture(page, size + '-memory-large-rechecking')
  }, { fail: true })
  await capture(page, size + '-memory-large-failure')
  const warning = await desk.locator('.wr-head .wl-live').boundingBox()
  assert(Math.abs(warning.height - baseline.height) <= 1 && Math.abs(warning.y - baseline.y) <= 1,
    'A wrapped lookup failure must fit in the same header')
  assert.equal(await search.inputValue(), 'mist')
  await tide.click()
  await headline.waitFor()
  const paper = desk.getByRole('region', { name: '기억 본문' })
  const keep = paper.getByRole('button', { name: '나중에 보기' })
  const link = paper.getByRole('link', { name: '이 판의 변경 보기 →' })
  const enlarged = await headline.evaluate(el => parseFloat(getComputedStyle(el).fontSize))
  assert(enlarged >= normalFont * scale - 0.1, 'The selected sentence must follow the requested text scale')
  assert(await paper.evaluate(el => el.scrollWidth <= el.clientWidth))
  assert.equal(await keep.getAttribute('aria-pressed'), 'true')
  assert.equal(await keep.getAttribute('aria-disabled'), 'true')
  await keep.evaluate(el => el.click())
  // The compact view replaces the list with the paper. On desktop the
  // conflict label remains on screen even when the personal mark disappears.
  const watch = await watchPaper(keep, headline, link, phone ? null : conflict)
  await capture(page, size + '-memory-large-reading')
  await refreshCurrent(async () => {
    assert.equal(await keep.getAttribute('aria-disabled'), 'true')
    assert(await headline.isVisible())
  }, { marks: false })
  await paper.getByText(/내 표시를 읽지 못했습니다/).waitFor()
  assert.equal(await keep.getAttribute('aria-pressed'), null)
  assert.equal(await keep.getAttribute('aria-disabled'), 'true')
  await capture(page, size + '-memory-large-review-failed')
  await refreshCurrent(async () => {
    assert.equal(await keep.getAttribute('aria-disabled'), 'true')
  })
  await keep.and(page.locator('[aria-disabled="false"]')).waitFor()
  rejectCancellation()
  await keep.press('Enter')
  await paper.getByText(/판이나 권한이 바뀌었습니다/).waitFor()
  assert.equal(await keep.getAttribute('aria-disabled'), 'true')
  await keep.evaluate(el => el.click())
  await capture(page, size + '-memory-large-stale')
  const result = await watch.evaluate(stop => stop())
  await watch.dispose()
  console.info(size, 'Scaled memory recovery', JSON.stringify({ scale, normalFont, enlarged, header: warning.height, ...result }))
  assert(!result.detached && result.focused && result.hit && result.moved <= 1 && result.clock <= 1)
  await desk.getByRole('button', { name: '다시 읽기', exact: true }).click()
  await paper.getByRole('button', { name: '나중에 보기', pressed: true }).waitFor()
  assert.equal(await keep.getAttribute('aria-disabled'), 'false')
  // Follow a real link through to the very same edition at the enlarged size.
  await link.click()
  await desk.getByRole('link', { name: '← 현재 기억으로' }).waitFor()
  assert.equal(new URL(page.url()).hash, worldMemoryEventHref(44))
  await headline.waitFor()
  await paper.getByRole('button', { name: '나중에 보기', pressed: true }).waitFor()
  await desk.getByRole('link', { name: '← 현재 기억으로' }).click()
  await tide.waitFor()
  assert.equal(await search.inputValue(), 'mist')
  assert(await tide.evaluate(node => node === document.activeElement))
}
