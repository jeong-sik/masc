import assert from 'node:assert/strict'
import { designBoardPath, designDraftLink, keeperPath } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { chatFrame, chatResponse, runStarted } from '../src/test-support/keeper-run-frames.ts'
import { inspectAt, placeAt } from '../../tools/design/src/serve/place.ts'

// Produce real PNG files locally in the same browser. No project data leaves the fixture.
async function card(page, colour, title) {
  await page.setContent(`<html lang="ko"><style>
    * { box-sizing:border-box } body { margin:0; font:16px/1.5 sans-serif }
    article { width:360px; padding:24px; color:white; background:${colour} }
    h1 { margin:28px 0 0; font-size:34px } p { margin:8px 0 }
    footer { border-top:1px solid #ffffff60; margin-top:28px; padding-top:16px }
  </style><article>동네 리그 · 예시<h1>${title}</h1>
    <p>새벽 vs 노을</p><footer>장소　우리 체육관<br>중계　동네 방송</footer></article></html>`)
  const box = page.locator('article')
  const bytes = await box.screenshot()
  const { width, height } = await box.boundingBox()
  const picture = await sha256(bytes)
  // Measure the same heading that is in the PNG. Only this fixture knows the
  // sample markup. The application receives the public projection of a point.
  const heading = await box.locator('h1').evaluate(element => {
    const style = getComputedStyle(element)
    const { x, y, width, height } = element.getBoundingClientRect()
    return {
      mark: 'e2', within: 'e1', tag: 'h1', words: element.textContent, reads: element.textContent,
      x, y, w: width, h: height, size: parseFloat(style.fontSize), weight: Number(style.fontWeight),
      family: style.fontFamily, ink: '#ffffff',
    }
  })
  const facts = {
    nodes: [{ mark: 'e1', tag: 'article', words: '', x: 0, y: 0, w: width, h: height, fill: colour }, heading],
    built: { places: {} }, worn: { looks: {} },
  }
  return { bytes, shot: { width, height, picture, glance: picture, frame: String(width) }, facts, heading }
}

