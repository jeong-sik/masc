// The pictures of README.md and README.ko.md. The gallery takes them only when asked by name:
//   gh workflow run linux-x64-probe.yml --ref BRANCH -f target=dashboard-looks -f dashboard_journeys=readme
// The `readme` folder of its artifact is docs/assets/readme/ as it stands.
//
// GitHub shows a README about 850 px wide, and a dense screen draws two or three pixels for each of
// those. So a picture holds only the part of the screen that the README speaks of, little wider than
// that, at the scale that theme-gallery.mjs sets for this journey. A whole screen shrinks its text to 9 px.
import assert from 'node:assert/strict'
import { mkdir } from 'node:fs/promises'
import { join } from 'node:path'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { ROUTE, keeperPath, patchbayPracticePath } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { emptyTurnRecords } from '../src/test-support/keeper-prompt-turns.ts'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from '../src/test-support/keepers-graphql.ts'
import { makeAccount, makeCall, makeKeeper, makeOffer, makeOrder, makeService, makeSettings, makeStep } from '../src/test-support/model-settings.ts'
import { pictureRow } from '../src/workspaces/keepers/browser-run.test-fixture.ts'
import { showPage, waitForColours } from './theme-inspection.mjs'
import { checkWorld } from './theme-world.mjs'

const KEEPER = 'dawn'
const NAMES = [KEEPER, 'mist', 'moon', 'noon', 'rain', 'star', 'sunset', 'tide']
const REVIEWERS = ['moon', 'star']
const SHOP = 'https://books.example.org/orders'
const LIST = { x: 0, y: 0, width: 1280, height: 420 }

const WORDS = {
  en: {
    shop: 'Corner Bookshop', title: 'Today’s orders', details: 'Details', out: 'Out of stock',
    books: [['The Sea Atlas', '2 copies'], ['Slow Walks', '1 copy'], ['A Small Kitchen', '1 copy']],
    ask: 'Check today’s orders and tell me which book we are out of.',
    answer: 'Three orders came in, and we are out of “Slow Walks”. I drafted a message to the publisher and have not sent it. Please read it first.',
    draft: 'Looks good. Check the orders every morning at nine.',
  },
  ko: {
    shop: '동네 책방', title: '오늘 들어온 주문', details: '자세히', out: '재고 없음',
    books: [['바다의 지도', '2권'], ['느린 산책', '1권'], ['작은 부엌', '1권']],
    ask: '오늘 들어온 주문을 보고, 재고가 없는 책을 알려 줘.',
    answer: '주문은 세 건이고, 「느린 산책」이 재고가 없어요. 출판사에 보낼 글은 초안만 써 두고 보내지 않았어요. 먼저 읽어 봐 주세요.',
    draft: '좋아. 매일 아침 아홉 시에 주문을 확인해 줘.',
  },
}

/** The list of orders as the Keeper's browser saw it, and the middle of the button it pressed. */
async function drawShop(browser, { shop, title, details, out, books }) {
  const tab = await browser.newPage({ viewport: { width: LIST.width, height: 720 } })
  try {
    await showPage(tab, `<!doctype html><meta charset="utf-8"><style>
      * { box-sizing:border-box; margin:0 }
      body { font:19px/1.5 sans-serif; color:#1d2433; background:#f4f6fa }
      header { padding:18px 56px; font-size:22px; font-weight:700; background:white; border-bottom:1px solid #dfe4ee }
      main { width:920px; margin:26px auto; padding:22px 36px; background:white; border:1px solid #dfe4ee; border-radius:12px }
      h1 { font-size:26px; margin-bottom:10px }
      li { display:grid; grid-template-columns:1fr 110px 150px 110px; align-items:center; padding:12px 0; border-top:1px solid #dfe4ee }
      ul { padding:0; list-style:none } b { color:#b42318 } span { color:#5b6475 }
      button { padding:8px 16px; font:inherit; font-weight:700; color:white; background:#2f5bd8; border:0; border-radius:8px }
    </style><header>${shop}</header><main><h1>${title}</h1><ul>${books.map(([book, copies], index) =>
      `<li><strong>${book}</strong><span>${copies}</span><b>${index === 1 ? out : ''}</b><button id="order-${index}">${details}</button></li>`).join('')}</ul></main>`)
    const { x, y, width, height } = await tab.locator('#order-1').boundingBox()
    return {
      picture: await tab.screenshot({ type: 'png', clip: LIST }),
      pressed: { x: Math.round(x + width / 2), y: Math.round(y + height / 2) },
    }
  } finally {
    await tab.close()
  }
}

