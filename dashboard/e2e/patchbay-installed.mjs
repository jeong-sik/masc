// Measurement branch. The second Board post and the failed comment file are
// fixtures. All stored comments and the duplicate refusal come from the installed server.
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
  }
  // Measurement branch only. Leave the preset journey untouched, and use
  // isolated pages of the installed Board in the same owned Chromium process.
  if (phase === 'preset' && output.endsWith('/run-1')) {
    stage = 'board-composer'
    const { tsImport } = await import('tsx/esm/api')
    const { parseGraphqlRequest } = await tsImport('../src/test-support/graphql-request.ts', import.meta.url)
    const { ROUTE } = await tsImport('../src/routes/paths.ts', import.meta.url)
    const storageState = await context.storageState()
    const observations = []
    const parse = request => parseGraphqlRequest(request.url(), { body: request.postData() })
    const creation = request => parse(request)?.op === 'BoardPostComposerCreateMutation'
    const commenting = request => parse(request)?.op === 'BoardCommentWriteMutation'
    for (const [width, height] of [[320, 784], [390, 844], [1280, 900]]) {
      const c = await browser.newContext({ storageState, viewport: { width, height }, serviceWorkers: 'block' })
      const p = await c.newPage()
      p.setDefaultTimeout(12000)
      const row = { width, height, reads: 0, writes: [], uploads: [], pickers: 0, passed: false }
      observations.push(row)
      p.on('filechooser', () => { row.pickers++ })
      p.on('response', response => {
        if (response.request().method() === 'POST' && new URL(response.url()).pathname === '/api/v1/attachments') {
          row.uploads.push(response.status())
        }
      })
      const step = name => { check = 'board-' + width + '-' + name; row.step = name }
      const savedTitle = '공유 기록 ' + width
      const first = '공개할 첫 번째 글 ' + width
      const next = '다음 글을 계속 작성합니다 ' + width
      const refusal = '보류된 게시 요청'
      let gate, pendingComment
      let rejectFile = false
      const comments = { requests: 0, outcomes: [] }
      row.comments = comments
      await c.route('**/*', async route => {
        const req = route.request()
        if (new URL(req.url()).origin !== origin) return route.abort('blockedbyclient')
        if (rejectFile && req.method() === 'POST' && new URL(req.url()).pathname === '/api/v1/attachments') {
          return route.fulfill({ status: 507, json: { ok: false, error: '공간이 부족합니다' } })
        }
        const op = parse(req)
        if (op?.op === 'BoardListQuery') row.reads++
        if (commenting(req)) {
          comments.requests++
          if (!pendingComment) return route.abort('blockedbyclient')
          await pendingComment.wait
          return route.continue()
        }
        if (!creation(req)) return route.continue()
        const current = gate
        row.writes.push({ title: op.vars.input.title, body: op.vars.input.body, mode: current?.mode })
        if (!current) return route.abort('blockedbyclient')
        await current.wait
        // Never proxy authenticated writes through the Node request client.
        // Chromium sends the real mutation with its own session cookie.
        if (current.mode === 'real') return route.continue()
        return route.fulfill({ status: 200, json: { data: {
          createBoardPost: { __typename: 'BoardWriteFailed', detail: refusal },
        } } })
      })
      try {
        step('navigate')
        const address = new URL('/dashboard/', origin)
        address.hash = ROUTE.knowledgeBoard
        await p.goto(address.href, { waitUntil: 'domcontentloaded' })
        const create = p.getByRole('button', { name: /새 글/ })
        const form = p.locator('form').filter({ has: p.getByPlaceholder('제목', { exact: true }) })
        const title = form.getByPlaceholder('제목', { exact: true })
        const body = form.getByPlaceholder(/Markdown/)
        const send = form.getByRole('button', { name: '게시', exact: true })
        const cancel = form.getByRole('button', { name: '취소', exact: true })
        const picker = form.getByRole('button', { name: /이미지 · 파일 첨부/ })
        const native = form.getByTestId('attachment-file-input')
        const hold = async mode => {
          let release
          const wait = new Promise(resolve => { release = resolve })
          gate = { mode, release, wait }
          const [request] = await Promise.all([p.waitForRequest(creation), send.click()])
          return parse(request).vars.input
        }
        const deliver = async () => {
          const pending = p.waitForResponse(res => creation(res.request()))
          gate.release()
          const response = await pending
          row.status = response.status()
          const data = await response.json()
          row.outcome = data?.data?.createBoardPost?.__typename
          return data?.data?.createBoardPost
        }
        const geometry = () => form.evaluate(el => {
          const rect = node => {
            const { x, y, width, height } = node.getBoundingClientRect()
            return { x, y, width, height, overflow: node.scrollWidth - node.clientWidth }
          }
          return { root: rect(document.documentElement), form: rect(el),
            title: rect(el.querySelector('input')), body: rect(el.querySelector('textarea')),
            native: rect(el.querySelector('input[type=file]')),
            picker: rect(el.querySelector('.att-composer-bar button')),
            send: rect(el.querySelector('[type=submit]')), cancel: rect(el.querySelector('.kn-actions [type=button]')) }
        })
        step('open')
        await create.click()
        await title.fill(savedTitle)
        await body.fill(first)
        await p.evaluate(() => document.fonts.ready)
        step('picker-hidden')
        row.empty = await geometry()
        assert.equal(await native.count(), 1)
        assert.equal(await native.isVisible(), false)
        assert.equal(await picker.isVisible(), true)
        await p.screenshot({ path: output + '/board-' + width + '-empty.png' })
        step('picker-open')
        const [chooser] = await Promise.all([p.waitForEvent('filechooser'), picker.click()])
        assert.equal(chooser.isMultiple(), true)
        assert.equal(await chooser.element().evaluate(el => !el.getClientRects().length), true)
        step('upload')
        const bytes = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=', 'base64')
        await chooser.setFiles({ name: 'board-probe.png', mimeType: 'image/png', buffer: bytes })
        const chip = form.getByTestId('attachment-chip')
        await chip.waitFor()
        step('upload-confirm')
        await form.locator('[data-testid=attachment-chip][data-status=ready]').waitFor()
        assert.equal(row.pickers, 1)
        assert.equal(row.uploads.length, 1)
        row.uploadReady = true
        row.closures = []
        const interrupt = async (keepReady, text) => {
          const proof = { keepReady }
          row.closures.push(proof)
          const label = keepReady ? 'ready' : 'alone'
          step('interrupt-' + label)
          gate = undefined
          const previous = row.writes.length
          // Hold just one test file in the browser. Keep the real abort
          // signal and deliberately deliver a late success after reopening.
          await p.evaluate(() => {
            const ordinary = globalThis.fetch
            let release
            const delayed = new Promise(resolve => { release = resolve })
            globalThis.__delay = { release }
            globalThis.fetch = (url, init) => {
              if (init?.method !== 'POST' || init.body?.name !== 'pending.png'
                  || new URL(url, location.href).pathname !== '/api/v1/attachments') return ordinary(url, init)
              globalThis.fetch = ordinary
              globalThis.__delay.signal = init.signal
              globalThis.__delay.file = init.body
              return delayed
            }
          })
          await native.setInputFiles({ name: 'pending.png', mimeType: 'image/png', buffer: bytes })
          const sending = form.locator('[data-testid=attachment-chip][data-status=uploading]')
          await sending.waitFor()
          await p.waitForFunction(() => !!globalThis.__delay.signal)
          step('pending-preview-' + label)
          // A displayed image and a fetch use different browser policies.
          // Observe decoding, then the real release of that exact object URL.
          proof.preview = await sending.locator('img').evaluate(async image => {
            await image.decode()
            const url = image.currentSrc
            const original = URL.revokeObjectURL
            const state = globalThis.__delay
            state.revoked = 0
            state.restore = () => { URL.revokeObjectURL = original }
            URL.revokeObjectURL = value => {
              original.call(URL, value)
              if (value === url) state.revoked++
            }
            const result = { local: url.startsWith('blob:'), width: image.naturalWidth, height: image.naturalHeight }
            try { result.fetchAllowed = (await fetch(url)).ok } catch { result.fetchAllowed = false }
            return result
          })
          assert.equal(proof.preview.local, true)
          assert.deepEqual([proof.preview.width, proof.preview.height], [1, 1])
          step('blocked-' + label)
          proof.blocked = await send.isDisabled()
          assert.equal(proof.blocked, true)
          await form.evaluate(el => el.requestSubmit())
          proof.waiting = await geometry()
          const close = p.locator('.kn-board-filter-bar').getByRole('button', { name: /^(새 글 )?닫기$/ })
          await close.click()
          await form.waitFor({ state: 'detached' })
          step('abort-' + label)
          await p.waitForFunction(() => globalThis.__delay.signal.aborted)
          proof.aborted = true
          proof.revocations = await p.evaluate(() => globalThis.__delay.revoked)
          assert.equal(proof.revocations, 1)
          await create.click()
          const expectReopened = async () => {
            assert.equal(await title.inputValue(), savedTitle)
            assert.equal(await body.inputValue(), text)
            assert.equal(await send.isEnabled(), true)
            assert.equal(await form.getByRole('alert').count(), 0)
            assert.deepEqual(await chip.evaluateAll(els => els.map(el => el.dataset.status)), keepReady ? ['ready'] : [])
            if (keepReady) assert.ok(await chip.getByRole('button', { name: 'board-probe.png 첨부 제거' }).isVisible())
            assert.equal(row.writes.length, previous)
          }
          step('before-late-answer-' + label)
          await expectReopened()
          await p.evaluate(async () => {
            const file = globalThis.__delay.file
            const digest = await crypto.subtle.digest('SHA-256', await file.arrayBuffer())
            const hash = [...new Uint8Array(digest)].map(n => n.toString(16).padStart(2, '0')).join('')
            const id = 'att_' + hash
            globalThis.__delay.release(Response.json({ ok: true, data: {
              id, attachment_id: id, sha256: hash, url: '/api/v1/attachments/' + id,
              mime_type: file.type, kind: 'image', bytes: file.size, filename: file.name, origin: 'user_upload',
            } }, { status: 201 }))
            await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
            globalThis.__delay.restore()
            delete globalThis.__delay
          })
          step('after-late-answer-' + label)
          await expectReopened()
          proof.after = await geometry()
          for (const g of [proof.waiting, proof.after]) {
            assert.equal(g.root.overflow, 0)
            assert.equal(g.form.overflow, 0)
          }
          proof.passed = true
          await p.screenshot({ path: output + '/board-' + width + '-closed-' + label + '.png' })
        }
        await interrupt(true, first)
        step('held-post')
        const submitted = await hold('real')
        assert.equal(submitted.body, first)
        assert.equal(submitted.title, savedTitle)
        assert.equal(submitted.attachmentIds.length, 1)
        assert.equal(await send.isDisabled(), true)
        await body.fill(next)
        row.before = await geometry()
        step('server-result')
        const answer = await deliver()
        row.accepted = answer?.__typename
        assert.equal(row.accepted, 'BoardPostCreated')
        step('first-visible')
        const posted = p.locator('button.kn-board-row').filter({ has: p.getByText(savedTitle, { exact: true }) })
        await posted.waitFor({ state: 'attached' })
        step('kept-draft')
        assert.equal(await title.inputValue(), savedTitle)
        assert.equal(await body.inputValue(), next)
        assert.equal(await send.isEnabled(), true)
        assert.equal(await chip.count(), 1)
        row.keptDraft = true
        row.after = await geometry()
        await p.screenshot({ path: output + '/board-' + width + '-success.png' })
        step('readback')
        const readBack = async () => p.evaluate(async ({ token, title }) => {
          const result = await fetch('/graphql', { method: 'POST', credentials: 'same-origin',
            headers: { 'content-type': 'application/json', 'x-masc-csrf-token': token },
            body: JSON.stringify({ query: `query ProbePostedDraft($title: String!) {
              boardPosts(first: 10, sortBy: RECENT, query: $title) {
                edges { node { id title body attachments { __typename ... on Attachment { attachmentId } } } }
              }
            }`, variables: { title } }) })
          const graph = await result.json()
          return graph.data?.boardPosts?.edges.map(edge => edge.node).filter(post => post.title === title)
        }, { token: csrfToken, title: savedTitle })
        const saved = await readBack()
        assert.deepEqual(saved, [{ id: answer.post.id, title: savedTitle, body: first,
          attachments: [{ __typename: 'Attachment', attachmentId: submitted.attachmentIds[0] }] }])
        row.verifiedSavedBody = true
        step('remove-attachment')
        await chip.getByRole('button', { name: 'board-probe.png 첨부 제거', exact: true }).click()
        await chip.waitFor({ state: 'detached' })
        row.removed = await geometry()
        row.stayed = await send.isVisible()
        assert.equal(row.stayed, true)
        assert.equal(await body.inputValue(), next)
        assert.equal(await send.isEnabled(), true)
        await p.screenshot({ path: output + '/board-' + width + '-removed.png' })
        await interrupt(false, next)
        step('held-refusal')
        const second = await hold('fixture-refusal')
        assert.equal(second.body, next)
        assert.deepEqual(second.attachmentIds, [])
        await cancel.click()
        await create.click()
        assert.equal(await body.inputValue(), next)
        step('reopened')
        const failed = await deliver()
        assert.equal(failed?.__typename, 'BoardWriteFailed')
        await p.getByText('「' + savedTitle + '」 게시글 작성 실패: ' + refusal, { exact: true }).waitFor()
        assert.equal(await form.getByRole('alert').count(), 0)
        assert.equal(await title.inputValue(), savedTitle)
        assert.equal(await body.inputValue(), next)
        assert.equal(await send.isEnabled(), true)
        row.refusalOutsideDraft = true
        row.reopened = await geometry()
        await p.screenshot({ path: output + '/board-' + width + '-reopened.png' })
        step('confirm')
        assert.deepEqual(await readBack(), saved)
        assert.equal(row.writes.length, 2)
        for (const state of [row.empty, row.before, row.after, row.reopened]) {
          assert.equal(state.root.overflow, 0)
          assert.equal(state.form.overflow, 0)
          assert.equal(state.native.width, 0)
          assert.equal(state.native.height, 0)
          for (const field of [state.title, state.body, state.picker, state.send, state.cancel]) {
            assert.ok(field.width > 0 && field.height > 0 && field.x >= 0 && field.x + field.width <= width + 0.5)
          }
        }
        step('comment-picker')
        await cancel.click()
        await posted.click()
        const opened = p.getByRole('heading', { level: 2, name: savedTitle, exact: true })
        await opened.waitFor()
        row.clicked = true
        const commentPicker = p.getByRole('button', { name: /댓글 파일 첨부/ })
        await commentPicker.waitFor()
        const commentZone = p.getByTestId('attachment-composer').filter({ has: commentPicker })
        row.comment = await commentZone.evaluate(el => {
          const input = el.querySelector('input[type=file]')
          const button = el.querySelector('.att-composer-bar button').getBoundingClientRect()
          return { nativeRects: input.getClientRects().length, width: button.width, height: button.height,
            overflow: el.scrollWidth - el.clientWidth }
        })
        assert.equal(row.comment.nativeRects, 0)
        assert.equal(row.comment.overflow, 0)
        const [commentChooser] = await Promise.all([p.waitForEvent('filechooser'), commentPicker.click()])
        await commentChooser.setFiles([])
        assert.equal(row.pickers, 2)
        assert.equal(row.uploads.length, 1)
        await p.screenshot({ path: output + '/board-' + width + '-comment.png' })
        const replyForm = p.locator('form').filter({ has: commentPicker })
        const text = replyForm.getByRole('textbox')
        const submit = replyForm.getByRole('button', { name: '댓글 등록', exact: true })
        const beginComment = async () => {
          let release
          const wait = new Promise(resolve => { release = resolve })
          pendingComment = { release, wait }
          const [request] = await Promise.all([p.waitForRequest(commenting), submit.click()])
          const input = parse(request).vars.input
          assert.equal(input.postId, answer.post.id)
          assert.deepEqual(input.attachmentIds, [])
          assert.equal(await submit.isDisabled(), true)
          return input
        }
        const finishComment = async () => {
          const received = p.waitForResponse(res => commenting(res.request()))
          pendingComment.release()
          const response = await received
          pendingComment = null
          assert.equal(response.status(), 200)
          const result = (await response.json()).data?.addBoardComment
          comments.outcomes.push(result?.__typename)
          return result
        }
        const readComments = async () => p.evaluate(async ({ token, title }) => {
          const response = await fetch('/graphql', { method: 'POST', credentials: 'same-origin',
            headers: { 'content-type': 'application/json', 'x-masc-csrf-token': token },
            body: JSON.stringify({ query: `query ProbeComments($title: String!) {
              boardPosts(first: 10, sortBy: RECENT, query: $title) {
                edges { node { id title comments(first: 10) {
                  edges { node { id commentId content parent { id } } }
                } } }
              }
            }`, variables: { title } }) })
          const graph = await response.json()
          const post = graph.data?.boardPosts?.edges.map(e => e.node).find(node => node.title === title)
          return post?.comments.edges.map(e => e.node)
        }, { token: csrfToken, title: savedTitle })
        const measureComment = () => replyForm.evaluate(form => {
          const box = el => {
            const { x, width, height } = el.getBoundingClientRect()
            return { x, width, height, overflow: el.scrollWidth - el.clientWidth }
          }
          return { root: box(document.documentElement), form: box(form),
            field: box(form.querySelector('textarea')), send: box(form.querySelector('[type=submit]')),
            alerts: form.querySelectorAll('[role=alert]').length }
        })
        step('comment-file-refused')
        const seedText = '첫 댓글 ' + width
        await text.fill(seedText)
        rejectFile = true
        await commentZone.getByTestId('attachment-file-input').setInputFiles({
          name: 'comment-file.png', mimeType: 'image/png', buffer: bytes,
        })
        await replyForm.getByRole('button', { name: 'comment-file.png 재시도', exact: true }).waitFor()
        rejectFile = false
        await text.press('Control+Enter')
        await replyForm.evaluate(form => form.requestSubmit())
        assert.equal(await submit.isDisabled(), true)
        comments.failed = await measureComment()
        assert.equal(comments.failed.alerts, 1)
        await p.screenshot({ path: output + '/board-' + width + '-comment-file-error.png' })
        await replyForm.getByRole('button', { name: 'comment-file.png 첨부 제거', exact: true }).click()
        assert.equal(comments.requests, 0)
        assert.equal(await submit.isEnabled(), true)
        assert.equal(await text.inputValue(), seedText)
        comments.removed = await measureComment()
        assert.equal(comments.removed.alerts, 0)
        step('comment-parent')
        assert.equal((await beginComment()).parentId, null)
        const seed = await finishComment()
        assert.equal(seed.__typename, 'BoardCommentAdded')
        const reply = p.getByRole('button', { name: '답글', exact: true })
        await reply.waitFor()
        await replyForm.locator('textarea:placeholder-shown').waitFor()
        const [parent] = await readComments()
        assert.equal(parent.commentId, seed.comment.commentId)
        assert.equal(parent.content, seedText)
        step('comment-change-parent')
        const same = '같은 답변 ' + width
        await text.fill(same)
        const submittedComment = await beginComment()
        assert.equal(submittedComment.parentId, null)
        await reply.click()
        await replyForm.getByText(parent.commentId, { exact: true }).waitFor()
        const rootComment = await finishComment()
        assert.equal(rootComment.__typename, 'BoardCommentAdded')
        const available = submit.and(p.locator(':enabled'))
        await available.waitFor()
        assert.equal(await text.inputValue(), same)
        assert.equal(await replyForm.getByText(parent.commentId, { exact: true }).isVisible(), true)
        comments.keptTarget = true
        await text.scrollIntoViewIfNeeded()
        comments.retargeted = await measureComment()
        await p.screenshot({ path: output + '/board-' + width + '-comment-target.png' })
        step('comment-undo')
        const child = await beginComment()
        assert.equal(child.parentId, parent.id)
        assert.equal(child.content, submittedComment.content)
        await text.fill('편집 중인 다음 댓글')
        await text.fill(same)
        const replySaved = await finishComment()
        assert.equal(replySaved.__typename, 'BoardCommentAdded')
        await available.waitFor()
        assert.equal(await text.inputValue(), same)
        comments.keptUndo = true
        step('comment-refused')
        assert.equal((await beginComment()).parentId, parent.id)
        const fresh = '다음 답변 ' + width
        await text.fill(fresh)
        const duplicate = await finishComment()
        assert.equal(duplicate.__typename, 'BoardWriteFailed')
        await p.getByText('댓글 작성 실패: ' + duplicate.detail, { exact: true }).waitFor()
        await available.waitFor()
        assert.equal(await text.inputValue(), fresh)
        comments.refused = await measureComment()
        assert.equal(comments.refused.alerts, 0)
        await p.screenshot({ path: output + '/board-' + width + '-comment-refused.png' })
        step('comment-readback')
        const persisted = await readComments()
        assert.equal(persisted.length, 3)
        assert.equal(comments.requests, 4)
        for (const [result, parentId] of [[rootComment, null], [replySaved, parent.id]]) {
          const written = persisted.find(one => one.commentId === result.comment.commentId)
          assert.equal(written.content, same)
          assert.equal(written.parent?.id ?? null, parentId)
        }
        comments.verifiedParentAndBody = true
        for (const state of [comments.failed, comments.removed, comments.retargeted, comments.refused]) {
          assert.equal(state.root.overflow, 0)
          assert.equal(state.form.overflow, 0)
          for (const box of [state.field, state.send]) {
            assert.ok(box.width > 0 && box.height > 0 && box.x >= 0 && box.x + box.width <= width + 0.5)
          }
        }
        row.keys = []
        for (const key of ['Enter', 'Space']) {
          step('return-for-' + key)
          await commentPicker.press('Escape')
          await posted.and(p.locator(':focus')).waitFor()
          step('open-with-' + key)
          await p.keyboard.press(key)
          await opened.waitFor()
          await p.getByRole('region', { name: '게시글 상세', exact: true }).and(p.locator(':focus')).waitFor()
          row.keys.push(key)
        }
        row.passed = true
      } catch (error) {
        row.error = error.name
        row.requestedTitleOccurrences = await p.getByText(savedTitle, { exact: true }).count()
        row.fileStates = await p.getByTestId('attachment-chip').evaluateAll(nodes => nodes.map(el => el.dataset.status))
        console.error('Board proof stopped', width, row.step, row.error)
        await p.screenshot({ path: output + '/board-' + width + '-failure.png' }).catch(() => {})
      } finally {
        pendingComment?.release()
        gate?.release()
        writeFileSync(output + '/board-drafts.json', JSON.stringify({ sourceSha, observations }, null, 2))
        await c.close()
      }
    }
    check = 'board-composer-all-widths'
    assert.ok(observations.every(row => row.passed))
  }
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
