import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { spaces } from '../fixtures/browser-schedules/examples.ts'
import { PICTURE_THEMES } from '../src/lib/appearance-names.ts'
import { entityPath, patchbayPath, ROUTE } from '../src/routes/paths.ts'
import { ROUTE_MANIFEST } from '../src/routes/router.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { laneAddonDeclarationRelayData, laneAddonDeclarationSourcePath } from '../src/test-support/lane-addons-graphql.ts'
import { boardSearch, missingPortraits, reviewedSubmission, searchTerm } from './theme-fixtures.mjs'
import { waitForColours } from './theme-inspection.mjs'
import { checkDefaultCard } from './theme-chooser.mjs'
import { documentId, documentReaderUrl } from './theme-route-fixtures.mjs'
import { checkLegibility } from './theme-legibility.mjs'
import { checkKeeperLimits } from './theme-keeper-limits.mjs'
import { checkSkillEditor } from './theme-skill-editor.mjs'

// Wait inside the workspace for its own data, a filter, or an action. The
// navigation and the address both change before the previous view unmounts.
const targets = {
  [ROUTE.lanes]: '[data-testid=lanes-spotlight-card-dawn]',
  [ROUTE.lanesAddons]: '[data-testid=runtime-addons-tab] .la-views',
  [ROUTE.lanesCourse]: '[data-testid=course-start]',
  [ROUTE.workGoals]: '[data-testid=goals-phase-filter]',
  [ROUTE.workTasks]: 'select[data-testid=tasks-status-filter]',
  [ROUTE.workSchedules]: '.wk-schedule-row',
  [ROUTE.workInbox]: 'input[data-testid=inbox-search]',
  [ROUTE.workCandle]: '[data-testid=candle-diagnostics-disclosure] summary',
  [ROUTE.keepers]: '.kp-roster-row[data-keeper=dawn]',
  [ROUTE.knowledgeBoard]: '.kn-board-filter-bar input[type=search]',
  [ROUTE.knowledgeWiki]: '.kn-wiki-filters summary',
  [ROUTE.knowledgeArtifacts]: '.kn-filter-bar input[type="search"][data-shortcut-search="true"]',
  [ROUTE.knowledgeMemory]: '.wr-root input[type=search]',
  [ROUTE.knowledgeConstitution]: '.cb-controls button[aria-pressed=true]',
  [ROUTE.knowledgeSkills]: '[data-testid=knowledge-skills-tab] button[data-skill-key]',
  [ROUTE.pulse]: '.pulse-kpi-value[data-absent=false]',
  [ROUTE.runtimeQuotas]: '[data-testid=quotas-view-now] [data-testid=quotas-overview]',
  [ROUTE.runtimeQuotasLimits]: '[data-testid=quotas-view-limits] [data-testid=quotas-overview]',
  [ROUTE.runtimeUsage]: '[data-testid=runtime-usage-tab] [data-testid=usage-keepers]',
  [ROUTE.jobRuns]: '[data-testid=job-runs-tab] button[role=radio][aria-checked=true]',
  [ROUTE.runtimeTools]: '[data-testid=runtime-tools-tab] .ap-viewseg button.on',
  // The empty fleet can render before the independent worker preflight has resolved.
  [ROUTE.infraSandboxes]: '[data-testid=infra-sandboxes-tab]:has(.fc-console [role=group]) [data-testid=sandboxes-none]',
  [ROUTE.infraDisk]: '[data-testid=infra-disk-tab] [data-testid=host-storage-status-badge]',
  [ROUTE.infraLogs]: '[data-testid=infra-logs-tab] .ap-viewseg button.on',
  [ROUTE.models]: '[data-testid=models-order][data-order=main]',
  [ROUTE.settings]: '[data-testid=settings-workspace][data-front=true] input.set-search',
  [ROUTE.settingsConnectors]: '[data-testid=settings-connectors-panel] button[data-connector-tab][aria-selected=true]',
  [ROUTE.settingsRepositories]: '[data-testid=settings-repositories] .rp-field input[required]',
  [ROUTE.settingsPrompts]: '[data-testid=settings-prompts] .pr-filters input',
  [ROUTE.settingsPresets]: '[data-testid=settings-presets] input[data-testid=preset-filter-input]',
  [ROUTE.sharedStorage]: '[data-testid=storage-places] .storage-places',
  [ROUTE.accountProfile]: '[data-testid=account-sessions-panel] [data-session-id=example-browser]',
  [ROUTE.accountPats]: '[data-testid=account-pats-tab] [data-pat-id=example-pat]',
  [ROUTE.accountProviders]: '[data-testid=personal-provider-accounts-section] .ap-card-head',
  [ROUTE.accountSlack]: '[data-testid=account-slack-tab] [data-testid=slack-link-empty]',
  [ROUTE.accountMembers]: '[data-testid=account-members-tab] [data-member-id=example]',
  [ROUTE.accountCredentials]: '[data-testid=account-credentials-tab] [data-session-id=example-browser]',
  [ROUTE.accountPermissionSets]: '[data-testid=permission-set-form] input[data-field=permission-set-name]',
  [ROUTE.accountInvites]: '[data-testid=account-invites-tab] [data-invite-id=example-invite]',
  [ROUTE.accountAllowlist]: '[data-testid=account-allowlist-tab] [data-allowlist-id=example-registration]',
  [ROUTE.accountChanges]: '[data-testid=account-changes-head]',
}

