import assert from 'node:assert/strict'
import { ROUTE, WORLD_LIVE_PATH } from '../src/routes/paths.ts'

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
  assert.deepEqual(writes, [])
  console.info(size, 'World access', { visits, catalog, writes, settingsOpenedSeparately: true })
}
