// Manual trial in a throwaway CI workspace. Only the model is scripted.
import { strict as assert } from 'node:assert'
import { readFile } from 'node:fs/promises'
import { createInterface } from 'node:readline'
import { chromium } from 'playwright'

const commands = createInterface({ input: process.stdin, crlfDelay: Infinity })
const lines = commands[Symbol.asyncIterator]()
const { origin, workspace, keeper, role, question, final } = JSON.parse((await lines.next()).value)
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
  const composer = page.getByRole('textbox', { name: 'Keeper 채팅 입력', exact: true })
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
  process.stdout.write('first reply\n')
  stage = 'receive-schedules'
  const { target, control, wanted, other } = JSON.parse((await lines.next()).value)
  assert.notEqual(target.schedule_id, control.schedule_id)
  const panel = page.getByRole('region', { name: '예약 메모', exact: true })
  const open = panel.getByRole('button', { name: '예약 메모 보기', exact: true })
  const writes = []
  const reads = []
  page.on('request', request => {
    if (request.method() !== 'POST' || new URL(request.url()).pathname !== '/mcp') return
    const rpc = request.postDataJSON()
    if (rpc.method !== 'tools/call') return
    const { name, arguments: args } = rpc.params
    if (name === 'masc_schedule_note_add') writes.push(args)
    if (name === 'masc_schedule_notes_list') reads.push(args)
  })
  page.on('response', response => {
    if (new URL(response.url()).pathname === '/mcp') trace({ stage, mcpStatus: response.status() })
  })
  const address = ({ schedule_id, expected_schedule_instance_id }) =>
    origin + '/dashboard/#/work/schedules/' + encodeURIComponent(schedule_id)
    + '?' + new URLSearchParams({ keeper, history: '1', instance: expected_schedule_instance_id })
  const seeOnly = async (record, body) => {
    const prior = reads.length
    await open.click()
    await panel.getByText(body, { exact: true }).waitFor()
    assert.equal(await panel.getByRole('article').count(), 1)
    assert.equal(await panel.getByText(body === wanted ? other : wanted, { exact: true }).count(), 0)
    assert.ok(reads.length > prior)
    assert.deepEqual(reads.at(-1), record)
  }
  stage = 'open-live-schedule'
  await page.goto(address(target), { waitUntil: 'domcontentloaded' })
  await open.click()
  await panel.getByText('남긴 메모가 없습니다.', { exact: true }).waitFor()
  assert.deepEqual(reads.at(-1), target)
  stage = 'write-note'
  const input = panel.getByRole('textbox', { name: '새 메모', exact: true })
  const save = panel.getByRole('button', { name: '메모 남기기', exact: true })
  await input.fill('   ')
  assert.ok(await save.isDisabled())
  assert.equal(writes.length, 0)
  await input.fill('  ' + wanted + '  ')
  await save.click()
  await panel.getByText('메모를 남겼습니다.', { exact: true }).waitFor()
  await panel.getByText(wanted, { exact: true }).waitFor()
  assert.deepEqual(writes, [{ ...target, body: wanted }])
  assert.equal(await input.inputValue(), '')
  trace({ stage, writes: writes.length, confirmed: true, cleared: true, emptyBlocked: true })
  stage = 'reopen-after-reload'
  await page.reload({ waitUntil: 'domcontentloaded' })
  await seeOnly(target, wanted)
  stage = 'cancelled-control'
  await page.goto(address(control), { waitUntil: 'domcontentloaded' })
  await seeOnly(control, other)
  stage = 'return-to-original'
  await page.goto(address(target), { waitUntil: 'domcontentloaded' })
  await seeOnly(target, wanted)
  assert.equal(writes.length, 1)
  assert.equal(requests.limited, 0)
  assert.deepEqual(errors, [])
  trace({ stage, reloaded: true, controls: 1, mixed: false, reads: reads.length,
    writes: writes.length, limited: requests.limited, pageErrors: errors.length })
  process.stdout.write('reloaded and isolated\n')
} catch (error) {
  trace({ stage, failed: error.name, ...requests, errors: errors.slice(0, 3) })
  process.exitCode = 1
} finally {
  commands.close()
  await browser.close()
}