const wait = { timeout: 10_000 }

// The empty pane and the loading notice both disappear when the first post arrives.
export const boardArticleSelector = '.kn-detail-pad > article'

async function searchBoard(main, input, result) {
  const rows = main.locator('button.kn-board-row')
  const match = rows.filter({ hasText: boardSearch.match.title })
  const other = rows.filter({ hasText: boardSearch.other.title })
  const article = main.locator(boardArticleSelector).filter({ hasText: boardSearch.match.body })
  await match.waitFor(wait)
  await other.waitFor(wait)
  // On a phone the list covers the detail until the reader taps the row.
  await article.waitFor({ ...wait, state: 'attached' })
  result.board = { before: await rows.count() }
  await input.fill(searchTerm, wait)
  await other.waitFor({ ...wait, state: 'detached' })
  await match.waitFor(wait)
  result.board.after = await rows.count()
  assert.equal(result.board.after, 1)
  return {
    async checkSelection() {
      assert.equal(await rows.count(), result.board.after)
      assert.equal(await match.getAttribute('data-selected', wait), 'true')
      assert.equal(await article.count(), 1, 'Keep the selected article while changing the theme')
    },
    async checkDestination(capture) {
      const picker = main.getByLabel('Hearth', { exact: true })
      await picker.selectOption(boardSearch.match.hearth, wait)
      await match.waitFor(wait)
      await main.getByRole('button', { name: /새 글/ }).click(wait)
      const form = main.getByRole('form', { name: '새 게시글 작성' })
      const destination = form.getByLabel('게시 위치')
      const title = form.getByPlaceholder('제목', { exact: true })
      assert.equal(await destination.inputValue(wait), boardSearch.match.hearth)
      await title.fill('오늘 산책길에 본 별자리', wait)
      await form.locator('textarea.kn-textarea').fill('동쪽 언덕에서 별 세 개가 나란히 보였습니다.', wait)
      await picker.selectOption(boardSearch.other.hearth, wait)
      await match.waitFor({ ...wait, state: 'detached' })
      assert.equal(await destination.inputValue(wait), boardSearch.match.hearth)
      const move = form.getByRole('button', { name: 'walks에 게시하도록 변경' })
      await move.scrollIntoViewIfNeeded(wait)
      await capture()
      assert.ok(await form.evaluate(node => node.scrollWidth <= node.clientWidth))
      await move.click(wait)
      assert.equal(await destination.inputValue(wait), boardSearch.other.hearth)
      assert.equal(await title.inputValue(wait), '오늘 산책길에 본 별자리')
      await form.getByRole('button', { name: '취소', exact: true }).click(wait)
      await picker.selectOption('', wait)
      await match.waitFor(wait)
    },
    async openDetail() {
      await match.click(wait)
      await article.waitFor(wait)
      const detail = main.locator('.kn-detail-pad').filter({ hasText: boardSearch.match.body })
      const readCredits = async selector => {
        const total = detail.locator(selector)
        await total.waitFor(wait)
        return total.evaluate(el => ({ value: el.value, clipped: el.scrollWidth > el.clientWidth }))
      }
      assert.deepEqual(await readCredits('.kn-section-head data'), { value: String(boardSearch.credits.post), clipped: false })
      assert.deepEqual(await readCredits('.kn-comment data'), { value: String(boardSearch.credits.comment), clipped: false })
      result.board.detail = await article.evaluate(el => ({
        width: el.getBoundingClientRect().width,
        overflow: el.scrollWidth - el.clientWidth,
      }))
      assert.ok(result.board.detail.width > 0)
      assert.equal(result.board.detail.overflow, 0)
    },
  }
}

async function readBrowserTabs(page, main) {
  // Choose a worker other than the first one the wide rack initially displays.
  const index = 1
  const client = 'client-' + index
  const worker = main.locator('[data-testid=addon-rack] button[data-instance-id="worker-' + client + '"]')
  await worker.click(wait)
  const installed = main.getByTestId('addon-impact')
  await installed.locator('.la-changes[data-mode=installed]').waitFor(wait)
  assert.equal(await installed.locator('h3 bdi').textContent(), 'worker-' + client)
  const browser = main.locator('article[data-client-id="' + client + '"]')
  const [response] = await Promise.all([
    page.waitForResponse(reply => new URL(reply.url()).pathname === '/api/v1/dashboard/browser-lane/read'
      && reply.request().method() === 'POST', wait),
    browser.locator('button.btn-primary').click(wait),
  ])
  assert.equal(response.status(), 200)
  assert.equal(response.request().postDataJSON().clientId, client)
  const { data } = await response.json()
  assert.equal(data.clientId, client)
  assert.equal(data.browserSpace.name, spaces[index][0])
  assert.deepEqual(data.tabs.map(tab => tab.title), spaces[index][1])
  const rows = browser.locator('ul.addon-browser-tabs > li[title]:visible')
  await rows.first().waitFor(wait)
  return async () => {
    const actual = await rows.evaluateAll(items => items.map(item => ({
      url: item.title, active: item.querySelector('strong') !== null,
      title: Array.from(item.childNodes).filter(node => node.nodeType === Node.TEXT_NODE)
        .map(node => node.textContent).join('').trim(),
    })))
    const expected = data.tabs.map(({ url, title, active }) => ({ url, title, active }))
    assert.deepEqual(actual, expected, 'Preserve the tabs read from the selected worker')
  }
}

