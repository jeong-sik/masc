// One task on the dashboard's Models screen, done with a real pointer and real keys, and counted.
//
// usage: node dashboard_tasks.mjs < ask.json    ask: {origin, cookie: {name, value}, task, want, shot, timezone, language, scale}
// Writes one line of JSON: what was pressed, what the screen said, and how the server answered each save.
// Whether the task is done is not decided here: tasks.py reads the settings file and the calls that went out.
//
// Counted as the old screens were counted. A click is a menu, a button, a row, a check or a choice. A field is a
// box something is typed into. Drags, letters and scrolls are counted apart. `ops` is the same in the operators of
// the Keystroke-Level Model, which hands.py turns into seconds.
import { writeFileSync } from 'node:fs'
import { chromium } from '../../dashboard/node_modules/playwright/index.mjs'

const ACTION_MS = 10_000
const SAVE_MS = 20_000
const OPEN_MS = 45_000
const ANSWER_MS = 90_000
const SETTLE_MS = 400
// Longer than the screen takes a read for new, and longer than a save that nobody asked for would take to go out.
const STALE_MS = 17_000
const UNASKED_MS = 3_000
// A read has its query in the address.
const READS = /\/graphql(\?|$)/
const PICTURE_FOOT_PX = 24
const SAVE_PATH = '/api/v1/runtime/models'
const LOCALES = { ko: 'ko-KR', en: 'en-US' }
const MENU = { ko: '모델', en: 'Models' }

let text = ''
for await (const part of process.stdin) text += part
const { origin, cookie, task, want, shot, timezone, language, scale } = JSON.parse(text)

const hand = { clicks: 0, drags: 0, fields: 0, letters: 0, scrolls: 0, ops: [] }
const saves = []
const problems = []
const routes = new Set()
const sending = new Map()

const browser = await chromium.connect(process.env.MODELS_BROWSER)
const context = await browser.newContext({
  viewport: { width: 1440, height: 1000 }, deviceScaleFactor: scale, colorScheme: 'dark', locale: LOCALES[language], timezoneId: timezone,
})
if (cookie) await context.addCookies([{ ...cookie, domain: '127.0.0.1', path: '/', secure: true, httpOnly: true, sameSite: 'Lax' }])
const page = await context.newPage()
page.setDefaultTimeout(ACTION_MS)
await page.addInitScript((prefs) => { localStorage.setItem('masc:user-prefs:v1', JSON.stringify(prefs)) }, { theme: 'dark', language })
page.on('console', (message) => { if (message.type() === 'error') problems.push(message.text().slice(0, 300)) })
page.on('pageerror', (error) => problems.push(`uncaught: ${error.message.slice(0, 300)}`))
const isSave = (request) => request.method() === 'POST' && new URL(request.url()).pathname === SAVE_PATH
page.on('request', (request) => { if (isSave(request)) sending.set(request, performance.now()) })
page.on('requestfailed', (request) => { sending.delete(request) })
page.on('response', async (response) => {
  const request = response.request()
  const began = sending.get(request)
  if (began === undefined) return
  const answer = await response.json().catch(() => null)
  saves.push({
    status: response.status(), ms: Math.round(performance.now() - began),
    changes: request.postDataJSON().changes.map((change) => change.change),
    code: answer?.code ?? null, refusals: answer?.refusals ?? [], warnings: answer?.warnings ?? [], keys_left: answer?.keys_left ?? [],
  })
  sending.delete(request)
})

// --- What a person finds on the screen ---------------------------------------------------------------------------

const exactly = (name) => new RegExp(`^${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`)
const order = (name) => page.getByTestId('models-order').filter({ has: page.locator('h3', { hasText: exactly(name) }) })
const step = (name, nth) => order(name).getByTestId('models-step').nth(nth)
const keeper = (name) => page.getByTestId('models-keeper').filter({ hasText: exactly(name) })
const account = (id) => page.locator(`[data-account="${id}"]`)
const editor = page.getByTestId('models-step-editor')
const dialog = page.locator('.mdl-dialog')
const connectable = (service) =>
  dialog.getByTestId('connect-service').filter({ has: page.locator('.mdl-way-name', { hasText: exactly(service) }) })
const option = (name, scope = page) => scope.getByRole('option').filter({ has: page.getByText(name, { exact: true }) }).first()
const button = (name, scope = page) => scope.getByRole('button', { name, exact: true })

