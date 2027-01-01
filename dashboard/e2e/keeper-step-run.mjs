// Runs in a conversation: the steps, a picture at the step that took it and a pointer on what each
// step touched. The shop and the notes are drawn here, so every place on them is known.
import assert from 'node:assert/strict'
import { keeperPath } from '../src/routes/paths.ts'
import { emptyTurnRecords } from '../src/test-support/keeper-prompt-turns.ts'
import { failedAnswer, pictureRow } from '../src/workspaces/keepers/browser-run.test-fixture.ts'
import { answerOf, noPicture, pictureBlock, pictureShows } from '../src/workspaces/keepers/mac-run.test-fixture.ts'
import { showPage } from './theme-inspection.mjs'

const keeper = 'dawn'
const VIEWPORT = { width: 1280, height: 720 }
const ADDRESS = 'https://books.example.org'

const shop = (body, account = '') => `<!doctype html><html lang="ko"><meta charset="utf-8"><style>
  * { box-sizing:border-box; margin:0 }
  body { height:720px; font:16px/1.6 sans-serif; color:#1d2433; background:#f4f6fa }
  header { display:flex; align-items:center; justify-content:space-between; height:80px; padding:0 24px 0 56px; font-size:20px; font-weight:700; background:white; border-bottom:1px solid #dfe4ee }
  main { display:grid; gap:20px; width:720px; margin:48px auto; padding:36px; background:white; border:1px solid #dfe4ee; border-radius:12px }
  h1 { font-size:28px } label { display:grid; gap:6px }
  input { padding:12px; font:inherit; border:1px solid #b8c1d4; border-radius:8px }
  button { padding:12px 20px; font:inherit; font-weight:700; color:white; background:#2f5bd8; border:0; border-radius:8px }
  li { display:flex; align-items:center; justify-content:space-between; padding:14px 0; border-top:1px solid #dfe4ee }
  ul { padding:0; list-style:none }
  aside { position:fixed; inset:0; display:grid; place-items:center; font-size:22px; background:#1d2433aa; color:white }
</style><header>동네 책방${account}</header><main>${body}</main></html>`
const signIn = shop(`<h1>로그인</h1><label>이메일<input value="dawn@example.org"></label>
  <label>비밀번호<input type="password" value="example"></label><button id="go">로그인</button>`)
const orders = shop(`<h1>내 주문</h1><ul>${['바다의 지도', '느린 산책', '작은 부엌'].map((title, index) =>
  `<li><span>${title}</span><button id="order-${index}">자세히</button></li>`).join('')}</ul>`, '<button id="leave">로그아웃</button>')
const covered = orders.replace('</main>', '</main><aside>새해 할인 쿠폰이 도착했습니다</aside>')

const WINDOW = { x: 0, y: 0, width: 800, height: 600 }
const notes = (title, text) => `<!doctype html><html lang="ko"><meta charset="utf-8"><style>
  * { box-sizing:border-box; margin:0 }
  body { display:grid; grid-template:52px 1fr / 220px 1fr; height:600px; font:14px/1.6 sans-serif; color:#22201c; background:#fffdf7 }
  header { display:flex; grid-column:1 / 3; align-items:center; gap:8px; padding:0 16px; background:#efe9dc; border-bottom:1px solid #ddd4c2 }
  i { width:12px; height:12px; border-radius:50%; background:#c9bfae }
  button { margin-inline-start:120px; padding:4px 12px; font:inherit; background:white; border:1px solid #cdc3b0; border-radius:6px }
  nav { padding:12px; background:#f7f2e7; border-inline-end:1px solid #ddd4c2 }
  nav p { padding:8px 10px; border-radius:6px } nav p:first-child { background:#f0d98c }
  textarea { padding:24px; font:18px/1.7 sans-serif; border:0; background:none; resize:none }
</style><header><i></i><i></i><i></i><button id="new">새로운 메모</button></header>
<nav><p>${title}</p><p>이사 준비</p><p>읽을 책</p></nav><textarea>${text}</textarea></html>`

