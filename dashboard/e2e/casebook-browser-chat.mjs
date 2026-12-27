// Manual trial in a throwaway CI workspace. Only the model is scripted.
import { strict as assert } from 'node:assert'
import { readFile } from 'node:fs/promises'
import { createInterface } from 'node:readline'
import { chromium } from 'playwright'

const commands = createInterface({ input: process.stdin, crlfDelay: Infinity })
const lines = commands[Symbol.asyncIterator]()
const { origin, workspace, keeper, question, final } = JSON.parse((await lines.next()).value)
assert.equal(new URL(origin).hostname, '127.0.0.1')
assert.equal(new URL(origin).protocol, 'http:')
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
  })
  stage = 'empty-roster'
  await page.goto(origin + '/dashboard/#/keepers', { waitUntil: 'domcontentloaded' })
  await page.getByRole('button', { name: '+ Keeper 만들기', exact: true }).click()
  stage = 'profile'
  const form = page.getByRole('dialog', { name: '새 Keeper 만들기', exact: true })
  await form.getByRole('textbox', { name: '이름', exact: true }).fill(keeper)
  await form.getByRole('combobox', { name: '실행 환경', exact: true }).selectOption('docker')
  await form.getByRole('combobox', { name: '샌드박스 이미지', exact: true }).selectOption('base')
  stage = 'available-fields'
  const roleInputs = await form.getByRole('textbox', { name: '개별 지시문', exact: true }).count()
  const activationInputs = await form.getByRole('combobox', { name: '언제 일하나', exact: true }).count()
  trace({ stage, roleInputs, activationInputs })
  assert.equal(roleInputs, 0)
  assert.equal(activationInputs, 0)
  const create = form.getByRole('button', { name: '만들기', exact: true })
  stage = 'save'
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
  // Let the driver check the saved file before the first message leaves.
  process.stdout.write(JSON.stringify({ digest: data.new_sha256 }) + '\n')
  stage = 'open-first-chat'
  assert.equal((await lines.next()).value, 'send')
  await form.waitFor({ state: 'detached' })
  const composer = page.getByRole('textbox', { name: 'Keeper 채팅 입력', exact: true })
  await composer.fill(question)
  stage = 'send'
  const [stream] = await Promise.all([
    page.waitForResponse(observes(chatPath), { timeout: 60000 }),
    page.getByRole('button', { name: '보내기 ↵', exact: true }).click(),
  ])
  assert.equal(stream.request().postDataJSON().name, keeper)
  assert.equal(stream.request().postDataJSON().message, question)
  stage = 'first-send'
  const failed = page.getByText('전송 실패', { exact: true })
  // A refusal before acceptance marks both the question and the empty reply.
  const events = (await stream.text()).split(/\r?\n/)
    .filter(line => line.startsWith('data:') && line.slice(5).trimStart().startsWith('{'))
    .map(line => JSON.parse(line.slice(5)))
  const rejected = events.filter(event => event.type === 'RUN_ERROR')
  const completed = events.filter(event => event.type === 'RUN_FINISHED')
  trace({ stage: 'stream-end', errors: rejected.length, completed: completed.length,
    requiresInstructions: rejected.some(event =>
      typeof event.message === 'string' && event.message.includes('keeper instructions are required')) })
  assert.ok(rejected.length > 0)
  assert.equal(completed.length, 0)
  await failed.first().waitFor({ timeout: 45000 })
  const visibleFailures = await failed.evaluateAll(items =>
    items.filter(item => item.getClientRects().length > 0).length)
  assert.ok(visibleFailures > 0)
  assert.equal(await page.getByText(final, { exact: true }).count(), 0)
  assert.equal(requests.create, 1)
  assert.equal(requests.chat, 1)
  assert.equal(requests.limited, 0)
  assert.deepEqual(errors, [])
  trace({ stage, browser: browser.version(), ...requests, deliveryFailed: true, visibleFailures,
    status: stream.status(), pageErrors: errors.length })
} catch (error) {
  trace({ stage, failed: error.name, ...requests, errors: errors.slice(0, 3),
    failedLabels: await context.pages().at(-1)?.getByText('전송 실패', { exact: true }).count() })
  process.exitCode = 1
} finally {
  commands.close()
  await browser.close()
}
