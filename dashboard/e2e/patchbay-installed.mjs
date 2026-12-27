// Original A12 installed-product browser journey, with no mocked API responses.
import { chromium } from 'playwright'
import { readFileSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { strict as assert } from 'node:assert'
let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, workspace, output, phase, sourceSha, controls, invalidSources } = JSON.parse(input)
const url = new URL(origin)
assert.equal(url.hostname, '127.0.0.1')
assert.equal(url.protocol, 'http:')
assert.ok(['preset', 'refusals'].includes(phase))
// Playwright owns Chromium's process group, including when it is detached from Node.
const browser = await chromium.launch({ headless: true, handleSIGTERM: true, handleSIGINT: true })
const context = await browser.newContext({ viewport: { width: 1600, height: 1050 } })
// Browser assets may only come from this owned product server, never a provider.
await context.route('**/*', route => new URL(route.request().url()).origin === origin
  ? route.continue() : route.abort('blockedbyclient'))
const page = await context.newPage()
const receipt = { phase, sourceSha, passed: false, checks: [], httpReadbacks: [], screenshots: {}, menus: {} }
const presetId = 'preset-it-studio'
let stage = 'local-login'
let check = 'local-login-status'
function verify(id, assertion) {
  check = id
  assertion()
  receipt.checks.push(id)
}
async function capture(name, fullPage = false) {
  check = `${name}-screenshot`
  const bytes = await page.screenshot({ path: `${output}/${name}.png`, fullPage })
  receipt.screenshots[name] = createHash('sha256').update(bytes).digest('hex')
}
async function tryBoard() {
  // Nothing can reach the operator's real Board. This installation has
  // a fresh local workspace, no other participants and no connectors.
  const begin = name => {
    stage = 'board-' + name
    check = stage
  }
  begin('open')
  const title = '진열대 실사 기록'
  const body = '실사를 마친 진열대 목록을 공유합니다.'
  const comment = '북쪽 진열대부터 확인했습니다.'
  const list = page.getByLabel('게시글 목록', { exact: true })
  const detail = page.getByLabel('게시글 상세', { exact: true })
  const comments = detail.getByLabel('댓글 스레드', { exact: true })
  const button = (scope, name) => scope.getByRole('button', { name, exact: true })
  const post = detail.locator('article + .kn-reactions')
  const entry = comments.locator('.kn-reactions')
  const pressed = (bar, emoji) => bar.getByRole('button', { name: emoji + ' 1', exact: true, pressed: true })
  const add = async (bar, emoji) => {
    await button(bar, '반응 추가').click()
    await button(bar, emoji).click()
    await pressed(bar, emoji).waitFor()
  }
  await page.goto(origin + '/dashboard/#/knowledge/board', { waitUntil: 'domcontentloaded' })
  await list.getByRole('button', { name: /새 글/ }).click()
  begin('write-post')
  await list.getByPlaceholder('제목', { exact: true }).fill(title)
  await list.getByPlaceholder(/Markdown 본문/).fill(body)
  await button(list, '게시').click()
  await list.getByText(title, { exact: true }).click()
  await detail.getByText(body, { exact: true }).waitFor()
  begin('post-reaction')
  await add(post, '🔥')
  begin('write-comment')
  await detail.getByRole('textbox').fill(comment)
  await button(detail, '댓글 등록').click()
  await comments.getByText(comment, { exact: true }).waitFor()
  begin('comment-reaction')
  await add(entry, '👍')
  await pressed(post, '🔥').waitFor()
  begin('reread')
  await page.reload({ waitUntil: 'domcontentloaded' })
  await detail.getByText(body, { exact: true }).waitFor()
  await comments.getByText(comment, { exact: true }).waitFor()
  await pressed(post, '🔥').waitFor()
  await pressed(entry, '👍').waitFor()
  await capture('board-post-and-comment')
  receipt.checks.push('board-reactions-on-distinct-entries-after-reload')
  begin('remove-comment-reaction')
  await pressed(entry, '👍').click()
  await pressed(entry, '👍').waitFor({ state: 'detached' })
  await button(entry, '반응 추가').click()
  await button(entry, '👍').waitFor()
  await pressed(post, '🔥').waitFor()
  await button(entry, '반응 추가').click()
  begin('remove-post-reaction')
  await pressed(post, '🔥').click()
  await pressed(post, '🔥').waitFor({ state: 'detached' })
  await button(post, '반응 추가').click()
  await button(post, '🔥').waitFor()
  receipt.checks.push('board-reactions-removed-independently')
}
async function measureGoal() {
  const goalStage = name => {
    stage = 'goal-' + name
    check = stage
  }
  goalStage('new')
  receipt.goalLoads = []
  page.on('response', response => {
    const type = response.request().resourceType()
    const status = response.status()
    const bucket = receipt.goalLoads.find(row => row.stage === stage && row.type === type && row.status === status)
    if (bucket) bucket.count++
    else receipt.goalLoads.push({ stage, type, status, count: 1 })
  })
  await page.goto(origin + '/dashboard/#/work/goals', { waitUntil: 'domcontentloaded' })
  page.setDefaultTimeout(15000)
  const title = '진열대 30곳의 수량을 확인한다'
  const note = '실사표에서 확인을 마친 진열대가 12곳입니다.'
  if (phase === 'refusals') {
    goalStage('after-restart')
    await page.getByRole('heading', { name: title, exact: true }).waitFor()
    const persisted = page.getByTestId('goal-latest-measurement')
    await persisted.locator('strong').filter({ hasText: /^12$/ }).waitFor()
    await persisted.getByText('메모 · ' + note, { exact: true }).waitFor()
    await persisted.scrollIntoViewIfNeeded()
    await capture('goal-after-restart')
    receipt.checks.push('goal-value-and-evidence-after-restart')
    return
  }
  const saves = []
  receipt.goalStatuses = []
  page.on('response', response => {
    const request = response.request()
    if (request.method() !== 'POST' || new URL(response.url()).pathname !== '/mcp') return
    const name = request.postDataJSON()?.params?.name
    if (name === 'masc_goal_measure' || name === 'masc_goal_upsert') {
      receipt.goalStatuses.push({ name, status: response.status() })
    }
  })
  page.on('request', request => {
    if (request.method() !== 'POST' || new URL(request.url()).pathname !== '/mcp') return
    const params = request.postDataJSON()?.params
    if (params?.name !== 'masc_goal_measure') return
    const { goal_id, criterion_revision, observed_value, evidence, expected_workspace } = params.arguments
    saves.push({ goal_id, criterion_revision, observed_value, evidence,
      bound: Boolean(expected_workspace?.base_path && expected_workspace?.masc_root) })
  })
  goalStage('open-create')
  await page.getByRole('button', { name: '+ 새 목표', exact: true }).click()
  goalStage('create-count')
  await page.locator('#goal-title').fill(title)
  await page.locator('#goal-measure-kind').selectOption('count')
  await page.locator('#goal-measure-noun').fill('진열대')
  await page.locator('#goal-measure-total').fill('30')
  await page.locator('#goal-procedure').fill('실사표에서 확인을 마친 진열대 수를 세세요.')
  await page.getByRole('button', { name: '목표 저장', exact: true }).click()
  goalStage('open-saved-goal')
  const detail = page.getByRole('heading', { name: title, exact: true })
  await detail.waitFor()
  const latest = page.getByTestId('goal-latest-measurement')
  const evidence = page.getByTestId('goal-measurement-evidence')
  const openEntry = async () => {
    const summary = page.locator('summary').filter({ hasText: '측정값 기록' })
    await summary.waitFor()
    if (!await summary.evaluate(el => el.parentElement.open)) await summary.click()
  }
  const entry = page.locator('details').filter({ has: page.locator('summary').filter({ hasText: '측정값 기록' }) })
  const value = entry.getByRole('textbox', { name: '측정값', exact: true })
  const kind = entry.getByRole('combobox')
  const save = entry.getByRole('button', { name: '측정값 저장', exact: true })
  const field = entry.locator('textarea')
  const waitForValue = async expected => {
    await latest.locator('strong').filter({ hasText: new RegExp('^' + expected + '$') }).waitFor()
    await evidence.waitFor()
  }
  const copy = async text => {
    await kind.selectOption('note')
    await field.fill(text)
    await field.press('Control+a')
    await field.press('Control+c')
    await kind.selectOption('task')
  }
  goalStage('value-without-evidence')
  await openEntry()
  await value.fill('0')
  if (!await save.isDisabled()) throw new Error('A measurement without evidence was offered')
  goalStage('copy-reference-id')
  await copy('shelf-12')
  goalStage('mark-literal')
  const task = entry.getByRole('textbox', { name: '근거로 쓸 할 일 ID', exact: true })
  const literal = page.getByRole('checkbox', { name: 'task:까지 ID에 포함', exact: true })
  const paste = async expected => {
    await task.press('Control+v')
    await page.waitForFunction(value => document.activeElement instanceof HTMLTextAreaElement &&
      document.activeElement.value === value, expected)
  }
  await task.fill('task:shelf-1')
  await literal.check()
  goalStage('partial-paste')
  await task.focus()
  await task.evaluate(el => el.setSelectionRange('task:'.length, el.value.length))
  await paste('task:shelf-12')
  if (!await literal.isChecked()) {
    throw new Error('Partial paste lost the operator choice')
  }
  await task.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await capture('goal-partial')
  receipt.checks.push('goal-partial-paste-keeps-prefix')
  goalStage('full-paste')
  await copy('task:shelf-17')
  await task.press('Control+a')
  await paste('task:shelf-17')
  if (await literal.isChecked()) {
    throw new Error('Full replacement inherited the previous reference choice')
  }
  receipt.checks.push('goal-full-paste-replaces-reference')
  goalStage('write-zero')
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
  await latest.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await capture('goal-zero')
  receipt.checks.push('goal-task-evidence-and-zero-after-reload')
  goalStage('note')
  await openEntry()
  await value.fill('12')
  await kind.selectOption('note')
  await field.fill(note)
  goalStage('write-twelve')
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
  await latest.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await capture('goal-twelve')
  receipt.checks.push('goal-partial-kept-full-reset', 'goal-zero-and-twelve-after-reload', 'goal-workspace-and-criterion')
  receipt.goal = { total: 30, values: saves.map(row => row.observed_value), reloads: 2, sameCriterion: true, workspaceBound: true }
}
const query = `query A12Readback { patchbay {
  templates { templateId card { order } patch { id enabled cables { id fromJack toJack } } }
  refusedTemplates { reason }
  patches { id enabled cables { id fromJack toJack } }
  refusedPatches { idOrFile reason }
} }`
async function checkDrawing(id, cables) {
  check = id
  await page.getByTestId('patchbay-cable-task-to-review').waitFor()
  const ids = await page.locator('[data-cable-id]').evaluateAll(nodes => nodes.map(n => n.dataset.cableId))
  verify(id, () => assert.deepEqual([...ids].sort(), cables.map(cable => cable.id).sort()))
  return ids
}
try {
  const key = readFileSync(`${workspace}/.masc/auth/local-operator.key`, 'utf8').trim()
  const login = await context.request.post(`${origin}/api/v1/auth/local-login`, {
    headers: { origin }, data: { key }, maxRedirects: 0,
  })
  assert.equal(login.status(), 200, 'private fixture local operator login')
  const { csrf_token: csrfToken } = await login.json()
  async function readback() {
    check = 'readback-same-origin'
    assert.equal(new URL(page.url()).origin, origin)
    // Chromium owns the authenticated UI session. APIRequestContext uses a
    // different cookie transport: it drops Secure __Host cookies on HTTP IP
    // loopback, while Chromium treats this origin as potentially trustworthy.
    // This is a fresh HTTP query, not the editor's mutation result or cache.
    check = 'readback-fetch'
    const { status, jsonDecoded, result } = await page.evaluate(async ({ query, csrfToken }) => {
      const response = await fetch('/graphql', {
        method: 'POST', credentials: 'same-origin', redirect: 'error',
        headers: { 'content-type': 'application/json', 'x-masc-csrf-token': csrfToken },
        body: JSON.stringify({ query }),
      })
      try {
        return { status: response.status, jsonDecoded: true, result: await response.json() }
      } catch {
        return { status: response.status, jsonDecoded: false, result: null }
      }
    }, { query, csrfToken })
    // Only allowlisted scalars cross into public failure evidence. Never copy
    // response headers, GraphQL error messages or a Playwright call log.
    receipt.httpReadbacks.push({ stage, status, jsonDecoded,
      graphqlErrorCount: Array.isArray(result?.errors) ? result.errors.length : null })
    verify('readback-http-200', () => assert.equal(status, 200))
    verify('readback-json', () => assert.equal(jsonDecoded, true))
    verify('readback-no-graphql-errors', () => assert.equal(result?.errors, undefined))
    verify('readback-snapshot-shape', () => {
      assert.ok(Array.isArray(result?.data?.patchbay?.patches))
      assert.ok(Array.isArray(result?.data?.patchbay?.templates))
      assert.ok(Array.isArray(result?.data?.patchbay?.refusedTemplates))
      assert.ok(Array.isArray(result?.data?.patchbay?.refusedPatches))
    })
    return result.data.patchbay
  }
  try {
    await measureGoal()
  } catch (error) {
    const failedAt = stage
    receipt.goalFailureKind = error.name
    await capture('goal-failure')
    check = failedAt
    throw error
  } finally {
    page.setDefaultTimeout(30000)
  }
  // Both phases need the browser's real same-origin cookie transport. The
  // refusal phase starts a new browser after the installed server restarted.
  stage = phase === 'preset' ? 'preset-navigation' : 'refusal-navigation'
  check = 'dashboard-navigation'
  await page.goto(`${origin}/dashboard/lanes`, { waitUntil: 'domcontentloaded' })
  if (phase === 'preset') {
    check = 'patchbay-navigation'
    await page.getByTestId('lanes-view-patchbay').click()
    check = 'preset-menu-open'
    const menu = page.getByTestId('pb-preset-menu-btn')
    await menu.waitFor({ state: 'visible', timeout: 60000 })
    await menu.click()
    stage = 'preset-catalog'
    const catalog = await readback()
    verify('no-refused-templates', () => assert.deepEqual(catalog.refusedTemplates, []))
    // A server template is a preset exactly when it has a card. IDs carry no
    // classification. An absent or duplicated item must fail even at equal counts.
    const presets = catalog.templates.filter(template => template.card !== null)
    const selected = presets.find(template => template.templateId === presetId)
    verify('server-preset-present', () => assert.ok(selected))
    const deck = page.getByTestId('pb-preset-deck')
    const choice = deck.getByTestId(`pb-preset-${presetId}`)
    check = 'preset-menu-ready'
    await choice.waitFor()
    const shown = await deck.getByRole('menuitem').evaluateAll(items => items.map(item => item.dataset.testid))
    const expected = catalog.templates.map(({ templateId, card }) =>
      `${card === null ? 'pb-template' : 'pb-preset'}-${templateId}`)
    receipt.catalogCount = presets.length
    receipt.catalog = { templates: catalog.templates.length, cards: presets.length, menuItems: shown.length }
    verify('menu-matches-catalog', () => assert.deepEqual(shown.sort(), expected.sort()))
    stage = 'preset-preview'
    check = 'preset-select'
    await choice.click()
    await checkDrawing('preview-cables-match-template', selected.patch.cables)
    await capture('preview', true)
    stage = 'preset-save'
    check = 'preset-sheet-submit'
    await page.getByTestId('pb-preset-apply').click()
    await page.getByTestId('pb-preset-sheet').waitFor()
    await page.getByTestId('pb-preset-sheet-submit').click()
    check = 'preset-sheet-closed'
    await page.getByTestId('pb-preset-sheet').waitFor({ state: 'hidden' })
    stage = 'saved-readback'
    const saved = await readback()
    const stored = saved.patches.find(patch => patch.id === presetId)
    const template = saved.templates.find(item => item.templateId === presetId)?.patch
    receipt.savedReadback = {
      patchPresent: stored !== undefined, templatePresent: template !== undefined,
      patchCableCount: Array.isArray(stored?.cables) ? stored.cables.length : null,
      templateCableCount: Array.isArray(template?.cables) ? template.cables.length : null,
      patchDisabled: stored?.enabled === false,
      makeAndReviewPresent: saved.templates.some(item => item.templateId === 'make-and-review'),
    }
    verify('saved-patch-present', () => assert.ok(stored))
    verify('saved-patch-disabled', () => assert.equal(stored.enabled, false))
    verify('saved-real-submission-source', () => assert.equal(
      stored.cables.find(cable => cable.id === 'task-to-review')?.fromJack, controls['group-submission']))
    const retired = new Set(Object.values(invalidSources))
    verify('saved-no-retired-port', () => assert.ok(stored.cables.every(cable => !retired.has(cable.fromJack))))
    verify('server-template-present', () => assert.ok(template))
    verify('template-wiring-unchanged', () => assert.deepEqual(template.cables, selected.patch.cables))
    verify('saved-cables-match-template', () => assert.deepEqual(stored.cables, template.cables))
    verify('make-and-review-present', () => assert.ok(receipt.savedReadback.makeAndReviewPresent))
    stage = 'preset-reopen'
    check = 'preset-reload'
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.getByTestId('patchbay-patch-select').waitFor({ timeout: 60000 })
    await page.getByTestId('patchbay-patch-select').selectOption(stored.id)
    receipt.domCableIds = await checkDrawing('reopened-drawing-matches-saved', stored.cables)
    check = 'reopened-is-not-a-preview'
    assert.equal(await page.getByTestId('pb-preset-apply').count(), 0)
    const reopened = await readback()
    const reopenedPatch = reopened.patches.find(patch => patch.id === stored.id)
    verify('reopened-cables-match-saved', () => assert.deepEqual(reopenedPatch?.cables, stored.cables))
    verify('reopened-patch-disabled', () => assert.equal(reopenedPatch?.enabled, false))
    await capture('reopened', true)
    check = 'write-preset-readback'
    writeFileSync(`${output}/preset-readback.json`, JSON.stringify({ saved, reopened }, null, 2))
    Object.assign(receipt, { savedId: stored.id, enabled: stored.enabled,
      cableCount: stored.cables.length, reopened: true })
    // An open menu can still put the first or last action off screen. Measure
    // before Playwright has a chance to scroll any of its items into view.
    stage = 'narrow-patchbay-menus'
    await page.setViewportSize({ width: 320, height: 784 })
    for (const item of ['preset', 'walkthrough', 'filter', 'modules', 'add']) {
      check = `narrow-${item}-menu`
      if (item === 'add') await page.getByTestId('pb-mode-toggle').click()
      const trigger = page.getByTestId(`pb-${item}-menu-btn`)
      await trigger.click()
      const menu = page.getByTestId('patchbay-efficiency-strip').getByRole(item === 'filter' ? 'dialog' : 'menu')
      const bounds = await menu.evaluate(el => {
        const { left, top, right, bottom, width, height } = el.getBoundingClientRect()
        return { left, top, right, bottom, width, height, scrollWidth: el.scrollWidth, clientWidth: el.clientWidth,
          viewportWidth: document.documentElement.clientWidth, viewportHeight: document.documentElement.clientHeight }
      })
      receipt.menus[item] = bounds
      verify(check, () => assert.ok(bounds.width > 0 && bounds.height > 0
        && bounds.left >= 0 && bounds.right <= bounds.viewportWidth
        && bounds.top >= 0 && bounds.bottom <= bounds.viewportHeight
        && bounds.scrollWidth <= bounds.clientWidth))
      check = `narrow-${item}-focus`
      await page.keyboard.press(item === 'filter' ? 'Tab' : 'End')
      const focus = await menu.evaluate((el) => {
        const target = document.activeElement
        const actions = el.querySelectorAll('button:enabled:not([aria-disabled="true"])')
        const expected = el.getAttribute('role') === 'dialog' ? actions[0] : actions[actions.length - 1]
        if (!target || target !== expected) return null
        const { x, y, width, height } = target.getBoundingClientRect()
        return { x, y, width, height, reachable: target.contains(document.elementFromPoint(x + width / 2, y + height / 2)) }
      })
      receipt.menus[item].focus = focus
      verify(check, () => assert.ok(focus?.reachable))
      await capture(`menu-${item}`)
      check = `narrow-${item}-return`
      await page.keyboard.press('Escape')
      const returned = await trigger.evaluate((el) => el === document.activeElement)
      verify(check, () => assert.ok(returned))
    }
  } else {
    stage = 'refusal-readback'
    const result = await readback()
    for (const [id, fromJack] of Object.entries(controls)) {
      const control = result.patches.find(patch => patch.id === id)
      verify(`${id}-accepted`, () => assert.deepEqual(control?.cables, [{
        id: 'probe', fromJack, toJack: 'keeper:fixture.in.inbox',
      }]))
      verify(`${id}-disabled`, () => assert.equal(control.enabled, false))
    }
    stage = 'unsupported-sources-refused'
    verify(stage, () => {
      const invalidPatchIds = Object.keys(invalidSources)
      assert.ok(invalidPatchIds.length > 0)
      assert.deepEqual(result.refusedPatches.map(row => row.idOrFile).sort(), invalidPatchIds.sort())
      for (const row of result.refusedPatches) {
        assert.equal(row.reason, 'invalid_schema')
        assert.ok(!result.patches.some(patch => patch.id === row.idOrFile))
      }
    })
    // This is a fresh browser after the server restart. Compare to what this
    // installation actually saved, even when a rewire preserves the count.
    stage = 'restarted-patch'
    check = 'read-saved-preset'
    const { saved } = JSON.parse(readFileSync(`${output}/preset-readback.json`, 'utf8'))
    const original = saved.patches.find(patch => patch.id === presetId)
    const restarted = result.patches.find(patch => patch.id === original.id)
    verify('restarted-cables-match-saved', () => assert.deepEqual(restarted?.cables, original.cables))
    verify('restarted-patch-disabled', () => assert.equal(restarted?.enabled, false))
    check = 'write-refusal-readback'
    writeFileSync(`${output}/refusal-readback.json`, JSON.stringify(result, null, 2))
    Object.assign(receipt, { refusals: result.refusedPatches })
    await tryBoard()
  }
  receipt.passed = true
} catch (error) {
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  if (stage.startsWith('board-') && !page.isClosed()) {
    await capture('board-failure').catch(() => console.error('Board capture unavailable'))
  }
  if (stage === 'preset-reopen' && !page.isClosed()) {
    await capture('preset-reopen-failure').catch(() => console.error('No screenshot at preset reload'))
  }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
