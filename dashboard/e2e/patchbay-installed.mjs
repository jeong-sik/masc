// Original A12 installed-product browser journey, with no mocked API responses.
import { chromium } from 'playwright'
import { readFileSync, writeFileSync } from 'node:fs'
import { strict as assert } from 'node:assert'
let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, workspace, output, phase, sourceSha } = JSON.parse(input)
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
const receipt = { phase, sourceSha, passed: false, checks: [], httpReadbacks: [] }
let stage = 'local-login'
let check = 'local-login-status'
function verify(id, assertion) {
  check = id
  assertion()
  receipt.checks.push(id)
}
const query = `query A12Readback { patchbay {
  templates { templateId patch { id enabled cables { id fromJack toJack } } }
  patches { id enabled toml cables { id fromJack toJack } }
  refusedPatches { idOrFile reason detail }
  state { __typename ... on PatchbayStateMalformed { detail } }
} }`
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
    const menu = page.getByTestId('pb-preset-menu-btn')
    await menu.waitFor({ state: 'visible', timeout: 60000 })
    await menu.click()
    const catalogCount = await page.locator('[data-testid^="pb-preset-preset-"]').count()
    assert.equal(catalogCount, 10, 'the shipped preset categories are present')
    stage = 'preset-preview'
    check = 'preset-preview-eight-cables'
    await page.getByTestId('pb-preset-preset-it-studio').click()
    await page.getByTestId('patchbay-cable-task-done-join').waitFor()
    assert.equal(await page.locator('[data-cable-id]').count(), 8)
    await page.screenshot({ path: `${output}/preview.png`, fullPage: true })
    stage = 'preset-save'
    check = 'preset-sheet-submit'
    await page.getByTestId('pb-preset-apply').click()
    await page.getByTestId('pb-preset-sheet').waitFor()
    await page.getByTestId('pb-preset-sheet-submit').click()
    await page.getByTestId('pb-preset-sheet').waitFor({ state: 'hidden' })
    stage = 'saved-readback'
    const saved = await readback()
    const stored = saved.patches.find(patch => patch.id === 'preset-it-studio')
    const template = saved.templates.find(item => item.templateId === 'preset-it-studio')?.patch
    receipt.savedReadback = {
      patchPresent: stored !== undefined, templatePresent: template !== undefined,
      patchCableCount: Array.isArray(stored?.cables) ? stored.cables.length : null,
      templateCableCount: Array.isArray(template?.cables) ? template.cables.length : null,
      patchDisabled: stored?.enabled === false,
      makeAndReviewPresent: saved.templates.some(item => item.templateId === 'make-and-review'),
    }
    verify('saved-patch-present', () => assert.ok(stored))
    verify('saved-patch-disabled', () => assert.equal(stored.enabled, false))
    verify('saved-eight-cables', () => assert.equal(stored.cables.length, 8))
    verify('saved-real-task-done-source', () => assert.equal(
      stored.cables.find(cable => cable.id === 'task-done-join')?.fromJack, 'domain:tasks.out.task_done'))
    verify('saved-no-retired-port', () => assert.ok(!stored.toml.includes('artifact_published')))
    verify('server-template-present', () => assert.ok(template))
    verify('saved-cables-match-template', () => assert.deepEqual(stored.cables, template.cables))
    verify('make-and-review-present', () => assert.ok(receipt.savedReadback.makeAndReviewPresent))
    stage = 'preset-reopen'
    check = 'preset-reload-eight-cables'
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.getByTestId('patchbay-patch-select').waitFor({ timeout: 60000 })
    await page.getByTestId('patchbay-patch-select').selectOption('preset-it-studio')
    await page.getByTestId('patchbay-cable-task-done-join').waitFor()
    assert.equal(await page.locator('[data-cable-id]').count(), 8)
    assert.equal(await page.getByTestId('pb-preset-apply').count(), 0)
    const reopened = await readback()
    verify('reopened-cables-match-saved', () => assert.deepEqual(
      reopened.patches.find(patch => patch.id === stored.id)?.cables, stored.cables))
    await page.screenshot({ path: `${output}/reopened.png`, fullPage: true })
    writeFileSync(`${output}/preset-readback.json`, JSON.stringify({ saved, reopened }, null, 2))
    Object.assign(receipt, { catalogCount, savedId: stored.id, enabled: stored.enabled,
      cableCount: stored.cables.length, reopened: true,
      domCableIds: await page.locator('[data-cable-id]').evaluateAll(nodes => nodes.map(n => n.dataset.cableId)) })
  } else {
    stage = 'refusal-readback'
    const result = await readback()
    verify('v2-state-malformed', () => assert.equal(result.state.__typename, 'PatchbayStateMalformed'))
    verify('v2-version-refused', () => assert.equal(
      result.state.detail, 'unsupported patchbay state version 2 (this build reads 3)'))
    const expected = ["unknown module address prefix 'schedule'", "unknown module address prefix 'connector'",
      "unknown domain source 'candle'", "unknown domain source 'artifacts'"]
    expected.forEach((detail, index) => {
      const refusal = result.refusedPatches.find(item => item.idOrFile === `removed-${index}`)
      verify(`retired-${index}-refused`, () => assert.ok(refusal))
      verify(`retired-${index}-invalid-schema`, () => assert.equal(refusal.reason, 'invalid_schema'))
      verify(`retired-${index}-source-location`, () => assert.ok(refusal.detail.includes('[[cables]][0].from')))
      verify(`retired-${index}-source-family`, () => assert.ok(refusal.detail.includes(detail)))
    })
    verify('valid-patch-survives-refusals', () => assert.equal(
      result.patches.find(patch => patch.id === 'preset-it-studio')?.cables.length, 8))
    writeFileSync(`${output}/refusal-readback.json`, JSON.stringify(result, null, 2))
    Object.assign(receipt, { state: result.state, refusals: result.refusedPatches })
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
