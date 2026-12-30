import assert from 'node:assert/strict'
import { THEME_PRESETS } from '../src/lib/appearance-names.ts'
import { keeperPath } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { resizeDashboard, waitForColours } from './theme-inspection.mjs'
import { contrastOn } from './theme-legibility.mjs'

const keeper = 'dawn'

function service(provider, provider_label, accounts = [], rest = {}) {
  const held = accounts.find(account => account.account === 'default')
  return {
    provider, provider_label, accounts, attached: held !== undefined, enabled: true,
    tools: Array.from({ length: held?.tool_count ?? 0 }, (_, i) => `${provider}_tool_${i + 1}`),
    several_accounts: true, login_kept_here: true, apps: [], shared_logins: [], ...rest,
  }
}

const account = (name, tool_count, rest = {}) => ({ account: name, tool_count, discovered_at: 1, ...rest })

const providers = [
  service('github', 'GitHub', [account('default', 43)], { login_kept_here: false, gh_hostname: 'github.com' }),
  service('googlecalendar', 'Google Calendar', [account('default', 9), account('work', 9, { login_ended_at: 1 })]),
  service('googledocs', 'Google Docs', [account('default', 6)], { enabled: false }),
  service('linear', 'Linear', [account('default', 38)]),
  service('slack', 'Slack', [account('default', 12)], { mcp_url: 'https://mcp.slack.com/mcp' }),
  ...Object.entries({
    documents: { notion: 'Notion', airtable: 'Airtable', dropbox: 'Dropbox', gitbook: 'GitBook' },
    planning: { atlassian: 'Atlassian', asana: 'Asana', todoist: 'Todoist' },
    design: { figma: 'Figma', canva: 'Canva', miro: 'Miro' },
    development: { vercel: 'Vercel', cloudflare: 'Cloudflare', postman: 'Postman' },
    monitoring: { sentry: 'Sentry', datadog: 'Datadog', grafana: 'Grafana', pagerduty: 'PagerDuty' },
    customers: { hubspot: 'HubSpot', zendesk: 'Zendesk', customerio: 'Customer.io' },
    payments: { stripe: 'Stripe', paypal: 'PayPal' },
  }).flatMap(([category, services]) =>
    Object.entries(services).map(([id, label]) => service(id, label, [], { category }))),
  service('own', 'Our own service'),
]

const profile = (slack_user_id, display_name, real_name, handle, rest = {}) =>
  ({ slack_user_id, team_id: 'T0EXAMPLE', display_name, real_name, handle, bot: false, ...rest })

/** What the messenger and secret screens of the same Keeper read. */
const otherReads = {
  [`/api/v1/keepers/${keeper}/webhooks`]: { keeper, complete: true, connections: [] },
  [`/api/v1/keepers/${keeper}/composite`]: { secret_projection: { error: null, saved_env: [] } },
  '/api/v1/auth/keepers/slack-guests': {
    owner: { state: 'active', team_id: 'T0EXAMPLE', slack_user_id: 'U0OWNER' },
    grants: [
      { grant_id: 'guest-1', team_id: 'T0EXAMPLE', slack_user_id: 'U0GUEST0001', display_name: '김손님', let_in_at_ms: 1_798_000_000_000, revocation_pending: false },
      { grant_id: 'guest-2', team_id: 'T0PARTNER01', slack_user_id: 'U0GUEST0002', display_name: null, let_in_at_ms: 1_798_100_000_000, revocation_pending: false },
    ],
    invitations: [],
    guest_path: {
      state: 'open', patch_id: 'guests', asks: [], reviewed: true,
      mention_list: { channels: [{ id: 'C0EXAMPLE', name: 'dawn-help' }], members: ['U0MEMBER', 'U0ROBOT'] },
    },
  },
  '/api/v1/auth/keepers/slack-profiles': {
    profiles: [
      profile('U0OWNER', 'mina', '이주인', 'mina.lee'),
      profile('U0GUEST0001', '김손님', '김손님', 'guest.kim'),
      profile('U0GUEST0002', 'sam', 'Sam Partner', 'sam', { team_id: 'T0PARTNER01' }),
      profile('U0ROBOT', 'release-bot', 'Release Bot', 'release_bot', { bot: true }),
    ],
  },
}

/** The marks beside the Keeper's name in the roster. Of all services the first two have the colours closest to a
    light and to a dark row. */