export async function checkDesignBoard({ page, origin, size, capture }) {
  const installation = 'studio', design = 'neighbourhood', owner = 'dawn'
  const cards = [await card(page, '#152942', '오후 2시'), await card(page, '#155445', '토요일 경기')]
  const reference = await card(page, '#713d24', '토요일 오후 2시')
  const files = new Map(cards.map(({ shot, bytes }) => [shot.picture, { type: 'image/png', bytes }]))
  const studio = designStudio({ installation, files, designs: [{
    design, owner, brief: '동네 리그 일정', rounds: [], frames: [cards[0].shot.frame],
    drafts: cards.map(({ shot }, index) => aDraft(index + 1, [shot], { who: owner })).reverse(),
  }] })
  const messages = []
  const goalId = 'weekend-league'
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    const op = graphqlOperation(request.url(), { body: request.postData() })
    if (op === 'LaneAddonsRelayQuery') return route.fulfill({ json: studio.addons() })
    if (op === 'PulseGoalsQuery') return route.fulfill({ json: { data: { goals: {
      __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [{
        id: btoa('Goal:' + goalId), goalId, title: '동네 리그 일정 공유', phase: { kind: 'EXECUTING', resumePhase: null },
        linkedKeeperNames: ['mist', owner], linkedTaskSummary: { total: 2, done: 0, awaitingVerification: 0 },
        pendingApprovalCount: 0, updatedAt: '2026-12-27T09:00:00Z',
      }],
    } } } })
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
    const request = route.request()
    const { action } = request.postDataJSON().arguments
    if (action.kind === 'inspect') {
      const card = cards[action.draft - 1]
      assert.equal(action.picture, card.shot.picture)
      assert.equal(action.frame, card.shot.frame)
      const result = inspectAt(card.facts, action.x, action.y)
      assert.equal(result.path.at(-1)?.mark, placeAt(card.facts, action.x, action.y).mark)
      return route.fulfill({ json: { status: 'confirmed', result } })
    }
    const result = await studio.fetch(request.url(), { body: request.postData() })
    await route.fulfill({ status: result.status, json: await result.json() })
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/chat/stream', async route => {
    const body = route.request().postDataJSON()
    messages.push(body)
    const stream = chatResponse([chatFrame(runStarted({ operationId: body.request_id, state: 'Queued', queuedCount: 1 }))])
    await route.fulfill({ contentType: 'text/event-stream', body: Buffer.from(await stream.arrayBuffer()) })
  })
  await page.goto(origin + '/dashboard/#' + designDraftLink(installation, design, 1))
  const board = page.locator('.db-room')
  const press = name => board.getByRole('button', { name, exact: true }).click()
  const decoded = locator => locator.locator('img.db-page[src]').evaluate(image => image.decode())
  const primary = board.locator('figure[data-draft="1"]')
  await decoded(primary)
  await board.getByLabel('비교할 버전').selectOption('2')
  await decoded(board.locator('figure[data-draft="2"]'))
  await capture(page, size + '-design-versions')
  await press('화면 가져오기')
  const url = 'https://example.org/schedule'
  await board.getByLabel('원본 링크').fill(url)
  await board.locator('input[type=file]').setInputFiles({ name: 'first.png', mimeType: 'image/png', buffer: cards[1].bytes })
  await press('가져오기')
  const source = board.getByRole('figure', { name: '참고 화면' })
  await decoded(source)
  const first = await source.locator('img.db-page').getAttribute('src')
  await press('참고 화면 변경')
  const transfer = size === 'phone' ? 'paste' : 'drop'
  await board.getByRole('group', { name: '참고 화면 가져오기' }).evaluate((area, { transfer, bytes }) => {
    const data = new DataTransfer()
    const file = new File([Uint8Array.from(atob(bytes), c => c.charCodeAt(0))], 'example.png', { type: 'image/png' })
    data.items.add(file)
    area.dispatchEvent(transfer === 'paste'
      ? new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: data })
      : new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: data }))
  }, { transfer, bytes: reference.bytes.toString('base64') })
  await press('가져오기')
  await board.getByRole('group', { name: '참고 화면 가져오기' }).waitFor({ state: 'detached' })
  const replacement = source.getByRole('img', { name: 'example.png' })
  await replacement.evaluate(image => image.decode())
  assert.notEqual(await replacement.getAttribute('src'), first, transfer + ' must replace the preview')
  assert.equal(await board.getByRole('link', { name: /원본 열기/ }).getAttribute('href'), url)
  if (size === 'phone') await press('참고 화면 보기')
  await capture(page, size + '-design-reference')
  if (size === 'phone') await press('시안 1 보기')
  const { heading, shot } = cards[0]
  const picture = primary.locator('img.db-page')
  const scale = (await picture.boundingBox()).width / shot.width
  await picture.click({ position: { x: (heading.x + heading.w / 2) * scale, y: (heading.y + heading.h / 2) * scale } })
  const properties = board.getByRole('region', { name: '요소 속성' })
  await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
  assert((await properties.innerText()).includes(heading.size + 'px'))
  assert.equal(await board.locator('button.db-pin[data-way=kept]').count(), 0)
  assert.equal(await board.locator('.db-selection-box').count(), 1)
  const outline = primary.locator('.db-selection-box')
  const selected = await outline.boundingBox()
  const drawn = await picture.boundingBox()
  for (const [actual, measured] of [[selected.x - drawn.x, heading.x], [selected.y - drawn.y, heading.y],
    [selected.width, heading.w], [selected.height, heading.h]]) assert(Math.abs(actual - measured * scale) < 1)
  assert(await properties.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
  await capture(page, size + '-design-inspect')
  await press('본문')
  assert((await outline.boundingBox()).height > selected.height)
  await press(heading.reads)
  assert.equal(messages.length, 0)
  await press('더 크게')
  const savedPin = primary.locator('button.db-pin[data-way=kept]')
  await savedPin.click()
  await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
  assert.deepEqual(studio.calls.filter(action => action.kind === 'pin').map(action => action.picture), [shot.picture])
  await press('그만두기')
  await properties.waitFor({ state: 'hidden' })
  if (size === 'phone') await press('참고 화면 보기')
  await press('수정 요청')
  await board.getByLabel('수정할 내용').fill('중계를 대진 옆에 놓아 주세요.')
  await board.getByRole('button', { name: '수정 요청 보내기', disabled: false }).waitFor()
  assert.equal(messages.length, 0)
  const visible = await primary.evaluate(pane => {
    const picture = pane.querySelector('img.db-page').getBoundingClientRect()
    const clip = pane.querySelector('.db-clip').getBoundingClientRect()
    const stage = pane.closest('.db-stage').getBoundingClientRect()
    return picture.top >= stage.top && picture.bottom <= stage.bottom + 1
      && picture.left >= stage.left - 1 && picture.right <= stage.right + 1 && clip.top >= picture.bottom
  })
  assert(visible, 'The example game time, location and broadcast must be visible while writing the request')
  await capture(page, size + '-design-request')
  const overflow = await board.locator('.db-versions, .db-hand, .db-bar').evaluateAll(nodes =>
    nodes.filter(node => node.scrollWidth > node.clientWidth + 1).map(node => node.className))
  assert.deepEqual(overflow, [])
  await press('수정 요청 보내기')
  await board.getByText(/서버가 접수했습니다/).waitFor()
  assert.equal(messages.length, 1)
  assert.equal(messages[0].name, owner)
  assert(messages[0].message.includes(design + '/1') && messages[0].message.includes('더 크게'))
  assert(!messages[0].message.includes(url) && !messages[0].attachments)
  assert.equal(studio.answers.length, 0)
  console.info(size, 'design comparison, import and revision passed')

  await page.goto(origin + '/dashboard/#' + designBoardPath(installation))
  await board.locator('.db-leaf img').first().evaluate(image => image.decode())
  assert.equal(await board.getByRole('textbox').count(), 0)
  await capture(page, size + '-design-home')
  await press('새 디자인 요청')
  const brief = '휴대폰에서 오늘 경기의 장소와 중계를 한눈에 보게 해 주세요.'
  await board.getByRole('textbox').fill(brief)
  await board.getByRole('combobox', { name: /관련 Goal/ }).selectOption(goalId)
  const recipient = board.getByRole('combobox', { name: '받는 Keeper' })
  await recipient.selectOption(owner)
  assert.deepEqual(await recipient.evaluate(picker => Array.from(picker.options, row => row.value).slice(0, 3)), ['', owner, 'mist'])
  const start = board.locator('.db-start')
  assert(await start.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
  await capture(page, size + '-design-start')
  assert.equal(messages.length, 1)
  await press('요청 보내기')
  await board.getByText(/서버가 접수했습니다/).waitFor()
  assert.equal(messages.length, 2)
  assert.equal(messages[1].name, owner)
  assert(messages[1].message.includes(brief) && messages[1].message.includes(goalId))
  assert.notEqual(messages[0].request_id, messages[1].request_id)

  await press('기존 시안 변경')
  await board.getByRole('combobox', { name: '디자인' }).selectOption(design)
  await board.getByRole('combobox', { name: '기준 시안' }).selectOption('2')
  const revision = board.getByLabel('수정할 내용')
  await revision.fill('두 번째 시안에서 날짜만 옮겨 주세요.')
  assert(await revision.evaluate(field => {
    const rect = field.getBoundingClientRect()
    const style = getComputedStyle(field)
    const extent = parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset)
    for (let node = field.parentElement; node; node = node.parentElement) {
      if (getComputedStyle(node).overflowX === 'visible') continue
      const clip = node.getBoundingClientRect()
      if (rect.left - extent < clip.left || rect.right + extent > clip.right) return false
    }
    return field.matches(':focus-visible') && extent > 0
  }), 'The revision field needs room for its focus ring on both sides')
  assert.equal(await board.getByRole('link', { name: '시안 2 보기' }).getAttribute('href'),
    '#' + designDraftLink(installation, design, 2))
  await capture(page, size + '-design-change')
  await press('기본 컴포넌트')
  const parts = '경기 카드와 복사 버튼의 기본, 눌림, 완료 상태를 보여 주세요.'
  const entry = board.getByRole('textbox', { name: /컴포넌트/ })
  assert.equal(await entry.inputValue(), '')
  await entry.fill(parts)
  await recipient.selectOption(owner)
  assert.equal(messages.length, 2)
  assert(await start.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
  await capture(page, size + '-design-components')
  await press('요청 보내기')
  await board.getByText(/서버가 접수했습니다/).waitFor()
  assert.equal(messages.length, 3)
  assert.equal(messages[2].name, owner)
  assert(messages[2].message.includes(parts) && !messages[2].message.includes(goalId))
  await press('기존 시안 변경')
  assert.equal(await board.getByLabel('수정할 내용').inputValue(), '두 번째 시안에서 날짜만 옮겨 주세요.')
  await press('새 화면')
  assert.equal(messages.length, 3)
  console.info(size, 'independent briefs for a new screen, a revision and components passed')
  const chat = board.getByRole('link', { name: '대화 보기' })
  assert.equal(await chat.getAttribute('href'), '#' + keeperPath(owner, 'chat'))
  studio.stop('gone')
  await chat.click()
  await page.locator('.kp-chat-feed .kp-msg').first().waitFor()
  await page.reload()
  const composer = page.locator('.kp-chat-main .kp-composer textarea.kp-textarea')
  await composer.fill('다음 경기는 언제인가요?')
  assert.equal(await composer.inputValue(), '다음 경기는 언제인가요?')
  assert.equal(await board.count(), 0)
  console.info(size, 'new design request and ordinary chat without the studio passed')
}