// Starting every route in picker order only tests neighbouring pictures.
// Walk out from a different tile on each route by 0, +1, -1, +2, -2, ...
// Each directed gap occurs once for an even set. For an odd set the
// reversed walks supply the missing gaps. Keep extra routes in picker order.
function pictureOrder(index) {
  const count = PICTURE_THEMES.length
  const walks = count % 2 === 0 ? count : 2 * count
  if (index >= walks) return PICTURE_THEMES
  const order = PICTURE_THEMES.map((_, step) => {
    const offset = step % 2 === 0 ? -step / 2 : (step + 1) / 2
    return PICTURE_THEMES[(index + count + offset) % count]
  })
  return index < count ? order : order.reverse()
}

// Count only choices actually observed on a complete visit, including
// the card restored at the end. A planned order alone proves no switch.
function checkTransitions(results, size) {
  const presets = ['dark', ...PICTURE_THEMES]
  const observed = new Map(presets.map(id => [id, new Set()]))
  for (const result of results) {
    if (!result.returned) continue
    let previous = result.initial
    for (const { selected } of Object.values(result.themes)) {
      observed.get(previous).add(selected)
      previous = selected
    }
    observed.get(previous).add(result.returned.preset)
  }
  let distinct = 0
  for (const [id, next] of observed) {
    assert.deepEqual(next, new Set(presets.filter(other => other !== id)), 'Transitions from ' + id)
    distinct += next.size
  }
  console.info(size, 'distinct directed theme transitions', distinct)
}

// A locator resolves again after every change. Hold the original element
// so that replacing an editor and copying just its text cannot pass.
async function visitPictures(target, result, order, visit) {
  const original = await target.elementHandle(wait)
  try {
    result.initial = await original.evaluate(el => el.ownerDocument.documentElement.dataset.themePreset)
    assert.equal(result.initial, 'dark')
    for (const id of order) {
      result.current = id
      await visit(id, original)
    }
    delete result.current
  } finally {
    await original.dispose()
  }
}

// Use the real foreground and fill of the mounted content. A root attribute
// and an inherited custom property alone cannot distinguish an unstyled page.
async function measure(target, original) {
  await target.evaluate(element => element.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' }),
    undefined, wait)
  await waitForColours(target)
  return target.evaluate((element, first) => {
    const rect = element.getBoundingClientRect()
    const left = Math.max(0, rect.left)
    const top = Math.max(0, rect.top)
    const right = Math.min(innerWidth, rect.right)
    const bottom = Math.min(innerHeight, rect.bottom)
    const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2)
    const root = document.documentElement
    const theme = getComputedStyle(root)
    const style = getComputedStyle(element)
    const token = name => style.getPropertyValue(name).trim()
    const foreground = token('--fg-1')
    const parent = getComputedStyle(element.parentElement)
    return {
      selected: root.dataset.dashboardLook,
      retained: element === first,
      visible: left < right && top < bottom && element.contains(hit),
      hit: hit && [hit.tagName, ...hit.classList].join('.'),
      inherits: foreground !== '' && foreground === theme.getPropertyValue('--fg-1').trim(),
      colours: { text: style.color, fill: style.backgroundColor, parentText: parent.color, parentFill: parent.backgroundColor },
      texture: style.backgroundImage !== 'none',
      shadow: style.boxShadow !== 'none',
      chassis: token('--pb-chassis-bg') === token('--bg-0'),
    }
  }, original, wait)
}

async function copyDocumentLink(page, main, screenshot) {
  const copy = main.getByTestId('artifact-share-copy')
  await copy.waitFor(wait)
  // Keep the host clipboard untouched when the gallery also runs on a laptop.
  const clipboard = await page.evaluateHandle(() => {
    const held = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
    const writes = []
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { async writeText(text) { writes.push(text) } },
    })
    return {
      writes,
      restore() {
        if (held) Object.defineProperty(navigator, 'clipboard', held)
        else Reflect.deleteProperty(navigator, 'clipboard')
      },
    }
  })
  try {
    await copy.click(wait)
    assert.deepEqual(await clipboard.evaluate(probe => probe.writes), [documentReaderUrl])
    await screenshot('-share')
  } finally {
    await clipboard.evaluate(probe => probe.restore())
    await clipboard.dispose()
  }
}

