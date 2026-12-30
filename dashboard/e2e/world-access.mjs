import assert from 'node:assert/strict'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { ROUTE, WORLD_LIVE_PATH } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { keeperToolApprovalsData } from '../src/test-support/keeper-tool-approvals.ts'
import { resizeDashboard } from './theme-inspection.mjs'

// Visit both ends of an invitation without issuing one. The same set
// changes while the form is open. Its name and id stay the same.
export async function checkWorldAccess({ page, origin, size, capture }) {
  const on = path => url => url.origin === origin && url.pathname === path
  const visit = path => page.goto(origin + '/dashboard/#' + path)
  const writes = []
  let denied = true
  const beforeAccess = []
  const protectedReads = new Set([
    '/api/v1/auth/permission-sets', '/api/v1/auth/invites', '/api/v1/auth/events',
    '/api/v1/dashboard/world-observer', '/graphql',
  ])
  page.context().on('request', request => {
    const url = new URL(request.url())
    if (denied && protectedReads.has(url.pathname)) beforeAccess.push(url.pathname)
    if ((url.pathname.startsWith('/api/v1/auth/') || url.pathname === '/auth/logout') && request.method() !== 'GET') {
      writes.push([request.method(), url.pathname])
    }
  })
  await page.route(on('/api/v1/auth/whoami'), route => denied
    ? route.fulfill({ status: 403, body: '' })
    : route.continue())
  await page.route(on('/health'), async route => {
    const response = await route.fetch()
    await route.fulfill({ response, json: { ...await response.json(), auth_methods: { github: true } } })
  })
  const member = { read_memory: 'allowed', ask_observer: 'outside_role' }
  const admin = { ...member, ask_observer: 'allowed' }
  const closed = { ...member, read_memory: 'outside_permission_set' }
  const set = 'guest-team'
  const name = '항만 운영팀'
  const start = Date.now()
  let restricted = true
  const catalog = []
  await page.context().route(on('/api/v1/auth/permission-sets'), async route => {
    catalog.push(restricted)
    await route.fulfill({ json: {
      world_access: { admin, member },
      permission_sets: [{
        permission_set_id: set, name, permissions: restricted ? [] : ['CanReadState'],
        scope: { runtimes: [], allowed_effects: [] }, holders: [], open_invitations: 0, open_registrations: 0,
        revocation_pending: false, created_at_ms: start, revised_at_ms: restricted ? start : Date.now(),
        world_access: restricted ? closed : member,
      }],
      member_permissions: ['CanReadState', 'CanAddTask'], effects: ['read_state'],
    } })
  })
  const visits = []
  const describe = async (scope, access, label) => {
    const card = scope.getByTestId('world-access')
    await card.locator('dd').first().and(page.locator('[data-decision="' + access.read_memory + '"]')).waitFor()
    await card.locator('dd').last().and(page.locator('[data-decision="' + access.ask_observer + '"]')).waitFor()
    await card.evaluate(el => el.scrollIntoView({ block: 'center' }))
    assert(await card.evaluate(el => el.scrollWidth <= el.clientWidth && el.getBoundingClientRect().right <= innerWidth))
    visits.push([label, access.read_memory, access.ask_observer])
    await capture(page, size + '-world-access-' + label)
  }
  await visit(WORLD_LIVE_PATH)
  const invites = page.getByTestId('account-invites-tab')
  const gate = page.getByTestId('route-gate-access-denied')
  await gate.waitFor()
  assert.equal(await invites.count(), 0)
  assert.equal(await page.getByTestId('account-signin-gate').count(), 0)
  assert(await gate.evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture(page, size + '-world-access-denied')
  const retry = gate.getByRole('button', { name: '권한 다시 확인' })
  const [refused] = await Promise.all([
    page.waitForResponse(response => on('/api/v1/auth/whoami')(new URL(response.url()))),
    retry.click(),
  ])
  assert.equal(refused.status(), 403)
  await gate.locator('button:enabled').first().waitFor()
  await visit(ROUTE.accountInvites)
  await gate.waitFor()
  assert.deepEqual(beforeAccess, [])
  assert.deepEqual(catalog, [])
  denied = false
  await retry.click()
  await invites.waitFor()
  assert.equal(new URL(page.url()).hash, '#' + ROUTE.accountInvites)
  const chooser = invites.locator('select[name=permission_set_id]')
  await chooser.selectOption(set)
  await describe(invites, closed, 'restricted')
  const [settings] = await Promise.all([
    page.context().waitForEvent('page'),
    invites.getByRole('link', { name: '권한 묶음 관리 (새 탭)' }).click(),
  ])
  try {
    await settings.locator('[data-permission-set-id="' + set + '"]').waitFor({ state: 'attached' })
    assert.equal(new URL(settings.url()).hash, '#' + ROUTE.accountPermissionSets)
    assert(await settings.evaluate(() => window.opener === null))
    assert.equal(await chooser.inputValue(), set)
  } finally {
    await settings.close()
  }
  await invites.locator('select[name=role]').selectOption('admin')
  await describe(invites, admin, 'admin')
  await invites.locator('select[name=role]').selectOption('member')
  assert.equal(await chooser.inputValue(), set)
  restricted = false
  await invites.getByRole('button', { name: '권한 다시 확인' }).click()
  await describe(invites, member, 'revised')
  assert.equal(await chooser.inputValue(), set)
  assert.equal(catalog.at(0), true)
  assert.equal(catalog.at(-1), false)

  await visit(ROUTE.accountAllowlist)
  const allowed = page.getByTestId('account-allowlist-tab')
  await allowed.locator('select[name=permission_set_id]').selectOption(set)
  await describe(allowed, member, 'allowlist')

  await page.route(on('/api/v1/auth/members/example/access'), route => route.fulfill({ json: {
    user_id: 'example', role: 'admin', status: 'active', acts: true, held: [], world_access: admin,
    permissions: [{ name: 'CanReadState', held: true, tools: [] }, { name: 'CanAdmin', held: true, tools: [] }],
    runtimes: [], borrowed_runtimes: [], provider_accounts: [], keepers: [], permission_set: null,
    open_pats: 0, slack_accounts: 0, slack_guests: [], open_invitations: 1, open_registrations: 0, patches: [],
  } }))
  await visit(ROUTE.accountMembers)
  const account = page.locator('[data-member-id="example"]')
  await account.locator('[data-action="toggle-access"]').click()
  await describe(account, admin, 'member')

  // Both pickers must ask the selected server. Hold the new identity
  // check open while making sure no reader inherits the first role.
  const mount = '/other-dock'
  let dockLogin = true
  const probes = []
  const unexpected = []
  const release = Promise.withResolvers()
  await page.route(url => url.origin === origin && url.pathname.startsWith(mount + '/'), async route => {
    const request = route.request()
    const path = new URL(request.url()).pathname.slice(mount.length)
    if (request.method() !== 'GET' || request.headers()['x-masc-csrf-token']) unexpected.push(path)
    switch (path) {
      case '/health/ready': return route.fulfill({ json: { ready: true } })
      case '/health':
        probes.push(path)
        return route.fulfill({ json: { account_mode: 'Multi_account', auth_methods: { github: true } } })
      case '/auth/session':
        probes.push(path)
        if (!dockLogin) return route.fulfill({ status: 401, body: '' })
        return route.fulfill({ json: { user_id: 'other', csrf_token: 'other-only' } })
      case '/api/v1/auth/whoami':
        probes.push(path)
        await release.promise
        return route.fulfill({ status: 403, body: '' })
      default:
        unexpected.push(path)
        return route.fulfill({ status: 403, body: '' })
    }
  })
  await visit(ROUTE.accountProfile)
  const profile = page.getByTestId('account-profile-tab')
  await profile.getByPlaceholder('예: 스테이징 MASC').fill('Dock')
  await profile.getByPlaceholder('/workspace-b').fill(mount)
  await profile.getByRole('button', { name: '작업 공간 추가' }).click()
  const dock = profile.locator('[data-ws-row="dock"]')
  const switcher = page.getByTestId('account-workspace-switcher')
  const address = page.locator('[data-workspace-target="dock"] .mono')
  const checkAddress = async () => {
    await address.scrollIntoViewIfNeeded()
    assert(await address.evaluate(el => {
      const box = el.getBoundingClientRect()
      const hit = document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2)
      return box.right <= innerWidth && el.closest('button').contains(hit)
    }), 'A workspace address must remain readable and clickable')
  }
  await switcher.click()
  await checkAddress()
  await page.keyboard.press('Escape')
  await address.waitFor({ state: 'detached' })
  try {
    await Promise.all([
      page.waitForRequest(request => on(mount + '/api/v1/auth/whoami')(new URL(request.url()))),
      dock.getByRole('button', { name: '전환', exact: true }).click(),
    ])
    await profile.waitFor({ state: 'detached' })
    assert.deepEqual(unexpected, [])
  } finally {
    release.resolve()
  }
  await gate.waitFor()
  assert.deepEqual(new Set(probes), new Set(['/api/v1/auth/whoami', '/auth/session', '/health']))
  await switcher.click()
  const home = page.locator('[data-workspace-target="default"]')
  await home.waitFor()
  await checkAddress()
  assert.equal(await page.locator('.ap-switcher-menu .ap-popover-foot-action').count(), 0)
  await capture(page, size + '-world-access-switch')
  // A previously waiting approval needs to be on screen even when the
  // stream resumes without a single new event to prompt a read.
  const waiting = { approvalId: 'on-return', tool: 'read-tide-table', keeperName: 'dawn',
    toolCallId: 'read-7', askedAt: Math.floor(Date.now() / 1000) - 30 }
  await page.route(on('/graphql'), route => {
    const req = route.request()
    if (graphqlOperation(req.url(), { body: req.postData() }) !== 'KeeperToolApprovalsQuery') return route.fallback()
    return route.fulfill({ json: { data: keeperToolApprovalsData([waiting]) } })
  })
  const instance = observerHeaders['x-masc-sse-instance-id']
  await page.route(on('/api/v1/auth/whoami'), async route => {
    const response = await route.fetch()
    await route.fulfill({ response, headers: {
      ...response.headers(), 'x-masc-sse-instance-id': instance, 'last-event-id': '37',
    } })
  })
  const [stream] = await Promise.all([
    page.waitForResponse(res => on('/api/v1/auth/events')(new URL(res.url()))),
    home.click(),
  ])
  assert.equal(stream.request().headers()['last-event-id'], '37')
  assert.equal(stream.headers()['x-masc-sse-replay'], 'resumed')
  const approval = page.getByTestId('fast-approval-strip').locator('.ap-fast-tool').filter({ hasText: waiting.tool })
  await approval.waitFor()
  await dock.getByRole('button', { name: '전환', exact: true }).waitFor()
  assert.equal(new URL(page.url()).hash, '#' + ROUTE.accountProfile)
  await capture(page, size + '-world-access-return')

  dockLogin = false
  await dock.getByRole('button', { name: '전환', exact: true }).click()
  const login = page.getByTestId('account-signin-gate')
  const again = login.getByRole('button', { name: '로그인 다시 확인' })
  await again.waitFor()
  await approval.waitFor({ state: 'detached' })
  assert.equal(await login.getByTestId('account-oauth-signin-link').count(), 0)
  await switcher.click()
  await address.waitFor()
  assert.equal(await page.getByTestId('switcher-signin-link').count(), 0)
  await page.keyboard.press('Escape')
  await again.click()
  await login.getByRole('alert').waitFor()
  dockLogin = true
  await again.click()
  await gate.waitFor()
  assert.deepEqual(unexpected, [])
  assert.deepEqual(writes, [])
  console.info(size, 'World access', { visits, catalog, probes, writes, resumed: waiting.approvalId, settingsOpenedSeparately: true })
}

