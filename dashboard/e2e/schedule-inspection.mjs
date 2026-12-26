import assert from 'node:assert/strict'

// The fixture is shared by the two viewports. Edit distinct schedules,
// leaving the other viewport's starting row intact.
export async function inspectSchedule(page, mobile, capture) {
  const title = mobile ? '문서 변경 사항 검토' : '릴리스 체크리스트 점검'
  const row = page.locator('.wk-schedule-row').filter({ hasText: title })
  const edit = page.locator('.wk-schedule-detail').getByRole('button', { name: '수정', exact: true })
  const form = page.locator('.wk-schedule-form')
  const zone = form.getByLabel('시간대', { exact: true })
  const date = form.getByLabel('시작 날짜', { exact: true })
  const clock = form.locator('input[type=time]')
  const region = 'America/New_York'
  // New York skips 02:30 on the second Sunday in March. Set the first
  // day to Saturday and check both instants from a Seoul browser.
  const year = new Date().getUTCFullYear() + 1
  const sunday = 8 + (7 - new Date(Date.UTC(year, 2, 8)).getUTCDay()) % 7
  const saturday = new Date(Date.UTC(year, 2, sunday - 1, 7, 30)).toISOString()
  const monday = new Date(Date.UTC(year, 2, sunday + 1, 6, 30)).toISOString()
  const start = saturday.slice(0, 10)
  const preview = () => form.locator('.wk-when-next time').evaluateAll(
    times => times.slice(0, 2).map(time => time.dateTime))

  await row.click()
  await edit.click()
  await zone.selectOption(region)
  await clock.fill('02:30')
  const toggle = form.getByRole('button', { name: '시작 날짜', exact: true })
  if (await toggle.getAttribute('aria-pressed') === 'false') await toggle.click()
  await date.fill(start)
  await date.blur()
  await zone.scrollIntoViewIfNeeded()
  assert(await zone.evaluate(el => {
    const box = el.getBoundingClientRect()
    return box.left >= 0 && box.right <= window.innerWidth &&
      document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2) === el
  }), 'The time zone selector must be reachable')
  assert.deepEqual(await preview(), [saturday, monday])
  await capture()

  const response = page.waitForResponse(r => new URL(r.url()).pathname === '/api/v1/tools/masc_schedule_update')
  await form.locator('button[type=submit]').click()
  const saved = await response
  const body = saved.request().postDataJSON()
  assert.equal(saved.status(), 200)
  assert.equal(body.recurrence_timezone, region)
  assert.equal(body.recurrence_start_date, start)
  assert.equal(body.due_at_iso, undefined)
  await form.waitFor({ state: 'detached' })
  await edit.click()
  assert.equal(await zone.inputValue(), region)
  assert.equal(await date.inputValue(), start)
  assert.deepEqual(await preview(), [saturday, monday])
  await form.getByRole('button', { name: '닫기', exact: true }).click()
  await form.waitFor({ state: 'detached' })
}
