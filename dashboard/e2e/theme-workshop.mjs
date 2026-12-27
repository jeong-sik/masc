// A real installation in the gallery's local rack. No production endpoint accepts a request here.
import assert from 'node:assert/strict'
import { ROUTE, entityPath } from '../src/routes/paths.ts'
import {
  controls, coverage, instance, options, progress, run, schema,
} from '../src/workspaces/runtime/addon-workshop.test-fixture.ts'

const suggestion = '화살표로 첫 그림에서 바람이 불어오는 방향을 보여 주세요.'
const stuck = '바람이 어느 쪽에서 시작하는지 모르겠어요.'
const reader = {
  role: 'reader', session: 'sample-reading', state: 'recorded', keeper: null, model: null,
  reading: { slot: '처음 보는 사람', frames: [], answers: [{ plate: 1, answer: '공기가 날개를 따라 움직여요.', stuck }] },
}
const workshop = { ...progress, detail: '날개를 접기 전과 후의 공기 흐름을 그렸습니다.', journal: { ...progress.journal, suggested: true } }

const patch = 'studio-review'
const deadline = Date.UTC(2030, 11, 7, 16, 30) / 1000
const retry = deadline + 7200
const request = 'gallery-illustration'
const waiting = {
  ...run, subject_id: 'r2',
  fields: { run: 'r2', topic: '씨앗은 어떻게 바람을 타고 날까요?', dry: false, publication: null,
    workshop: { schema: progress.schema, step: 'review', kind: 'waiting', headline: '그림 판독 결과를 기다려요',
      detail: '첫 독자의 답을 기다려요.', host_request: { request_id: request, deadline },
      delivery: { ...progress.delivery, review: 'pending', upload: 'pending' } } },
}

export function workshopConnections(id) {
  return id === instance.instance_id ? [
    { kind: 'input', effect: 'provided', name: 'question', detail: '그림으로 설명할 질문' },
    { kind: 'output', effect: 'provided', name: 'draft', detail: '첫 그림과 설명' },
    { kind: 'action', effect: 'provided', name: 'revise', detail: '수정 요청' },
    { kind: 'patch', effect: 'dependent', name: patch, detail: '초안을 검토 담당자에게 전달합니다.' },
    { kind: 'consumer', effect: 'dependent', name: 'studio-editor', detail: '구독 · draft' },
    { kind: 'storage', effect: 'retained', name: 'journal', detail: '검토 기록' },
  ] : null
}

export function workshopRack() {
  const worker = {
    ...instance, rows_count: 3,
    host_requests: { waiting: [{ request_id: request, reason: { reason: 'every_slot_held', until: retry } }] },
    configuration: { id: instance.instance_id, revision: 'sample' }, action_schema: schema, binding: { sources: [] }, visibility: { kind: 'shared' },
    package: {
      outputs: {}, exported_tools: [], contributions: ['observe', 'act'],
      refresh_policy: 'every_hint', model_access: 'disabled',
    },
  }
  const rows = [options, waiting, { ...run, fields: { ...run.fields, workshop } }].map(row => ({
    ...row, id: row.subject_id ?? row.lane_id, observed_at: Date.now() / 1000,
  }))
  return { worker, rows, coverage }
}

export function readJournal(body) {
  const { tool, arguments: args } = body.arguments ?? {}
  if (body.instance_id !== instance.instance_id || body.expected_incarnation !== instance.incarnation ||
      tool !== 'workshop_journal_v1' || args?.operation !== 'inspect' ||
      args.run !== run.subject_id || args.expected_seq !== controls.sequence) return null
  return Response.json({ status: 'confirmed', result: {
    ...progress.journal, run: args.run, attempts: [{ attempt: 1, suggestion, rounds: [], sessions: [reader] }],
  } })
}

