// The worker supplies a sealed page. A hit on its link must stay inside the
// board even when the browser has a real navigation target.
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { designDraftLink } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'

const style = `
* { box-sizing:border-box }
body { margin:0; color:#14253b; font:16px/1.55 system-ui,sans-serif; background:#f2f5f9; padding:22px }
nav, .pair { display:flex; align-items:center; justify-content:space-between; gap:8px }
nav { font-weight:800; color:#16439a; letter-spacing:.02em }
small { font-size:13px; font-weight:500; color:#5b687a }
h1 { font-size:24px; margin:32px 0 14px; letter-spacing:-.04em }
article, section { padding:20px; border-radius:18px; box-shadow:0 3px 12px #1221310b }
article { color:white; background:linear-gradient(120deg,#0b2147,#15488c) }
article small { color:#d1e3fc }
.score { font-size:45px; font-weight:800; letter-spacing:-.04em; margin:14px 0 0; font-variant-numeric:tabular-nums }
.score em { font:400 28px system-ui; color:#92b5ed }
summary { margin-top:20px; padding:14px 0 0; border-top:1px solid #ffffff4d }
table { margin-top:10px; width:100%; text-align:center; font-size:14px; font-variant-numeric:tabular-nums }
section { background:white; margin:16px 0 }
label { display:block; line-height:44px }
input { accent-color:#1856bd; width:18px; height:18px; margin:0 8px 0 0; vertical-align:middle }
a { display:block; border-radius:12px; padding:15px; color:white; text-align:center; text-decoration:none; font-weight:700; background:#1856bd }
strong { display:block; margin:4px 0 }
aside { color:#08744d; font-weight:700; margin-bottom:12px }`

const score = `<article>
  <div class="pair"><small>12월 25일</small><small>경기 종료</small></div>
  <div class="pair score"><span>70</span><em>–</em><span>66</span></div>
  <div class="pair"><b>삼성생명</b><b>신한은행</b></div>
  <details><summary id="quarters">쿼터별 점수</summary>
  <table><tr><th>팀</th><th>1Q</th><th>2Q</th><th>3Q</th><th>4Q</th></tr>
  <tr><td>삼성생명</td><td>23</td><td>25</td><td>7</td><td>15</td></tr>
  <tr><td>신한은행</td><td>25</td><td>14</td><td>14</td><td>13</td></tr></table></details>
</article>`

const draft = body => `<!doctype html><html lang="ko"><head>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>${style}</style></head>
<body><nav>WKBL <small>여자프로농구 · 기록실</small></nav>${body}</body></html>`

export const pages = [
  draft(`<h1>경기 결과</h1>${score}<section><strong>공유할 내용</strong>
    <label><input type="checkbox" id="include">쿼터별 점수 포함</label></section>
    <a href="https://outside.invalid/copy">경기 정보 복사</a>`),
  draft(`<h1>공유할 경기 정보</h1>${score}<section><aside>경기 정보를 복사했어요</aside>
    <strong>삼성생명 70 – 66 신한은행</strong>
    <small>1Q 23–25 · 2Q 25–14 · 3Q 7–14 · 4Q 15–13</small></section>
    <a href="https://outside.invalid/back">경기 기록으로 돌아가기</a>`),
]

export async function checkDesignFlow({ page, origin, size, capture }) {
  const installation = 'studio', design = 'basketball', frame = '390'
  const files = new Map()
  const drafts = []
  await page.setViewportSize({ width: 390, height: 844 })
  for (const body of pages) {
    await page.setContent(body)
    const image = await page.screenshot({ scale: 'css' })
    const picture = await sha256(image)
    const shot = { frame, width: 390, height: 844, picture, glance: picture }
    const bytes = Buffer.from(body.replace('</body>', `<script>parent.document.body.dataset.unsealed = 'yes'</script>
      <img src="https://outside.invalid/image" hidden></body>`))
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
    await route.fulfill({ status: response.status, json: await response.json() })
  })
  const url = origin + '/dashboard/#' + designDraftLink(installation, design, 1)
  await page.goto(url)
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
  await hit('쿼터별 점수 포함')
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
  await hit('이전 단계')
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
  assert.equal(await page.locator('body').getAttribute('data-unsealed'), null)
  assert.equal(await board.locator('iframe').getAttribute('sandbox'), 'allow-same-origin')
  assert.equal(page.url(), url)
  assert.equal(await board.evaluate(b => b.scrollWidth > b.clientWidth), false)
  assert.equal(studio.calls.filter(action => action.kind === 'save_flow').length, 1)
}