async function readDocument(page, main) {
  const iframe = main.locator('.kn-artifact-frame')
  await iframe.waitFor(wait)
  assert.equal(await iframe.getAttribute('sandbox'), '')
  const card = iframe.contentFrame().locator('.masc-card')
  const action = card.locator('.masc-action')
  const heading = card.locator('h2')
  await action.waitFor(wait)
  // A theme change replaces the frame. Take the one whose page was given this fill.
  const frameWith = async fill => {
    const shown = await page.waitForFunction(fill => {
      const node = document.querySelector('.kn-artifact-frame')
      return node?.srcdoc.includes(`--cta-bg: ${fill};`) && node
    }, fill, wait)
    try {
      return await shown.asElement().contentFrame()
    } finally {
      await shown.dispose()
    }
  }
  const readSurface = async (frame, fill, over) => {
    const result = await frame.waitForFunction(({ fill, over }) => {
      const link = document.querySelector('.masc-action')
      if (!link || link.matches(':hover') !== over) return false
      const style = getComputedStyle(link)
      if (style.getPropertyValue('--cta-bg').trim() !== fill) return false
      const card = getComputedStyle(link.closest('.masc-card'))
      return {
        action: style.backgroundColor, text: style.color,
        shadow: card.boxShadow, texture: card.backgroundImage,
      }
    }, { fill, over }, wait)
    try {
      return await result.jsonValue()
    } finally {
      await result.dispose()
    }
  }
  return async () => {
    const { fill, surface, hover } = await page.evaluate(() => {
      const sample = document.createElement('span')
      sample.hidden = true
      sample.style.cssText = 'background-color:var(--cta-bg);color:var(--cta-fg);box-shadow:var(--look-shadow);background-image:var(--look-panel)'
      document.body.append(sample)
      try {
        const style = getComputedStyle(sample)
        const surface = {
          action: style.backgroundColor, text: style.color,
          shadow: style.boxShadow, texture: style.backgroundImage,
        }
        sample.style.backgroundColor = 'var(--cta-bg-hover)'
        return { fill: style.getPropertyValue('--cta-bg').trim(), surface, hover: style.backgroundColor }
      } finally {
        sample.remove()
      }
    })
    // In full Chromium a jump straight to the parent can leave the
    // sandbox's last hovered element active. Cross the link's edge
    // inside its own document, including on a touch-capable viewport.
    const frame = await frameWith(fill)
    await heading.hover(wait)
    const actual = await readSurface(frame, fill, false)
    assert.notEqual(actual.action, 'rgba(0, 0, 0, 0)')
    assert.notEqual(actual.text, actual.action)
    assert.notEqual(actual.texture, 'none')
    assert.notEqual(actual.shadow, 'none')
    assert.deepEqual(actual, surface, 'The sandboxed card and action render the selected colours and shadow')
    await action.hover(wait)
    const hovered = await readSurface(frame, fill, true)
    assert.notEqual(hover, surface.action)
    assert.deepEqual(hovered, { ...surface, action: hover })
    await heading.hover(wait)
    assert.deepEqual(await readSurface(frame, fill, false), surface, 'Leaving the link restores the selected fill')
    await page.locator('.dl-trigger').hover(wait)
    assert.deepEqual(await readSurface(frame, fill, false), surface, 'Returning to the dashboard keeps the selected fill')
    return { ...actual, hover: hovered.action }
  }
}

// Use the real Add-on and document consumers after a file import. The host
// and the sandbox must agree on both the action fill and the ink above it.
export async function checkPaletteConsumers(page, colors, capture) {
  const visit = path => page.evaluate(address => { location.hash = address }, path)
  const main = page.locator('.ap-main:not([aria-busy])')
  await visit(ROUTE.lanesAddons)
  const read = await readBrowserTabs(page, main)
  await read()
  const button = main.locator('article.addon-browser-list:has(ul.addon-browser-tabs) button.btn-primary:visible').first()
  await button.scrollIntoViewIfNeeded(wait)
  await page.locator('.dl-trigger').hover(wait)
  await waitForColours(button)
  const addon = await button.evaluate(node => [getComputedStyle(node).backgroundColor, getComputedStyle(node).color])
  assert.deepEqual(addon, colors)
  await capture('addon')
  await visit(entityPath(ROUTE.knowledgeArtifacts, documentId))
  const open = await readDocument(page, main)
  const { action, text } = await open()
  assert.deepEqual([action, text], colors)
  await capture('document')
  console.info('Authored palette on Add-on and HTML preview', JSON.stringify({ addon, action, text }))
  await visit(ROUTE.accountProfile)
}

const additionalViews = [
  {
    id: 'model-answers', workspace: 'models', path: ROUTE.modelAnswers,
    selector: '[data-testid=settings-workspace][data-alone=true] [data-field-key="turn.temperature"] input',
  },
  {
    id: 'addon-browser', workspace: 'lanes', path: ROUTE.lanesAddons,
    selector: '.la-overview[data-testid=addon-overview]', open: readBrowserTabs,
  },
  {
    id: 'patchbay', workspace: 'lanes', path: patchbayPath(),
    selector: '[data-testid=patchbay-rack-root] .pb-chassis[data-loading=false]',
  },
  {
    id: 'document', workspace: 'knowledge', path: entityPath(ROUTE.knowledgeArtifacts, documentId),
    selector: '.kn-artifact-frame', framed: true, open: readDocument,
  },
]