// --- What a person does ------------------------------------------------------------------------------------------

let far = 0
const inView = (locator) => locator.evaluate((element) => {
  const box = element.getBoundingClientRect()
  const x = box.left + box.width / 2
  const y = box.top + box.height / 2
  const at = document.elementFromPoint(x, y)
  return y > 0 && y < innerHeight && at !== null && (element.contains(at) || at.contains(element))
})
async function reach(locator) {
  await locator.waitFor()
  if (await inView(locator)) return
  hand.scrolls += 1
  // How far a person scrolls, going down past everything that stands between.
  far += Math.abs(await locator.evaluate((element) => element.getBoundingClientRect().top - innerHeight / 2))
  await locator.evaluate((element) => element.scrollIntoView({ block: 'center' }))
  await page.waitForTimeout(80)
}
async function click(locator) {
  await reach(locator)
  hand.clicks += 1
  hand.ops.push('M P BB')
  await locator.click()
  await page.waitForTimeout(120)
}
async function drag(from, to, targetPosition) {
  await reach(from)
  hand.drags += 1
  hand.ops.push('M P B P B')
  await from.dragTo(to, targetPosition ? { targetPosition } : undefined)
  await page.waitForTimeout(120)
}
/** Types where the focus already is. A box that had to be pressed first has cost a click of its own. */
async function type(letters) {
  hand.fields += 1
  hand.letters += letters.length
  hand.ops.push(`H M K*${letters.length} H`)
  await page.keyboard.type(letters)
  await page.waitForTimeout(120)
}
/** The hands are on the keys already. */
async function enter() {
  hand.clicks += 1
  hand.ops.push('K')
  await page.keyboard.press('Enter')
  await page.waitForTimeout(120)
}
/** Nobody types a key letter by letter: two keys are held down. It goes where the focus already is. */
async function paste(key) {
  hand.fields += 1
  hand.ops.push('H M K*2 H')
  await page.keyboard.insertText(key)
  await page.waitForTimeout(120)
}
/** The press that saves: done once the server has answered. */
async function save(act) {
  const before = saves.length
  await act()
  const until = performance.now() + SAVE_MS
  while (saves.length === before || sending.size > 0) {
    if (performance.now() > until) throw new Error(`nothing was saved within ${SAVE_MS} ms`)
    await page.waitForTimeout(50)
  }
  await page.waitForTimeout(SETTLE_MS)
}
const models = () => click(page.locator('nav').getByText(MENU[language], { exact: true }).first())
async function menu() {
  await models()
  await page.getByTestId('models-order').first().waitFor({ timeout: OPEN_MS })
  await page.waitForTimeout(SETTLE_MS)
}
const EVERYBODYS = '모든 Keeper의 모델 정하기'
const FOR_ALL = '모든 Keeper에 적용'
const read = async (locator) => (await locator.allInnerTexts()).map((said) => said.replace(/\s+/g, ' ').trim())

/** The model that no service lists, typed by its name, and what only a person can say of it. */
async function typeUnlisted({ model, service }) {
  await type(model)
  await click(page.getByRole('option').filter({ hasText: service }).last())
}

/** Opens the connect window and the row of a service in it. */
async function unfold(service) {
  await click(button('모델 계정 연결'))
  const row = connectable(service)
  // The server looks for what this computer has before it lists anything.
  await row.waitFor({ timeout: OPEN_MS })
  await click(row.locator('.mdl-way-head'))
  return row
}
const firsts = page.getByTestId('models-first-connection').getByTestId('connect-service')
async function firstRow(service) {
  await models()
  const row = firsts.filter({ has: page.locator('.mdl-way-name', { hasText: exactly(service) }) })
  await row.waitFor({ timeout: OPEN_MS })
  await click(row.locator('.mdl-way-head'))
  return row
}
/** The new account is asked by itself, and the task ends with what the row says of that, or of why there is no account. */
async function connected(row) {
  await row.locator('.mdl-verdict:not([data-tone="off"]), .ap-field-error').first().waitFor({ timeout: ANSWER_MS })
  return { answer: (await read(row)).join(' ') }
}

/** Opens the connect window at an account that waits for a person, by the words on its line that say so. */
async function letIn(id) {
  await click(account(id).locator('.mdl-account-state button'))
  const row = dialog.locator('.mdl-waiting li').first()
  await row.waitFor({ timeout: OPEN_MS })
  return row
}

