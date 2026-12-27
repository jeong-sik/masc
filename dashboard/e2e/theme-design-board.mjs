import assert from 'node:assert/strict'
import { designDraftLink } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { chatFrame, chatResponse, runStarted } from '../src/test-support/keeper-run-frames.ts'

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
  return { bytes, shot: { width, height, picture, glance: picture, frame: String(width) } }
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
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    return graphqlOperation(request.url(), { body: request.postData() }) === 'LaneAddonsRelayQuery'
      ? route.fulfill({ json: studio.addons() }) : route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
    const request = route.request()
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
  await primary.locator('img.db-page').click()
  await press('더 크게')
  await primary.locator('button.db-pin[data-way=kept]').waitFor()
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
}