async function checkHarness(page, main, screenshot) {
  const name = '모델 판정 바로잡기'
  await main.getByRole('button', { name }).click(wait)
  const dialog = page.getByRole('dialog', { name })
  await dialog.getByText(/관리자 판정 · 반려/).waitFor(wait)
  const submit = dialog.getByRole('button', { name: '판정 기록' })
  await dialog.getByRole('radio', { name: '승인' }).check(wait)
  assert(await submit.isDisabled(wait))
  const reason = '일지 뒷장에 같은 날짜의 자료가 있습니다.'
  await dialog.getByRole('textbox', { name: /판정 이유/ }).fill(reason, wait)
  assert(await submit.isEnabled(wait))
  assert(await dialog.evaluate(node => node.scrollWidth <= node.clientWidth), 'The selected task overflows the dialog')
  await dialog.locator('details').evaluate(node => { node.open = true })
  assert(await dialog.evaluate(node => node.scrollWidth <= node.clientWidth), 'Submission identity overflows the dialog')
  await screenshot('-harness-identity')
  await dialog.locator('details').evaluate(node => { node.open = false })
  await dialog.evaluate(node => { node.scrollTop = 0 })
  await screenshot('-harness')
  await dialog.getByRole('button', { name: '제출문 확인' }).press('Enter', wait)
  const share = dialog.getByRole('checkbox', { name: '이 글을 다음 심사 예시에 함께 보내기' })
  await share.waitFor(wait)
  assert.equal(await share.isChecked(), false)
  assert.equal(await dialog.locator('blockquote').textContent(), reviewedSubmission.note)
  await page.keyboard.press('Tab')
  assert(await share.evaluate(node => node === document.activeElement), 'Tab should reach the sharing checkbox from the preview')
  assert.equal(await share.isChecked(), false, 'Moving focus must not opt in to sharing')
  await page.keyboard.press('Space')
  assert(await share.isChecked())
  assert(await dialog.evaluate(node => node.scrollWidth <= node.clientWidth), 'Preview overflows the dialog')
  // The two-line fixture and the full action fit without scrolling. A
  // locator click would silently scroll a clipped button into view.
  assert(await submit.evaluate(button => {
    const panel = button.closest('[role="dialog"]')
    const quote = panel?.querySelector('blockquote')
    if (!panel || !quote) return false
    const bounds = panel.getBoundingClientRect()
    return quote.getBoundingClientRect().top >= Math.max(0, bounds.top)
      && button.getBoundingClientRect().bottom <= Math.min(window.innerHeight, bounds.bottom)
  }), 'The short submission and save action should be visible together')
  await screenshot('-harness-share')
  const writes = []
  const path = '**/api/v1/dashboard/harness-label'
  const record = route => {
    writes.push({ method: route.request().method(), body: route.request().postDataJSON() })
    return route.fulfill({ json: {
      ok: true, state: 'recorded', notes_hash: reviewedSubmission.hash, verdict: 'approve',
      shares_submitted_note: true, follow_up: 'completed',
    } })
  }
  // The fixture keeps the prior decision on readback, as if a different
  // administrator had since written it. Capture the requested write here.
  await page.route(path, record)
  try {
    await submit.click(wait)
    await dialog.getByText(/최근에 읽은 판정은 다릅니다/).waitFor(wait)
    assert.deepEqual(writes, [{
      method: 'POST',
      body: { notes_hash: reviewedSubmission.hash, verdict: 'approve', reason, shared_note: reviewedSubmission.note },
    }])
    assert.equal(await share.count(), 0)
  } finally {
    await page.unroute(path, record)
  }
  await page.keyboard.press('Escape')
  await dialog.waitFor({ ...wait, state: 'hidden' })
}

// Choose the connection in an empty workspace. No token or external account is needed.
async function checkCalendarChoice(page, main, screenshot) {
  // The stage toolbar belongs to an open patch. New users start at the rack header.
  await main.getByTestId('pb-webhooks-btn').click(wait)
  const drawer = page.getByTestId('patchbay-webhooks-drawer')
  await drawer.getByTestId('pb-wiz-search').fill('캘린더', wait)
  const choice = drawer.getByTestId('pb-wiz-choice-wh-google-calendar')
  await choice.scrollIntoViewIfNeeded(wait)
  await screenshot('-calendar')
  await choice.click(wait)
  const form = drawer.getByTestId('pb-trigger-wizard-step2')
  await form.getByTestId('pb-wiz-advanced-toggle').click(wait)
  assert.equal(await form.getByLabel('연결 ID (binding id)').inputValue(wait), 'google-calendar')
  assert.equal(await form.getByLabel('Patchbay 포트 이름').inputValue(wait), 'calendar_event')
  await drawer.getByTestId('pb-webhooks-drawer-close').click(wait)
  await drawer.waitFor({ ...wait, state: 'hidden' })
}

