// Exercise the built editor in a fresh gallery context. All account and
// patch writes in this scenario end here, without a runtime or a real store.
import assert from 'node:assert/strict'
import { parse as parseToml } from 'smol-toml'
import { inJack, outJack, splitOutJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { resizeDashboard } from './theme-inspection.mjs'

const runtime = 'a'.repeat(64) + '.example'
const id = 'review'
const cable = (name, event, keeper) => ({
  id: name, fromJack: outJack('domain:tasks', event), toJack: inJack('keeper:' + keeper, 'inbox'),
  wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null, fromJackProduced: true,
  judge: null, review: null, lastSubjectKey: null, lastFiredAt: null, passage: null,
})
const first = cable('cable-1', 'task_submitted', 'dawn')
const second = cable('cable-2', 'task_done', 'mist')
const extra = cable('cable-3', 'task_started', 'moon')
const weekly = '금요일에는 주간 요약도 필요해요.'
function documentFor(cables) {
  const base = createEmptyPatch(id)
  return {
    ...base, cables, toml: renderPatchToml({ ...base, cables }), layout: null, selfRunningLoop: null,
    outsideText: [], mounted: [], bays: [], judges: [], revision: 'b'.repeat(64),
    authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
  }
}

async function fixtures(page, origin) {
  const requests = []
  const reviews = []
  const saves = []
  const question = '제출한 작업을 어느 Keeper가 검토할까요?'
  const initial = documentFor([first])
  const replaced = documentFor([{ ...second, id: first.id }])
  const revised = documentFor([first, second])
  const more = documentFor([first, second, extra])
  const proposal = (patch, explanation, step, links) => ({
    kind: 'proposed', toml: patch.toml, added: patch.cables.map(c => c.id),
    removed: [], note: null, activation_blocked: null, explanation, since_previous: step,
    examples: patch.cables.map(c => ({ from: c.fromJack, context: 'task' })), evidence: { links },
  })
  const finalLinks = [
    { id: first.id, previous_id: first.id },
    { id: second.id, sources: ['3.1'] },
    // A valid citation is not proof. This unrequested third route cites the same line.
    { id: extra.id, sources: ['3.1'] },
  ]
  const replies = [
    { kind: 'reply', message: question },
    proposal(initial, '제출하면 dawn에게 보냅니다. 본인이 제출한 경우는 제외합니다.', null,
      [{ id: first.id, sources: ['1.1', '2.1'] }]),
    // Dropping a provisional connection is invisible in the net diff of an empty rack.
    proposal(replaced, '완료되면 mist에게 알립니다.', { added: [first.id], removed: [first.id] },
      [{ id: first.id, sources: ['3.1'] }]),
    proposal(more, '일치하지 않는 응답', { added: ['unknown'], removed: [] }, finalLinks),
    proposal(more, '제출 검토를 유지하고 완료 알림과 시작 알림을 추가했습니다.',
      { added: [second.id, extra.id], removed: [] }, finalLinks),
    { kind: 'restored', message: '제출 검토와 두 알림을 모두 거두었습니다.' },
    { kind: 'reply', message: '새 알림을 받을 사람을 골라 주세요.' },
  ]
  const local = path => url => url.origin === origin && url.pathname === path
  await page.route(local('/api/v1/auth/patch-plans/runtimes'), route =>
    route.fulfill({ json: { runtimes: [{ runtime_id: runtime, availability: 'available', model: '개인 모델' }] } }))
  await page.route(local('/api/v1/auth/patch-plans'), route => {
    const body = route.request().postDataJSON()
    requests.push(body)
    const reply = replies.shift()
    if (reply?.evidence) {
      const turns = [...(body.follow_up?.history ?? []).map(row => row.request), body.plan]
      reply.evidence.lines = turns.flatMap((text, turn) => text.split('\n').map((line, i) => ({
        id: `${turn + 1}.${i + 1}`, text: line,
      }))).filter(line => line.text.trim())
    }
    return reply ? route.fulfill({ json: reply }) : route.abort()
  })
  await page.route(local('/api/v1/auth/patch-plans/review'), route => {
    const body = route.request().postDataJSON()
    reviews.push(body)
    if (body.selection_toml !== revised.toml) return route.abort()
    const effects = body.sample?.from === second.fromJack ? [{ kind: 'wake', cables: [second.id] }] : []
    return route.fulfill({ json: {
      kind: 'checked', toml: revised.toml, added: [first.id, second.id], removed: [],
      activation_blocked: null, sample: body.sample ? { ...body.sample, effects } : null,
    } })
  })
  await page.route(local('/graphql'), async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    if (op === 'PatchbayRelayDraftQuery') {
      const patch = [initial, replaced, revised, more].find(doc => doc.toml === vars.toml && doc.id === vars.patchId)
      if (!patch) return route.abort()
      return route.fulfill({ json: { data: { patchbayDraft: { __typename: 'PatchbayDraftView', patch } } } })
    }
    if (op === 'PatchbayRelaySavePatchMutation') {
      saves.push(vars)
      return route.fulfill({ json: { data: { savePatch: { __typename: 'SavePatchSuccess', patch: revised } } } })
    }
    if (op === 'PatchbayRelayQuery' && saves.length) {
      const response = await route.fetch()
      const json = await response.json()
      json.data.patchbay.patches = [revised]
      return route.fulfill({ response, json })
    }
    return route.fallback()
  })
  return { requests, reviews, saves, question, initial, revised }
}

