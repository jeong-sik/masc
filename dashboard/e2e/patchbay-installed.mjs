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
// Exercise the signed-in product in both phases of each isolated installation.
async function subBoards(csrfToken) {
  const calls = { create: 0, post: 0, errors: 0, rateLimited: 0 }
  const begin = label => {
    stage = check = 'sub-board-' + label
    receipt.subBoardCalls = calls
    writeFileSync(output + '/sub-board-' + phase + '-progress.json', JSON.stringify({
      stage, calls, checks: receipt.checks.filter(name => name.startsWith('sub-board-')),
    }))
  }
  const done = id => receipt.checks.push('sub-board-' + id)
  const target = origin + '/graphql'
  const create = 'BoardSubBoardCreateMutation'
  const matches = (request, name) => request.method() === 'POST' && request.url() === target
    && request.postDataJSON()?.operationName === name
  page.on('request', req => {
    if (matches(req, create)) calls.create++
    if (matches(req, 'BoardPostComposerCreateMutation')) calls.post++
  })
  page.on('response', res => { if (res.status() === 429) calls.rateLimited++ })
  page.on('pageerror', () => { calls.errors++ })
  page.setDefaultTimeout(14500)
  const board = origin + '/dashboard/#/knowledge/board'
  const list = page.getByLabel('게시글 목록', { exact: true })
  const post = page.getByLabel('게시글 상세', { exact: true })
  const button = (scope, name) => scope.getByRole('button', { name, exact: true })
  const form = list.getByRole('form', { name: '하위 게시판 만들기' })
  const address = form.getByLabel('짧은 이름 (주소)', { exact: true })
  const title = '창고별 입고 수량'
  const paragraph = '동쪽 창고에 상자 열두 개가 도착했습니다.'
  const slug = 'warehouse-east'
  const name = '동쪽 창고'
  const description = '입고 내역과 검수 결과'
  const destination = list.getByLabel('게시 위치', { exact: true })
  const selector = list.getByLabel('Hearth', { exact: true })
  const fill = async () => {
    await button(list, '하위 게시판 만들기').click()
    await form.getByLabel('게시판 제목', { exact: true }).fill(name)
    await address.fill('Warehouse-East')
    await form.getByLabel('설명 (선택)', { exact: true }).fill(description)
  }
  const read = async postId => {
    const result = await page.evaluate(async ({ csrfToken, postId }) => {
      const response = await fetch('/graphql', {
        method: 'POST', credentials: 'same-origin', redirect: 'error',
        headers: { 'content-type': 'application/json', 'x-masc-csrf-token': csrfToken },
        body: JSON.stringify({
          query: 'query SavedWarehouse($id:String!) { boardSubBoards { __typename ... on BoardSubBoardsReady { subBoards { id slug name description postCount } } } boardPost(id:$id) { __typename ... on BoardPost { postId title body hearth } } }',
          operationName: 'SavedWarehouse', variables: { id:postId },
        }),
      })
      if (!response.ok) return { ok: false }
      const answer = await response.json()
      return { ok: !answer.errors?.length, data: answer.data }
    }, { csrfToken, postId })
    assert.equal(result.ok, true)
    assert.equal(result.data.boardSubBoards.__typename, 'BoardSubBoardsReady')
    assert.deepEqual(result.data.boardPost, { __typename: 'BoardPost', postId, title, body: paragraph, hearth: slug })
    const ours = result.data.boardSubBoards.subBoards.filter(b => b.slug === slug || b.slug === 'lost-reply')
      .sort((a,b) => a.slug.localeCompare(b.slug))
    assert.equal(ours.length, 2)
    assert.equal(ours[0].slug, 'lost-reply')
    assert.equal(ours[0].postCount, 0)
    assert.equal(ours[0].name, name)
    assert.deepEqual(ours[1], { id: ours[1].id, slug, name, description, postCount: 1 })
    assert.ok(ours[0].id && ours[1].id && ours[0].id !== ours[1].id)
    return { postId, boards: ours }
  }
  begin(phase + '-open')
  await page.setViewportSize({ width: 1440, height: 960 })
  await page.goto(board, { waitUntil: 'domcontentloaded' })
  await button(list, '하위 게시판 만들기').waitFor()
  if (phase === 'preset') {
    begin('draft')
    await list.getByRole('button', { name: /새 글/ }).click()
    await list.getByRole('radio',{ name:'지정한 수신자',exact:true }).check()
    assert.equal(await button(list,'수신자 확인').isDisabled(),true)
    await list.getByRole('radio',{ name:'작업공간 구성원 모두',exact:true }).check()
    done('explicit-workspace-selection-before-writing')
    await list.getByPlaceholder('제목', { exact: true }).fill(title)
    await destination.fill('incoming')
    await list.getByPlaceholder(/Markdown 본문/).fill(paragraph)
    await fill()
    await form.getByRole('radio', {name:'나와 지정한 구성원', exact:true}).check()
    const writers = form.getByLabel('작성할 구성원 또는 Keeper의 ID', { exact: true })
    assert.equal(await button(form,'만들기').isDisabled(), true)
    await writers.fill('inventory-team\ninventory-team\nkeeper-east')
    await form.scrollIntoViewIfNeeded()
    await capture('sub-board-writers')
    begin('send')
    const [created] = await Promise.all([
      page.waitForResponse(r => matches(r.request(), create)), button(form, '만들기').click(),
    ])
    assert.equal(created.status(), 200)
    assert.deepEqual(created.request().postDataJSON().variables.input.members, ['inventory-team','keeper-east'])
    const reply = (await created.json()).data.createBoardSubBoard
    assert.equal(reply.__typename, 'BoardSubBoard')
    assert.equal(reply.slug, slug)
    begin('received')
    await button(list, '/' + slug + ' 열기').waitFor()
    assert.equal(await destination.inputValue(), 'incoming')
    assert.equal(await list.getByPlaceholder('제목', {exact:true}).inputValue(), title)
    await button(list, '/' + slug + ' 열기').click()
    begin('destination')
    await button(list, slug + '에 게시하도록 변경').waitFor()
    assert.equal(await destination.inputValue(), 'incoming')
    await button(list, slug + '에 게시하도록 변경').click()
    assert.equal(await destination.inputValue(), slug)
    done('members-and-preserved-draft')
    begin('publish')
    await button(list, '게시').click()
    await list.getByText(title, {exact:true}).click()
    await post.getByText(paragraph, {exact:true}).waitFor()
    const postId = await post.locator('.kn-board-reference code').getAttribute('title')
    assert.ok(postId)
    await capture('sub-board-posted')
    done('published-at-selected-address')
    begin('duplicate')
    await fill()
    await form.getByLabel('게시판 제목', { exact: true }).fill('다른 제목')
    const [duplicate] = await Promise.all([
      page.waitForResponse(r => matches(r.request(), create)), button(form, '만들기').click(),
    ])
    assert.equal((await duplicate.json()).data.createBoardSubBoard.__typename,'BoardWriteFailed')
    await form.getByRole('alert').waitFor()
    assert.equal(await address.inputValue(), 'Warehouse-East')
    assert.equal(await form.getByLabel('게시판 제목',{exact:true}).inputValue(),'다른 제목')
    done('duplicate-kept-input')
    begin('lost-answer')
    await address.fill('lost-reply')
    await form.getByLabel('게시판 제목', { exact: true }).fill(name)
    await form.getByRole('radio', { name:'나만',exact:true }).check()
    let written
    const loseReply = async route => {
      if (!matches(route.request(), create)) return route.fallback()
      const response = await route.fetch()
      written = (await response.json()).data.createBoardSubBoard
      await route.abort('failed')
    }
    await page.route(target, loseReply)
    try {
      await button(form, '만들기').click()
      await form.getByRole('alert').filter({ hasText: '게시판이 만들어졌는지 확인하지 못했습니다' }).waitFor()
      assert.equal(written.__typename, 'BoardSubBoard')
      await selector.locator('option[value="lost-reply"]').waitFor({state:'attached'})
      assert.equal(await selector.locator('option[value="warehouse-east"]').count(), 1)
      assert.equal(await address.inputValue(), 'lost-reply')
      await capture('sub-board-lost-reply')
    } finally {
      await page.unroute(target, loseReply)
    }
    begin('readback')
    const result = await read(postId)
    assert.equal(result.boards[0].id, written.id)
    assert.equal(result.boards[1].id, reply.id)
    assert.deepEqual(calls,{ create:3,post:1,errors:0,rateLimited:0 })
    receipt.savedBoards = result
    done('lost-success-readback-without-retry')
  } else {
    begin('restarted')
    const saved = JSON.parse(readFileSync(output + '/preset-result.json', 'utf8')).savedBoards
    const again = await read(saved.postId)
    assert.deepEqual(again, saved)
    receipt.savedBoards = again
    done('same-board-and-post-after-restart')
    begin('mobile')
    await page.setViewportSize({ width: 390, height: 844 })
    await button(list, '하위 게시판 만들기').click()
    await address.fill('next-shift')
    await form.getByLabel('게시판 제목', {exact:true}).fill('다음 교대')
    await form.getByRole('radio', {name:'나만',exact:true}).check()
    await form.scrollIntoViewIfNeeded()
    const fits = await form.evaluate(form => [...form.querySelectorAll('input,button,textarea')].every(control => {
      const r = control.getBoundingClientRect()
      return r.width > 0 && r.left >= 0 && r.right <= window.innerWidth
    }))
    await capture('sub-board-mobile')
    assert.ok(fits)
    await button(form,'만들기').click()
    await button(list, '/next-shift 열기').click()
    assert.equal(await selector.inputValue(), 'next-shift')
    done('mobile-created-and-selected')
    begin('mobile-reopen')
    await context.grantPermissions(['clipboard-read','clipboard-write'], { origin })
    const namesCopied = []
    const doCopy = async selected => {
      await selector.selectOption(selected)
      const copy = button(list,'게시판 짧은 이름 복사: ' + selected)
      await copy.click()
      await page.waitForFunction(async text => (await navigator.clipboard.readText()) === text, selected)
      const actual = await page.evaluate(() => navigator.clipboard.readText())
      const box = await copy.boundingBox()
      assert.ok(box && box.x >= 0 && box.x + box.width <= 390)
      assert.equal(actual, selected)
      namesCopied.push(actual)
      await list.getByText(name, {exact:true}).first().waitFor()
    }
    await doCopy('lost-reply')
    await doCopy(slug)
    assert.equal(await selector.inputValue(), slug)
    receipt.shortNames = namesCopied
    await capture('sub-board-mobile-copy')
    done('two-equal-titles-distinct-short-names-copied')
    await list.getByText(title, {exact:true}).click()
    await post.getByText(paragraph, {exact:true}).waitFor()
    assert.equal(await post.locator('.kn-board-reference code').getAttribute('title'), saved.postId)
    await capture('sub-board-mobile-post')
    assert.deepEqual(calls,{ create:1,post:0,errors:0,rateLimited:0 })
    done('mobile-post-survived')
  }
  begin(phase + '-complete')
}
const query = `query A12Readback { patchbay {
  templates { templateId card { order } patch {
    id enabled cables { id fromJack toJack }
    utilities { id kind fusionPreset modelSeat { order minAnswered } }
  } }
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

// A control can fit the editor while its caption wraps one character at a
// time or the native select hides the end of the chosen option. Measure
// both with the installed fonts and the browser's own select decorations.
async function measureFields(editor, phase, width) {
  check = phase
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  const layout = await editor.evaluate(root => {
    const bounds = root.getBoundingClientRect()
    const fields = []
    for (const input of root.querySelectorAll('input[type=text], input[type=number], select')) {
      const box = input.getBoundingClientRect()
      const label = input.labels[0]
      const caption = [...label.childNodes].find(n => n.nodeType === Node.TEXT_NODE && n.textContent.trim())
      const range = document.createRange()
      range.selectNodeContents(caption)
      const intrinsicWidth = probe => {
        probe.style.cssText = 'position:absolute;visibility:hidden;white-space:nowrap;width:max-content;max-width:none'
        label.append(probe)
        const width = probe.getBoundingClientRect().width
        probe.remove()
        return width
      }
      const text = document.createElement('span')
      text.textContent = caption.textContent.trim()
      const field = { type: input.type, left: box.left, right: box.right, width: box.width,
        caption: range.getBoundingClientRect().width, textWidth: intrinsicWidth(text) }
      if (input instanceof HTMLSelectElement) {
        const choice = input.cloneNode(false)
        choice.append(input.selectedOptions[0].cloneNode(true))
        field.choiceWidth = intrinsicWidth(choice)
      }
      fields.push(field)
    }
    return { viewport: innerWidth, left: bounds.left, right: bounds.right, fields,
      overflow: root.scrollWidth - root.clientWidth, pageOverflow: document.documentElement.scrollWidth - innerWidth }
  })
  receipt.panelLayouts[phase] = layout
  verify(phase, () => {
    assert.equal(layout.viewport, width)
    assert.ok(layout.fields.length > 0 && layout.left >= 0 && layout.right <= layout.viewport)
    assert.equal(layout.overflow, 0)
    assert.equal(layout.pageOverflow, 0)
    for (const field of layout.fields) {
      assert.ok(field.width > 0 && field.left >= layout.left && field.right <= layout.right)
      assert.ok(field.caption >= field.textWidth)
      if (field.choiceWidth !== undefined) assert.ok(field.width >= field.choiceWidth)
    }
  })
}

async function checkPanels(baseline, readback) {
  stage = 'panel-editor'
  check = 'panel-template'
  const template = catalog => catalog.templates.find(item => item.templateId === 'fusion-trio')
  const selected = template(baseline)
  assert.equal(selected.patch.enabled, false)
  const panels = selected.patch.utilities.filter(item => item.kind === 'FUSION_PANEL')
  const final = selected.patch.utilities.find(item => item.kind === 'FUSION_FINAL')
  await page.setViewportSize({ width: 1440, height: 900 })
  await page.reload({ waitUntil: 'domcontentloaded' })
  await page.getByTestId('pb-preset-menu-btn').click()
  await page.getByTestId(`pb-template-${selected.templateId}`).click()
  const editor = page.getByTestId('pb-model-seats')
  await editor.locator('summary').click()
  const first = editor.getByTestId(`pb-model-seat-${panels[0].id}`)
  const order = first.getByTestId('pb-judge-order')
  const name = first.getByRole('textbox', { name: '자리 이름' })
  const judge = editor.getByTestId(`pb-model-seat-${final.id}`)
  const quorum = judge.getByLabel('심의에 필요한 답')
  const original = await name.inputValue()
  const minimum = String(final.modelSeat.minAnswered)
  assert.equal(await order.inputValue(), panels[0].modelSeat.order ?? '')
  assert.equal(await quorum.inputValue(), minimum)
  receipt.panelLayouts = {}
  for (const [width, height] of [[1440, 900], [390, 844], [320, 784]]) {
    await page.setViewportSize({ width, height })
    await order.evaluate(el => el.scrollIntoView({ block: 'center' }))
    await measureFields(editor, `panel-${width}`, width)
  }
  await capture('panel-320')
  check = 'panel-keyboard'
  await name.fill(original + '-edit')
  await name.press('Tab')
  assert.equal(await name.inputValue(), original + '-edit')
  const focused = await order.evaluate(el => el === document.activeElement)
  verify(check, () => assert.ok(focused))
  await name.fill(original)
  assert.equal(await name.inputValue(), original)
  check = 'panel-quorum'
  await editor.getByTestId(`pb-add-panel-${final.fusionPreset}`).click()
  await quorum.selectOption(String(panels.length + 1))
  assert.equal(await quorum.getAttribute('aria-invalid'), 'true')
  const id = await quorum.getAttribute('aria-describedby')
  assert.ok(id)
  const warning = judge.locator(`[role="status"][id="${id}"]`)
  await warning.waitFor()
  await warning.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await measureFields(editor, 'panel-unwired', 320)
  await capture('panel-unwired')
  check = 'panel-recovery'
  await quorum.selectOption(minimum)
  assert.equal(await quorum.getAttribute('aria-invalid'), 'false')
  assert.equal(await quorum.getAttribute('aria-describedby'), null)
  assert.equal(await warning.count(), 0)
  const after = await readback()
  verify('panel-recovery', () => {
    assert.deepEqual(template(after), selected)
    assert.deepEqual(after.patches, baseline.patches)
  })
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
    await checkPanels(reopened, readback)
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
  }
  await subBoards(csrfToken)
  receipt.passed = true
} catch (error) {
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