/** The pages and the windows as pictures, and where their buttons are. */
async function drawScreens(browser) {
  const tab = await browser.newPage({ viewport: VIEWPORT })
  try {
    const picture = async (html, clip) => {
      await showPage(tab, html)
      return tab.screenshot({ type: 'png', scale: 'css', ...(clip ? { clip } : {}) })
    }
    const middle = async selector => {
      const { x, y, width, height } = await tab.locator(selector).boundingBox()
      return { x: Math.round(x + width / 2), y: Math.round(y + height / 2) }
    }
    const signedOut = await picture(signIn)
    const go = await middle('#go')
    const list = await picture(orders)
    const first = await middle('#order-0')
    // So near the right edge that its pointer leans the other way, in a strip that is lower than a line of text on a phone.
    const leave = await middle('#leave')
    const strip = { x: 0, y: 0, width: 1280, height: 80 }
    const top = await picture(orders, strip)
    const under = await picture(covered)
    await tab.setViewportSize(WINDOW)
    const corner = { x: 0, y: 0, width: 400, height: 120 }
    const begun = await picture(notes('새로운 메모', ''), corner)
    const fresh = await middle('#new')
    const written = await picture(notes('장보기', '장보기\n우유, 달걀, 식빵'))
    const page = await middle('textarea')
    return { go, first, leave, strip, corner, fresh, page, files: { a: signedOut, b: list, c: top, d: under, e: begun, f: written } }
  } finally {
    await tab.close()
  }
}

/** Makes a note in an app of the Mac, and looks at the window again later. */
function recordMacRuns({ corner, fresh, page, files }) {
  const block = (file, size) => ({ ...pictureBlock(file, size), bytes: files[file].length })
  const told = text => ({ type: 'text', text })
  const noted = {
    tool: 'mac_run',
    call: { window: 12, steps: [
      { kind: 'click', element: 3 },
      { kind: 'screenshot', region: corner },
      { kind: 'fill', element: 7, text: '장보기\n우유, 달걀, 식빵' },
      { kind: 'screenshot' },
      { kind: 'waitForQuiet' },
      { kind: 'menu', path: ['파일', '모두 저장'] },
      { kind: 'keyboard.press', key: 'Meta+Shift+s', times: 2 },
    ] },
    answer: answerOf([told('1 pressed [3] button "새로운 메모".'), block('e', corner), told('Now window 12 "장보기", 800x600.'), block('f', WINDOW)], {
      completed: [
        { index: 0, kind: 'click', landed: { ...fresh, element: 'button "새로운 메모"' } },
        { index: 1, kind: 'screenshot' },
        { index: 2, kind: 'fill', landed: { ...page, element: 'text area' } },
        { index: 3, kind: 'screenshot' },
        {
          index: 4, kind: 'waitForQuiet',
          doubt: { kind: 'moves', after_ms: 15_000, region: { x: 244, y: 90, width: 2, height: 24 } },
        },
        { index: 5, kind: 'menu' },
        { index: 6, kind: 'keyboard.press', doubt: { kind: 'unheard_in_the_back' } },
      ],
      pictures: [pictureShows(1, [0], corner), pictureShows(3, [2], WINDOW), noPicture(null, 'same')],
    }),
  }
  const looked = {
    tool: 'mac_look',
    call: { window: 12 },
    answer: answerOf([told('Window 12 "장보기" of 메모, 800x600.'), block('f', WINDOW)], {
      completed: [], pictures: [pictureShows(null, [], WINDOW)],
    }),
  }
  const locked = {
    tool: 'mac_look',
    call: { app: '메모' },
    answer: answerOf([told('No picture: macOS took no picture. The screen is locked.')], {
      completed: [], pictures: [noPicture(null, 'untaken', { screen: 'locked', why: 'macOS took no picture' })],
    }),
  }
  return [noted, looked, locked]
}

