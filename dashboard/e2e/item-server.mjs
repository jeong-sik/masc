// Real native server acceptance. Credentials arrive on stdin, never in argv/URL/artifacts.
import { chromium } from 'playwright'
import { createHash } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'

let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, token, output, sourceSha, keeper, ownedItem, balanceLabel } = JSON.parse(input)
input = ''
if (typeof balanceLabel !== 'string' || !balanceLabel) throw new Error('Missing expected wallet label')
const target = new URL(origin)
if (target.hostname !== '127.0.0.1' || target.protocol !== 'http:') {
  throw new Error('Item browser acceptance requires isolated loopback HTTP')
}
const browser = await chromium.launch({ headless: true })
let validationFailed = false
let successReceipt = null
const requests = []
const captures = []
const errors = []
let page = null
let stage = 'context'
async function retainFailure(failedStage) {
  try {
    await writeFile(`${output}/browser-evidence.json`, JSON.stringify({
      scope: 'Failed isolated native-server dashboard acceptance; no PASS or rollout proof',
      source_sha: sourceSha, keeper, owned_item: ownedItem,
      browser_version: browser.version(), stage: failedStage, requests, captures,
      page_error_count: errors.length, passed: false,
    }, null, 2) + '\n')
  } catch {
    console.error('Item failure receipt could not be retained')
  }
}
try {
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 } })
  await context.addInitScript(({ token, origin }) => {
    if (location.origin === origin) {
      sessionStorage.setItem('masc_bearer_token', token)
      sessionStorage.setItem('masc_bearer_token_meta', JSON.stringify({ source: 'manual' }))
    }
  }, { token, origin: target.origin })
  // Keep all requests inside the isolated server; every API response is real.
  await context.route('**/*', route => {
    const url = new URL(route.request().url())
    if (url.origin === target.origin) return route.continue()
    return route.abort('blockedbyclient')
  })
  page = await context.newPage()
  page.on('pageerror', error => errors.push(error.message))
  page.on('response', response => {
    const url = new URL(response.url())
    if (url.origin === target.origin && url.pathname.startsWith('/api/')) {
      requests.push({ path: url.pathname, status: response.status() })
    }
  })
  stage = 'desktop-navigation'
  await page.goto(`${target.origin}/dashboard/#keepers?keeper=${encodeURIComponent(keeper)}`)
  // Keeper routes open the chat workspace; its detail action exposes the tabs.
  stage = 'desktop-detail-entry'
  await page.getByRole('button', { name: '대화 도구', exact: true }).click()
  await page.getByTestId('kw-chat-command-detail').click()
  await page.getByRole('tab', { name: '아이템', exact: true }).click()
  async function verifyPanel(requestStart) {
    const panel = page.getByRole('tabpanel', { name: '아이템', exact: true })
    await panel.getByText('현재 잔액', { exact: true }).locator('..')
      .getByText(balanceLabel, { exact: true }).waitFor()
    await panel.getByText('보유 1 / 18개', { exact: true }).waitFor()
    await panel.getByRole('listitem').filter({ has: page.getByText(ownedItem, { exact: true }) })
      .getByText('착용 중', { exact: true }).waitFor()
    await panel.locator('img').first().waitFor()
    await panel.locator('img').first().evaluate(image => image.decode())
    if (!requests.slice(requestStart).some(row => row.path === `/api/v1/keepers/${keeper}/items` && row.status === 200)) {
      throw new Error('Item account was not read from the real server for this entry')
    }
  }
  stage = 'desktop-item-account'
  await verifyPanel(0)
  async function verifyMobileLayout() {
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    if (overflow > 1) throw new Error(`served mobile dashboard overflows by ${overflow}px`)
    const widths = await page.locator('.kw-detail-alert-strip').evaluate(strip => ({
      alert: strip.getBoundingClientRect().width,
      body: strip.parentElement.getBoundingClientRect().width,
    }))
    if (widths.alert + 1 < widths.body) {
      throw new Error('Runtime alert is squeezed into the mobile navigation column')
    }
    await page.getByRole('tabpanel', { name: '아이템', exact: true }).scrollIntoViewIfNeeded()
  }
  async function capture(name) {
    const path = `${output}/${name}.png`
    await page.screenshot({ path, fullPage: true })
    captures.push({ name, sha256: createHash('sha256').update(await readFile(path)).digest('hex') })
  }
  await capture('item-server-desktop')
  stage = 'retained-detail-360px'
  await page.setViewportSize({ width: 360, height: 844 })
  await page.getByRole('tabpanel', { name: '아이템', exact: true })
    .getByText('보유 1 / 18개', { exact: true }).waitFor()
  await verifyMobileLayout()
  await capture('item-server-mobile')
  // Reload at the narrow viewport and verify the mobile command menu is
  // visible and unclipped before entering Item from fresh application state.
  const mobileRequestStart = requests.length
  stage = 'fresh-document-mobile-entry'
  await page.reload()
  await page.getByRole('button', { name: 'keeper 명령', exact: true }).click()
  const menuUnclipped = await page.getByRole('menu').evaluate(menu => {
    const box = menu.getBoundingClientRect()
    return menu.contains(document.elementFromPoint(box.left + box.width / 2, box.bottom - 2))
  })
  if (!menuUnclipped) throw new Error('Mobile Keeper menu is clipped at its lower edge')
  await page.getByTestId('kw-chat-command-detail').click()
  await page.getByRole('tab', { name: '아이템', exact: true }).click()
  stage = 'fresh-document-mobile-item-account'
  await verifyPanel(mobileRequestStart)
  await verifyMobileLayout()
  await capture('item-server-mobile-entry')
  // The composer's command list remains a second visible entry. Exercise it
  // on a separate fresh document so each path owns its real account request.
  stage = 'fresh-document-mobile-composer-entry'
  const composerRequestStart = requests.length
  await page.reload()
  await page.getByRole('textbox', { name: '메시지 입력', exact: true }).fill('/detail')
  const commands = page.getByRole('listbox', { name: 'keeper slash commands', exact: true })
  await commands.getByRole('option', { name: /\/detail\b/ }).click()
  await page.getByRole('tab', { name: '아이템', exact: true }).click()
  stage = 'fresh-document-mobile-composer-item-account'
  await verifyPanel(composerRequestStart)
  await verifyMobileLayout()
  await capture('item-server-mobile-composer-entry')
  stage = 'fresh-document-landscape-entry'
  await page.setViewportSize({ width: 740, height: 360 })
  const landscapeRequestStart = requests.length
  await page.reload()
  await page.getByRole('button', { name: 'keeper 명령', exact: true }).click()
  const menu = page.getByRole('menu')
  const toggle = page.getByRole('button', { name: 'keeper 명령', exact: true })
  async function verifyUserMenuScroll() {
    const before = await menu.evaluate(element => {
      const box = element.getBoundingClientRect()
      return { top: element.scrollTop, extent: element.scrollHeight - element.clientHeight,
        overflowY: getComputedStyle(element).overflowY,
        x: box.left + box.width / 2, y: box.top + box.height / 2 }
    })
    if (!['auto', 'scroll'].includes(before.overflowY)) {
      throw new Error('Landscape menu does not allow user scrolling')
    }
    if (before.extent <= 0) throw new Error('Landscape fixture does not exercise menu overflow')
    await page.mouse.move(before.x, before.y)
    await page.mouse.wheel(0, before.extent)
    await page.waitForFunction(({ top }) => {
      const element = document.querySelector('[role="menu"]')
      return element && element.scrollTop > top
    }, { top: before.top })
    await page.waitForFunction(() => {
      const button = document.querySelector('[data-testid="kw-chat-command-config"]')
      if (!button) return false
      const box = button.getBoundingClientRect()
      return button.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    })
    const fits = await menu.evaluate(element => {
      const box = element.getBoundingClientRect()
      const chat = element.closest('.kw-chat').getBoundingClientRect()
      const viewport = window.visualViewport
      const top = viewport ? viewport.offsetTop : 0
      const bottom = viewport ? top + viewport.height : innerHeight
      return box.top >= Math.max(top, chat.top) - 1
        && box.bottom <= Math.min(bottom, chat.bottom) + 1
        && element.contains(document.elementFromPoint(box.left + box.width / 2, box.top + 2))
        && element.contains(document.elementFromPoint(box.left + box.width / 2, box.bottom - 2))
    })
    if (!fits) throw new Error('Landscape command menu exceeds its clipping pane')
    const toggleReachable = await toggle.evaluate(button => {
      const box = button.getBoundingClientRect()
      return button.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    })
    if (!toggleReachable) throw new Error('Landscape menu toggle is clipped')
  }
  // A hidden overflow container is programmatically scrollable, but cannot
  // satisfy this user-input contract. Keep the production geometry unchanged.
  const originalOverflow = await menu.evaluate(element => ({
    value: element.style.getPropertyValue('overflow-y'),
    priority: element.style.getPropertyPriority('overflow-y'),
  }))
  await menu.evaluate(element => element.style.setProperty('overflow-y', 'hidden', 'important'))
  let hiddenRejected = false
  try { await verifyUserMenuScroll() } catch (error) {
    if (error.message !== 'Landscape menu does not allow user scrolling') throw error
    hiddenRejected = true
  } finally {
    await menu.evaluate((element, original) => {
      if (original.value) element.style.setProperty('overflow-y', original.value, original.priority)
      else element.style.removeProperty('overflow-y')
    }, originalOverflow)
  }
  if (!hiddenRejected) throw new Error('Hidden-overflow negative control was accepted')
  await verifyUserMenuScroll()
  await page.getByTestId('kw-chat-command-detail').click()
  await page.getByRole('tab', { name: '아이템', exact: true }).click()
  stage = 'fresh-document-landscape-item-account'
  await verifyPanel(landscapeRequestStart)
  await verifyMobileLayout()
  await capture('item-server-landscape-entry')
  // Continue the isolated inventory session with a count Goal. All writes and
  // subsequent reads use the native server, including the workspace lookup.
  const goalStage = name => {
    stage = 'goal-' + name
    console.log('CASEBOOK_GOAL stage=' + stage)
  }
  goalStage('new')
  await page.setViewportSize({ width: 1440, height: 980 })
  await page.goto(new URL('/dashboard/#/work/goals', target.origin).href)
  await page.reload()
  page.setDefaultTimeout(15000)
  const title = '진열대 30곳의 수량을 확인한다'
  const note = '실사표에서 확인을 마친 진열대가 12곳입니다.'
  const saves = []
  page.on('request', request => {
    if (request.method() !== 'POST' || new URL(request.url()).pathname !== '/mcp') return
    const params = request.postDataJSON()?.params
    if (params?.name !== 'masc_goal_measure') return
    const { goal_id, criterion_revision, observed_value, evidence, expected_workspace } = params.arguments
    saves.push({ goal_id, criterion_revision, observed_value, evidence,
      bound: Boolean(expected_workspace?.base_path && expected_workspace?.masc_root) })
  })
  await page.getByRole('button', { name: '+ 새 목표', exact: true }).click()
  await page.locator('#goal-title').fill(title)
  await page.locator('#goal-measure-kind').selectOption('count')
  await page.locator('#goal-measure-noun').fill('진열대')
  await page.locator('#goal-measure-total').fill('30')
  await page.locator('#goal-procedure').fill('실사표에서 확인을 마친 진열대 수를 세세요.')
  await page.getByRole('button', { name: '목표 저장', exact: true }).click()
  const detail = page.getByRole('heading', { name: title, exact: true })
  await detail.waitFor()
  const latest = page.getByTestId('goal-latest-measurement')
  const evidence = page.getByTestId('goal-measurement-evidence')
  const openEntry = async () => {
    const summary = page.locator('summary').filter({ hasText: '측정값 기록' })
    await summary.waitFor()
    if (!await summary.evaluate(el => el.parentElement.open)) await summary.click()
  }
  const value = page.getByLabel('측정값', { exact: true })
  const kind = page.getByLabel('근거 유형', { exact: true })
  const save = page.getByRole('button', { name: '측정값 저장', exact: true })
  const waitForValue = async expected => {
    await latest.locator('strong').filter({ hasText: new RegExp('^' + expected + '$') }).waitFor()
    await evidence.waitFor()
  }
  const copy = async text => {
    await kind.selectOption('note')
    const field = page.getByLabel('근거 메모', { exact: true })
    await field.fill(text)
    await field.press('Control+a')
    await field.press('Control+c')
    await kind.selectOption('task')
  }
  goalStage('partial-paste')
  await openEntry()
  await value.fill('0')
  if (!await save.isDisabled()) throw new Error('A measurement without evidence was offered')
  await copy('shelf-12')
  const task = page.getByLabel('근거로 쓸 할 일 ID', { exact: true })
  const literal = page.getByRole('checkbox', { name: 'task:까지 ID에 포함', exact: true })
  const paste = async expected => {
    await task.press('Control+v')
    await page.waitForFunction(value => document.activeElement instanceof HTMLTextAreaElement &&
      document.activeElement.value === value, expected)
  }
  await task.fill('task:shelf-1')
  await literal.check()
  await task.focus()
  await task.evaluate(el => el.setSelectionRange('task:'.length, el.value.length))
  await paste('task:shelf-12')
  if (!await literal.isChecked()) {
    throw new Error('Partial paste lost the operator choice')
  }
  await task.scrollIntoViewIfNeeded()
  await capture('item-server-goal-partial')
  goalStage('full-paste')
  await copy('task:shelf-17')
  await task.press('Control+a')
  await paste('task:shelf-17')
  if (await literal.isChecked()) {
    throw new Error('Full replacement inherited the previous reference choice')
  }
  await save.click()
  await waitForValue('0')
  await evidence.getByRole('button', { name: 'Task shelf-17 →', exact: true }).waitFor()
  if (saves.length !== 1 || saves[0].observed_value !== '0' || saves[0].evidence !== 'task:shelf-17') {
    throw new Error('Unexpected Task reference in the first write')
  }
  goalStage('reload-zero')
  await page.reload()
  await detail.waitFor()
  await waitForValue('0')
  await evidence.getByRole('button', { name: 'Task shelf-17 →', exact: true }).waitFor()
  await latest.scrollIntoViewIfNeeded()
  await capture('item-server-goal-zero')
  goalStage('note')
  await openEntry()
  await value.fill('12')
  await kind.selectOption('note')
  await page.getByLabel('근거 메모', { exact: true }).fill(note)
  await save.click()
  await waitForValue('12')
  if (saves.length !== 2 || saves[1].observed_value !== '12' || saves[1].evidence !== 'note:' + note ||
      saves.some(row => !row.bound || !row.criterion_revision || !row.goal_id) ||
      saves[0].goal_id !== saves[1].goal_id || saves[0].criterion_revision !== saves[1].criterion_revision) {
    throw new Error('Measurement requests lost the criterion, value or evidence')
  }
  goalStage('reload-twelve')
  await page.reload()
  await detail.waitFor()
  await waitForValue('12')
  await evidence.getByText('메모 · ' + note, { exact: true }).waitFor()
  await latest.scrollIntoViewIfNeeded()
  await capture('item-server-goal-twelve')
  console.log('CASEBOOK_GOAL passed=true count_target=30 writes=2 reads_after_reload=2 first=0 last=12 partial_literal=true full_literal=false same_criterion=true bound=true')
  stage = 'page-errors-and-receipt'
  if (errors.length) throw new Error(`served dashboard page errors: ${errors.join(' | ')}`)
  successReceipt = {
    scope: 'Production dashboard bundle served by isolated native CI server; authenticated real API and synthetic paused Keeper with real free purchase/equipment ledger; no provider/model decision or rollout',
    source_sha: sourceSha, keeper, owned_item: ownedItem, browser_version: browser.version(),
    entry_paths: ['desktop-overflow-detail-items', 'retained-detail-360px', 'fresh-document-mobile-menu-detail-items-360px', 'fresh-document-mobile-composer-detail-items-360px', 'fresh-document-mobile-menu-detail-items-740x360'],
    requests, captures, page_errors: errors, passed: true,
  }
} catch (error) {
  validationFailed = true
  // Keep failure evidence distinct from a PASS receipt. Never persist storage,
  // credentials, request headers/bodies, DOM dumps or raw error text.
  if (page && !page.isClosed()) {
    try {
      const name = 'item-server-failure'
      const path = `${output}/${name}.png`
      await page.screenshot({ path, fullPage: true, timeout: 5000 })
      captures.push({ name, sha256: createHash('sha256').update(await readFile(path)).digest('hex') })
    } catch {
      console.error('Item failure screenshot could not be retained')
    }
  }
  await retainFailure(stage)
  throw error
} finally {
  try {
    await browser.close()
  } catch (error) {
    if (validationFailed) console.error('Item browser cleanup failed after validation failure')
    else {
      await retainFailure('browser-cleanup')
      throw error
    }
  }
}
// The pageerror listener remains active during cleanup. Validate at the final
// publication boundary, then freeze the empty list used by the PASS receipt.
if (errors.length) {
  await retainFailure('browser-cleanup')
  throw new Error('served dashboard emitted page errors during browser cleanup')
}
successReceipt.page_errors = [...errors]
// Publish a success receipt only after browser cleanup also succeeded.
await writeFile(`${output}/browser-evidence.json`, JSON.stringify(successReceipt, null, 2) + '\n')