// A long identifier must be readable in both the open disclosure and the
// history. Count text lines inside the scrollport, excluding either scrollbar.
function planTextInView(element) {
  const body = element.closest('.pb-plan-body')
  const pane = body.getBoundingClientRect()
  const left = pane.left + body.clientLeft
  const top = pane.top + body.clientTop
  const range = document.createRange()
  range.selectNodeContents(element)
  const lines = Array.from(range.getClientRects())
  const inside = lines.length > 0 && body.scrollLeft === 0 && lines.every(line =>
    line.left >= left && line.right <= left + body.clientWidth &&
    line.top >= top && line.bottom <= top + body.clientHeight)
  return inside && {
    lines: lines.length, top: body.scrollTop,
    below: top + body.clientHeight - Math.max(...lines.map(line => line.bottom)),
  }
}

async function measure(page, action, name, capture) {
  await action.waitFor()
  await page.evaluate(() => document.fonts.ready)
  const result = await action.evaluate(button => {
    const body = button.closest('.pb-plan-sheet, .pb-header, .pb-draft-bar')
    const content = body.querySelector('.pb-plan-body')
    const history = content?.querySelector('.pb-plan-history')
    const r = button.getBoundingClientRect()
    const b = body.getBoundingClientRect()
    const reachable = node => {
      const rect = node.getBoundingClientRect()
      return rect.top >= 0 && rect.bottom <= innerHeight &&
        node.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
    }
    const touch = document.querySelector('.ap-shell').dataset.mobile === 'true'
    const fields = Array.from(body.querySelectorAll('.pb-plan-trial select'))
    const ports = Array.from(body.querySelectorAll('.pb-plan-diff code span')).filter(port => port.getClientRects().length)
    const wrapped = ports.filter(port => {
      const range = document.createRange()
      range.selectNodeContents(port)
      return new Set(Array.from(range.getClientRects(), rect => rect.top)).size > 1
    })
    // Check the rendered text against the scrollport, excluding any
    // vertical scrollbar. A cut-off line can fit the outer sheet.
    const historyFits = () => {
      const left = content.getBoundingClientRect().left + content.clientLeft
      const right = left + content.clientWidth
      const text = document.createTreeWalker(history, NodeFilter.SHOW_TEXT)
      const range = document.createRange()
      while (text.nextNode()) {
        range.selectNodeContents(text.currentNode)
        if (Array.from(range.getClientRects()).some(rect => rect.width && (rect.left < left || rect.right > right))) return false
      }
      return content.scrollLeft === 0
    }
    return {
      width: innerWidth, height: innerHeight, panel: body.clientWidth,
      overflow: body.scrollWidth - body.clientWidth, inside: b.left >= 0 && b.right <= innerWidth,
      reachable: reachable(button), actionHeight: r.height,
      touchTarget: touch ? parseFloat(getComputedStyle(button).getPropertyValue('--mobile-touch-target-min')) : null,
      ...(content && {
        contentWidth: content.clientWidth,
        flowWidth: content.querySelector('.pb-plan-flow').offsetWidth,
        gutter: content.offsetWidth - content.clientWidth,
        contentOverflow: content.scrollWidth - content.clientWidth,
        contentScroll: content.scrollHeight - content.clientHeight,
        ...(history && { historyFits: historyFits() }),
        addresses: ports.length, wrappedAddresses: wrapped.length,
        ...(fields.length && {
          scrollTop: content.scrollTop, fields: fields.map(field => {
            const { top, height, bottom } = field.getBoundingClientRect()
            const area = content.getBoundingClientRect()
            return { height, visible: top >= area.top && bottom <= area.bottom && reachable(field) }
          }),
        }),
        close: reachable(body.querySelector('header button')),
        controls: Array.from(body.querySelectorAll('footer button')).every(reachable),
      }),
    }
  })
  console.info('Patch plan', name, JSON.stringify(result))
  await capture(page, name)
  assert.equal(result.overflow, 0)
  assert.ok(result.inside && result.reachable)
  if ('contentOverflow' in result) {
    assert.equal(result.contentOverflow, 0)
    assert(result.flowWidth <= result.contentWidth, 'Keep the proposal clear of the scrollbar')
    if ('historyFits' in result) assert(result.historyFits, 'Read every history line without scrolling sideways')
    assert.ok(result.close && result.controls)
  }
  if (result.touchTarget !== null) assert.ok(result.actionHeight >= result.touchTarget)
  if (result.fields) {
    assert.equal(result.scrollTop, 0)
    for (const field of result.fields) {
      assert.ok(field.visible)
      if (result.touchTarget !== null) assert.ok(field.height >= result.touchTarget)
    }
  }
}