function recordBrowserRuns({ go, first, leave, strip, files }) {
  const call = steps => ({ action: 'workflow', tabId: 7, expectedUrl: ADDRESS, steps })
  const seen = (index, file, title, path, region) =>
    ({ ...pictureRow(index, file, title, region), url: ADDRESS + path, bytes: files[file].length })
  const clicked = (element, place) => ({ outcome: 'clicked', element, ...place })
  const longPath = '/orders?from=' + 'a'.repeat(600)
  const signedIn = {
    call: call([
      { method: 'goto', url: ADDRESS + '/login' },
      { method: 'fill', selector: '#email', text: 'dawn@example.org' },
      { method: 'screenshot' },
      { method: 'mouse.click', ...go },
      { method: 'waitForQuiet', milliseconds: 5000 },
      { method: 'screenshot' },
      { method: 'screenshot', region: strip },
      { method: 'click', selector: 'text=자세히' },
      { method: 'click', selector: '#leave' },
      { method: 'screenshot' },
    ]),
    answer: {
      tabId: 7, action: 'workflow',
      pictures: [
        { ...seen(2, 'a', '로그인', '/login'), clicks: [3] },
        { ...seen(5, 'b', '내 주문', longPath), clicks: [7] },
        { ...seen(6, 'c', '내 주문', longPath, strip), clicks: [8] },
        // The page looks as it did at first, so its picture is the same file.
        seen(9, 'a', '로그인', '/login'),
      ],
      completed: [
        { index: 0, method: 'goto', receipt: null }, { index: 1, method: 'fill', receipt: null },
        { index: 2, method: 'screenshot', receipt: null },
        { index: 3, method: 'mouse.click', receipt: {}, landed: clicked('button "로그인"', go) },
        { index: 4, method: 'waitForQuiet', receipt: { quiet: true, waitedMs: 640 } },
        { index: 5, method: 'screenshot', receipt: null }, { index: 6, method: 'screenshot', receipt: null },
        { index: 7, method: 'click', receipt: {}, landed: clicked('button "자세히"', first) },
        { index: 8, method: 'click', receipt: {}, landed: clicked('button "로그아웃"', leave) },
        { index: 9, method: 'screenshot', receipt: null },
      ],
      failure: null, url: ADDRESS + '/login', title: '로그인', snapshot: '',
    },
  }
  const asked = {
    call: call([
      { method: 'mouse.click', ...first },
      { method: 'waitForQuiet', milliseconds: 3000 },
      { method: 'screenshot' },
      { method: 'click', selector: '#cancel' },
      { method: 'snapshot' },
    ]),
    answer: failedAnswer('Browser command failed after part of its effect.', {
      pictures: [{ ...seen(2, 'd', '내 주문', '/orders'), clicks: [0] }],
      completed: [
        { index: 0, method: 'mouse.click', receipt: {}, landed: clicked('aside "새해 할인 쿠폰이 도착했습니다"', first) },
        { index: 1, method: 'waitForQuiet', receipt: { quiet: false, waitedMs: 3000, still: ['aside changed 40 ms ago'] } },
        { index: 2, method: 'screenshot', receipt: null },
        { index: 3, method: 'click', receipt: { dialog: { type: 'confirm', message: '주문을 취소할까요?' } } },
      ],
      failure: {
        index: 3, method: 'click', message: 'answer the JavaScript dialog before continuing',
        dialog: { type: 'confirm', message: '주문을 취소할까요?' },
      },
    }),
  }
  const refused = {
    call: call([{ method: 'goto', url: ADDRESS + '/orders' }, { method: 'screenshot' }]),
    answer: failedAnswer('Browser command was refused before any effect. The tab is at another address now.'),
  }
  return [signedIn, asked, refused]
}

// The tip of the arrow is 4 units into its box of 24, from the top and from the left, or from the right in its mirror image.
const tipOnPicture = mark => mark.evaluate(element => {
  const arrow = element.querySelector('svg').getBoundingClientRect()
  const picture = element.closest('.img-frame, .media-lightbox-stage').querySelector('img').getBoundingClientRect()
  const inset = arrow.width / 6
  const x = element.classList.contains('is-turned') ? arrow.right - inset : arrow.left + inset
  return [(x - picture.left) / picture.width, (arrow.top + inset - picture.top) / picture.height]
})

function assertAt([x, y], place, region = { x: 0, y: 0, ...VIEWPORT }) {
  const expected = [(place.x - region.x) / region.width, (place.y - region.y) / region.height]
  assert(Math.abs(x - expected[0]) < 0.01 && Math.abs(y - expected[1]) < 0.01,
    `The pointer is at ${[x, y]} of the picture and the click was at ${expected}`)
}

