// Exercise the built editor in a fresh gallery context. All account and
// patch writes in this scenario end here, without a runtime or a real store.
import assert from 'node:assert/strict'
import { parse as parseToml } from 'smol-toml'
import { inJack, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'

const runtime = 'a'.repeat(64) + '.example'
const id = 'review'
const cable = (name, event, keeper) => ({
  id: name, fromJack: outJack('domain:tasks', event), toJack: inJack('keeper:' + keeper, 'inbox'),
  wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null, fromJackProduced: true,
  judge: null, review: null, lastSubjectKey: null, lastFiredAt: null, passage: null,
})
const first = cable('cable-1', 'task_submitted', 'dawn')
const second = cable('cable-2', 'task_done', 'mist')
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
  const saves = []
  const question = '제출한 작업을 어느 Keeper가 검토할까요?'
  const initial = documentFor([first])
  const replaced = documentFor([{ ...second, id: first.id }])
  const revised = documentFor([first, second])
  const proposal = (patch, explanation, step) => ({
    kind: 'proposed', toml: patch.toml, added: patch.cables.map(c => c.id),
    removed: [], note: null, activation_blocked: null, explanation, since_previous: step,
  })
  const replies = [
    { kind: 'reply', message: question },
    proposal(initial, '제출하면 dawn에게 보냅니다. 본인이 제출한 경우는 제외합니다.', null),
    // Dropping a provisional connection is invisible in the net diff of an empty rack.
    proposal(replaced, '완료되면 mist에게 알립니다.', { added: [first.id], removed: [first.id] }),
    proposal(revised, '일치하지 않는 응답', { added: ['unknown'], removed: [] }),
    proposal(revised, '검토 요청은 유지하고 완료되면 mist에게도 알립니다.', { added: [second.id], removed: [] }),
  ]
  const local = path => url => url.origin === origin && url.pathname === path
  await page.route(local('/api/v1/auth/patch-plans/runtimes'), route =>
    route.fulfill({ json: { runtimes: [{ runtime_id: runtime, availability: 'available', model: '개인 모델' }] } }))
  await page.route(local('/api/v1/auth/patch-plans'), route => {
    requests.push(route.request().postDataJSON())
    const reply = replies.shift()
    return reply ? route.fulfill({ json: reply }) : route.abort()
  })
  await page.route(local('/graphql'), async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    if (op === 'PatchbayRelayDraftQuery') {
      const patch = [initial, replaced, revised].find(doc => doc.toml === vars.toml && doc.id === vars.patchId)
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
  return { requests, saves, question, initial, revised }
}

async function measure(page, action, name, capture) {
  await action.waitFor()
  await page.evaluate(() => document.fonts.ready)
  const result = await action.evaluate(button => {
    const body = button.closest('.pb-plan-sheet, .pb-header')
    const content = body.querySelector('.pb-plan-body')
    const r = button.getBoundingClientRect()
    const b = body.getBoundingClientRect()
    const reachable = node => {
      const rect = node.getBoundingClientRect()
      return rect.top >= 0 && rect.bottom <= innerHeight &&
        node.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
    }
    const touch = document.querySelector('.ap-shell').dataset.mobile === 'true'
    const ports = Array.from(body.querySelectorAll('.pb-plan-diff code span'))
    const wrapped = ports.filter(port => {
      const range = document.createRange()
      range.selectNodeContents(port)
      return new Set(Array.from(range.getClientRects(), rect => rect.top)).size > 1
    })
    return {
      width: innerWidth, height: innerHeight, panel: body.clientWidth,
      overflow: body.scrollWidth - body.clientWidth, inside: b.left >= 0 && b.right <= innerWidth,
      reachable: reachable(button), actionHeight: r.height,
      touchTarget: touch ? parseFloat(getComputedStyle(button).getPropertyValue('--mobile-touch-target-min')) : null,
      ...(content && {
        contentOverflow: content.scrollWidth - content.clientWidth,
        contentScroll: content.scrollHeight - content.clientHeight,
        addresses: ports.length, wrappedAddresses: wrapped.length,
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
    assert.ok(result.close && result.controls)
  }
  if (result.touchTarget !== null) assert.ok(result.actionHeight >= result.touchTarget)
}

export async function checkPatchPlan({ page, origin, mobile, capture }) {
  const { requests, saves, question, initial, revised } = await fixtures(page, origin)
  const name = mobile ? 'phone-plan-' : 'desktop-plan-'
  const shot = (stage, action) => measure(page, action, name + stage, capture)
  const open = page.getByTestId('pb-plan-open')
  await page.getByTestId('lanes-view-patchbay').click()
  await measure(page, open, name + 'entry', capture)
  if (mobile) await page.setViewportSize({ width: 320, height: 720 })
  await open.click()
  const sheet = page.getByRole('dialog', { name: 'AI로 연결' })
  const button = label => sheet.getByRole('button', { name: label, exact: true })
  const plan = sheet.getByLabel('작업 계획서')
  const account = sheet.getByLabel('내 런타임')
  const submit = button('연결 제안받기')
  const written = '작업을 제출할 때 검토를 요청해 주세요.'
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
    await page.setViewportSize({ width: 320, height: 568 })
    await answer.click()
    await shot('short', retry)
    await page.setViewportSize(normal)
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
  assert.equal(requests.length, 5)
  await apply.click()
  await sheet.waitFor({ state: 'detached' })
  const dirty = page.getByTestId('patchbay-unsaved-tag')
  await dirty.waitFor()
  assert.equal(saves.length, 0)
  const save = page.getByTestId('patchbay-save-btn')
  await save.scrollIntoViewIfNeeded()
  await shot('draft', save)
  await save.click()
  await dirty.waitFor({ state: 'detached' })
  assert.equal(saves.length, 1)
  assert.equal(saves[0].createOnly, true)
  assert.deepEqual(parseToml(saves[0].toml), parseToml(revised.toml))
  console.info('Patch plan reviewed', name, { requests: requests.length, saves: saves.length, enabled: parseToml(saves[0].toml).patch.enabled })
}