/** Answers one GraphQL query of the page. */
const answerQuery = (page, origin, operation, data) => page.route(
  url => url.origin === origin && url.pathname === '/graphql',
  route => {
    const request = route.request()
    return graphqlOperation(request.url(), { body: request.postData() }) === operation
      ? route.fulfill({ json: { data: data() } }) : route.fallback()
  })

const address = (origin, lang, theme, path) => `${origin}/dashboard/?lang=${lang}&theme=${theme}#${path}`

/** dawn looks at the orders of a bookshop in its browser and answers. */
async function takeKeeper({ page, origin, size, save, lang }) {
  const words = WORDS[lang]
  const { picture, pressed } = await drawShop(page.context().browser(), words)
  const observer_instance_id = observerHeaders['x-masc-sse-instance-id']
  const keepers = NAMES.map((name, index) => ({
    name, status: 'active', phase: 'running', health: 'healthy', attention: { state: 'clear' }, ownership: 'operator',
    operator_disposition: 'pass', operator_disposition_reason: 'healthy', keepalive_running: true, activation_mode: 'manual',
    runtime_id: 'main', context_ratio: (index + 3) / 20, context_tokens: (index + 3) * 10_000, context_max: 200_000,
    candle_balance_milli: (index + 1) * 1000, candle_account_revision: 1,
  }))
  const roster = () => makeKeepersRosterGqlEnvelope({ keepers, observer_instance_id }).data
  for (const operation of ['KeeperRosterRelayQuery', 'KeeperRosterNamesQuery', 'PulseDataKeepersQuery'])
    await answerQuery(page, origin, operation, roster)
  await answerQuery(page, origin, 'KeeperTurnsRelayQuery', () => makeKeepersTurnsGqlEnvelope({
    observer_instance_id, keepers: NAMES.map(name => ({ keeper_name: name, status: 'ok', turn: null })),
  }).data)

  const call = { action: 'workflow', tabId: 7, expectedUrl: 'about:blank', steps: [
    { method: 'goto', url: SHOP },
    { method: 'screenshot', region: LIST },
    { method: 'mouse.click', ...pressed },
  ] }
  const result = JSON.stringify({
    tabId: 7, action: 'workflow',
    pictures: [{ ...pictureRow(1, 'a', words.title, LIST), url: SHOP, bytes: picture.length, clicks: [2] }],
    completed: [
      { index: 0, method: 'goto', receipt: null },
      { index: 1, method: 'screenshot', receipt: null },
      { index: 2, method: 'mouse.click', receipt: {}, landed: { outcome: 'clicked', element: `button "${words.details}"`, ...pressed } },
    ],
    failure: null, url: SHOP, title: words.title, snapshot: '',
  })
  const start = Math.floor(Date.now() / 1000) - 180
  const messages = [
    { id: 'ask', role: 'user', speaker_authority: 'owner', ts: start, content: words.ask },
    { id: 'run', role: 'tool', ts: start + 20, tool_call_name: 'BrowserInteract', content: JSON.stringify(call), execution_id: 'run' },
    { id: 'answer', role: 'assistant', ts: start + 45, content: words.answer },
  ]
  const base = `/api/v1/keepers/${KEEPER}/`
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const path = new URL(route.request().url()).pathname.slice(base.length)
    if (path === 'turn-records') return route.fulfill({ json: emptyTurnRecords(KEEPER) })
    if (path === 'chat/history/page') return route.fulfill({ json: { messages, has_more: false, next_cursor: null } })
    if (path === 'tool-result') {
      const bytes = Buffer.byteLength(result)
      return route.fulfill({ json: {
        keeper: KEEPER, execution_id: 'run', state: 'page', source_id: 'a'.repeat(64), recorded_bytes: bytes, is_error: false,
        page: { ok: true, offset: 0, next_offset: bytes, total_bytes: bytes, eof: true, content: result, encoding: 'utf-8' },
      } })
    }
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname.startsWith('/api/v1/attachments/att_'), route =>
    route.fulfill({ contentType: 'image/png', body: picture }))

  await page.goto(address(origin, lang, 'dusk', keeperPath(KEEPER, 'chat')))
  const chat = page.locator('.kp-chat-main')
  const card = chat.getByTestId('chat-step-run')
  await card.locator('summary.kp-block-summary').click()
  await card.locator('.img-frame img').waitFor()
  assert.equal(await card.locator('.media-hotspot-pin--pointer').count(), 1, 'The picture shows where the Keeper pressed')
  const draft = chat.locator('.kp-composer textarea.kp-textarea')
  await draft.fill(words.draft)
  await draft.blur()
  await chat.locator('.kp-msg[data-role=user]').first().evaluate(message => message.scrollIntoView({ block: 'start' }))
  const answer = chat.locator('.kp-msg[data-role=assistant]').last()
  await waitForColours(answer)
  const [spoken, composer] = [await answer.boundingBox(), await chat.locator('.kp-composer').boundingBox()]
  assert(spoken.y + spoken.height <= composer.y, 'The whole answer is in the picture')
  await save(size === 'desktop' ? page.locator('.kp-workspace-shell') : page, `${size}-keeper-${lang}`)
}