/** What the form says right above the button that saves. */
const refused = async () => ({ notes: await read(editor.getByTestId('models-note')) })

// What of the window the picture at the end is of. All of it when no task says.
let frame

// --- The tasks ---------------------------------------------------------------------------------------------------

const tasks = {
  'connect-login': async ({ service }) => {
    await menu()
    const row = await unfold(service)
    await click(button('로그인', row))
    // The page of the provider is left out: signing in there is the same work on every screen.
    return connected(row)
  },
  'paste-code': async ({ service, code }) => {
    await menu()
    const row = await unfold(service)
    await click(button('로그인', row))
    await row.getByText('Paste code here').waitFor({ timeout: ANSWER_MS })
    await click(row.locator('.mdl-login').getByRole('textbox').first())
    await paste(code)
    await click(button('보내기', row))
    return connected(row)
  },
  'connect-key': async ({ service, key }) => {
    await menu()
    const row = await unfold(service)
    await paste(key)
    await click(button('연결', row))
    return connected(row)
  },
  // The list of what can be connected stands on the page itself while there is no model.
  'first-look': async () => {
    await models()
    await firsts.first().waitFor({ timeout: OPEN_MS })
    await page.setViewportSize({ width: 1440, height: 1600 })
    await page.mouse.move(0, 0)
    await page.waitForTimeout(SETTLE_MS)
    return { orders: await page.getByTestId('models-order').count(), problems }
  },
  'first-key': async ({ service, key }) => {
    const row = await firstRow(service)
    await paste(key)
    await click(button('연결', row))
    const found = await connected(row)
    await page.setViewportSize({ width: 1440, height: 1600 })
    await page.waitForTimeout(SETTLE_MS)
    return found
  },
  /** A server of one's own names its models once it is connected, so the first order is made of what it names. */
  'first-server': async ({ address, model, before, window }) => {
    const row = await firstRow('내 서버')
    await type(address)
    await click(button('연결', row))
    await page.getByTestId('connect-result').waitFor({ timeout: ANSWER_MS })
    const form = page.getByTestId('models-new-order')
    await form.waitFor({ timeout: ACTION_MS })
    // The first list is fetched on request from the account just connected.
    await click(form.locator('[role="option"][data-more="true"]'))
    await option(model, form).waitFor({ timeout: ANSWER_MS })
    await page.setViewportSize({ width: 1440, height: 1600 })
    await page.waitForTimeout(SETTLE_MS)
    await page.screenshot({ path: before })
    const said = { result: (await read(page.getByTestId('connect-result'))).join(' '), form: (await read(form)).join(' ') }
    await click(option(model, form))
    const make = button('만들기', form)
    const size = form.getByLabel(/^컨텍스트 크기/)
    await size.waitFor()
    if (!await make.isDisabled()) throw new Error('an unknown context size must be supplied before the first save')
    await click(size)
    await type(window)
    await save(() => click(make))
    await page.getByTestId('models-order').first().waitFor({ timeout: ACTION_MS })
    return said
  },
  'sign-in-again': async ({ account: id }) => {
    await menu()
    const row = await letIn(id)
    await click(button('다시 로그인', row))
    return connected(row)
  },
  'replace-key': async ({ account: id, key }) => {
    await menu()
    const row = await letIn(id)
    await paste(key)
    await click(button('키 교체', row))
    const { answer } = await connected(row)
    await click(button('닫기', dialog.locator('.mdl-card-head')))
    await click(account(id).getByRole('button', { name: /계정 고치기/ }))
    await click(page.getByRole('menuitem', { name: /^연결 테스트/ }))
    const answers = account(id).getByTestId('models-answers')
    await answers.locator('.mdl-verdict:not([data-tone="off"])').first().waitFor({ timeout: ANSWER_MS })
    return { answer, 'answer to 연결 테스트': (await read(answers)).join(' ') }
  },
  everybody: async ({ models }) => {
    await menu()
    await click(button(EVERYBODYS))
    for (const model of models) await click(option(model))
    await save(() => click(button(FOR_ALL)))
  },
  'move-keeper': async ({ keeper: name, from, to }) => {
    await menu()
    await click(keeper(name))
    await save(() => click(button(to, order(from))))
  },
  'move-by-eye': async ({ keeper: name, to }) => {
    await menu()
    const page_px = await page.locator('.mdl').evaluate((element) => Math.round(element.getBoundingClientRect().height))
    const more = page.getByTestId('models-order').getByRole('button', { name: /^외 \d+명$/ })
    if (await keeper(name).count() === 0) for (const each of await more.all()) await click(each)
    await click(keeper(name))
    await save(() => click(button(to, page.getByTestId('models-keeper-reason'))))
    return { page_px, scrolled_px: Math.round(far) }
  },
  'move-by-name': async ({ keeper: name, to }) => {
    await menu()
    hand.clicks += 1
    hand.ops.push('M K')
    await page.keyboard.press('/')
    await type(name)
    await enter()
    await save(() => click(button(to, page.getByTestId('models-keeper-reason'))))
    return { scrolled_px: Math.round(far), in_sight: await read(page.getByTestId('models-order').filter({ visible: true }).locator('h3')) }
  },
  tidy: async () => {
    await menu()
    const page_px = await page.locator('.mdl').evaluate((element) => Math.round(element.getBoundingClientRect().height))
    const judged = await read(page.getByTestId('models-order').filter({ has: page.locator('a[href*="patch="]') }).locator('h3'))
    const all = button(/^\d+개 모두 삭제$/)
    const label = await read(all)
    await save(() => click(all))
    return { page_px, then_px: await page.locator('.mdl').evaluate((element) => Math.round(element.getBoundingClientRect().height)), label, judged, told: await read(page.getByTestId('models-undo').locator('p')), scrolled_px: Math.round(far) }
  },
  'see-crowd': async ({ words }) => {
    await menu()
    const tall = () => page.locator('.mdl').evaluate((element) => Math.round(element.getBoundingClientRect().height))
    const before = await tall()
    hand.clicks += 1
    hand.ops.push('M K')
    await page.keyboard.press('/')
    await type(words)
    const status = await read(page.locator('.mdl > [role=status]'))
    const folds = await read(page.locator('.mdl-orders .mdl-fold'))
    const marked = await page.locator('.mdl [data-found]').count()
    return { page_px: before, then_px: await tall(), status, folds, marked, in_sight: await read(page.getByTestId('models-order').filter({ visible: true }).locator('h3')) }
  },
  'drag-keeper': async ({ keeper: name, to }) => {
    await menu()
    await save(() => drag(keeper(name), order(to)))
  },
  'described-model': async ({ order: name, model, service, window, effort }) => {
    await menu()
    await click(order(name).locator('.mdl-add'))
    await typeUnlisted({ model: [model, effort, window].filter(Boolean).join(' '), service })
    if (await button('더하기', editor).isDisabled()) await click(editor.getByRole('radio', { name: '네', exact: true }))
    await save(() => click(button('더하기', editor)))
  },
  'sized-order': async ({ model, effort, window }) => {
    await menu()
    await click(button(EVERYBODYS))
    await option(model).waitFor()
    await type(`${model} ${effort} ${window}`)
    await enter()
    await save(() => click(button(FOR_ALL)))
  },
  why: async ({ keeper: name }) => {
    await menu()
    await click(keeper(name))
    return { why: (await read(page.getByTestId('models-keeper-reason'))).join(' ') }
  },
  resting: async ({ accounts }) => {
    await menu()
    const said = {}
    for (const id of accounts) {
      const row = account(id)
      await row.waitFor()
      if (!(await inView(row))) {
        hand.scrolls = 1
        await row.evaluate((element) => element.scrollIntoView({ block: 'center' }))
      }
      said[id] = (await read(row.locator('.mdl-account-line'))).join(' ')
    }
    return said
  },
  replace: async ({ from, to }) => {
    await menu()
    await click(button('모든 곳에서 모델 바꾸기'))
    await click(dialog.getByTestId('models-replace-from').filter({ has: page.getByText(from, { exact: true }) }))
    await click(option(to, dialog))
    const places = await read(dialog.locator('.mdl-places li'))
    await save(() => click(dialog.getByRole('button', { name: /모두 바꾸기/ })))
    return { places, open: await dialog.count() }
  },
  'first-model': async ({ order: name, model }) => {
    await menu()
    await click(step(name, 0))
    await click(option(model))
    await save(() => click(button('저장', editor)))
  },
  'listed-model': async ({ order: name, model }) => {
    await menu()
    await click(order(name).locator('.mdl-add'))
    await click(option(model))
    await save(() => click(button('더하기', editor)))
  },
  effort: async ({ order: name, step: nth, effort }) => {
    await menu()
    await click(step(name, nth))
    await click(editor.getByRole('radio', { name: effort, exact: true }))
    await save(() => click(button('저장', editor)))
  },
  'account-order': async ({ account: id }) => {
    await menu()
    await click(account(id).getByRole('button', { name: /계정 고치기/ }))
    await save(() => click(page.getByRole('menuitem', { name: '앞으로' })))
  },
  'drag-account': async ({ account: id, before }) => {
    await menu()
    await save(() => drag(account(id), account(before), { x: 120, y: 3 }))
  },
  job: async ({ job, model }) => {
    await menu()
    // A job with nothing to say is folded behind a button of its name.
    const folded = page.locator('.mdl-toggles button').filter({ hasText: job })
    if (await folded.count() > 0) await click(folded.first())
    await click(button(`「${job}」 따로 정하기`))
    await click(option(model))
    await save(() => click(button('저장', editor)))
  },
  disconnect: async ({ account: id }) => {
    await menu()
    await click(account(id).getByRole('button', { name: /계정 고치기/ }))
    await click(page.getByRole('menuitem', { name: /^연결 끊기/ }))
    const form = page.getByTestId('models-account-removal')
    await form.waitFor()
    const lost = async () => (await read(form.getByTestId('models-account-lost'))).join(' ')
    const press = () => save(() => click(button('연결 끊기', form)))
    const shown = [await lost()]
    await press()
    // The server names the steps that were not shown, and a person reads those before the next press.
    if (saves.at(-1).status === 400) {
      shown.push(await lost())
      await press()
    }
    return { shown }
  },
  undo: async (want) => {
    await tasks['first-model'](want)
    const line = page.getByTestId('models-undo')
    const changed = (await read(line)).join(' ')
    await save(() => click(button('되돌리기', line)))
    return { changed, back: (await read(line)).join(' ') }
  },
  /** Three saves, and back to where it was one press at a time. */
  'undo-three': async ({ order: name, step: nth, model, effort, account: id }) => {
    await tasks.effort({ order: name, step: nth, effort })
    await click(account(id).getByRole('button', { name: /계정 고치기/ }))
    await save(() => click(page.getByRole('menuitem', { name: '앞으로' })))
    await click(step(name, 0))
    await click(option(model))
    await save(() => click(button('저장', editor)))
    const line = page.getByTestId('models-undo')
    const said = []
    for (let press = 0; press < 3; press += 1) {
      await save(() => click(line.getByRole('button', { name: /되돌리기/ })))
      said.push((await read(line)).join(' '))
    }
    return { said }
  },
  /** The server refused its file at the start. A press before the file is corrected, then the correction, then the one press. */
  'corrected-beside': async ({ file, text: corrected }) => {
    await models()
    const again = page.getByRole('button', { name: /다시 불러오기$/ })
    await again.waitFor({ timeout: OPEN_MS })
    const before = (await read(page.locator('.mdl'))).join(' ').slice(0, 600)
    await click(again)
    await page.waitForTimeout(UNASKED_MS)
    const early = saves.length
    const still = await read(again)
    writeFileSync(file, corrected)
    await save(() => click(again))
    await page.getByTestId('models-order').first().waitFor({ timeout: OPEN_MS })
    return { before, early, still, after: (await read(page.locator('.mdl-headline'))).join(' ') }
  },
  /** The file was corrected before the screen was opened. */
  'corrected-before': async () => {
    await models()
    const readIn = page.getByRole('button', { name: '지금 불러오기', exact: true })
    await readIn.waitFor({ timeout: OPEN_MS })
    const before = (await read(page.locator('.mdl-headline, .mdl-note'))).join(' ')
    await save(() => click(readIn))
    await page.waitForTimeout(SETTLE_MS)
    return { before, after: (await read(page.locator('.mdl-headline'))).join(' ') }
  },
  /** The server runs, somebody is at the file, and one read of the screen fails. The press on that notice may only read. */
  'half-edited': async ({ file, text: halfway }) => {
    await menu()
    await page.route(READS, (route) => route.abort())
    writeFileSync(file, halfway)
    await page.goto(`${origin}/dashboard/#/keepers`)
    await page.waitForTimeout(STALE_MS)
    await menu()
    const behind = page.getByRole('alert').filter({ hasText: '지금 상태를 읽지 못했습니다' })
    await behind.waitFor({ timeout: OPEN_MS })
    await page.unroute(READS)
    await click(behind.getByRole('button', { name: '다시 불러오기' }))
    const asks = page.getByRole('alert').filter({ hasText: '설정 파일이 화면 밖에서 바뀌었습니다' })
    await asks.waitFor({ timeout: OPEN_MS })
    await page.waitForTimeout(UNASKED_MS)
    return { unasked: saves.length, asks: await read(asks) }
  },
  window: async ({ order: name }) => {
    await menu()
    const trigger = order(name).getByRole('button', { name: /^컨텍스트/ }).or(order(name).locator('.mdl-card-head .mdl-quiet')).first()
    const size = (await read(trigger)).join(' ')
    await click(trigger)
    return { size, note: (await read(page.locator('.mdl-pop'))).join(' ') }
  },

  /** Nothing is done here. The picture is the screen without the bars around it, down to where the orders and the accounts end. */
  picture: async () => {
    await menu()
    await page.mouse.move(0, 0)
    const ends = await page.locator('[data-testid="models-order"], .mdl-service-list > *').evaluateAll((found) =>
      Math.max(...found.map((element) => element.getBoundingClientRect().bottom)))
    await page.setViewportSize({ width: 1440, height: Math.ceil(ends) + PICTURE_FOOT_PX })
    await page.waitForTimeout(SETTLE_MS)
    const { x, y, width } = await page.locator('.mdl').boundingBox()
    frame = { x, y, width, height: Math.ceil(ends) + PICTURE_FOOT_PX - y }
    const heads = await page.locator('.mdl-section-head').evaluateAll((found) => found.map((head) => head.getBoundingClientRect().height))
    return { mails: await read(page.getByText('@')), heads, console: problems }
  },

  /** The card of an order while a person picks a model in it. Nothing is saved. */
  'picture-edit': async ({ order: name }) => {
    await menu()
    await click(step(name, 0))
    await editor.waitFor()
    await page.waitForTimeout(SETTLE_MS)
    await page.setViewportSize({ width: 1440, height: 1400 })
    await page.mouse.move(0, 0)
    await order(name).evaluate((element) => element.scrollIntoView({ block: 'center' }))
    await page.waitForTimeout(SETTLE_MS)
    frame = await order(name).boundingBox()
  },
  /** The card of an order once a person has pressed one of its Keepers. */
  'picture-why': async ({ order: name, keeper: who }) => {
    await menu()
    await click(keeper(who))
    await page.setViewportSize({ width: 1440, height: 1400 })
    await page.mouse.move(0, 0)
    await order(name).evaluate((element) => element.scrollIntoView({ block: 'center' }))
    await page.waitForTimeout(SETTLE_MS)
    frame = await order(name).boundingBox()
  },
  /** The form of a new order: `picks` are taken one after the other, and `typed` is left in the search. Nothing is saved. */
  'picture-new': async ({ picks, typed, phone }) => {
    await menu()
    await click(button(EVERYBODYS))
    const form = page.getByTestId('models-new-order')
    await form.getByRole('option').first().waitFor()
    for (const words of picks) {
      await type(words)
      await enter()
    }
    if (typed) await type(typed)
    await page.setViewportSize({ width: phone ? 390 : 1440, height: 1400 })
    await page.mouse.move(0, 0)
    await form.evaluate((element) => element.scrollIntoView({ block: 'start' }))
    await page.waitForTimeout(SETTLE_MS)
    frame = await form.boundingBox()
    return { overflows: await form.evaluate((element) => element.scrollWidth - element.clientWidth) }
  },
  /** The window that replaces a model everywhere, with what the new one does not take. Nothing is saved. */
  'picture-replace': async ({ from, to }) => {
    await menu()
    await click(button('모든 곳에서 모델 바꾸기'))
    await click(dialog.getByTestId('models-replace-from').filter({ has: page.getByText(from, { exact: true }) }))
    await click(option(to, dialog))
    await page.mouse.move(0, 0)
    await page.waitForTimeout(SETTLE_MS)
    frame = await dialog.boundingBox()
  },
  /** What a phone shows first. */
  'picture-phone': async () => {
    await menu()
    await page.setViewportSize({ width: 390, height: 844 })
    await page.mouse.move(0, 0)
    await page.evaluate(() => { for (const element of document.querySelectorAll('*')) if (element.scrollTop > 0) element.scrollTop = 0 })
    await page.waitForTimeout(SETTLE_MS)
    frame = { x: 0, y: 0, width: 390, height: 844 }
    // Every place to press at the top, whether two of them share a point, and where the first card starts.
    const boxes = await page.locator('.mdl-head button, .mdl-head a').evaluateAll((found) => found.map((element) => {
      const { left, right, top, bottom, height } = element.getBoundingClientRect()
      return { says: element.textContent.trim().slice(0, 24), left, right, top, bottom, height }
    }).filter(({ height }) => height > 0))
    const shared = boxes.flatMap((one, at) => boxes.slice(at + 1).filter((other) =>
      one.left < other.right - 0.5 && other.left < one.right - 0.5 && one.top < other.bottom - 0.5 && other.top < one.bottom - 0.5)
      .map((other) => `${one.says} / ${other.says}`))
    const card = await page.getByTestId('models-order').first().boundingBox()
    return { lowest: Math.min(...boxes.map(({ height }) => height)), shared, card: card?.y, boxes: boxes.map(({ says, top, bottom }) => `${says} ${Math.round(top)}-${Math.round(bottom)}`) }
  },

  // The four planted faults, as far as the screen lets a person go.
  'fault-service': async ({ order: name, service, model }) => {
    await menu()
    await click(order(name).locator('.mdl-add'))
    await type(`${service} ${model}`)
    // The rows that ask an account for more models stand there whatever is typed, and offer none.
    return { options: await read(page.locator('[role="option"]:not([data-more])')), none: await read(page.locator('.mdl-options-none')) }
  },
  'fault-account': async ({ order: name, account: id, model }) => {
    await menu()
    await click(account(id).getByRole('button', { name: /계정 고치기/ }))
    await save(() => click(page.getByRole('menuitem', { name: '끄기' })))
    if (saves.at(-1).status !== 200) throw new Error(`the account could not be turned off: ${JSON.stringify(saves.at(-1))}`)
    await click(order(name).locator('.mdl-add'))
    await click(option(model))
    await save(() => click(button('더하기', editor)))
    return refused()
  },
  'fault-window': async ({ order: name, model, service }) => {
    await menu()
    await click(order(name).locator('.mdl-add'))
    await typeUnlisted({ model, service })
    return { asks: await read(editor.locator('.mdl-labelled--ask')), disabled: await button('더하기', editor).isDisabled() }
  },
  'fault-effort': async ({ from, to }) => {
    await menu()
    await click(button('모든 곳에서 모델 바꾸기'))
    await click(dialog.getByTestId('models-replace-from').filter({ has: page.getByText(from, { exact: true }) }))
    await click(option(to, dialog))
    return {
      marked: await read(dialog.locator('.mdl-places li[data-tone="refused"]')),
      disabled: await dialog.getByRole('button', { name: /모두 바꾸기/ }).isDisabled(),
    }
  },
}

let said = null
let error = null
let seconds = 0
try {
  const act = tasks[task]
  if (!act) throw new Error(`no task is called ${task}`)
  await page.goto(`${origin}/dashboard/#/keepers`)
  await page.locator('nav').getByText(MENU[language], { exact: true }).first().waitFor({ timeout: OPEN_MS })
  await page.waitForTimeout(1_500)
  page.on('framenavigated', (frame) => { if (frame === page.mainFrame()) routes.add(new URL(frame.url()).hash) })
  const began = performance.now()
  said = (await act(want)) ?? null
  seconds = (performance.now() - began) / 1000
} catch (caught) {
  error = String(caught.message).split('\n').slice(0, 6).join(' ').slice(0, 900)
}
// A window that is open lies over the screen, and is what a person reads.
const seen = await page.evaluate(() =>
  (document.querySelector('.mdl-dialog') ?? document.querySelector('.mdl') ?? document.body).innerText).catch(() => '')
if (shot) await page.screenshot({ path: shot, clip: frame })
await context.close()
await browser.close()
console.log(JSON.stringify({ ...hand, screens: routes.size, seconds, said, error, saves, problems, seen: seen.slice(0, 4000) }))
