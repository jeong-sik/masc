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
// Run only on the second phase of each isolated installation. The production
// client writes through its own controls to the installed loopback server.
async function readAgain() {
  const begin = step => {
    stage = 'knowledge-' + step
    check = stage
    writeFileSync(output + '/knowledge-progress.json', JSON.stringify({
      stage, checks: receipt.checks.filter(x => x.startsWith('knowledge-')),
      results: receipt.continuedWrites ?? [], counts: requests,
    }))
  }
  const requests = { edits: 0, closes: 0, reopens: 0, posts: 0, comments: 0, votes: 0, errors: 0, rateLimited: 0 }
  page.on('response', res => { if (res.status() === 429) requests.rateLimited++ })
  page.on('pageerror', () => { requests.errors++ })
  page.on('request', req => {
    if (req.method() !== 'POST' || req.url() !== origin + '/graphql') return
    switch (req.postDataJSON().operationName) {
      case 'BoardPostComposerCreateMutation': requests.posts++; break
      case 'BoardCommentWriteMutation': requests.comments++; break
      case 'BoardVotesCastMutation': requests.votes++; break
      case 'BoardPostClosureCloseMutation': requests.closes++; break
      case 'BoardPostClosureReopenMutation': requests.reopens++; break
      case 'BoardPostEditMutation': requests.edits++; break
    }
  })
  const button = (scope, name) => scope.getByRole('button', { name, exact: true })
  const list = page.getByLabel('게시글 목록', { exact: true })
  const post = page.getByLabel('게시글 상세', { exact: true })
  const comments = post.getByLabel('댓글 스레드', { exact: true })
  const first = '동쪽 창고 점검'
  const second = '서쪽 창고 점검'
  const note = '입구부터 진열대를 셌습니다.'
  const body = title => title + '을 시작합니다.'
  const open = async title => {
    await list.getByText(title, { exact: true }).click()
    await post.getByText(body(title), { exact: true }).waitFor()
  }
  const write = async title => {
    await list.getByRole('button', { name: /새 글/ }).click()
    await list.getByPlaceholder('제목', { exact: true }).fill(title)
    await list.getByPlaceholder(/Markdown 본문/).fill(body(title))
    await button(list, '게시').click()
    await open(title)
  }
  begin('board-first')
  await page.goto(origin + '/dashboard/#/knowledge/board', { waitUntil: 'domcontentloaded' })
  const readId = () => post.locator('.kn-board-reference code').getAttribute('title')
  await write(first)
  const firstId = await readId()
  assert.ok(firstId)
  await post.getByRole('textbox').fill(note)
  await button(post, '댓글 등록').click()
  await comments.getByText(note, { exact: true }).waitFor()
  begin('board-second')
  await write(second)
  const secondId = await readId()
  assert.ok(secondId && secondId !== firstId)
  assert.equal(await post.getByText(note, { exact: true }).count(), 0)
  begin('board-back')
  await open(first)
  await comments.getByText(note, { exact: true }).waitFor()
  assert.equal(await post.getByRole('button', { name: /^(추천 \d+|비추천)$/ }).count(), 0)
  await capture('board-return')
  receipt.checks.push('knowledge-board-comment-returned')
  const outcome = async (operation, field, trigger, wanted) => {
    const [response] = await Promise.all([
      page.waitForResponse(res => res.url() === origin + '/graphql'
        && res.request().method() === 'POST' && res.request().postDataJSON().operationName === operation),
      trigger(),
    ])
    begin('board-receipt-' + operation + '-' + wanted)
    assert.equal(response.status(), 200)
    const result = await response.json()
    check = 'board-receipt-' + operation + '-answer'
    assert.deepEqual(result.errors ?? [], [])
    assert.equal(result.data[field].__typename, wanted)
  }
  begin('board-close-invalid')
  await button(post, '글 닫기').click()
  const closeForm = post.locator('form[aria-label="글 닫기"]')
  const summary = closeForm.locator('textarea')
  const successor = closeForm.locator('input[type=text]')
  const reason = '동쪽 점검을 마쳤습니다. 다음 글에서 서쪽 기록을 확인하세요.'
  const close = () => button(post, '닫기 확인').click()
  await summary.fill('   ')
  assert.equal(await button(post, '닫기 확인').isDisabled(), true)
  assert.equal(requests.closes, 0)
  await summary.fill(reason)
  await successor.fill(firstId)
  await outcome('BoardPostClosureCloseMutation', 'closeBoardPost', close, 'BoardWriteFailed')
  begin('board-self-alert')
  await closeForm.getByRole('alert').waitFor()
  begin('board-self-retained')
  assert.equal(await summary.inputValue(), reason)
  assert.equal(await successor.inputValue(), firstId)
  begin('board-self-comments')
  await button(post, '댓글 등록').waitFor()
  await capture('board-refusal')
  receipt.checks.push('knowledge-board-self-link-refused-kept-draft')
  begin('board-close')
  await successor.fill(secondId)
  await outcome('BoardPostClosureCloseMutation', 'closeBoardPost', close, 'BoardEntryWritten')
  const checkClosed = async () => {
    check = stage + '-summary'
    await post.getByText(reason, { exact: true }).waitFor()
    await button(post, '글 다시 열기').waitFor()
    await comments.getByText(note, { exact: true }).waitFor()
    check = stage + '-next'
    await button(post, second).waitFor()
    assert.equal(await button(post, '댓글 등록').count(), 0)
    assert.equal(await button(post, '답글').count(), 0)
    assert.equal(await readId(), firstId)
    check = stage + '-feed'
    await list.getByText(second, { exact: true }).waitFor()
    await list.getByText(first, { exact: true }).waitFor({ state: 'detached' })
  }
  await checkClosed()
  receipt.checks.push('knowledge-board-closed-no-new-comment')
  begin('board-follow')
  await button(post, second).click()
  await post.getByText(body(second), { exact: true }).waitFor()
  assert.equal(await readId(), secondId)
  begin('board-predecessor')
  await post.getByRole('button', { name: '이전 체인 펼치기' }).click()
  await post.getByRole('button').filter({ has: page.getByText(first, { exact: true }) }).click()
  check = 'board-back-from-successor'
  await checkClosed()
  receipt.checks.push('knowledge-board-follows-both-directions')
  begin('board-closed-reload')
  await page.goto(origin + '/dashboard/#/knowledge/board/' + encodeURIComponent(firstId), { waitUntil: 'domcontentloaded' })
  await post.getByText(reason, { exact: true }).waitFor()
  await page.reload({ waitUntil: 'domcontentloaded' })
  await checkClosed()
  await capture('board-closed')
  receipt.checks.push('knowledge-board-closed-after-reload')
  begin('board-reopen')
  await button(post, '글 다시 열기').click()
  await post.locator('form[aria-label="글 다시 열기"]').getByRole('button', { name: '취소' }).click()
  assert.equal(requests.reopens, 0)
  await button(post, '글 다시 열기').click()
  await outcome('BoardPostClosureReopenMutation', 'reopenBoardPost', () => button(post, '다시 열기 확인').click(), 'BoardEntryWritten')
  await button(post, '댓글 등록').waitFor()
  await list.getByText(first, { exact: true }).waitFor()
  assert.equal(await post.getByText(reason, { exact: true }).count(), 0)
  assert.equal(await button(post, second).count(), 0)
  const followup = '다시 연 뒤에 확인한 내용입니다.'
  await post.getByRole('textbox').fill(followup)
  await button(post, '댓글 등록').click()
  await comments.getByText(followup, { exact: true }).waitFor()
  await page.reload({ waitUntil: 'domcontentloaded' })
  await comments.getByText(followup, { exact: true }).waitFor()
  await comments.getByText(note, { exact: true }).waitFor()
  await button(post, '글 닫기').waitFor()
  await capture('board-reopened')
  receipt.checks.push('knowledge-board-reopened-both-comments-after-reload')
  begin('board-tab-race')
  const peer = await context.newPage()
  const peerPanel = peer.getByLabel('게시글 상세', { exact: true })
  await peer.goto(page.url(), { waitUntil: 'domcontentloaded' })
  await button(peerPanel, '글 닫기').waitFor()
  await button(post, '글 닫기').click()
  const previous = '이 결론은 다른 창에서 이미 재검토했습니다.'
  await summary.fill(previous)
  // Only delay an actual request. Both writes and every response come
  // from the installed server. The peer can finish while this tab waits.
  const held = Promise.withResolvers()
  const resume = Promise.withResolvers()
  const intercept = async route => {
    const req = route.request()
    if (req.method() !== 'POST' || req.postDataJSON().operationName !== 'BoardPostClosureCloseMutation') {
      await route.fallback()
      return
    }
    held.resolve()
    await resume.promise
    await route.continue()
  }
  await page.route(origin + '/graphql', intercept)
  const late = outcome('BoardPostClosureCloseMutation', 'closeBoardPost', close, 'BoardWriteFailed')
  try {
    await Promise.race([held.promise, late.then(() => { throw Error('request was not held') })])
    begin('board-peer-close')
    await button(peerPanel, '글 닫기').click()
    await peerPanel.locator('form[aria-label="글 닫기"] textarea').fill('검토 중입니다.')
    await button(peerPanel, '닫기 확인').click()
    await button(peerPanel, '글 다시 열기').waitFor()
    begin('board-peer-reopen')
    await button(peerPanel, '글 다시 열기').click()
    await button(peerPanel, '다시 열기 확인').click()
    await button(peerPanel, '글 닫기').waitFor()
  } finally {
    resume.resolve()
    await late
    await page.unroute(origin + '/graphql', intercept)
    await peer.close()
  }
  begin('board-peer-reviewed')
  await closeForm.getByRole('alert').waitFor()
  await button(post, '현재 글을 확인했습니다').waitFor()
  assert.equal(await summary.inputValue(), previous)
  assert.equal(await button(post, '닫기 확인').isDisabled(), true)
  await button(post, '댓글 등록').waitFor()
  await capture('board-older-tab')
  await button(closeForm, '취소').click()
  await page.reload({ waitUntil: 'domcontentloaded' })
  await button(post, '글 닫기').waitFor()
  await comments.getByText(followup, { exact: true }).waitFor()
  receipt.checks.push('knowledge-board-reopened-during-write-stays-open')
  begin('board-edit-tabs')
  const author = await context.newPage()
  const other = author.getByLabel('게시글 상세', { exact: true })
  await author.goto(page.url(), {waitUntil:'domcontentloaded'})
  const formOf = panel => panel.locator('form[aria-label="글 수정"]')
  const editTitle = panel => formOf(panel).locator('input[type=text]')
  const editBody = panel => formOf(panel).locator('textarea')
  const changedTitle = '동쪽 점검 결과'
  const competing = '다른 탭의 본문입니다.'
  const paragraph = '진열대 두 곳의 수량을 다시 확인했습니다.'
  await button(other, '글 수정').click()
  await button(post, '글 수정').click()
  assert.equal(await editTitle(post).inputValue(), first)
  assert.equal(await editBody(post).inputValue(), body(first))
  assert.equal(await button(post, '수정 저장').isDisabled(), true)
  await editBody(post).fill('   ')
  assert.equal(await button(post, '수정 저장').isDisabled(), true)
  await editBody(post).fill(paragraph)
  await editTitle(other).fill(changedTitle)
  await editBody(other).fill(competing)
  const hasEdit = Promise.withResolvers()
  const sendEdit = Promise.withResolvers()
  const holdEdit = async route => {
    const req = route.request()
    if (req.method() !== 'POST' || req.postDataJSON().operationName !== 'BoardPostEditMutation') return route.fallback()
    hasEdit.resolve()
    await sendEdit.promise
    await route.continue()
  }
  await page.route(origin + '/graphql', holdEdit)
  const saveMine = () => button(post, '수정 저장').click()
  const olderEdit = outcome('BoardPostEditMutation', 'editBoardPost', saveMine, 'BoardWriteFailed')
  try {
    await Promise.race([hasEdit.promise, olderEdit.then(() => { throw Error('edit was not held') })])
    begin('board-edit-peer')
    await button(other, '수정 저장').click()
    await button(other, '글 수정').waitFor()
    await other.getByText(competing, { exact: true }).waitFor()
  } finally {
    sendEdit.resolve()
    await olderEdit
    await page.unroute(origin + '/graphql', holdEdit)
    await author.close()
  }
  begin('board-edit-conflict')
  const edited = formOf(post)
  await edited.getByRole('alert').waitFor()
  await button(edited, '내 본문 유지').waitFor()
  const reconcile = button(edited, '비교한 내용 반영')
  assert.equal(await editBody(post).inputValue(), paragraph)
  assert.equal(await reconcile.isDisabled(), true)
  assert.equal(await button(edited, '수정 저장').isDisabled(), true)
  await capture('board-conflict')
  await button(edited, '내 본문 유지').click()
  await reconcile.click()
  assert.equal(await editBody(post).inputValue(), paragraph)
  assert.equal(await editTitle(post).inputValue(), changedTitle)
  receipt.checks.push('knowledge-board-title-from-peer-and-body-from-editor')
  begin('board-edit-commit')
  await outcome('BoardPostEditMutation', 'editBoardPost', saveMine, 'BoardPostEdited')
  await button(post, '글 수정').waitFor()
  await post.getByText(paragraph, { exact: true }).waitFor()
  await page.reload({waitUntil:'domcontentloaded'})
  await post.getByRole('heading', { name: changedTitle, exact:true }).waitFor()
  await list.getByText(changedTitle, {exact:true}).waitFor()
  await post.getByText(paragraph, {exact:true}).waitFor()
  await comments.getByText(note, {exact:true}).waitFor()
  await comments.getByText(followup, {exact:true}).waitFor()
  assert.equal(await readId(), firstId)
  await capture('board-edited')
  receipt.checks.push('knowledge-board-edit-reload-same-id-and-both-comments')
  begin('board-lost-response')
  const recovered = await context.newPage()
  const panel = recovered.getByLabel('게시글 상세', { exact: true })
  const finalReason = '확인 후 보류합니다.'
  await button(post, '글 닫기').click()
  await summary.fill(finalReason)
  const persisted = Promise.withResolvers()
  const discard = Promise.withResolvers()
  const rereading = Promise.withResolvers()
  const sendRead = Promise.withResolvers()
  let blockReads = false
  const loseResponse = async route => {
    const req = route.request()
    const op = req.method() === 'POST' ? req.postDataJSON().operationName : new URL(req.url()).searchParams.get('operationName')
    if (op === 'BoardPostClosureCloseMutation') {
      try {
        const committed = await route.fetch({maxRetries:0})
        assert.equal(committed.status(), 200)
        const json = await committed.json()
        assert.deepEqual(json.errors ?? [], [])
        assert.equal(json.data.closeBoardPost.__typename, 'BoardEntryWritten')
        blockReads = true
        persisted.resolve()
        await discard.promise
      } catch (error) {
        persisted.reject(error)
      }
      return route.abort('failed')
    }
    if (blockReads && op === 'BoardPostQuery') {
      rereading.resolve()
      await sendRead.promise
    }
    return route.continue()
  }
  await page.route(origin + '/graphql**', loseResponse)
  try {
    await close()
    await Promise.race([persisted.promise, closeForm.getByRole('alert').waitFor().then(() => { throw Error('close failed before commit') })])
    begin('board-lost-reopen')
    await recovered.goto(page.url(), {waitUntil:'domcontentloaded'})
    await panel.getByText(finalReason, {exact:true}).waitFor()
    await button(panel, '글 다시 열기').click()
    await button(panel, '다시 열기 확인').click()
    await button(panel, '글 닫기').waitFor()
    discard.resolve()
    begin('board-lost-await-thread')
    await closeForm.getByRole('alert').waitFor()
    await Promise.race([rereading.promise, button(closeForm, '현재 글을 확인했습니다').waitFor().then(() => { throw Error('no thread held') })])
    assert.equal(await button(post, '닫기 확인').isDisabled(), true)
    assert.equal(await summary.inputValue(), finalReason)
    await closeForm.evaluate(node => node.requestSubmit())
    assert.equal(requests.closes, 4)
    await capture('board-waiting-read')
    sendRead.resolve()
    begin('board-lost-returned')
    await button(closeForm, '현재 글을 확인했습니다').waitFor()
    await button(post, '댓글 등록').waitFor()
    assert.equal(await summary.inputValue(), finalReason)
    assert.equal(await button(post, '닫기 확인').isDisabled(), true)
    await capture('board-lost-reopened')
    await button(closeForm, '취소').click()
  } finally {
    discard.resolve()
    sendRead.resolve()
    await page.unroute(origin + '/graphql**', loseResponse)
    await recovered.close()
  }
  await page.reload({waitUntil:'domcontentloaded'})
  await button(post, '글 닫기').waitFor()
  await post.getByText(paragraph, {exact:true}).waitFor()
  await comments.getByText(note, {exact:true}).waitFor()
  await comments.getByText(followup, {exact:true}).waitFor()
  assert.equal(await readId(), firstId)
  receipt.checks.push('knowledge-board-lost-close-reopened-before-reread')
  begin('board-write-counts')
  assert.deepEqual(requests, { edits: 2, closes: 4, reopens: 1, posts: 2, comments: 2, votes: 0, errors: 0, rateLimited: 0 })
  receipt.boardCounts = requests
  receipt.checks.push('knowledge-board-no-retry-or-browser-error')
  begin('board-complete')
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
    await readAgain()
  }
  receipt.passed = true
} catch (error) {
  if (stage.startsWith('knowledge-')) {
    await page.screenshot({ path: `${output}/knowledge-failure.png` }).catch(() => {})
  }
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