/** The first account of `main` rests, so the second step answers. */
async function takeModels({ page, origin, save, lang }) {
  const now = Date.now()
  const rests = { state: 'DEFERRED', cause: 'WINDOW', until: { at: Math.floor(now / 1000) + 7200, by: 'PROVIDER' } }
  const answers = { state: 'VERIFIED', cause: null, until: null }
  const claude = makeAccount('claude-team', 0, { label: 'Claude Code', standing: rests })
  const studio = makeAccount('studio', 0, { label: 'Studio', standing: answers })
  const second = makeAccount('second', 1, { label: 'Second', standing: answers })
  const glm = makeAccount('glm', 0, { label: 'GLM', standing: answers })
  const opus = makeStep('claude-code', 'claude-opus-5-6', { effort: 'high', calls: [makeCall(claude.name, rests)] })
  const sol = makeStep('codex', 'gpt-6.2-sol', { effort: 'high', calls: [makeCall(studio.name, answers), makeCall(second.name, answers)] })
  const flash = makeStep('glm-coding', 'glm-5.4', { calls: [makeCall(glm.name, answers)] })
  const main = makeOrder('main', [opus, sol, flash], { answersNow: { step: 1, account: studio.name } })
  const review = makeOrder('review', [flash, sol], { answersNow: { step: 0, account: glm.name } })
  const modelSettings = makeSettings({
    generatedAt: new Date(now).toISOString(), orders: [main, review],
    services: [
      makeService('claude-code', [claude], { label: 'Claude Code', offers: [makeOffer(opus.model)] }),
      makeService('codex', [studio, second], { label: 'Codex', offers: [makeOffer(sol.model)] }),
      makeService('glm-coding', [glm], { label: 'GLM Coding Plan', kind: 'API', offers: [makeOffer(flash.model)] }),
    ],
    keepers: NAMES.map(name => {
      const order = REVIEWERS.includes(name) ? review : main
      return makeKeeper(name, order.name, {
        followsDefault: order === main, next: { order: order.name, ...order.answersNow },
        skipped: order === main ? [{ order: main.name, step: 0, account: claude.name, standing: rests }] : [],
      })
    }),
  })
  await answerQuery(page, origin, 'modelsScreenQuery', () => ({ modelSettings }))
  await page.goto(address(origin, lang, 'dark', ROUTE.models))
  await page.locator('[data-testid=models-order][data-order=main]').waitFor()
  await page.getByTestId('models-service').last().waitFor()
  const screen = page.locator('.ap-main')
  await waitForColours(screen)
  await save(screen.locator('.mdl-orders'), `desktop-order-${lang}`)
  // The guide to the dashboard speaks of the accounts beside the orders too.
  await save(screen, `desktop-models-${lang}`)
}