// The account control is the way back to text size settings. A button
// can still receive clicks while its initials spill out above and below it.
async function checkAccountMenu({ page, size, capture, on, visit }) {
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
        fits: letters.width > 0 && letters.height > 0 && inside(letters, badge) && inside(badge, box)
          && inside(box, bar) && box.right <= next.getBoundingClientRect().left + 1,
        hit: button.contains(centre),
      }
    })
    console.info(size, 'Account menu', stage, JSON.stringify(geometry))
    assert(geometry.fits && geometry.hit, 'Both initials must fit inside the reachable account button')
    return geometry
  }
  await trigger.press('Enter')
  const profile = menu.getByRole('menuitem', { name: '프로필 · 화면' })
  await profile.click()
  await slider.waitFor()
  const baseline = await measure('default')
  const maximum = await slider.evaluate(node => Number(node.max))
  await slider.press('End')
  if (phone) await resizeDashboard(page, { width: 320, height: 568 })
  await visit(ROUTE.knowledgeMemory)
  const search = page.getByRole('searchbox', { name: '현재 기억 검색' })
  await search.waitFor()
  const scale = phone ? maximum : 2
  async function enlarge() {
    if (!phone) await page.evaluate(value => document.documentElement.style.setProperty('--ui-scale', String(value)), scale)
    await page.waitForFunction(value => Number(getComputedStyle(document.documentElement).getPropertyValue('--ui-scale')) === value, scale)
  }
  await enlarge()
  const enlarged = await measure('enlarged')
  assert(enlarged.font >= baseline.font * scale - 0.1, 'Keep the requested text size')
  await capture(page, size + '-world-access-initials')
  await trigger.press('Enter')
  await profile.waitFor()
  await page.keyboard.press('Escape')
  await menu.waitFor({ state: 'detached' })
  assert(await trigger.evaluate(el => el === document.activeElement))

  // A second fixture session exposes the full name in the menu, even
  // when the label is abbreviated or hidden in the top bar.
  const id = 'WestHarbourNightOperationsCoordinator'
  await page.route(on('/auth/session'), async route => {
    const response = await route.fetch()
    await route.fulfill({ response, json: { ...await response.json(), user_id: id } })
  })
  await page.route(on('/api/v1/auth/whoami'), async route => {
    const response = await route.fetch()
    await route.fulfill({ response, json: { ...await response.json(), principal: { kind: 'human', id } } })
  })
  await page.reload()
  await search.waitFor()
  await enlarge()
  await measure('long-account')
  if (phone) await trigger.tap()
  else await trigger.click()
  await menu.getByText(id, { exact: true }).waitFor()
  assert(await menu.evaluate(el => {
    const box = el.getBoundingClientRect()
    const text = el.querySelector('.ap-switcher-id-name')
    return box.left >= 0 && box.right <= innerWidth && box.bottom <= innerHeight
      && el.scrollWidth <= el.clientWidth && text.scrollWidth <= text.clientWidth
  }), 'Keep the full account name and actions inside the viewport')
  await capture(page, size + '-world-access-account-menu')
  await profile.click()
  await slider.waitFor()
  assert.equal(new URL(page.url()).hash, '#' + ROUTE.accountProfile)
}
