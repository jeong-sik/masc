// Manual trial in a throwaway CI workspace. Only the model is scripted.
import { strict as assert } from 'node:assert'
import { readFile } from 'node:fs/promises'
import { createInterface } from 'node:readline'
import { chromium } from 'playwright'

const commands = createInterface({ input: process.stdin, crlfDelay: Infinity })
const lines = commands[Symbol.asyncIterator]()
const { origin, workspace, keeper, role, question, final, endpoint, model } = JSON.parse((await lines.next()).value)
assert.equal(new URL(origin).hostname, '127.0.0.1')
assert.equal(new URL(origin).protocol, 'http:')
assert.equal(new URL(endpoint).hostname, '127.0.0.1')
assert.equal(new URL(endpoint).protocol, 'http:')
const browser = await chromium.launch({ channel: 'chrome', headless: true })
const context = await browser.newContext({ locale: 'ko-KR', viewport: { width: 1440, height: 960 } })
const trace = data => console.error('CHAT_PROOF ' + JSON.stringify(data))
let stage = 'login'
const errors = []
const requests = { create: 0, chat: 0, limited: 0 }
const createPath = '/api/v1/config/patch'
const chatPath = '/api/v1/keepers/chat/stream'
try {
  await context.route('**/*', route => new URL(route.request().url()).origin === origin
    ? route.continue() : route.abort('blockedbyclient'))
  const key = (await readFile(workspace + '/.masc/auth/local-operator.key', 'utf8')).trim()
  const login = await context.request.post(origin + '/api/v1/auth/local-login', {
    headers: { origin }, data: { key }, maxRedirects: 0,
  })
  assert.equal(login.status(), 200)
  const page = await context.newPage()
  page.setDefaultTimeout(25000)
  await page.addInitScript(() => {
    localStorage.setItem('masc:user-prefs:v1', JSON.stringify({ theme: 'dark', language: 'ko' }))
  })
  page.on('pageerror', error => errors.push(error.name))
  page.on('request', request => {
    if (request.method() !== 'POST') return
    const path = new URL(request.url()).pathname
    if (path === createPath) requests.create++
    if (path === chatPath) requests.chat++
  })
  page.on('response', response => {
    if (response.status() === 429) requests.limited++
    const path = new URL(response.url()).pathname
    if (path === createPath || path === chatPath) trace({ stage, path, status: response.status() })
    if (path === '/api/v1/runtime/models' && response.request().method() === 'POST') {
      trace({ stage, status: response.status(), operations: response.request().postDataJSON().changes.map(c => c.change) })
    }
  })
  stage = 'new-workspace'
  await page.goto(origin + '/dashboard/#/models', { waitUntil: 'domcontentloaded' })
  const choices = page.getByTestId('models-first-connection').getByTestId('connect-service')
  const own = choices.filter({ has: page.locator('.mdl-way-name', { hasText: /^내 서버$/ }) })
  await own.waitFor()
  assert.equal(await page.getByTestId('models-order').count(), 0)
  trace({ stage, orderCount: 0 })
  stage = 'add-account'
  await own.locator('.mdl-way-head').click()
  await own.getByLabel('주소', { exact: true }).fill(endpoint)
  await own.getByRole('button', { name: '연결', exact: true }).click()
  await page.getByTestId('connect-result').waitFor()
  stage = 'list-account-models'
  const order = page.getByTestId('models-new-order')
  await order.locator('[role="option"][data-more="true"]').click()
  const pick = order.getByRole('option').filter({ has: page.getByText(model, { exact: true }) })
  await pick.first().click()
  stage = 'choose-context'
  const make = order.getByRole('button', { name: '만들기', exact: true })
  const size = order.getByLabel(/^컨텍스트 크기/)
  await size.waitFor()
  assert.equal(await make.isDisabled(), true)
  await size.fill('128000')
  stage = 'first-order'
  const [saved] = await Promise.all([
    page.waitForResponse(res => res.request().method() === 'POST' &&
      new URL(res.url()).pathname === '/api/v1/runtime/models'),
    make.click(),
  ])
  assert.equal(saved.status(), 200)
  await page.getByTestId('models-order').first().waitFor()
  assert.deepEqual(requests, { create: 0, chat: 0, limited: 0 })
  trace({ stage, saved: true, beforeSizeBlocked: true, ...requests })
  stage = 'empty-roster'
  await page.goto(origin + '/dashboard/#/keepers', { waitUntil: 'domcontentloaded' })
  await page.getByRole('button', { name: '+ Keeper 만들기', exact: true }).click()
  stage = 'profile'
  const form = page.getByRole('dialog', { name: '새 Keeper 만들기', exact: true })
  await form.getByRole('textbox', { name: '이름', exact: true }).fill(keeper)
  await form.getByRole('combobox', { name: '실행 환경', exact: true }).selectOption('docker')
  await form.getByRole('combobox', { name: '샌드박스 이미지', exact: true }).selectOption('base')
  await form.getByRole('combobox', { name: '언제 일하나', exact: true }).selectOption('on_demand')
  stage = 'empty-instructions'
  const instructions = form.getByRole('textbox', { name: '개별 지시문', exact: true })
  const create = form.getByRole('button', { name: '만들기', exact: true })
  await instructions.fill('   ')
  await create.click()
  await form.getByText('이 Keeper가 맡을 일을 적어 주세요.', { exact: true }).waitFor()
  assert.ok(await instructions.evaluate(field => field === document.activeElement))
  assert.equal(requests.create, 0)
  trace({ stage, focused: true, writes: requests.create })
  stage = 'save'
  await instructions.fill(role)
  const observes = path => response =>
    new URL(response.url()).pathname === path && response.request().method() === 'POST'
  const [created] = await Promise.all([page.waitForResponse(observes(createPath)), create.click()])
  assert.equal(created.status(), 200)
  const request = created.request().postDataJSON()
  assert.equal(request.target, 'keeper_create')
  assert.equal(request.keeper_name, keeper)
  const data = (await created.json()).data
  assert.ok(data && data.applied === true && data.dry_run === false)
  assert.equal(data.target, 'keepers/' + keeper + '.toml')
  assert.equal(requests.create, 1)
  trace({ stage, targetMatches: true, writes: requests.create })
  // Return only the saved file identity. The driver confirms the declaration
  // and installs the same test-only approval settings as its CLI journey.
  process.stdout.write(JSON.stringify({ digest: data.new_sha256 }) + '\n')
  stage = 'open-first-chat'
  assert.equal((await lines.next()).value, 'send')
  await form.waitFor({ state: 'detached' })
  const composer = page.getByRole('textbox', { name: 'Keeper 대화 입력', exact: true })
  await composer.fill(question)
  stage = 'send'
  const [stream] = await Promise.all([
    page.waitForResponse(observes(chatPath), { timeout: 60000 }),
    page.getByRole('button', { name: '보내기 ↵', exact: true }).click(),
  ])
  assert.equal(stream.status(), 200)
  assert.equal(stream.request().postDataJSON().name, keeper)
  assert.equal(stream.request().postDataJSON().message, question)
  stage = 'first-reply'
  const reply = page.getByText(final, { exact: true }).first()
  await reply.waitFor({ timeout: 150000 })
  trace({ stage, replies: 1, ...requests })
  stage = 'reload'
  await page.reload({ waitUntil: 'domcontentloaded' })
  await reply.waitFor({ timeout: 45000 })
  assert.equal(requests.create, 1)
  assert.equal(requests.chat, 1)
  assert.equal(requests.limited, 0)
  assert.deepEqual(errors, [])
  trace({ stage, browser: browser.version(), ...requests, replyMatches: true, pageErrors: errors.length })
} catch (error) {
  trace({ stage, failed: error.name, ...requests, errors: errors.slice(0, 3) })
  process.exitCode = 1
} finally {
  commands.close()
  await browser.close()
}