const marked = [
  { providerId: 'algolia', providerLabel: 'Algolia', state: 'ON', detail: null },
  { providerId: 'braze', providerLabel: 'Braze', state: 'ON', detail: null },
  { providerId: 'gmail', providerLabel: 'Gmail', state: 'UNREADABLE', detail: 'switch list: not json' },
]
const rosterReads = {
  KeeperIdentityConnectionsQuery: ({ keepers }) => ({ keeperIdentityConnections: keepers.map(name =>
    ({ keeper: name, connections: name === keeper ? marked : [] })) }),
  KeeperChannelBindingsQuery: () => ({ gateConnectors: [{
    connectorId: 'slack', displayName: 'Slack', connection: 'CONNECTED', bindings: null,
    gateway: { slackApps: { apps: [{ keeperName: keeper, phase: 'OPEN', connected: true }], folderError: null } },
  }] }),
}

/** Every theme leaves the coloured marks readable on the picked row, where they stand out least. */
async function checkMarks(page, size, capture, choose) {
  const row = page.locator(`.kp-roster-row[data-keeper="${keeper}"][data-selected=true]`)
  const mark = provider => `.kp-identity-mark[data-provider="${provider}"]`
  const rings = await row.locator('.kp-identity-mark').evaluateAll(marks => marks.map(node => getComputedStyle(node).outlineStyle))
  assert.deepEqual(rings, ['none', 'none', 'solid'], 'Only the mark that warns has a ring')
  for (const theme of THEME_PRESETS) {
    await choose(theme)
    // The list that has the focus tints its picked row the most.
    await row.focus()
    await waitForColours(row)
    for (const { providerId } of marked) {
      const { opaque, ratio } = await contrastOn(row, { selector: mark(providerId) + ' .identity-mark', property: 'color' })
      assert(opaque, 'The picked row has its own fill in ' + theme)
      assert(ratio >= 3, `${providerId} has contrast ${ratio} in ${theme}`)
    }
    await capture(page, `${size}-keeper-marks-${theme}`)
  }
}

/** What a pane or a row cuts off sideways, and the names that end in an ellipsis are not that. */
const cutOff = pane => pane.evaluate(node => [node, ...node.querySelectorAll('button, a, summary, h4, p, li')]
  .filter(el => el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).display !== 'inline')
  .map(el => el.className || el.tagName))

/** Who may talk to the Keeper in Slack: one line each on a desktop, and nothing cut off on a phone. */
async function checkSlackPeople(page, phone) {
  const card = page.locator('.sg-guests')
  await card.getByText('@guest.kim').waitFor()
  const review = card.locator('a[href="#' + keeperPath(keeper, 'memory') + '"]')
  await review.waitFor()
  assert.equal(await review.getAttribute('target'), '_blank')
  const people = card.locator('.sg-who')
  assert.deepEqual(await cutOff(card), [])
  if (phone) return
  const lines = await people.evaluateAll(all => all.map(who => {
    const middles = [...who.children].map(part => part.getBoundingClientRect()).map(box => box.top + box.height / 2)
    return Math.max(...middles) - Math.min(...middles)
  }))
  assert(lines.every(spread => spread < 6), 'Each person takes one line: ' + lines)
}