async function checkEditor(control, size, field) {
  await control.scrollIntoViewIfNeeded()
  const geometry = await control.evaluate(input => {
    const pane = input.closest('.md-detail')
    if (!pane) throw new Error('Expected an editor in the detail pane')
    const box = input.getBoundingClientRect()
    const bounds = pane.getBoundingClientRect()
    // Computed widths can be nonzero even for style:none. Log the visible
    // borders for the gallery alongside the actual interaction checks.
    const frames = []
    const painted = (style, edge) => !['none', 'hidden'].includes(style[edge + 'Style'])
      && parseFloat(style[edge + 'Width']) > 0 && style[edge + 'Color'] !== 'rgba(0, 0, 0, 0)'
    for (let node = input; node; node = node.parentElement) {
      const style = getComputedStyle(node)
      if (painted(style, 'outline') || ['Top', 'Right', 'Bottom', 'Left'].every(side => painted(style, 'border' + side))) {
        frames.push(node.classList[0] || node.localName)
      }
      if (node === pane) break
    }
    return {
      frames, focused: input === document.activeElement,
      reachable: document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2) === input,
      contained: box.left >= bounds.left && box.right <= bounds.right,
      editorWidth: Math.round(box.width), paneWidth: Math.round(bounds.width),
    }
  })
  console.info('workshop geometry', size, field, JSON.stringify(geometry))
  assert(geometry.focused && geometry.contained && geometry.reachable, 'The active editor must be reachable inside its pane')
}

async function checkConnections(page, size, impact, fixtures) {
  const link = impact.getByRole('link', { name: patch })
  await link.waitFor()
  await link.evaluate(async el => {
    await document.fonts.ready
    el.scrollIntoView({ block: 'center', behavior: 'instant' })
    el.focus({ preventScroll: true })
  })
  const layout = () => impact.evaluate(panel => {
    const link = panel.querySelector('a')
    if (!link || link !== document.activeElement) throw new Error('Lost the focused patch on refresh')
    const box = link.getBoundingClientRect()
    const scroll = []
    for (let node = panel; node; node = node.parentElement) {
      if (node.scrollTop) scroll.push(node.scrollTop)
    }
    return { x: box.x, y: box.y, height: panel.getBoundingClientRect().height, scroll }
  })
  const before = await layout()
  const path = '/api/v1/lane-addons/impact?installation_id=' + encodeURIComponent(instance.instance_id)
  const url = new URL(path, page.url()).href
  for (const change of [{ dataset: 'patchbay' }, { dataset: 'dashboard_observation', topic: 'scheduled_automation' }]) {
    // Hold the HTTP reply across a paint so a list removed only while busy
    // cannot pass by returning to its original position before measurement.
    const release = fixtures.hold(path)
    let pending
    try {
      const reading = page.waitForRequest(request => request.url() === url)
      fixtures.notifyDataset(change)
      await reading
      await impact.locator('button[aria-busy="true"]').waitFor()
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
      pending = await layout()
      assert.deepEqual(pending, before, 'The patch must stay in place during an automatic refresh')
    } finally {
      release()
    }
    await impact.locator('button[aria-busy="false"]').waitFor()
    const settled = await layout()
    console.info('workshop connections', size, change.topic ?? change.dataset, JSON.stringify({ before, pending, settled }))
    assert.deepEqual(settled, before, 'An unchanged reply must preserve scroll and patch focus')
  }
}

