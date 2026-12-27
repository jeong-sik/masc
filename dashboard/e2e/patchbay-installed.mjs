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
  await captureFrom(page, name, fullPage)
}
async function captureFrom(view, name, fullPage = false) {
  check = `${name}-screenshot`
  const bytes = await view.screenshot({ path: `${output}/${name}.png`, fullPage })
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
  const requests = { posts: 0, comments: 0, votes: 0, pages: 0, errors: 0, rateLimited: 0 }
  page.on('response', res => { if (res.status() === 429) requests.rateLimited++ })
  page.on('pageerror', () => { requests.errors++ })
  page.on('request', req => {
    if (req.method() !== 'POST' || req.url() !== origin + '/graphql') return
    switch (req.postDataJSON().operationName) {
      case 'BoardPostComposerCreateMutation': requests.posts++; break
      case 'BoardCommentWriteMutation': requests.comments++; break
      case 'BoardVotesCastMutation': requests.votes++; break
      case 'WikiTabSaveMutation': requests.pages++; break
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
  await write(first)
  await post.getByRole('textbox').fill(note)
  await button(post, '댓글 등록').click()
  await comments.getByText(note, { exact: true }).waitFor()
  begin('board-second')
  await write(second)
  assert.equal(await post.getByText(note, { exact: true }).count(), 0)
  begin('board-back')
  await open(first)
  await comments.getByText(note, { exact: true }).waitFor()
  assert.equal(await post.getByRole('button', { name: /^(추천 \d+|비추천)$/ }).count(), 0)
  await capture('board-return')
  receipt.checks.push('knowledge-board-comment-returned')

  begin('wiki-open')
  await page.goto(origin + '/dashboard/#/knowledge/wiki', { waitUntil: 'domcontentloaded' })
  const index = page.getByLabel('Wiki 인덱스', { exact: true })
  const detail = page.getByLabel('Wiki 본문', { exact: true })
  const editor = detail.getByLabel('Markdown 본문 편집기', { exact: true })
  const east = { slug: 'east-log', title: '동쪽 창고 기록', body: '동쪽 창고에는 진열대가 세 개 있습니다.' }
  const west = { slug: 'west-log', title: '서쪽 창고 기록', body: '서쪽 창고에는 진열대가 두 개 있습니다.' }
  const edited = '동쪽 창고의 진열대 세 개를 모두 확인했습니다.'
  const tab = item => page.getByTestId('doc-tab-' + item.slug)
  const expectBody = async (item, text) => {
    await detail.locator('article.kn-md-panel').getByText(text, { exact: true }).waitFor()
    assert.equal(await tab(item).getAttribute('aria-selected'), 'true')
  }
  const summary = detail.getByLabel('페이지 요약', { exact: true })
  const save = button(detail, '저장')
  const onField = async (control, name) => {
    const notice = detail.getByRole('alert').filter({ hasText: name })
    await notice.waitFor()
    assert.equal(await control.evaluate(el => el === document.activeElement), true)
    assert.equal(await control.getAttribute('aria-invalid'), 'true')
    assert.equal(await control.getAttribute('aria-describedby'), await notice.getAttribute('id'))
  }
  const create = async item => {
    begin('wiki-create-' + item.slug)
    await index.getByRole('button', { name: /새 페이지/ }).click()
    await detail.locator('#wiki-slug').fill(item.slug)
    await detail.locator('#wiki-title').fill(item.title)
    const before = requests.pages
    if (item === east) {
      begin('wiki-missing-summary')
      await editor.fill(item.body)
      await save.click()
      await onField(summary, '요약')
      assert.equal(await editor.inputValue(), item.body)
      await capture('wiki-summary')
      assert.equal(requests.pages, before)
      receipt.checks.push('knowledge-wiki-missing-summary')
      await summary.fill('동쪽 창고의 진열대 수를 기록합니다.')
      begin('wiki-commit-east')
      await save.click()
    } else {
      begin('wiki-missing-body')
      await summary.fill('서쪽 창고의 진열대 수를 기록합니다.')
      await page.getByTestId('wiki-editor-mode-preview').click()
      await editor.waitFor({ state: 'detached' })
      await page.keyboard.press('Control+s')
      await onField(editor, '본문')
      assert.equal(requests.pages, before)
      receipt.checks.push('knowledge-wiki-missing-body')
      begin('wiki-commit-west')
      await editor.fill(item.body)
      await editor.press('Control+Enter')
    }
    await expectBody(item, item.body)
    assert.equal(requests.pages, before + 1)
  }
  await create(east)
  await create(west)
  begin('wiki-back')
  await tab(east).click()
  await expectBody(east, east.body)
  receipt.checks.push('knowledge-wiki-previous-page')
  begin('wiki-restore-draft')
  await button(detail, '편집').click()
  await editor.fill(edited)
  await tab(west).click()
  await expectBody(west, west.body)
  await tab(east).click()
  assert.equal(await editor.inputValue(), edited)
  await capture('wiki-draft')
  receipt.checks.push('knowledge-wiki-draft-on-return')
  begin('wiki-save-again')
  await save.click()
  await expectBody(east, edited)
  begin('wiki-reload')
  await page.reload({ waitUntil: 'domcontentloaded' })
  await index.getByText(east.title, { exact: true }).click()
  await expectBody(east, edited)
  await capture('wiki-saved')
  receipt.checks.push('knowledge-wiki-edited-page-after-reload')
  // Give the writer time to edit again before a real save reaches the server.
  // Only the request timing changes. All responses come from this installation.
  const third = { slug: 'north-log', title: '북쪽 창고 기록' }
  const firstLine = '북쪽 창고의 첫 조사입니다.'
  const missing = 'f'.repeat(64)
  const submitted = firstLine + '\n\n![[media:' + missing + '|현장 사진]]'
  const nextLine = '두 번째 조사에서 진열대를 셌습니다.'
  const finalLine = '세 번째로 수량을 확인했습니다.'
  const rival = '다른 탭에서 기록한 수량입니다.'
  const combined = {
    title: '북쪽 창고 공동 점검', summary: '두 탭에서 센 수량을 대조했습니다.',
    tags: ['core', 'review'], body: finalLine + '\n\n두 번째 탭의 기록도 반영했습니다.',
  }
  const lastLine = '두 기록을 대조한 다음 한 줄을 더 적었습니다.'
  const extra = combined.body + '\n\n' + lastLine + '\n'
  const endpoint = origin + '/graphql'
  const mutation = req => req.method() === 'POST' && req.url() === endpoint
    && req.postDataJSON().operationName === 'WikiTabSaveMutation'
  const writes = []
  receipt.continuedWrites = writes
  receipt.heldSelections = []
  const observeLine = async (panel, step) => {
    const position = await panel.evaluate(async (pane, at) => {
      const editor = pane.querySelector('textarea[aria-label="Markdown 본문 편집기"]')
      if (!(editor instanceof HTMLTextAreaElement)) throw new Error('missing editor')
      if (at === 'before') {
        const offset = editor.getBoundingClientRect().top - pane.getBoundingClientRect().top
        pane.scrollTop += offset - pane.clientHeight / 4
      }
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
      const area = pane.getBoundingClientRect()
      const style = getComputedStyle(editor)
      const lineTop = editor.getBoundingClientRect().top + editor.clientTop + parseFloat(style.paddingTop) - editor.scrollTop
      const lineEnd = lineTop + parseFloat(style.lineHeight)
      return {
        width: innerWidth, height: innerHeight, scroll: pane.scrollTop, extent: pane.scrollHeight,
        top: area.top, bottom: area.bottom, lineTop, lineEnd,
        visible: lineTop >= Math.max(0, area.top) && lineEnd <= Math.min(innerHeight, area.bottom),
      }
    }, step)
    receipt.readingPosition[step] = position
    await capture('wiki-scroll-' + step)
    check = 'wiki-continued-line-' + step
    assert.ok(position.scroll > 0 && position.visible)
  }
  const send = async (view, action, expected, before, continued, outcome) => {
    const panel = view.getByLabel('Wiki 본문', { exact: true })
    const input = panel.getByLabel('Markdown 본문 편집기', { exact: true })
    assert.equal(await input.inputValue(), before)
    const count = requests.pages
    let release
    const gate = new Promise(resolve => { release = resolve })
    const hold = async route => {
      if (!mutation(route.request())) return route.fallback()
      await gate
      await route.continue()
    }
    if (continued) await view.route(endpoint, hold)
    const submit = async () => {
      try {
        const [req] = await Promise.all([view.waitForRequest(mutation), action.click()])
        check = 'wiki-write-' + (writes.length + 1) + '-input'
        const sent = req.postDataJSON().variables.input
        assert.equal(sent.slug, third.slug)
        assert.equal(sent.body, before)
        assert.equal(sent.expectedRevision, expected?.revision ?? null)
        assert.equal(sent.expectedSha256, expected?.sha256 ?? null)
        if (expected?.revision === 3 || expected?.revision === 4) {
          assert.equal(sent.title, combined.title)
          assert.equal(sent.summary, combined.summary)
          assert.deepEqual(sent.tags, combined.tags)
        }
        if (!expected) assert.equal(sent.source, 'RESEARCH')
        else assert.equal(Object.hasOwn(sent, 'source'), false)
        if (!continued) return { sent }
        await input.fill(continued)
        const original = await input.elementHandle()
        await original.evaluate(el => {
          el.focus()
          el.setSelectionRange(0, 2, 'backward')
        })
        if (!expected) await observeLine(panel, 'before')
        return { sent, original }
      } finally {
        release()
      }
    }
    const [response, { sent, original }] = await Promise.all([
      view.waitForResponse(res => mutation(res.request())), submit(),
    ])
    if (continued) await view.unroute(endpoint, hold)
    check = 'wiki-write-' + (writes.length + 1) + '-reply'
    assert.equal(response.status(), 200)
    const result = (await response.json()).data.saveWikiPage
    assert.equal(result.__typename, outcome)
    const version = outcome === 'SaveWikiPageConflict' ? result.currentPage : result
    assert.equal(version.slug, third.slug)
    assert.match(version.sha256, /^[a-f0-9]{64}$/)
    if (outcome === 'SaveWikiPageSuccess') {
      assert.equal(version.revision, (expected?.revision ?? 0) + 1)
      assert.equal(result.action, expected ? 'UPDATED' : 'CREATED')
    }
    writes.push({ sent: sent.expectedRevision, result: result.__typename, revision: version.revision,
      continued: Boolean(continued), warningCount: result.warnings?.length ?? 0 })
    if (continued) {
      check = 'wiki-write-' + writes.length + '-retained'
      await panel.locator('.kn-sub-id').filter({ hasText: 'rev ' + version.revision + ' · sha256 ' + version.sha256.slice(0, 12) }).waitFor()
      await button(panel, '저장').waitFor()
      assert.equal(await input.inputValue(), continued)
      const observed = await input.evaluate((el, old) => ({
        same: el === old, focused: document.activeElement === old, start: el.selectionStart,
        end: el.selectionEnd, direction: el.selectionDirection,
      }), original)
      assert.deepEqual(observed, { same: true, focused: true, start: 0, end: 2, direction: 'backward' })
      if (!expected) await observeLine(panel, 'after')
      await view.keyboard.insertText('확인')
      assert.equal(await input.inputValue(), '확인' + continued.slice(2))
      await view.keyboard.press('Control+z')
      assert.equal(await input.inputValue(), continued)
      receipt.heldSelections.push({ revision: version.revision, ...observed, typed: true, undo: true })
      await original.dispose()
      assert.equal(await panel.locator('.kn-conflict-box').count(), 0)
      const source = panel.locator('#wiki-source')
      assert.equal(await source.inputValue(), 'research')
      assert.equal(await source.isDisabled(), true)
    }
    assert.equal(requests.pages, count + 1)
    return version
  }

  begin('wiki-create-and-continue')
  await index.getByRole('button', { name: /새 페이지/ }).click()
  await detail.locator('#wiki-slug').fill(third.slug)
  await detail.locator('#wiki-title').fill(third.title)
  await detail.locator('#wiki-source').selectOption('research')
  await summary.fill('두 탭에서 같은 기록을 확인합니다.')
  await editor.fill(submitted)
  const originalSize = page.viewportSize()
  receipt.readingPosition = {}
  await page.setViewportSize({ width: 1280, height: 480 })
  const v1 = await send(page, save, null, submitted, nextLine, 'SaveWikiPageSuccess')
  await page.setViewportSize(originalSize)
  assert.equal(v1.missingMediaRefs.length, 1)
  assert.ok(v1.warnings.length > 0)
  assert.equal(await tab(third).getAttribute('aria-selected'), 'true')
  receipt.checks.push('knowledge-wiki-created-and-continued')
  begin('wiki-warning')
  const notice = page.locator('.ap-toast--warning').filter({ hasText: third.slug })
  await notice.waitFor()
  await notice.hover()
  assert.equal(await notice.getAttribute('role'), 'status')
  await capture('wiki-continued')
  const [other] = await Promise.all([
    context.waitForEvent('page'), button(notice, '문서 새 탭에서 보기').click(),
  ])
  try {
    other.on('request', req => { if (mutation(req)) requests.pages++ })
    other.on('response', res => { if (res.status() === 429) requests.rateLimited++ })
    other.on('pageerror', () => { requests.errors++ })
    begin('wiki-new-tab-opened')
    // The pointer was over the action, which pauses the toast above Save.
    if (await notice.isVisible()) await button(notice, '닫기').click()
    await notice.waitFor({ state: 'hidden' })
    await other.waitForURL(origin + '/dashboard/#/knowledge/wiki/' + third.slug)
    const otherPanel = other.getByLabel('Wiki 본문', { exact: true })
    const otherEditor = otherPanel.getByLabel('Markdown 본문 편집기', { exact: true })
    await otherPanel.locator('article.kn-md-panel').filter({ hasText: firstLine }).waitFor()
    assert.equal(await editor.inputValue(), nextLine)
    await button(otherPanel, '편집').click()
    await otherEditor.fill(rival)
    receipt.checks.push('knowledge-wiki-warning-opened')
    begin('wiki-second-write')
    const v2 = await send(page, save, v1, nextLine, finalLine, 'SaveWikiPageSuccess')
    begin('wiki-third-write')
    const v3 = await send(page, save, v2, finalLine, null, 'SaveWikiPageSuccess')
    await expectBody(third, finalLine)
    receipt.checks.push('knowledge-wiki-next-versions')
    begin('wiki-stale-tab')
    const otherSave = button(otherPanel, '저장')
    const conflict = await send(other, otherSave, v1, rival, null, 'SaveWikiPageConflict')
    assert.equal(conflict.sha256, v3.sha256)
    assert.equal(conflict.revision, v3.revision)
    await otherPanel.locator('.kn-diff-box[aria-busy="false"]').waitFor()
    assert.equal(await otherEditor.inputValue(), rival)
    await captureFrom(other, 'wiki-conflict')
    receipt.checks.push('knowledge-wiki-conflict-retained')
    begin('wiki-combine')
    const comparison = otherPanel.locator('.kn-conflict-box')
    const previousCount = requests.pages
    await otherPanel.locator('#wiki-title').fill('  ' + combined.title + ' ')
    await otherPanel.getByLabel('페이지 요약', { exact: true }).fill(' ' + combined.summary + '  ')
    await otherPanel.getByLabel('태그', { exact: true }).fill(' core, , review ')
    await otherEditor.fill(combined.body)
    const shown = comparison.locator('.kn-diff-box')
    await shown.filter({ hasText: '두 번째 탭의 기록도 반영했습니다.' }).waitFor()
    assert.ok((await shown.textContent()).includes(finalLine))
    assert.ok(!(await shown.textContent()).includes(rival))
    assert.deepEqual(await comparison.locator('ins').allTextContents(),
      [combined.title, combined.summary, combined.tags.join(', ')])
    assert.equal(requests.pages, previousCount)
    await otherPanel.locator('.kn-editor-preview-pane').getByText('두 번째 탭의 기록도 반영했습니다.', { exact: true }).waitFor()
    await captureFrom(other, 'wiki-combined')
    begin('wiki-retry-and-continue')
    const retry = otherPanel.getByRole('button', { name: /내 수정본 저장/ })
    const v4 = await send(other, retry, conflict, combined.body, extra, 'SaveWikiPageSuccess')
    receipt.reconciliation = {
      version: conflict.revision, compared: ['title', 'summary', 'tags', 'body'], requestMatched: true,
    }
    await otherPanel.locator('.kn-editor-preview-pane').getByText(lastLine, { exact: true }).waitFor()
    await captureFrom(other, 'wiki-retry')
    begin('wiki-fifth-write')
    const v5 = await send(other, otherSave, v4, extra, null, 'SaveWikiPageSuccess')
    assert.equal(v5.revision, 5)
    await otherPanel.locator('article.kn-md-panel').getByText(lastLine, { exact: true }).waitFor()
    receipt.checks.push('knowledge-wiki-retry-continued')
  } catch (error) {
    const at = check
    await captureFrom(other, 'wiki-other-failure').catch(() => console.error('No other tab'))
    check = at
    throw error
  } finally {
    await other.close()
  }
  begin('wiki-reload-fifth')
  await page.reload({ waitUntil: 'domcontentloaded' })
  await index.getByText(combined.title, { exact: true }).click()
  await expectBody(third, lastLine)
  for (const line of combined.body.split('\n\n')) await expectBody(third, line)
  await capture('wiki-final')
  receipt.checks.push('knowledge-wiki-latest-reloaded')
  begin('wiki-overlapping-drafts')
  await button(detail, '편집').click()
  assert.equal(await editor.inputValue(), extra)
  assert.equal(await detail.locator('#wiki-title').inputValue(), combined.title)
  assert.equal(await summary.inputValue(), combined.summary)
  assert.equal(await detail.getByLabel('태그', { exact: true }).inputValue(), combined.tags.join(', '))
  const waiting = '원래 탭에서 쓰던 메모입니다.'
  const newDraft = '새 문서 탭에 적은 별도 메모입니다.'
  await editor.fill(waiting)
  await index.getByRole('button', { name: /새 페이지/ }).click()
  await detail.locator('#wiki-slug').fill(third.slug)
  await detail.locator('#wiki-title').fill('같은 주소로 쓰던 초안')
  await summary.fill('주소를 바꾸기 전 초안입니다.')
  await editor.fill(newDraft)
  const [reply] = await Promise.all([page.waitForResponse(res => mutation(res.request())), save.click()])
  assert.equal(reply.status(), 200)
  const collision = (await reply.json()).data.saveWikiPage
  assert.equal(collision.__typename, 'SaveWikiPageConflict')
  assert.equal(collision.currentPage.revision, 5)
  const originalTab = button(detail, '같은 주소의 초안 열기')
  await originalTab.waitFor()
  await detail.locator('.kn-diff-box[aria-busy="false"]').waitFor()
  await capture('wiki-overlap')
  await originalTab.click()
  assert.equal(await tab(third).getAttribute('aria-selected'), 'true')
  assert.equal(await editor.inputValue(), waiting)
  await capture('wiki-original-draft')
  await page.getByTestId('doc-tab-__new__').click()
  assert.equal(await editor.inputValue(), newDraft)
  await originalTab.waitFor()
  await detail.locator('.kn-diff-box[aria-busy="false"]').waitFor()
  await capture('wiki-return-draft')
  receipt.reconciliation = {
    ...receipt.reconciliation, combinedAfterReload: true, duplicateVersion: collision.currentPage.revision,
    duplicate: collision.__typename, retained: ['existing', 'new'],
  }
  begin('wiki-long-version')
  await button(detail, '취소').click()
  await tab(third).click()
  assert.equal(await editor.inputValue(), waiting)
  const serverBody = Array.from({ length: 1200 }, (_, i) => i + '. 함께 작성하는 창고 점검 기록입니다.\n').join('')
  const draftBody = serverBody.replaceAll('창고 점검', '재고 정리')
  const saveLongDraft = async (action, expectedRevision, expectedSha256, text) => {
    const [response] = await Promise.all([page.waitForResponse(res => mutation(res.request())), action()])
    const sent = response.request().postDataJSON().variables.input
    assert.equal(sent.expectedRevision, expectedRevision)
    assert.equal(sent.expectedSha256, expectedSha256)
    assert.equal(sent.body, text)
    assert.equal(response.status(), 200)
    return (await response.json()).data.saveWikiPage
  }
  await editor.fill(serverBody)
  const firstLong = await saveLongDraft(() => editor.press('Control+Enter'), 5, collision.currentPage.sha256, serverBody)
  assert.equal(firstLong.__typename, 'SaveWikiPageSuccess')
  assert.equal(firstLong.revision, 6)
  await button(detail, '편집').waitFor()
  begin('wiki-long-conflict')
  const workers = []
  page.on('worker', worker => {
    const name = new URL(worker.url()).pathname.split('/').at(-1)
    if (name?.includes('wiki-diff-worker')) workers.push(name)
  })
  await index.getByRole('button', { name: /새 페이지/ }).click()
  await detail.locator('#wiki-slug').fill(third.slug)
  await detail.locator('#wiki-title').fill(combined.title)
  await summary.fill(combined.summary)
  await editor.fill(draftBody)
  const otherVersion = await saveLongDraft(() => editor.press('Control+Enter'), null, null, draftBody)
  assert.equal(otherVersion.__typename, 'SaveWikiPageConflict')
  assert.equal(otherVersion.currentPage.revision, 6)
  assert.equal(otherVersion.currentPage.sha256, firstLong.sha256)
  const complete = detail.locator('.kn-diff-box[aria-busy="false"]')
  await complete.waitFor()
  begin('wiki-compare-while-scrolled')
  await complete.evaluate(el => el.scrollIntoView({ behavior: 'instant', block: 'center' }))
  await complete.hover()
  await page.mouse.wheel(0, 1540)
  await page.waitForFunction(() => document.querySelector('.kn-diff-box').scrollTop >= 1500)
  await capture('wiki-inside-before')
  await complete.evaluate(panel => {
    const button = document.querySelector('.kn-conflict-box .kn-btn-warn')
    const observation = {
      initial: panel.scrollTop, minimum: panel.scrollTop, pending: 0, statusWithinPanel: true,
      allowedWhilePending: false, previousVisible: false,
    }
    const watcher = new MutationObserver(() => {
      observation.minimum = Math.min(observation.minimum, panel.scrollTop)
      if (panel.getAttribute('aria-busy') !== 'true') return
      observation.pending++
      const bounds = panel.getBoundingClientRect()
      const status = panel.querySelector('.kn-diff-progress')?.getBoundingClientRect()
      if (!status || status.top < bounds.top || status.bottom > bounds.bottom) observation.statusWithinPanel = false
      if (!button.disabled) observation.allowedWhilePending = true
      if (panel.querySelector('pre')) observation.previousVisible = true
    })
    watcher.observe(panel, { attributes: true, subtree: true, characterData: true, childList: true })
    window.finishCompare = () => {
      watcher.disconnect()
      return { ...observation, end: panel.scrollTop }
    }
  })
  begin('wiki-long-input')
  await editor.evaluate(el => {
    el.focus()
    el.setSelectionRange(0, 0)
    el.scrollTop = 0
    el.scrollIntoView({ behavior: 'instant', block: 'center' })
    window.inputFrames = []
    el.addEventListener('input', () => {
      const start = performance.now()
      const before = el.getBoundingClientRect().top
      requestAnimationFrame(() => {
        const after = el.getBoundingClientRect().top
        window.inputFrames.push([Number((performance.now() - start).toFixed(2)), before, after, document.activeElement === el])
      })
    }, { capture: true })
  })
  const prefix = 'abcdefgh'
  for (const [i, key] of [...prefix].entries()) {
    await page.keyboard.press(key)
    await page.waitForFunction(n => window.inputFrames.length === n, i + 1)
  }
  const series = await page.evaluate(() => window.inputFrames)
  const expectedBody = prefix + draftBody
  await complete.locator('.kn-diff-added').filter({ hasText: prefix }).first().waitFor()
  const top = await editor.evaluate(el => el.getBoundingClientRect().top)
  receipt.inputTrial = {
    lines: 1200, bytes: Buffer.byteLength(draftBody), series, top, workers, requests: requests.pages,
  }
  assert.ok(series.every(row => row[3]))
  assert.equal(await editor.inputValue(), expectedBody)
  assert.equal(requests.pages, 12)
  await capture('wiki-typed-line')
  const comparison = await page.evaluate(() => window.finishCompare())
  receipt.inputTrial.comparison = comparison
  await complete.evaluate(el => el.scrollIntoView({ behavior: 'instant', block: 'center' }))
  await capture('wiki-inside-after')
  assert.equal(comparison.minimum, comparison.initial)
  assert.equal(comparison.end, comparison.initial)
  assert.equal(comparison.allowedWhilePending, false)
  assert.equal(comparison.previousVisible, false)
  assert.ok(comparison.pending > 0)
  assert.ok(comparison.statusWithinPanel)
  begin('wiki-comparison-shrinks')
  await editor.fill(serverBody)
  await complete.waitFor()
  const reset = await complete.evaluate(el => el.scrollTop)
  assert.equal(reset, 0)
  receipt.inputTrial.sameTextScroll = reset
  await editor.fill(expectedBody)
  await complete.locator('.kn-diff-added').filter({ hasText: prefix }).first().waitFor()
  assert.equal(requests.pages, 12)
  begin('wiki-second-writer')
  const secondTab = await context.newPage()
  secondTab.on('request', req => { if (mutation(req)) requests.pages++ })
  secondTab.on('response', res => { if (res.status() === 429) requests.rateLimited++ })
  secondTab.on('pageerror', () => { requests.errors++ })
  const appendix = '다른 탭에서 마지막 선반을 확인했습니다.\n'
  const serverUpdate = await (async () => {
    try {
      await secondTab.goto(origin + '/dashboard/#/knowledge/wiki/' + third.slug, { waitUntil: 'domcontentloaded' })
      const pane = secondTab.getByLabel('Wiki 본문', { exact: true })
      const field = pane.getByLabel('Markdown 본문 편집기', { exact: true })
      await button(pane, '편집').click()
      assert.equal(await field.inputValue(), serverBody)
      await field.fill(serverBody + appendix)
      const [reply] = await Promise.all([secondTab.waitForResponse(r => mutation(r.request())), field.press('Control+Enter')])
      const sent = reply.request().postDataJSON().variables.input
      assert.equal(sent.expectedRevision, 6)
      assert.equal(sent.expectedSha256, firstLong.sha256)
      const result = (await reply.json()).data.saveWikiPage
      assert.equal(result.__typename, 'SaveWikiPageSuccess')
      assert.equal(result.revision, 7)
      await button(pane, '편집').waitFor()
      return result
    } finally {
      await secondTab.close()
    }
  })()
  await page.bringToFront()
  begin('wiki-keyboard-retry')
  const sendDraft = detail.getByRole('button', { name: /내 수정본 저장/ })
  await complete.evaluate(el => el.scrollIntoView({ behavior: 'instant', block: 'center' }))
  await complete.hover()
  await page.mouse.wheel(0, 1540)
  await page.waitForFunction(() => document.querySelector('.kn-diff-box').scrollTop >= 1500)
  const box = detail.getByRole('region', { name: '초안으로 바뀌는 내용' })
  const focusInBox = () => box.evaluate(el => el === document.activeElement)
  let release
  const delay = new Promise(resolve => { release = resolve })
  const hold = async route => {
    if (!mutation(route.request())) return route.fallback()
    await delay
    await route.continue()
  }
  await page.route(endpoint, hold)
  const useKeyboard = async () => {
    try {
      await sendDraft.focus()
      await Promise.all([page.waitForRequest(mutation), page.keyboard.press('Enter')])
      for (let i = 0; i < 8 && !await focusInBox(); i++) await page.keyboard.press('Shift+Tab')
      assert.equal(await focusInBox(), true)
      assert.ok(await box.evaluate(el => el.scrollTop > 0))
    } finally {
      release()
    }
  }
  const newer = await saveLongDraft(useKeyboard, 6, firstLong.sha256, expectedBody)
  await page.unroute(endpoint, hold)
  assert.equal(newer.__typename, 'SaveWikiPageConflict')
  assert.equal(newer.currentPage.revision, 7)
  assert.equal(newer.currentPage.sha256, serverUpdate.sha256)
  await complete.filter({ hasText: appendix.trim() }).waitFor()
  assert.equal(await editor.inputValue(), expectedBody)
  const held = await focusInBox()
  const start = await box.evaluate(el => el.scrollTop)
  receipt.inputTrial.keyboard = { submitted: 6, received: 7, held, start }
  assert.equal(held, true)
  assert.equal(start, 0)
  begin('wiki-keyboard-page')
  await page.keyboard.press('PageDown')
  await page.waitForFunction(() => document.querySelector('.kn-diff-box').scrollTop > 0)
  receipt.inputTrial.keyboard.advanced = await focusInBox()
  assert.ok(receipt.inputTrial.keyboard.advanced)
  await capture('wiki-keyboard')
  begin('wiki-long-save')
  const reconciled = expectedBody + appendix
  await editor.fill(reconciled)
  await complete.locator('.kn-diff-added').filter({ hasText: prefix }).first().waitFor()
  const committed = await saveLongDraft(() => sendDraft.click(), 7, serverUpdate.sha256, reconciled)
  assert.equal(committed.__typename, 'SaveWikiPageSuccess')
  assert.equal(committed.revision, 8)
  await button(detail, '편집').waitFor()
  await page.reload({ waitUntil: 'domcontentloaded' })
  await index.getByText(combined.title, { exact: true }).click()
  await button(detail, '편집').click()
  assert.equal(await editor.inputValue(), reconciled)
  receipt.inputTrial.persisted = committed.revision
  begin('request-counts')
  assert.deepEqual(requests, { posts: 2, comments: 1, votes: 0, pages: 15, errors: 0, rateLimited: 0 })
  receipt.knowledge = { ...requests, browser: browser.version() }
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
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  if (stage.startsWith('knowledge-') && !page.isClosed()) {
    await capture('knowledge-failure').catch(() => console.error('No screenshot'))
  }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