// Only the declaration preview is requested. Never save a module or contact GitHub.
export async function checkWebhookConditions({ page, size, capture, visit }) {
  const source = {
    installation_id: 'orders', run_id: 'ops', file_name: 'orders.toml', enabled: true,
    source_path: '/cfg/lane-addons/orders.toml', source_revision: 'a'.repeat(64),
  }
  const binding = {
    id: 'order', direction: 'inbound', identity: { kind: 'installation' }, port: 'paid',
    protocol: 'masc_v1', destination: null, endpoint_path: '/api/v1/lane-webhooks/orders/order',
    patchbay_jack: 'addon:ops/orders.out.paid', secret_name: 'orders_key',
    timestamp_tolerance_seconds: null, deliver_when: {}, event_key: [],
    turn_context: ['/order/id'], credential_status: 'ready', can_provision: true,
  }
  const booth = {
    ...binding, id: 'studio', port: 'studio', secret_name: 'studio_key', turn_context: null,
    patchbay_jack: 'addon:ops/orders.out.studio', endpoint_path: '/api/v1/lane-webhooks/orders/studio',
    fork: { kind: 'radio_panel', guest: 'Guest.Name' },
  }
  await page.route(url => url.pathname === '/api/v1/lane-addons/webhook-tunnel', route => {
    assert.equal(route.request().method(), 'GET')
    return route.fulfill({ json: {
      state: 'stopped', provider: null, public_origin: null, configured_public_origin: null,
      effective_public_origin: null, effective_source: 'none', local_target: null,
      started_at: null, last_error: null, available_providers: [],
      scope: 'POST /api/v1/lane-webhooks/<installation>/<binding>',
    } })
  })
  await page.route(url => url.pathname === '/api/v1/lane-addons/webhooks', route =>
    route.fulfill({ json: { complete: true, declarations: [{
      ...source, package_id: 'webhook', operator_authority: true, forbids_binding_sources: true,
      forbids_binding_records: true, available_outputs: ['paid', 'studio'], available_actions: [], bindings: [binding, booth],
    }] } }))
  await page.route(url => url.pathname === '/graphql', route => {
    const request = route.request()
    if (laneAddonDeclarationSourcePath(request.url(), { body: request.postData() }) !== source.source_path) return route.fallback()
    return route.fulfill({ json: laneAddonDeclarationRelayData({
      ...source, source_text: 'id = "orders"\npackage = "webhook"\n',
      validation: { valid: true, messages: [] }, binding: {},
      webhook_ports: [binding, booth].map(({ id, direction, port }) => ({ id, direction, port })),
    }) })
  })
  await visit(patchbayPath(), '[data-testid=patchbay-rack-root] .pb-chassis[data-loading=false]')
  await page.getByTestId('pb-webhooks-btn').click(wait)
  const drawer = page.getByTestId('patchbay-webhooks-drawer')
  await drawer.getByTestId('pb-wiz-search').fill('GitHub', wait)
  await drawer.getByTestId('pb-wiz-choice-wh-github').click(wait)
  const form = drawer.getByTestId('pb-trigger-wizard-step2')
  await form.getByLabel('저장할 모듈').selectOption('__create_new__', wait)
  await form.getByTestId('pb-wiz-advanced-toggle').click(wait)
  const add = async (index, path, comparison) => {
    await form.getByRole('button', { name: '조건 추가' }).click(wait)
    const row = form.getByRole('group', { name: '전달 조건 ' + index })
    await row.getByLabel('본문 경로').fill(path, wait)
    await row.getByLabel('비교 방법').selectOption(comparison, wait)
    return row
  }
  const actions = ['opened', 'reopened', 'ready_for_review', 'synchronize', 'review_requested']
  const action = await add(1, '/action', 'one-of')
  await action.getByRole('textbox', { name: '문자열 목록 (JSON 배열)' }).fill(JSON.stringify(actions), wait)
  const draft = await add(2, '/pull_request/draft', 'boolean')
  await draft.getByLabel('참 또는 거짓').selectOption('false', wait)
  await draft.scrollIntoViewIfNeeded(wait)
  await capture(page, 'webhook-conditions-' + size)
  const repo = await add(3, '/repository/full_name', 'exact')
  await repo.getByRole('textbox', { name: '비교할 문자열', exact: true }).fill('team/project', wait)
  const context = form.getByLabel('Keeper에 전달할 정보')
  const endpoint = '**/api/v1/lane-addons/declaration/edit'
  await page.route(endpoint, route => route.fulfill({ status: 400, json: { error: 'Preview only' } }))
  for (const [choice, view] of [
    ['github_public_pull_request_receipt', 'webhook-receipt-'],
    ['github_public_pull_request', 'webhook-context-'],
  ]) {
    await context.selectOption(choice, wait)
    await context.scrollIntoViewIfNeeded(wait)
    await capture(page, view + size)
    const preview = page.waitForResponse(endpoint, wait)
    await form.getByTestId('pb-wiz-submit').click(wait)
    const { change } = (await preview).request().postDataJSON()
    assert.equal(change.fields.protocol, 'github_v1')
    assert.equal(change.fields.turn_context, choice)
    assert.deepEqual(change.fields.deliver_when, {
      '/action': actions, '/pull_request/draft': false, '/repository/full_name': 'team/project',
    })
  }

  await drawer.getByTestId('pb-wh-mode-webhooks').click(wait)
  const guest = drawer.locator('[data-webhook-id="studio"]').getByText(booth.fork.guest, { exact: true })
  await guest.scrollIntoViewIfNeeded(wait)
  await capture(page, 'webhook-guest-' + size)
  await drawer.getByTestId('webhook-edit-btn-order').click(wait)
  const editor = drawer.getByTestId('addon-webhook-editor-form')
  const mode = editor.getByLabel('Keeper에 전달할 정보')
  const paths = editor.getByLabel('본문 경로 · 한 줄에 하나씩')
  assert.equal(await paths.inputValue(wait), '/order/id')
  const revised = '/order/id\n"/order "'
  await paths.fill(revised, wait)
  await mode.selectOption('none', wait)
  await mode.selectOption('fields', wait)
  assert.equal(await paths.inputValue(wait), revised)
  await paths.scrollIntoViewIfNeeded(wait)
  await capture(page, 'webhook-edit-' + size)
  const replacement = page.waitForRequest(endpoint, wait)
  await editor.getByTestId('addon-webhook-editor-submit').click(wait)
  const request = (await replacement).postDataJSON().change
  assert.equal(request.kind, 'replace_webhook')
  assert.equal(request.webhook_id, binding.id)
  assert.deepEqual(request.fields.turn_context, ['/order/id', '/order '])
  assert.equal(request.fields.fork, undefined)
}