/** Two cables of the practice Patchbay: a new Task to a builder, and what it submits to a reviewer. */
async function takePatchbay({ page, origin, save }) {
  await page.goto(address(origin, 'ko', 'dark', patchbayPracticePath('example')))
  await page.getByTestId('pb-practice-example').and(page.locator('[aria-current=page]')).waitFor()
  const rack = page.getByTestId('patchbay-rack-root')
  const chassis = rack.locator('.pb-chassis[data-loading=false]')
  await chassis.waitFor()
  const cables = rack.locator('[data-cable-id] path.pb-cable-shadow')
  await cables.nth(1).waitFor({ state: 'attached' })
  assert.equal(await cables.count(), 2)
  assert(await cables.evaluateAll(paths => paths.every(path => path.getTotalLength() > 0)), 'Both cables are drawn')
  await waitForColours(rack)
  await save(chassis, 'desktop-patchbay')
}

/** The world view, down to the row of Keepers, when the walk through the world has it open. */
async function takeWorld(page, save) {
  const walk = page.viewportSize()
  const resize = async viewport => {
    await page.setViewportSize(viewport)
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))))
  }
  await resize({ width: 1140, height: 900 })
  const world = page.getByRole('region', { name: '세계 보기', exact: true })
  const row = world.getByRole('group', { name: '활동 중인 Keeper' })
  await waitForColours(row)
  const [all, last] = [await world.boundingBox(), await row.boundingBox()]
  const edge = 16
  await save(page, 'desktop-world', { x: all.x - edge, y: all.y - edge,
    width: all.width + 2 * edge, height: last.y + last.height - all.y + 2 * edge })
  await resize(walk)
}

export async function takeReadmePictures({ page, origin, size, directory, ...walk }) {
  const folder = join(directory, 'readme')
  await mkdir(folder, { recursive: true })
  const save = async (target, name, clip) => {
    await page.evaluate(() => document.fonts.ready.then(() => undefined))
    await target.screenshot({ path: join(folder, name + '.png'), animations: 'disabled', clip })
  }
  if (size === 'desktop') {
    // The walk expects the page as the gallery opens it, so it comes first.
    let isTaken = false
    await checkWorld({ page, origin, size, ...walk, async capture(page, name) {
      if (name !== 'desktop-world') return
      await takeWorld(page, save)
      isTaken = true
    } })
    assert(isTaken, 'The walk through the world still shows the world view')
    await page.unrouteAll({ behavior: 'wait' })
  }
  // Tall enough for the question, the whole run and the answer.
  await page.setViewportSize(size === 'desktop' ? { width: 1180, height: 1040 } : { width: 390, height: 932 })
  for (const lang of ['en', 'ko']) {
    await takeKeeper({ page, origin, size, save, lang })
    await page.unrouteAll({ behavior: 'wait' })
  }
  if (size === 'phone') return
  await page.setViewportSize({ width: 1480, height: 740 })
  for (const lang of ['en', 'ko']) {
    await takeModels({ page, origin, save, lang })
    await page.unrouteAll({ behavior: 'wait' })
  }
  await page.setViewportSize({ width: 1120, height: 1000 })
  await takePatchbay({ page, origin, save })
}