export async function checkPatchPlan({ page, origin, mobile, capture }) {
  const { requests, reviews, saves, question, initial, revised } = await fixtures(page, origin)
  const name = mobile ? 'phone-plan-' : 'desktop-plan-'
  const shot = (stage, action) => measure(page, action, name + stage, capture)
  const open = page.getByTestId('pb-plan-open')
  await page.getByTestId('lanes-view-patchbay').click()
  await measure(page, open, name + 'entry', capture)
  if (mobile) await resizeDashboard(page, { width: 320, height: 720 })
  await open.click()
  const sheet = page.getByRole('dialog', { name: 'AI로 연결' })
  const button = label => sheet.getByRole('button', { name: label, exact: true })
  const plan = sheet.getByLabel('작업 계획서')
  const account = sheet.getByLabel('내 런타임')
  const submit = button('연결 제안받기')
  const written = '작업을 제출할 때 검토를 요청해 주세요.\n' + weekly
  await sheet.getByLabel('새 패치 ID').fill(id)
  const [chooser] = await Promise.all([page.waitForEvent('filechooser'), button('텍스트 파일 추가').click()])
  await chooser.setFiles({ name: 'plan.md', mimeType: 'text/markdown', buffer: Buffer.from(written) })
  await account.selectOption(runtime)
  assert.equal(await plan.inputValue(), written)
  await page.keyboard.press('Escape')
  await sheet.waitFor({ state: 'detached' })
  await open.click()
  assert.equal(await plan.inputValue(), written)
  assert.equal(await account.inputValue(), '')
  assert(await submit.isDisabled())
  assert.equal(requests.length, 0)
  await account.selectOption(runtime)
  await shot('request', submit)
  const details = sheet.locator('details.pb-plan-note')
  const reveal = details.locator('summary')
  if (mobile) await reveal.tap()
  else await reveal.click()
  const fullId = details.locator('code')
  await fullId.waitFor()
  // The disclosure must reveal its own last line. A test-driven scroll
  // would mask a summary pinned immediately above the footer.
  const expanded = await fullId.elementHandle()
  try {
    const shown = await page.waitForFunction(planTextInView, expanded)
    await shown.dispose()
  } finally {
    await expanded.dispose()
  }
  assert.equal(await fullId.textContent(), runtime)
  await shot('runtime', submit)
  const title = await reveal.evaluate(planTextInView)
  const identifier = await fullId.evaluate(planTextInView)
  console.info('Plan disclosure', name, JSON.stringify({ title, identifier }))
  assert(title, 'Keep the summary in reach when the identifier opens')
  assert(identifier, 'Show the full runtime ID when expanded')
  await reveal.click()
  await fullId.waitFor({ state: 'hidden' })
  assert.equal(await account.inputValue(), runtime)
  await submit.click()
  await sheet.getByText(question, { exact: true }).waitFor()
  const answer = sheet.getByLabel('답변 또는 수정 요청')
  const next = button('이어서 요청')
  const apply = button('초안에 반영')
  const recipient = 'dawn에게요. 제출한 사람은 제외해 주세요.'
  await answer.fill(recipient)
  await shot('question', next)
  await next.click()
  const changes = sheet.getByRole('region', { name: '연결 제안' })
  await changes.waitFor()
  assert.deepEqual(requests[1].follow_up, { history: [{ request: written, answer: question }], proposal_toml: null })
  await answer.fill('작업이 완료되면 mist에게도 알려 주세요.')
  assert(await apply.isDisabled())
  await shot('refine', next)
  await next.click()
  const diff = sheet.getByRole('region', { name: '직전 제안과 비교' })
  const compare = sheet.getByRole('button', { name: /이번 수정 보기/ })
  const all = button('전체 변경 검토')
  await diff.locator('[data-change="remove"]').getByText(first.toJack, { exact: false }).waitFor()
  await diff.locator('[data-change="add"]').getByText(second.toJack, { exact: false }).waitFor()
  assert.equal(await apply.count(), 0)
  await shot('difference', all)
  assert.deepEqual(parseToml(requests[2].follow_up.proposal_toml), parseToml(initial.toml))
  await all.click()
  await changes.getByText(second.toJack, { exact: false }).waitFor()
  assert.equal(await changes.locator('[data-change="remove"]').count(), 0)
  await shot('single', compare)
  await compare.click()
  await button('직전 제안 보기').click()
  const latest = button('최신으로 돌아가기')
  await changes.getByText(first.toJack, { exact: false }).waitFor()
  assert.equal(await changes.getByText(second.toJack, { exact: false }).count(), 0)
  await shot('earlier', latest)
  await latest.click()
  await changes.getByText(second.toJack, { exact: false }).waitFor()
  await sheet.getByRole('button', { name: /대화 기록/ }).click()
  const earlier = button('이 제안 보기')
  await earlier.scrollIntoViewIfNeeded()
  await shot('history', earlier)
  assert.equal(await apply.count(), 0)
  const sourceAddress = sheet.locator('.pb-plan-history .pb-plan-diff code > span').first()
  const port = splitOutJack(first.fromJack).port
  const address = await sourceAddress.evaluate((element, name) => {
    const range = document.createRange()
    range.selectNodeContents(element)
    const copied = range.toString()
    const end = element.lastChild
    range.setStart(end, end.length - name.length)
    range.setEnd(end, end.length)
    return { copied, port: range.toString(), lines: new Set(Array.from(range.getClientRects(), r => r.top)).size }
  }, port)
  assert.deepEqual(address, { copied: first.fromJack, port, lines: 1 })
  const historyId = sheet.locator('.pb-plan-history').getByText(runtime, { exact: true })
  await historyId.scrollIntoViewIfNeeded()
  assert(await historyId.evaluate(planTextInView), 'Read the complete runtime ID in history without horizontal scrolling')
  await capture(page, name + 'history-runtime')
  await earlier.click()
  await changes.getByText(first.toJack, { exact: false }).waitFor()
  assert.equal(requests.length, 3)
  const correction = 'dawn의 검토는 유지하고 완료 알림만 mist에게 추가해 주세요.'
  await answer.fill(correction)
  await next.click()
  await sheet.getByRole('alert').waitFor()
  assert.equal(await answer.inputValue(), correction)
  assert(await apply.isDisabled())
  assert(await latest.isVisible())
  const retry = button('다시 요청')
  await shot('retry', retry)
  if (mobile) {
    const normal = page.viewportSize()
    await resizeDashboard(page, { width: 320, height: 568 })
    await answer.click()
    await shot('short', retry)
    await resizeDashboard(page, normal)
  }
  assert.equal(requests.length, 4)
  await retry.click()
  await changes.getByText(second.toJack, { exact: false }).waitFor()
  await changes.getByText(first.toJack, { exact: false }).waitFor()
  assert.equal(await latest.count(), 0)
  assert.equal(requests.length, 5)
  for (const request of requests.slice(3)) {
    assert.equal(request.plan, correction)
    assert.deepEqual(request.follow_up, requests[2].follow_up)
  }
  assert(requests.every(x => x.draft_toml === requests[0].draft_toml
    && x.patch_id === id && x.runtime_id === runtime && x.expected_revision === null))
  await compare.click()
  await diff.getByText(second.toJack, { exact: false }).waitFor()
  assert.equal(await diff.getByText(first.toJack, { exact: false }).count(), 0)
  await shot('addition', all)
  await all.click()
  await shot('review', apply)
  const undo = '제안한 연결을 전부 빼고 원래대로 돌아가 줘.'
  await answer.fill(undo)
  await next.click()
  await changes.waitFor({ state: 'detached' })
  const back = button('직전 제안 보기')
  await back.waitFor()
  assert.equal(await apply.count(), 0)
  assert.equal(saves.length, 0)
  await shot('restored', back)
  await answer.fill('새 알림을 하나 추가하고 싶어요.')
  await next.click()
  await back.waitFor({ state: 'detached' })
  const afterReset = requests.at(-1)
  assert.equal(afterReset.follow_up.proposal_toml, null)
  assert.equal(afterReset.follow_up.history.at(-1).request, undo)
  assert.equal(afterReset.draft_toml, requests[0].draft_toml)
  await sheet.getByRole('button', { name: /대화 기록/ }).click()
  await earlier.last().click()
  await changes.getByText(extra.toJack, { exact: false }).waitFor()
  const openChoices = sheet.getByRole('button', { name: /계획 대조/ })
  await openChoices.click()
  const inspect = button('선택 검사')
  const unwanted = sheet.getByRole('checkbox', { name: /moon/ })
  assert(await unwanted.isChecked())
  await shot('sources', inspect)
  await sheet.getByText(/인용 안 된 원문/).click()
  await sheet.getByText(weekly, { exact: false }).waitFor()
  const reuse = button('수정 요청에 담기')
  await reuse.scrollIntoViewIfNeeded()
  await shot('missing', reuse)
  await reuse.click()
  assert.equal(await answer.inputValue(), weekly)
  assert(await apply.isDisabled())
  assert.equal(requests.at(-1), afterReset)
  await answer.fill('')
  await openChoices.click()
  await unwanted.uncheck()
  assert(!await unwanted.isChecked())
  const prepare = button('사건 시험')
  await shot('selected', prepare)
  await prepare.click()
  const source = sheet.getByLabel('시험할 사건')
  const trial = button('시험하기')
  assert(await trial.isDisabled())
  await source.selectOption(extra.fromJack)
  const fields = sheet.getByRole('region', { name: '가상 사건', exact: true })
  await fields.getByLabel('사건 작성자').waitFor()
  await fields.getByLabel('연결된 Goal').waitFor()
  await shot('event', trial)
  if (mobile) {
    const normal = page.viewportSize()
    await resizeDashboard(page, { width: 320, height: 568 })
    await shot('event-short', trial)
    await resizeDashboard(page, normal)
  }
  assert.equal(reviews.length, 0)
  await trial.click()
  const result = sheet.getByRole('region', { name: '가상 사건 결과' })
  await result.waitFor()
  assert.equal(await result.locator('li').count(), 0)
  assert.equal(saves.length, 0)
  await shot('stopped', apply)
  await button('다른 사건').click()
  assert.equal(await source.inputValue(), extra.fromJack)
  assert.equal(await apply.count(), 0)
  await source.selectOption(second.fromJack)
  await shot('event-next', trial)
  assert.equal(reviews.length, 1)
  await trial.click()
  await result.locator('li').getByText(/mist/).waitFor()
  assert.equal(await result.locator('li').count(), 1)
  assert.equal(await sheet.getByText(extra.toJack, { exact: false }).count(), 0)
  await shot('trial', apply)
  assert.equal(reviews.length, 2)
  for (const [i, review] of reviews.entries()) {
    assert.deepEqual(review, {
      patch_id: id, runtime_id: runtime, draft_toml: requests[0].draft_toml, expected_revision: null,
      selection_toml: revised.toml,
      sample: { from: i === 0 ? extra.fromJack : second.fromJack, actor: null, goal_id: null },
    })
  }
  assert.equal(requests.at(-1), afterReset)
  assert.equal(saves.length, 0)
  console.info('Patch selection tested', name, { checks: reviews.length, kept: revised.cables.length })
  await apply.click()
  await sheet.waitFor({ state: 'detached' })
  const dirty = page.getByTestId('patchbay-unsaved-tag')
  await dirty.waitFor()
  assert.equal(saves.length, 0)
  const save = page.getByTestId('pb-draft-bar').getByTestId('patchbay-save-btn')
  await shot('draft', save)
  if (mobile) await save.click()
  else await save.press('Enter')
  await dirty.waitFor({ state: 'detached' })
  if (!mobile) assert.ok(await page.getByRole('heading', { name: '배선 랙' }).evaluate(el => document.activeElement === el))
  assert.equal(saves.length, 1)
  assert.equal(saves[0].createOnly, true)
  assert.deepEqual(parseToml(saves[0].toml), parseToml(revised.toml))
  console.info('Patch plan reviewed', name, { requests: requests.length, saves: saves.length, enabled: parseToml(saves[0].toml).patch.enabled })
}
