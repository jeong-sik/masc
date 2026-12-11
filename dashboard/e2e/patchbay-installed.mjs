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
const receipt = { phase, sourceSha, passed: false }
let stage = 'local-login'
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
    const response = await context.request.post(`${origin}/graphql`, {
      headers: { origin, 'x-masc-csrf-token': csrfToken }, data: { query }, maxRedirects: 0,
    })
    assert.equal(response.status(), 200)
    const result = await response.json()
    assert.equal(result.errors, undefined, JSON.stringify(result.errors))
    return result.data.patchbay
  }
  if (phase === 'preset') {
    stage = 'preset-navigation'
    await page.goto(`${origin}/dashboard/lanes`, { waitUntil: 'domcontentloaded' })
    await page.getByTestId('lanes-view-patchbay').click()
    const menu = page.getByTestId('pb-preset-menu-btn')
    await menu.waitFor({ state: 'visible', timeout: 60000 })
    await menu.click()
    const catalogCount = await page.locator('[data-testid^="pb-preset-preset-"]').count()
    assert.equal(catalogCount, 10, 'the shipped preset categories are present')
    stage = 'preset-preview'
    await page.getByTestId('pb-preset-preset-it-studio').click()
    await page.getByTestId('patchbay-cable-task-done-join').waitFor()
    assert.equal(await page.locator('[data-cable-id]').count(), 8)
    await page.screenshot({ path: `${output}/preview.png`, fullPage: true })
    stage = 'preset-save'
    await page.getByTestId('pb-preset-apply').click()
    await page.getByTestId('pb-preset-sheet').waitFor()
    await page.getByTestId('pb-preset-sheet-submit').click()
    await page.getByTestId('pb-preset-sheet').waitFor({ state: 'hidden' })
    stage = 'saved-readback'
    const saved = await readback()
    const stored = saved.patches.find(patch => patch.id === 'preset-it-studio')
    assert.ok(stored, 'real GraphQL lists the UI-saved patch')
    assert.equal(stored.enabled, false)
    assert.equal(stored.cables.length, 8)
    assert.equal(stored.cables.find(cable => cable.id === 'task-done-join').fromJack,
      'domain:tasks.out.task_done')
    assert.ok(!stored.toml.includes('artifact_published'))
    const template = saved.templates.find(item => item.templateId === 'preset-it-studio').patch
    assert.deepEqual(stored.cables, template.cables)
    assert.ok(saved.templates.some(item => item.templateId === 'make-and-review'))
    stage = 'preset-reopen'
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.getByTestId('patchbay-patch-select').waitFor({ timeout: 60000 })
    await page.getByTestId('patchbay-patch-select').selectOption('preset-it-studio')
    await page.getByTestId('patchbay-cable-task-done-join').waitFor()
    assert.equal(await page.locator('[data-cable-id]').count(), 8)
    assert.equal(await page.getByTestId('pb-preset-apply').count(), 0)
    const reopened = await readback()
    assert.deepEqual(reopened.patches.find(patch => patch.id === stored.id).cables, stored.cables)
    await page.screenshot({ path: `${output}/reopened.png`, fullPage: true })
    writeFileSync(`${output}/preset-readback.json`, JSON.stringify({ saved, reopened }, null, 2))
    Object.assign(receipt, { catalogCount, savedId: stored.id, enabled: stored.enabled,
      cableCount: stored.cables.length, reopened: true,
      domCableIds: await page.locator('[data-cable-id]').evaluateAll(nodes => nodes.map(n => n.dataset.cableId)) })
  } else {
    stage = 'refusal-readback'
    const result = await readback()
    assert.equal(result.state.__typename, 'PatchbayStateMalformed')
    assert.equal(result.state.detail, 'unsupported patchbay state version 2 (this build reads 3)')
    const expected = ["unknown module address prefix 'schedule'", "unknown module address prefix 'connector'",
      "unknown domain source 'candle'", "unknown domain source 'artifacts'"]
    expected.forEach((detail, index) => {
      const refusal = result.refusedPatches.find(item => item.idOrFile === `removed-${index}`)
      assert.ok(refusal, `retired grammar ${index} must be refused`)
      assert.equal(refusal.reason, 'invalid_schema')
      assert.ok(refusal.detail.includes('[[cables]][0].from'), refusal.detail)
      assert.ok(refusal.detail.includes(detail), refusal.detail)
    })
    assert.equal(result.patches.find(patch => patch.id === 'preset-it-studio').cables.length, 8)
    writeFileSync(`${output}/refusal-readback.json`, JSON.stringify(result, null, 2))
    Object.assign(receipt, { state: result.state, refusals: result.refusedPatches })
  }
  receipt.passed = true
} catch (error) {
  receipt.failure = { stage, kind: 'browser_check_failed' }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