/** The services of a Keeper: a list beside the one that is picked, each scrolling in the window's own height. */
export async function checkKeeperServices({ page, origin, size, capture, choose }) {
  const phone = size === 'phone'
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/oauth/attached-tools',
    route => route.fulfill({ json: { keeper, providers } }))
  for (const [path, json] of Object.entries(otherReads)) {
    await page.route(url => url.origin === origin && url.pathname === path, route => route.fulfill({ json }))
  }
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    const query = parseGraphqlRequest(request.url(), { body: request.postData() })
    const read = rosterReads[query?.op]
    return read ? route.fulfill({ json: { data: read(query.vars) } }) : route.fallback()
  })
  await page.goto(`${origin}/dashboard/#${keeperPath(keeper, 'config')}?section=services`)
  const list = page.getByRole('region', { name: '서비스 목록' })
  const detail = page.getByRole('region', { name: '서비스 설정' })
  const linear = list.getByRole('button', { name: /^Linear/ })
  await linear.waitFor()
  await capture(page, size + '-keeper-services')
  // The one that needs a person is open beside the list, and a phone starts with the list.
  assert.equal(await detail.isVisible(), !phone)
  assert.deepEqual(await cutOff(list), [])
  const rows = await list.locator('[data-standing]').evaluateAll(all => all.map(row => row.getBoundingClientRect().height))
  assert.equal(rows.length, 5)
  if (!phone) {
    assert(rows.every(height => height <= 34), 'Each service takes one line: ' + rows)
    assert.deepEqual(await list.locator('.ap-service-name').evaluateAll(names =>
      names.filter(name => name.scrollWidth > name.clientWidth).map(name => name.textContent)), [], 'Names are read in full')
    const bottom = await detail.evaluate(node => node.getBoundingClientRect().bottom)
    assert(bottom <= page.viewportSize().height, 'The panes end inside the window')
    await detail.getByRole('group', { name: 'Google Calendar' }).waitFor()
  }

  await linear.click()
  await detail.getByRole('group', { name: 'Linear' }).waitFor()
  await detail.getByText('도구 38개 이름 보기').click()
  await detail.getByText('linear_tool_38', { exact: true }).scrollIntoViewIfNeeded()
  assert.deepEqual(await cutOff(detail), [])
  await capture(page, size + '-keeper-service-tools')
  if (phone) await page.getByRole('button', { name: '서비스 목록', exact: true }).click()

  await list.getByRole('button', { name: /서비스 추가/ }).click()
  const offered = detail.getByRole('list', { name: '추가할 서비스' })
  await offered.getByRole('list', { name: '문서 · 파일', exact: true }).getByRole('button', { name: 'Notion' }).waitFor()
  assert.deepEqual(await cutOff(detail), [])
  assert.equal(await detail.getByRole('searchbox').evaluate(input => input === document.activeElement), !phone,
    'A phone does not raise its keyboard over the services')
  await capture(page, size + '-keeper-service-add')
  await offered.getByRole('button', { name: 'Notion' }).click()
  await detail.getByRole('button', { name: 'Notion 앱 설정' }).click()
  await detail.getByRole('form', { name: 'Notion 앱 설정' }).waitFor()
  assert.deepEqual(await cutOff(detail), [])
  await capture(page, size + '-keeper-service-app')

  for (const section of ['connections', 'secrets']) {
    await page.getByTestId(`keeper-l2-${section}`).filter({ visible: true }).click()
    await page.locator('.kp-config-connections:not(.kp-services) .kp-card').first().waitFor()
    if (section === 'connections') {
      await checkSlackPeople(page, phone)
      await page.locator('.sg-guests [data-action="take-code"]').scrollIntoViewIfNeeded()
    }
    await capture(page, `${size}-keeper-${section}`)
  }
  // A change that the server refuses is told over the list too, where the service is out of sight on a phone.
  await page.route(url => url.origin === origin && url.pathname === `/api/v1/keepers/${keeper}/identity-switch`,
    route => route.fulfill({ status: 400, json: { error: { message: 'Linear is busy' } } }))
  await page.getByTestId('keeper-l2-services').filter({ visible: true }).click()
  // The one that was looked at last is still open, and on a phone its list comes first.
  if (phone) await linear.waitFor()
  else await detail.getByRole('group', { name: 'Notion' }).waitFor()
  await linear.click()
  if (phone) {
    const { height } = await detail.getByRole('switch', { name: 'Linear 사용' }).boundingBox()
    assert(height >= 44, 'The switch is as tall as a thumb: ' + height)
  }
  await detail.getByRole('switch', { name: 'Linear 사용' }).click()
  if (phone) await page.getByRole('button', { name: '서비스 목록', exact: true }).click()
  await list.waitFor()
  await page.getByRole('alert').filter({ hasText: 'Linear is busy' }).waitFor()
  await capture(page, size + '-keeper-services-refused')
  if (phone) return
  await checkMarks(page, size, capture, choose)
  // A smaller window, where the list and the service may take turns.
  await resizeDashboard(page, { width: 1180, height: 760 })
  await page.evaluate(path => { location.hash = path }, `${keeperPath(keeper, 'config')}?section=oauth&provider=github`)
  await detail.getByRole('group', { name: 'GitHub' }).waitFor()
  assert.deepEqual(await cutOff(detail), [])
  await capture(page, size + '-keeper-services-small-window')
}