export async function checkWorkshop({ page, size, capture, fixtures }) {
  const writes = []
  const observe = request => {
    if (request.method() === 'POST' && new URL(request.url()).pathname === '/api/v1/lane-addons/actions') {
      writes.push(request.url())
    }
  }
  page.on('request', observe)
  try {
    await page.evaluate(path => { location.hash = path }, entityPath(ROUTE.lanesAddons, instance.instance_id))
    const panel = page.getByTestId('addon-workshop')
    const question = panel.getByLabel('그림 질문')
    await question.fill('새가 날개를 접으면 공기는 어떻게 흐를까요?')
    await checkEditor(question, size, 'question')
    await panel.getByRole('button', { name: '기획안 먼저 보기' }).click()
    const impact = page.getByTestId('addon-impact')
    const logs = page.getByTestId('addon-installation-logs')
    // A collapsed disclosure can retain layout boxes. Its nested summary
    // and refresh button must stay out of keyboard navigation.
    const settings = page.locator('details.la-fold').filter({ has: impact }).filter({ has: logs })
    await settings.locator(':scope > summary').waitFor()
    assert.equal(await settings.evaluate(fold => fold.open), false, 'Start with the installation details collapsed')
    const details = [logs.locator(':scope > summary'), impact.locator('button').first()]
    for (const control of details) {
      assert.equal(await control.evaluate(el => {
        el.focus({ preventScroll: true })
        return document.activeElement === el
      }), false, 'A collapsed installation control received focus')
    }
    await capture(page, size + '-workshop-question')
    await panel.getByText(/독자·설명 목표/).click()
    await panel.getByLabel(/표현 예시로 시작/).selectOption('bird')
    const audience = panel.getByLabel(/누가 읽을까요/)
    await audience.fill('처음 관찰하는 사람')
    await panel.getByRole('button', { name: /의뢰 내용 확인/ }).click()
    const confirmation = panel.getByRole('region', { name: '의뢰 확인' })
    await confirmation.getByText('처음 관찰하는 사람').waitFor()
    const consent = confirmation.getByRole('button', { name: /동의하고 의뢰/ })
    await consent.scrollIntoViewIfNeeded()
    assert(await consent.isEnabled())
    await capture(page, size + '-workshop-confirm')
    await confirmation.getByRole('button', { name: '돌아가서 수정' }).click()
    assert.equal(await audience.inputValue(), '처음 관찰하는 사람')
    await panel.getByRole('button', { name: /진행 상황/ }).click()
    const hold = panel.locator('.lw-host-wait[data-risk]')
    await hold.scrollIntoViewIfNeeded()
    const queue = page.locator('.la-host-status')
    assert(!await queue.isVisible(), 'The same wait appears above the question editor')
    const times = await hold.locator('time').evaluateAll(nodes => nodes.map(node => node.dateTime))
    assert.deepEqual(times, [retry, deadline].map(t => new Date(t * 1000).toISOString()))
    assert.equal(await hold.getByRole('link').getAttribute('href'), '#' + ROUTE.models)
    assert(await panel.evaluate(el => el.scrollWidth <= el.clientWidth + 1), 'Waiting details exceed the workshop')
    console.info('workshop reader delay', size, times)
    await capture(page, size + '-workshop-wait')
    await panel.locator('.lw-recent > details > summary').click()
    await panel.locator('.lw-run-summary').click()
    await panel.locator('.lw-journal summary').click()
    const useSuggestion = panel.getByRole('button', { name: '제안으로 수정 요청 쓰기' })
    const form = panel.getByRole('region', { name: '수정 요청' })
    const editor = form.getByRole('textbox')
    const focused = locator => locator.evaluate(el => document.activeElement === el)
    await useSuggestion.click()
    assert(await focused(editor))
    assert.equal(await editor.inputValue(), suggestion)
    await form.getByRole('button', { name: '취소' }).click()
    assert(await focused(panel.getByRole('button', { name: '수정 요청', exact: true })))
    await useSuggestion.click()
    const note = '첫 장면에 바람 방향을 표시해 주세요.'
    await editor.fill(note)
    await panel.getByRole('button', { name: '작성 중인 요청으로 이동' }).click()
    assert(await focused(editor))
    assert.equal(await editor.inputValue(), note)
    await panel.getByRole('button', { name: '이 지점으로 수정 요청 쓰기' }).click()
    const combined = await editor.inputValue()
    assert(combined.includes(note) && combined.includes(stuck))
    assert(await focused(editor))
    const final = '첫 장면 왼쪽에 화살표를 넣어 바람이 시작되는 곳을 보여 주세요.'
    await editor.fill(final)
    await checkEditor(editor, size, 'revision')
    const revise = form.getByRole('button', { name: '비용·제출 동의하고 수정 요청' })
    assert(await revise.isEnabled())
    await revise.scrollIntoViewIfNeeded()
    assert(await panel.evaluate(el => el.scrollWidth <= el.clientWidth + 1), 'Workshop is wider than its pane')
    await capture(page, size + '-workshop-revision')
    await panel.getByRole('button', { name: /연결과 설정/ }).click()
    await settings.locator(':scope > summary:focus').waitFor()
    assert(await settings.evaluate(fold => fold.open))
    await impact.waitFor()
    await logs.waitFor()
    await queue.waitFor()
    assert.equal(await queue.locator('summary time').getAttribute('datetime'), new Date(retry * 1000).toISOString())
    for (const control of details) {
      await control.focus()
      assert(await focused(control), 'Opening the settings should expose the same controls to the keyboard')
    }
    await checkConnections(page, size, impact, fixtures)
    await capture(page, size + '-workshop-connections')
    assert.equal(await editor.inputValue(), final)
    assert.deepEqual(writes, [], 'Editing must not submit a request')
  } finally {
    page.off('request', observe)
  }
}