// Follow a real selection as focus moves between the row, another control
// in its pane and the dashboard header. Each theme supplies its own colours.
async function checkSelectionFocus(page, row, neighbour) {
  const fill = async () => {
    await waitForColours(row)
    return row.evaluate(node => getComputedStyle(node).backgroundColor)
  }
  await row.focus(wait)
  const active = await fill()
  await neighbour.focus(wait)
  assert.equal(await fill(), active, 'Focus inside the pane keeps its active selection')
  await page.locator('.dl-trigger').focus(wait)
  assert.notEqual(await fill(), active, 'The selected row must dim when focus leaves its pane')
  await row.focus(wait)
  assert.equal(await fill(), active, 'Returning to the row must restore its highlight')
}

async function checkView(page, choose, view, result, index, screenshot) {
  const { workspace, path, selector } = view
  assert(selector, 'A manifest entry needs a content selector for ' + path)
  await page.evaluate(address => { location.hash = address }, path)
  const main = page.locator('.ap-shell[data-workspace="' + workspace + '"] .ap-main:not([aria-busy])')
  const checkState = await view.open?.(page, main)
  const target = main.locator(selector + ':visible').first()
  await target.waitFor(wait)
  const board = path === ROUTE.knowledgeBoard ? await searchBoard(main, target, result) : null
  const search = board !== null || path === ROUTE.workInbox || path === ROUTE.knowledgeArtifacts
  const draft = search ? searchTerm : 'preview'
  const edit = search || path === ROUTE.accountPermissionSets || path === ROUTE.settingsRepositories
  if (edit && !board) await target.fill(draft, wait)
  if (path === ROUTE.workTasks) await target.selectOption('todo', wait)
  const colours = new Set()
  const captureTheme = PICTURE_THEMES[index % PICTURE_THEMES.length]
  await visitPictures(target, result, pictureOrder(index), async (id, original) => {
    await choose(id)
    const sample = await measure(target, original)
    assert.equal(sample.selected, id)
    // A framed page is drawn again for each theme, in a frame of its own.
    if (!view.framed) assert(sample.retained, selector + ' was replaced while switching to ' + id)
    assert(sample.visible, selector + ' is off-screen or covered by ' + sample.hit)
    assert(sample.inherits, selector + ' lost the dashboard foreground')
    if (edit) assert.equal(await target.inputValue(wait), draft)
    if (board) await board.checkSelection()
    if (path === ROUTE.workTasks) assert.equal(await target.inputValue(wait), 'todo')
    if (view.id === 'addon-browser') assert(sample.shadow, 'Missing Add-on card shadow')
    else if (path === ROUTE.lanesAddons) assert(!sample.texture, 'The Add-on view switcher stays flat')
    if (view.id === 'patchbay') assert(sample.chassis && sample.texture && sample.shadow, 'Missing patchbay surfaces')
    sample.placeholderContrast = await checkLegibility(main, path)
    const embedded = await checkState?.()
    if (embedded) sample.embedded = embedded
    colours.add(JSON.stringify(embedded ?? sample.colours))
    result.themes[id] = sample
    if (id === captureTheme) {
      // The hit test centres an interactive control, sometimes several
      // panels down. Show the top of the view in the gallery.
      await target.evaluate(element => {
        for (let el = element.parentElement; el; el = el.parentElement) {
          if (el.scrollTop > 0) el.scrollTop = 0
        }
      })
      await screenshot()
      result.capture = id
    }
  })
  assert.equal(colours.size, PICTURE_THEMES.length, 'Content colours must change with each theme')
  if (path === ROUTE.workCandle) {
    const table = main.getByTestId('work-candle-tab').locator('.dtable tbody')
    await table.locator('tr[tabindex]').first().press('ArrowDown', wait)
    await checkSelectionFocus(page, table.locator('tr[data-selected=true]'),
      table.locator('tr[tabindex]:not([data-selected=true])').first())
  }
  // On a phone a selection opens the detail pane in place of the list.
  if ((board || path === ROUTE.keepers) && await page.locator('.ap-shell').getAttribute('data-mobile') !== 'true') {
    if (board) await checkSelectionFocus(page, main.locator('.kn-board-row[data-selected=true]'), target)
    else await checkSelectionFocus(page, main.locator('.kp-roster-row[data-selected=true]'),
      main.locator('.kp-roster-find input[type=search]'))
  }
  if (view.id === 'document') await copyDocumentLink(page, main, screenshot)
  if (path === ROUTE.workTasks) {
    await checkHarness(page, main, screenshot)
    assert.equal(await target.inputValue(wait), 'todo')
  }
  if (view.id === 'patchbay') await checkCalendarChoice(page, main, screenshot)
  if (board) {
    await board.checkDestination(() => screenshot('-draft'))
    await board.openDetail()
    await screenshot('-detail')
    await page.evaluate(address => { location.hash = address }, entityPath(ROUTE.knowledgeBoard, boardSearch.other.postId))
    const other = main.locator('.kn-detail-pad').filter({ hasText: boardSearch.other.body })
    const notice = other.locator('.kn-section-head details').filter({ hasText: '추천 합계 확인 불가' })
    const summary = notice.locator('summary')
    const reason = notice.getByText(/서버가 Board의 투표 기록/)
    await summary.waitFor(wait)
    assert.equal(await reason.isVisible(), false)
    await summary.press('Enter', wait)
    await reason.waitFor(wait)
    assert(await reason.evaluate(node => node.scrollWidth <= node.clientWidth))
    assert(await summary.evaluate(node => {
      const style = getComputedStyle(node)
      const box = node.getBoundingClientRect()
      const ring = parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth)
      const text = node.nextElementSibling.getBoundingClientRect()
      const touch = document.querySelector('.ap-shell[data-mobile="true"]')
      return (!touch || box.height >= parseFloat(style.getPropertyValue('--mobile-touch-target-min')))
        && text.top > box.bottom + ring
    }), 'The disclosure needs room for focus and touch')
    await screenshot('-credits')
    await summary.press('Space', wait)
    await reason.waitFor({ ...wait, state: 'hidden' })
  }
  if (path === ROUTE.keepers) await checkKeeperLimits(page, screenshot, wait)
  const recovered = path === ROUTE.knowledgeSkills
    ? await checkSkillEditor(page, main, screenshot, wait)
    : null
  const failures = await main.locator(
    '.ap-error[role=alert]:visible, .ap-error:has([role=alert]):visible, .ap-inline-alert--err:visible, .kn-notice--err:visible, .wk-notice--err:visible, ' +
    '[data-testid=addon-subscriptions-unread]:visible, [data-testid=connector-load-error-panel]:visible',
  ).allTextContents()
  assert.deepEqual(failures, [], 'Workspace reported a read failure: ' + failures.join(' / '))
  return recovered
}

