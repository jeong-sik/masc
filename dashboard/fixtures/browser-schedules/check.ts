import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import { chromium, type Page } from 'playwright'
import { clock, schedules } from './examples'

async function readTabs(page: Page) {
  const panel = page.getByTestId('browser-lane-section')
  await page.getByRole('button', { name: /docs-preview/ }).click()
  await panel.getByRole('button', { name: 'Open Tabs 읽기' }).click()
  const result = panel.getByText('릴리스 체크리스트', { exact: true })
  const before = await result.elementHandle()
  assert.ok(before)
  await page.getByRole('button', { name: /워커 갱신 시험/ }).click()
  await page.getByRole('button', { name: /워커 갱신 시험.*1회/ }).waitFor()
  assert.ok(await before.evaluate(element => element.isConnected))
  await panel.getByRole('button', { name: '탭 상세 보기' }).click()
  const drawer = page.getByRole('dialog')
  await drawer.getByText('https://example.invalid/docs-preview/2').waitFor()
  await page.keyboard.press('Escape')
  await drawer.waitFor({ state: 'hidden' })
}

async function changeSchedules(page: Page) {
  const detail = page.locator('.wk-schedule-detail')
  const select = (title: string) => page.locator('.wk-schedule-row').filter({ hasText: title }).click()
  const submit = async () => {
    const form = page.locator('.wk-schedule-form')
    await form.locator('button[type=submit]').click()
    await form.waitFor({ state: 'detached' })
  }
  await page.getByRole('link', { name: 'Work · 예약' }).click()
  await select('릴리스 체크리스트 점검')
  await detail.getByRole('button', { name: '수정' }).click()
  await page.locator('#schedule-title').fill('제목만 변경')
  await submit()
  await detail.getByText('제목만 변경', { exact: true }).first().waitFor()
  await detail.getByText('매일 11:30:00 Asia/Seoul', { exact: true }).first().waitFor()
  const previousEdit = page.url()

  // The edited instance only exists until reload. Its address must not
  // select the initial record as if it were still the edited version.
  await page.reload()
  await detail.waitFor()
  assert.equal(await page.getByText('제목만 변경').count(), 0)
  assert.equal(new URL(page.url()).hash, '#/work/schedules')

  await select('릴리스 체크리스트 점검')
  await detail.getByRole('button', { name: '수정' }).click()
  await page.locator('#schedule-title').fill('두 번째 편집')
  await page.locator('.wk-schedule-timing-toggle input').check()
  await page.locator('#schedule-clock').fill('11:30:15')
  await page.locator('#schedule-zone').fill('UTC')
  await submit()
  await detail.getByText('매일 11:30:15 UTC', { exact: true }).first().waitFor()
  assert.notEqual(page.url(), previousEdit)

  await page.getByRole('button', { name: /새 예약/ }).click()
  await page.locator('#schedule-keeper').fill('review')
  await page.locator('#schedule-title').fill('아침 회의')
  await page.locator('textarea[name=message]').fill('회의 자료를 확인하세요.')
  const tomorrow = await page.evaluate(() => {
    const day = new Date()
    day.setDate(day.getDate() + 1)
    return day.toLocaleDateString('sv-SE')
  })
  await page.locator('#schedule-due').fill(tomorrow + 'T07:30')
  await submit()
  await detail.getByText('아침 회의', { exact: true }).first().waitFor()
  assert.match(await page.locator('.wk-schedule-row').first().innerText(), /아침 회의/)

  await detail.getByRole('button', { name: '예약 취소' }).click()
  await page.getByLabel('취소 이유').fill('일정 변경')
  await submit()
  await page.getByRole('button', { name: '전체 이력', exact: true }).click()
  await select('아침 회의')
  await detail.getByText('일정 변경', { exact: true }).waitFor()
}

async function checkReadOnly(page: Page, output: string) {
  await page.goto('about:blank')
  await page.setContent('<iframe sandbox="" title="preview" style="width:100%;height:90vh"></iframe>')
  await page.locator('iframe').evaluate((frame: HTMLIFrameElement, source) => {
    frame.srcdoc = source
  }, await readFile(output, 'utf8'))
  const viewer = page.frameLocator('iframe')
  await viewer.locator('summary').filter({ hasText: 'docs-preview' }).click()
  await viewer.getByText('릴리스 체크리스트', { exact: true }).waitFor()
  for (const [keeper, title, hour, minute, state] of schedules) {
    const item = viewer.locator('details').filter({ hasText: title })
    const summary = item.locator('summary')
    const scheduled = state !== 'cancelled'
    const time = clock(hour, minute)
    assert.equal((await summary.innerText()).includes(time), scheduled)
    await summary.click()
    const detail = item.locator('p')
    await detail.waitFor()
    const text = await detail.innerText()
    assert.ok(text.includes(keeper))
    assert.equal(text.includes(time), scheduled)
    assert.equal(await detail.locator('time').count(), scheduled ? 1 : 0)
  }
}

export async function checkPreview(output: string) {
  const browser = await chromium.launch()
  const url = pathToFileURL(output).href
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, timezoneId: 'Asia/Seoul' })
    const errors: string[] = []
    page.on('pageerror', error => errors.push(error.message))
    await page.route(/^https?:/, route => {
      errors.push('Unexpected request: ' + route.request().url())
      return route.abort()
    })
    await page.goto(url)
    await readTabs(page)
    await changeSchedules(page)
    await page.setViewportSize({ width: 390, height: 844 })
    await page.getByRole('link', { name: 'Lanes · Add-ons' }).click()
    await readTabs(page)
    await page.getByRole('button', { name: '목록', exact: true }).click()
    await page.getByRole('button', { name: /docs-preview/ }).click()
    await page.getByTestId('browser-lane-section').getByText('릴리스 체크리스트').waitFor()
    await checkReadOnly(page, output)
    assert.deepEqual(errors, [])
  } finally {
    await browser.close()
  }
}
