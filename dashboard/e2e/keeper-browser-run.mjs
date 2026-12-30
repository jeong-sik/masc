// Browser runs in a conversation: the steps, a picture at the step that took it and a pointer on what
// each click hit. The shop is drawn here, so every place on it is known.
import assert from 'node:assert/strict'
import { keeperPath } from '../src/routes/paths.ts'
import { emptyTurnRecords } from '../src/test-support/keeper-prompt-turns.ts'
import { failedAnswer, pictureRow } from '../src/workspaces/keepers/browser-run.test-fixture.ts'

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

/** The pages as pictures, and where their buttons are. */
async function drawShop(browser) {
  const tab = await browser.newPage({ viewport: VIEWPORT })
  try {
    const picture = async (html, clip) => {
      await tab.setContent(html)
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
    return { go, first, leave, strip, files: { a: signedOut, b: list, c: await picture(orders, strip), d: await picture(covered) } }
  } finally {
    await tab.close()
  }
}

function recordRuns({ go, first, leave, strip, files }) {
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

export async function checkBrowserRuns({ page, origin, size, capture }) {
  const drawn = await drawShop(page.context().browser())
  const runs = recordRuns(drawn)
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
        ...runs.map(({ call }, index) => ({
          id: 'run-' + index, role: 'tool', ts: 2, tool_call_name: 'BrowserInteract',
          content: JSON.stringify(call), execution_id: 'run-' + index,
        })),
        { id: 'answer', role: 'assistant', ts: 3, content: '첫 번째 주문은 「바다의 지도」입니다. 취소는 확인 창이 떠서 멈췄습니다.' },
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
  const cards = group.getByTestId('chat-browser-run')
  await cards.last().waitFor()
  assert.equal(await cards.count(), runs.length)
  const open = async index => {
    const card = cards.nth(index)
    await card.locator('summary.kp-block-summary').click()
    await card.locator('.browser-run').waitFor()
    return card
  }
  // A pointer near the bottom of its picture may stand over that edge, and a caption is cut on purpose.
  const checkPlace = async card => {
    const { wide, covered, gap, accent } = await card.evaluate(root => ({
      wide: [root, ...root.querySelectorAll('.browser-run, .browser-run :not(.img-frame, .img-frame *)')]
        .filter(element => element.scrollWidth > element.clientWidth + 1)
        .filter(element => { const style = getComputedStyle(element); return style.display !== 'inline' && style.textOverflow !== 'ellipsis' })
        .map(element => element.getAttribute('class') ?? element.tagName),
      covered: [...root.querySelectorAll('.img-out')].flatMap(figure => {
        const caption = figure.querySelector('figcaption > span').getBoundingClientRect()
        return [...figure.querySelectorAll('.media-hotspot-pin--pointer > span')]
          .filter(number => number.getBoundingClientRect().bottom > caption.top).map(() => figure.textContent)
      }),
      gap: root.querySelector('.browser-run-number').getBoundingClientRect().left - root.getBoundingClientRect().left,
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
    await figures.nth(index).scrollIntoViewIfNeeded()
    await figures.nth(index).locator('img').waitFor()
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
  const reason = refused.locator('.browser-run-note[data-tone="bad"]')
  await reason.waitFor()
  assert.equal(await reason.textContent(), runs[2].answer.message)
  await checkPlace(refused)
  await capture(page, size + '-browser-run-refused')
  console.info('Browser runs', size, { places })
}
