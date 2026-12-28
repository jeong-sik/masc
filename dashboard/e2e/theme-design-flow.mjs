// The worker supplies a sealed page. A hit on its link must stay inside the
// board even when the browser has a real navigation target.
import assert from 'node:assert/strict'
import { readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { writeFlowExample } from '../fixtures/design-flow/export.ts'
import { pages } from '../fixtures/design-flow/pages.ts'
import { designDraftLink } from '../src/routes/paths.ts'
import { FLOW_FORMAT } from '../src/workspaces/design-board/design-flow.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'

async function openDraft({ page, origin, size, from = 1, bodies = pages, onDesign }) {
  const installation = 'studio', design = 'basketball', frame = '390'
  const files = new Map()
  const drafts = []
  await page.setViewportSize({ width: 390, height: 844 })
  for (const body of bodies) {
    await page.setContent(body)
    const image = await page.screenshot({ scale: 'css' })
    const picture = await sha256(image)
    const shot = { frame, width: 390, height: 844, picture, glance: picture }
    const bytes = Buffer.from(body.replace('</body>', `<script>parent.document.body.dataset.unsealed = 'yes'</script>
      <img src="https://outside.invalid/image" hidden>
      <div style="opacity:0"><button>보이지 않는 단추</button></div></body>`))
    const src = await sha256(bytes)
    files.set(picture, { bytes: image, type: 'image/png' })
    files.set(src, { bytes, type: 'text/html' })
    drafts.unshift(aDraft(drafts.length + 1, [shot], { page: src }))
  }
  if (size === 'desktop') await page.setViewportSize({ width: 1440, height: 900 })
  const studio = designStudio({ installation, files,
    designs: [{ design, drafts, owner: 'sports', brief: '경기 결과 공유', rounds: [], frames: [frame] }],
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    return graphqlOperation(request.url(), { body: request.postData() }) === 'LaneAddonsRelayQuery'
      ? route.fulfill({ json: studio.addons() }) : route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
    const request = route.request()
    const response = await studio.fetch(request.url(), { body: request.postData() })
    const json = await response.json()
    const { action } = request.postDataJSON().arguments
    if (onDesign && action.kind === 'design') return onDesign(route, action, json)
    await route.fulfill({ status: response.status, json })
  })
  const url = origin + '/dashboard/#' + designDraftLink(installation, design, from)
  await page.goto(url)
  return { studio, files, drafts, url, design, frame }
}

export async function checkPartialFlow({ page, origin, size, capture }) {
  const visits = []
  let lost = true
  const { studio, design, frame, url } = await openDraft({
    page, origin, size, from: 2, bodies: [pages[1], pages[0]],
    onDesign: (route, action, json) => {
      const offset = action.offset ?? 0
      visits.push({ offset, lost: offset === 1 && lost })
      if (offset === 1 && lost) return route.abort('connectionfailed')
      const { drafts } = json.result
      const result = { ...json.result, drafts: drafts.slice(offset, offset + 1) }
      if (offset + 1 < drafts.length) result.next_offset = offset + 1
      return route.fulfill({ json: { ...json, result } })
    },
  })
  const board = page.locator('.db-room')
  const button = name => board.getByRole('button', { name, exact: true })
  const editor = board.getByRole('region', { name: '시안 동작' })
  const failure = board.getByRole('alert').filter({ hasText: '이어지지 않았습니다' })
  await button('동작 보기').click()
  await failure.waitFor()
  assert.equal(await editor.count(), 0)
  await button('시안으로').click()
  await button('동작 보기').click()
  await failure.waitFor()
  assert.equal(await editor.count(), 0)
  await capture(page, size + '-partial-list-error')
  const before = visits.length
  assert(visits.some(v => v.lost))
  lost = false
  await button('다시 읽기').click()
  await editor.waitFor()
  assert.deepEqual(visits.slice(before), [{ offset: 0, lost: false }, { offset: 1, lost: false }])
  const file = { revision: 0, flow: {
    format: FLOW_FORMAT, design, frame, draft: 2, name: '나중에 읽은 결과 열기',
    steps: [{ kind: 'go', target: { kind: 'id', id: 'copy' }, label: '경기 정보 복사', to: 1, motion: 'cut' }],
  } }
  await editor.locator('input[type="file"]').setInputFiles({
    name: 'prior.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(file)),
  })
  await editor.getByRole('status').filter({ hasText: '0 / 1' }).waitFor()
  const next = button('다음 단계')
  await editor.locator('button[aria-label="다음 단계"]:enabled').waitFor()
  const box = await next.evaluate(async element => {
    await document.fonts.ready
    const { x, y, width, height } = element.getBoundingClientRect()
    const center = document.elementFromPoint(x + width / 2, y + height / 2)
    return { viewport: [innerWidth, innerHeight], x, y, width, height, reachable: element.contains(center) }
  })
  assert(box.reachable)
  await next.click()
  await editor.getByRole('status').filter({ hasText: '1 / 1' }).waitFor()
  await editor.frameLocator('iframe[title="동작 시안"]').getByText('경기 정보를 복사했어요').waitFor()
  assert.equal(await board.getByRole('alert').count(), 0)
  assert.equal(page.url(), url)
  const writes = studio.calls.filter(c => c.kind === 'save_flow').length
  assert.equal(writes, 0)
  await capture(page, size + '-partial-list-destination')
  console.info('Retrieved missing draft', size, JSON.stringify({ visits, box, writes, draft: 1 }))
}

export async function checkDesignFlow({ page, origin, size, capture }) {
  const { studio, files, drafts, url, design, frame } = await openDraft({ page, origin, size })
  const board = page.locator('.db-room')
  const hit = name => board.getByRole('button', { name, exact: true }).click()
  const inside = board.frameLocator('iframe[title="동작 시안"]')
  const quarter = inside.locator('details')
  const note = board.getByLabel('단계 의견')
  const selection = board.getByLabel('저장한 동작')
  const position = (step, count) => board.getByRole('status').filter({ hasText: `${step} / ${count}` }).waitFor()
  await hit('동작 보기')
  await hit('쿼터별 점수')
  await quarter.locator('table').waitFor()
  assert.equal(await board.getByRole('button', { name: '보이지 않는 단추' }).count(), 0)
  // A click on the checkbox itself must work even outside its label.
  await board.getByRole('button', { name: '쿼터별 점수 포함' }).scrollIntoViewIfNeeded()
  const checkbox = await inside.locator('input').boundingBox()
  assert(checkbox)
  await page.mouse.click(checkbox.x + checkbox.width / 2, checkbox.y + checkbox.height / 2)
  assert(await inside.locator('input').isChecked())
  const comment = '선택한 쿼터를 복사할 문장에도 보여 주세요.'
  await note.fill(comment)
  await capture(page, size + '-design-flow-record')
  await hit('경기 정보 복사')
  await board.getByLabel('전환 효과').selectOption('slide')
  await hit('시안 2')
  await position(3, 3)
  await inside.getByText('경기 정보를 복사했어요').waitFor()
  await hit('기록 마치기')
  await board.getByLabel('동작 이름').fill('경기 결과 공유')
  await hit('저장')
  await selection.locator('option').filter({ hasText: '경기 결과 공유 · 1판' }).waitFor({ state: 'attached' })
  const download = page.waitForEvent('download')
  await hit('JSON 내보내기')
  const bytes = await readFile(await (await download).path())
  const file = JSON.parse(bytes.toString())
  assert.equal(file.revision, 1)
  assert.deepEqual(file.flow.steps.map(s => s.kind), ['open', 'check', 'go'])
  assert.equal(file.flow.steps[1].comment, comment)
  assert.equal(file.flow.steps[2].to, 2)
  await hit('시안으로')
  await hit('동작 보기')
  await selection.selectOption({ label: '경기 결과 공유 · 1판' })
  await position(0, 3)
  await board.getByLabel('재생 속도').selectOption('2')
  await hit('재생')
  await position(3, 3)
  const previous = board.getByRole('button', { name: '이전 단계', exact: true })
  const bounds = await previous.evaluate(async button => {
    await document.fonts.ready
    const { x, y, width, height } = button.getBoundingClientRect()
    const center = document.elementFromPoint(x + width / 2, y + height / 2)
    return { viewport: [innerWidth, innerHeight], x, y, width, height, reachable: button.contains(center) }
  })
  console.info('Flow previous before scrolling', size, JSON.stringify(bounds))
  assert(bounds.reachable, 'The previous step must be reachable without scrolling after playback')
  await previous.click()
  await position(2, 3)
  await quarter.locator('table').waitFor()
  assert(await inside.locator('input').isChecked())
  assert.equal(await note.inputValue(), comment)
  await capture(page, size + '-design-flow-rewind')
  const upload = buffer => board.locator('input[type="file"]').setInputFiles({ buffer, mimeType: 'application/json', name: 'flow.json' })
  await upload(Buffer.from('{"revision":1,"flow":{"script":"outside"}}'))
  await board.getByRole('alert').waitFor()
  assert.equal(await note.inputValue(), comment)
  await upload(bytes)
  await position(0, 3)
  await hit('다음 단계')
  await quarter.locator('table').waitFor()

  // Reopen the saved revision with an empty page cache. Losing the next
  // drawing after save must not consume the last successful interaction.
  await page.reload()
  await hit('동작 보기')
  await selection.selectOption({ label: '경기 결과 공유 · 1판' })
  await position(0, 3)
  await hit('다음 단계')
  await position(1, 3)
  await hit('다음 단계')
  await position(2, 3)
  const destination = drafts.find(draft => draft.n === 2).page
  const savedPage = files.get(destination)
  assert(savedPage)
  const reads = () => studio.calls.filter(action => action.kind === 'page' && action.draft === 2).length
  const before = reads()
  files.delete(destination)
  try {
    await hit('다음 단계')
    await board.getByRole('alert').waitFor()
    await position(2, 3)
    assert.equal(reads(), before + 1)
  } finally {
    files.set(destination, savedPage)
  }
  await hit('이전 단계')
  await quarter.locator('table').waitFor()
  await position(2, 3)
  assert(await inside.locator('input').isChecked())
  assert.equal(await note.inputValue(), comment)
  assert.equal(await board.getByRole('alert').count(), 0)
  await capture(page, size + '-design-flow-recovered')
  await hit('다음 단계')
  await hit('다시 읽기')
  await position(3, 3)
  await inside.getByText('경기 정보를 복사했어요').waitFor()
  assert.equal(reads(), before + 2)
  console.info('Flow restored after missing page', size, { reads: reads() - before })
  assert.equal(await page.locator('body').getAttribute('data-unsealed'), null)
  assert.equal(await board.locator('iframe').getAttribute('sandbox'), 'allow-same-origin')
  assert.equal(page.url(), url)
  assert.equal(await board.evaluate(b => b.scrollWidth > b.clientWidth), false)
  assert.equal(studio.calls.filter(action => action.kind === 'save_flow').length, 1)
}

/** Open the artifact from disk as documented. A loopback origin would give
 * the example different browser capabilities from a file opened offline. */
export async function checkFlowExample({ page, directory, capture }) {
  const url = pathToFileURL(await writeFlowExample(directory)).href
  const unexpected = []
  const context = page.context()
  // WebKit's offline emulation also prevents file navigation and local Blob
  // reads. Only the exported document may be requested in this context.
  if (context.browser().browserType().name() !== 'webkit') await context.setOffline(true)
  await context.route('**/*', route => {
    const request = route.request()
    if (request.url() === url && request.isNavigationRequest()) return route.continue()
    unexpected.push(request.url())
    return route.abort()
  })
  await context.routeWebSocket('**/*', socket => {
    unexpected.push(socket.url())
    return socket.close()
  })
  await page.goto(url)
  assert.equal(page.url(), url)
  console.info('Flow example from disk', await page.evaluate(() => ({
    protocol: location.protocol, secure: isSecureContext, online: navigator.onLine,
    digest: typeof globalThis.crypto?.subtle?.digest,
  })))
  const open = label => page.getByLabel('저장한 동작').selectOption({ label })
  const press = name => page.getByRole('button', { name, exact: true }).click()
  const inside = page.frameLocator('iframe')
  async function save(name) {
    const next = page.waitForEvent('download')
    await press('JSON 내보내기')
    const bytes = await readFile(await (await next).path())
    await writeFile(join(directory, name), bytes)
    return JSON.parse(bytes.toString())
  }
  await open('쿼터 점수까지 공유 · 1판')
  await page.getByLabel('재생 속도').selectOption('2')
  await press('재생')
  await inside.getByText('경기 정보를 복사했어요').waitFor()
  await capture(page, 'wkbl-flow-result')
  const success = await save('wkbl-result.json')
  assert.equal(success.flow.steps.at(-1).to, 2)
  await open('복사 권한이 없을 때 · 1판')
  await press('재생')
  await inside.getByText('공유할 내용 보기').waitFor()
  await inside.locator('details[open] p').waitFor()
  const denied = await save('wkbl-permission.json')
  assert.equal(denied.flow.steps[0].to, 3)
  await capture(page, 'wkbl-flow-permission')
  assert.deepEqual(unexpected, [])
}