export async function checkStepRuns({ page, origin, size, capture }) {
  const drawn = await drawScreens(page.context().browser())
  const browserRuns = recordBrowserRuns(drawn).map(run => ({ tool: 'BrowserInteract', ...run }))
  const runs = [...browserRuns, ...recordMacRuns(drawn)]
  const base = '/api/v1/keepers/' + keeper + '/'
  let showPictures
  const held = new Promise(resolve => { showPictures = resolve })
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const url = new URL(route.request().url())
    const path = url.pathname.slice(base.length)
    if (path === 'turn-records') return route.fulfill({ json: emptyTurnRecords(keeper) })
    if (path === 'chat/history/page') {
      const messages = [
        { id: 'question', role: 'user', speaker_authority: 'owner', ts: 1, content: '책방에 로그인해서 첫 번째 주문을 확인해 줘' },
        ...runs.map(({ tool, call }, index) => ({
          id: 'run-' + index, role: 'tool', ts: 2, tool_call_name: tool,
          content: JSON.stringify(call), execution_id: 'run-' + index,
        })),
        { id: 'answer', role: 'assistant', ts: 3, content: '첫 번째 주문은 「바다의 지도」입니다. 취소는 확인 창이 떠서 멈췄고, 장 볼 것은 메모 앱에 적었습니다.' },
      ]
      return route.fulfill({ json: { messages, has_more: false, next_cursor: null } })
    }
    if (path === 'tool-result') {
      const id = url.searchParams.get('execution_id')
      const { answer } = runs[Number(id.slice('run-'.length))]
      const content = JSON.stringify(answer)
      const bytes = Buffer.byteLength(content)
      return route.fulfill({ json: {
        keeper, execution_id: id, state: 'page', source_id: 'a'.repeat(64), recorded_bytes: bytes,
        is_error: 'message' in answer,
        page: { ok: true, offset: 0, next_offset: bytes, total_bytes: bytes, eof: true, content, encoding: 'utf-8' },
      } })
    }
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname.startsWith('/api/v1/attachments/att_'), async route => {
    await held
    const letter = new URL(route.request().url()).pathname.slice('/api/v1/attachments/att_'.length)[0]
    return route.fulfill({ contentType: 'image/png', body: drawn.files[letter] })
  })

  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'chat'))
  const group = page.getByTestId('chat-tool-group')
  await group.locator('summary.kp-activity-group-summary').click()
  const cards = group.getByTestId('chat-step-run')
  await cards.last().waitFor()
  assert.equal(await cards.count(), runs.length)
  const open = async index => {
    const card = cards.nth(index)
    await card.locator('summary.kp-block-summary').click()
    await card.locator('.step-run').waitFor()
    return card
  }
  // A picture is asked for when it comes near the view, and an open card can begin above that.
  const comeToPicture = async figure => {
    await figure.scrollIntoViewIfNeeded()
    await figure.locator('img').waitFor()
  }
  // A pointer near the bottom of its picture may stand over that edge, and a caption is cut on purpose.
  const checkPlace = async card => {
    const { wide, covered, gap, accent } = await card.evaluate(root => ({
      wide: [root, ...root.querySelectorAll('.step-run, .step-run :not(.img-frame, .img-frame *)')]
        .filter(element => element.scrollWidth > element.clientWidth + 1)
        .filter(element => { const style = getComputedStyle(element); return style.display !== 'inline' && style.textOverflow !== 'ellipsis' })
        .map(element => element.getAttribute('class') ?? element.tagName),
      covered: [...root.querySelectorAll('.img-out')].flatMap(figure => {
        const caption = figure.querySelector('figcaption > span').getBoundingClientRect()
        return [...figure.querySelectorAll('.media-hotspot-pin--pointer > span')]
          .filter(number => number.getBoundingClientRect().bottom > caption.top).map(() => figure.textContent)
      }),
      gap: root.querySelector('.step-run-number').getBoundingClientRect().left - root.getBoundingClientRect().left,
      accent: parseFloat(getComputedStyle(root).getPropertyValue('--card-accent-w')),
    }))
    assert.deepEqual(wide, [], 'Nothing in a run is wider than its place')
    assert.deepEqual(covered, [], 'The number of a pointer covers no caption')
    assert(gap > accent, `The steps start ${gap}px into a card whose accent is ${accent}px wide`)
  }

  // The place of a picture is there before the picture is, so the steps below it do not move.
  const signedIn = await open(0)
  const figures = signedIn.locator('.img-out')
  await figures.last().waitFor()
  const order = Array.from({ length: await figures.count() }, (_, index) => index)
  assert.equal(order.length, runs[0].answer.pictures.length)
  const placeOf = figure => figure.locator('.img-ph, .img-frame').evaluate(element => {
    const { width, height } = element.getBoundingClientRect()
    return [Math.round(width), Math.round(height)]
  })
  const places = await Promise.all(order.map(index => placeOf(figures.nth(index))))
  showPictures()
  for (const index of order) {
    await comeToPicture(figures.nth(index))
    assert.deepEqual(await placeOf(figures.nth(index)), places[index])
  }
  const marks = signedIn.locator('.img-frame .media-hotspot-pin--pointer')
  assert.equal(await marks.count(), 3)
  assertAt(await tipOnPicture(marks.nth(0)), drawn.go)
  assertAt(await tipOnPicture(marks.nth(1)), drawn.first)
  assertAt(await tipOnPicture(marks.nth(2)), drawn.leave, drawn.strip)
  await checkPlace(signedIn)
  await signedIn.locator('summary.kp-block-summary').evaluate(summary => summary.scrollIntoView({ block: 'start' }))
  await capture(page, size + '-browser-run')
  await figures.last().scrollIntoViewIfNeeded()
  await capture(page, size + '-browser-run-end')

  await figures.first().locator('.img-frame').click()
  const viewer = page.getByRole('dialog')
  const pointer = viewer.locator('.media-hotspot-pin--pointer')
  await viewer.locator('.media-lightbox-stage[data-sized="true"]').waitFor()
  assertAt(await tipOnPicture(pointer), drawn.go)
  await pointer.click()
  await viewer.getByTestId('lightbox-hotspot-detail').getByText('button "로그인"').waitFor()
  await capture(page, size + '-browser-run-viewer')
  for (const [index, ...place] of [[1, drawn.first], [2, drawn.leave, drawn.strip], [3]]) {
    await page.keyboard.press('ArrowRight')
    await viewer.getByText(`${index + 1} / ${order.length}`).waitFor()
    await viewer.locator('.media-lightbox-stage[data-sized="true"]').waitFor()
    assert.equal(await pointer.count(), place.length > 0 ? 1 : 0)
    if (place.length > 0) assertAt(await tipOnPicture(pointer), ...place)
  }
  await page.keyboard.press('Escape')
  await viewer.waitFor({ state: 'detached' })

  await signedIn.locator('summary.kp-block-summary').click()
  const stopped = await open(1)
  await stopped.getByText('주문을 취소할까요?', { exact: false }).first().waitFor()
  await stopped.locator('.img-out img').waitFor()
  assertAt(await tipOnPicture(stopped.locator('.img-frame .media-hotspot-pin--pointer')), drawn.first)
  await checkPlace(stopped)
  await stopped.locator('summary.kp-block-summary').evaluate(summary => summary.scrollIntoView({ block: 'start' }))
  await capture(page, size + '-browser-run-stopped')

  await stopped.locator('summary.kp-block-summary').click()
  const refused = await open(2)
  const reason = refused.locator('.step-run-note[data-tone="bad"]')
  await reason.waitFor()
  assert.equal(await reason.textContent(), runs[2].answer.message)
  await checkPlace(refused)
  await capture(page, size + '-browser-run-refused')

  await refused.locator('summary.kp-block-summary').click()
  const noted = await open(browserRuns.length)
  const taken = noted.locator('.img-out')
  await taken.last().waitFor()
  assert.equal(await taken.count(), 2)
  for (const picture of await taken.all()) await comeToPicture(picture)
  assertAt(await tipOnPicture(taken.first().locator('.media-hotspot-pin--pointer')), drawn.fresh, drawn.corner)
  assertAt(await tipOnPicture(taken.last().locator('.media-hotspot-pin--pointer')), drawn.page, WINDOW)
  await checkPlace(noted)
  await noted.locator('summary.kp-block-summary').evaluate(summary => summary.scrollIntoView({ block: 'start' }))
  await capture(page, size + '-mac-run')
  await noted.evaluate(card => card.scrollIntoView({ block: 'end' }))
  await capture(page, size + '-mac-run-end')

  await noted.locator('summary.kp-block-summary').click()
  const looked = await open(browserRuns.length + 1)
  await comeToPicture(looked.locator('.img-out'))
  await checkPlace(looked)
  await capture(page, size + '-mac-look')

  await looked.locator('summary.kp-block-summary').click()
  const locked = await open(browserRuns.length + 2)
  await locked.locator('.step-run-note[data-tone="warn"]').waitFor()
  assert.equal(await locked.locator('.img-out').count(), 0)
  await checkPlace(locked)
  await capture(page, size + '-mac-look-locked')
  console.info('Runs', size, { places })
}