// A background read can fail while the primary control still works. Record
// both outcomes and omit the fixture's intentionally absent portrait images.
function recordFailedReads(page, result) {
  // A scenario can recover from a deliberate refusal. Track the exact
  // response so a second failure at the same URL still fails the run.
  const missed = new Map()
  const inspect = reply => {
    if (reply.status() < 400) return
    const url = new URL(reply.url())
    if (reply.status() === 404 && missingPortraits.has(url.pathname)) return
    const request = reply.request()
    const operation = graphqlOperation(url, { body: request.postData() }) ?? url.pathname
    missed.set(reply, reply.status() + ' ' + operation)
  }
  page.on('response', inspect)
  return recovered => {
    page.off('response', inspect)
    if (recovered) {
      assert(missed.has(recovered), 'the workspace must have received the tested refusal')
      result.recovered = missed.get(recovered)
      missed.delete(recovered)
    }
    result.failedReads = [...missed.values()]
  }
}

export async function checkRoutes({ withView, size, directory, capture, errors }) {
  const folder = join('routes', size)
  await mkdir(join(directory, folder), { recursive: true })
  const manifest = ROUTE_MANIFEST.map(route => ({ ...route, selector: targets[route.path] }))
  const results = []
  let viewport = null
  for (const [index, view] of [...manifest, ...additionalViews].entries()) {
    const { id, path, selector } = view
    const result = { id, path, selector, themes: {} }
    results.push(result)
    // Each route gets its own storage, pointer and page. Keep the same
    // mounted content across all choices and the return to Lanes.
    try {
      await withView(id, async (page, choose) => {
        viewport ??= page.viewportSize()
        assert.deepEqual(page.viewportSize(), viewport, 'All visits in a report use the same viewport')
        const finish = recordFailedReads(page, result)
        let recovered = null
        const alerts = () => page.locator('.ap-main [role=alert]:visible').allTextContents()
        try {
          recovered = await checkView(page, choose, view, result, index, (suffix = '') => capture(page, join(folder, id + suffix)))
          result.alerts = await alerts()
          await choose('dark')
          await page.evaluate(address => { location.hash = address }, ROUTE.lanes)
          await page.locator(targets[ROUTE.lanes]).waitFor(wait)
          result.returned = await checkDefaultCard(page)
        } catch (error) {
          try { result.alerts ??= await alerts() }
          catch (readError) { result.alertError = String(readError) }
          throw error
        } finally {
          finish(recovered)
        }
      })
    } catch (error) {
      result.error = String(error)
      const failure = [size, path, id, result.current, result.error].join(' ')
      errors.push(failure)
      console.error(failure)
    }
    if (result.failedReads?.length) errors.push(size + ' ' + id + ': ' + result.failedReads.join(', '))
    console.info(size, id, path, Object.keys(result.themes), { alerts: result.alerts, failedReads: result.failedReads })
  }
  const routes = results.slice(0, manifest.length)
  const extras = results.slice(manifest.length)
  const passed = routes.filter(result => !result.error).length
  const report = { viewport, routes, extras }
  await writeFile(join(directory, folder, 'coverage.json'), JSON.stringify(report, null, 2))
  console.info(size, 'manifest routes checked under every picture theme', passed, '/', routes.length)
  checkTransitions(results, size)
}
