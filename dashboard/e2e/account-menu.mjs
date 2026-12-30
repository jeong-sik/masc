import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { previewAccount } from './theme-fixtures.mjs'
import { resizeDashboard } from './theme-inspection.mjs'

// The account control is the way back to text size settings. A button
// can still receive clicks while its initials spill out above and below it.
export async function checkAccountMenu({ page, origin, size, capture }) {
  const visit = path => page.goto(origin + '/dashboard/#' + path)
  const writes = []
  page.on('request', request => {
    const { pathname } = new URL(request.url())
    if ((pathname.startsWith('/api/v1/auth/') || pathname.startsWith('/auth/')) && request.method() !== 'GET') {
      writes.push([request.method(), pathname])
    }
  })
  const phone = size === 'phone'
  const trigger = page.getByTestId('account-workspace-switcher')
  const menu = page.getByRole('menu', { name: '계정 및 작업 공간' })
  const slider = page.getByTestId('account-appearance').getByRole('slider', { name: '전체 크기' })
  async function measure(stage) {
    const geometry = await trigger.evaluate(async button => {
      await document.fonts.ready
      const avatar = button.querySelector('.ap-switcher-avatar')
      const range = document.createRange()
      range.selectNodeContents(avatar)
      const letters = range.getBoundingClientRect()
      const badge = avatar.getBoundingClientRect()
      const box = button.getBoundingClientRect()
      const header = button.closest('header')
      const bar = header.getBoundingClientRect()
      const next = header.querySelector('nav') ?? header.querySelector('.ap-topbar-right')
      const inside = (a, b) => a.left >= b.left - 1 && a.right <= b.right + 1
        && a.top >= b.top - 1 && a.bottom <= b.bottom + 1
      const centre = document.elementFromPoint(badge.left + badge.width / 2, badge.top + badge.height / 2)
      return {
        font: parseFloat(getComputedStyle(avatar).fontSize), diameter: badge.width, height: box.height,
        fits: avatar.textContent.trim().length === 2 && letters.width > 0 && letters.height > 0
          && inside(letters, badge) && inside(badge, box)
          && inside(box, bar) && box.right <= next.getBoundingClientRect().left + 1,
        hit: button.contains(centre),
      }
    })
    console.info(size, 'Account menu', stage, JSON.stringify(geometry))
    assert(geometry.fits && geometry.hit, 'Both initials must fit inside the reachable account button')
    return geometry
  }
  const search = page.getByRole('searchbox', { name: '현재 기억 검색' })
  await visit(ROUTE.knowledgeMemory)
  await search.waitFor()
  await trigger.press('Enter')
  const profile = menu.getByRole('menuitem', { name: '프로필 · 화면' })
  await profile.click()
  await slider.waitFor()
  const baseline = await measure('default')
  const maximum = await slider.evaluate(node => Number(node.max))
  await slider.press('End')
  if (phone) await resizeDashboard(page, { width: 320, height: 568 })
  await visit(ROUTE.knowledgeMemory)
  await search.waitFor()
  const scale = phone ? maximum : 2
  async function enlarge() {
    if (!phone) await page.evaluate(value => document.documentElement.style.setProperty('--ui-scale', String(value)), scale)
    await page.waitForFunction(value => Number(getComputedStyle(document.documentElement).getPropertyValue('--ui-scale')) === value, scale)
  }
  await enlarge()
  const enlarged = await measure('enlarged')
  assert(enlarged.font >= baseline.font * scale - 0.1, 'Keep the requested text size')
  await capture(page, size + '-world-account-initials')
  await trigger.press('Enter')
  await profile.waitFor()
  await page.keyboard.press('Escape')
  await menu.waitFor({ state: 'detached' })
  assert(await trigger.evaluate(el => el === document.activeElement))

  // A second fixture session exposes the full name in the menu, even
  // when the label is abbreviated or hidden in the top bar.
  const id = 'WestHarbourNightOperationsCoordinator'
  const { session, whoami } = previewAccount(id)
  const on = path => url => url.origin === origin && url.pathname === path
  await page.route(on('/auth/session'), route => route.fulfill({ json: session }))
  await page.route(on('/api/v1/auth/whoami'), route => route.fulfill({ json: whoami }))
  await page.reload()
  await search.waitFor()
  // The page can be ready while the button still shows one '…' for the session check.
  await trigger.locator('.ap-switcher-principal', { hasText: id }).waitFor({ state: 'attached' })
  await enlarge()
  await measure('long-account')
  if (phone) await trigger.tap()
  else await trigger.click()
  await menu.getByText(id, { exact: true }).waitFor()
  assert.equal(await menu.getByText(id).count(), 1, 'The same name and ID must only appear once')
  assert(await menu.evaluate(el => {
    const box = el.getBoundingClientRect()
    const text = el.querySelector('.ap-switcher-id-name')
    return box.left >= 0 && box.right <= innerWidth && box.bottom <= innerHeight
      && el.scrollWidth <= el.clientWidth && text.scrollWidth <= text.clientWidth && text.scrollHeight <= text.clientHeight
  }), 'Keep the full account name and actions inside the viewport')
  await capture(page, size + '-world-account-menu')
  await profile.click()
  await slider.waitFor()
  assert.equal(new URL(page.url()).hash, '#' + ROUTE.accountProfile)
  assert.deepEqual(writes, [])
}
