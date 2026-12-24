import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { AddonWorkshop } from './addon-workshop'
import { checkPointer, decodeEvidence, previousVotes } from './addon-workshop-evidence'
import { RUNTIME_RESOLVED_KEY, type RuntimeResolvedPayload } from './types'

const pointer = { schema: 'masc.lane.workshop-checks.v1', revision: 'a'.repeat(64), draft: true, models: true } as const
const instance = { instance_id: 'studio', incarnation: 'active', run_id: 'workspace', addon_id: 'guide', title: 'Guide',
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, revision: 'rev', observation_seq: 1, rows_count: 1 }
const offer = { scope: 'external_review_only', max: 200, title: 'Draw a guide', intro: 'Ask', example: null, otherActions: null }
const finding = {
  id: '3'.repeat(64), step: 'layout', title: 'Label collision', tip: 'Move the pointer', viewport: '1180x900',
  layout: { main: [25, 25, 75, 75], size: [1040, 820], furniture: [[5, 17, 28, 32]], overlap: [31.2, 57.4] },
  actions: ['open · label → key'],
}
const pass = { ...finding, layout: { ...finding.layout, overlap: null }, actions: [] }
const absent = { ...finding, id: '4'.repeat(64), viewport: '390x844', title: 'Missing mobile', layout: null }
const scan = {
  previous: { source: '5'.repeat(64), steps: 3, ok: false, spread: { passed: 23, total: 25 }, faults: 2 },
  current: { source: '6'.repeat(64), steps: 3, ok: true, spread: { passed: 24, total: 24 }, faults: 0 },
  changes: [{ change: 'cleared', before: finding, after: pass }, { change: 'missing', before: absent, after: null }],
}
const reader = { role: 'reader', model: 'one', plate: 'main', width: 390, slot: 'one.slot', verdict: 'accept', note: 'Readable' }
const editor = { ...reader, role: 'editor', model: 'editor', slot: 'editor.slot', note: 'Matches' }
const panel = {
  revision: 'b'.repeat(64), stage: 'page', decision: 'revise', keeper: null, archived: false, retries: 1,
  votes: [reader, { ...reader, width: 1280 }, { ...reader, slot: 'two.slot', model: 'two', verdict: 'partial', note: 'Evidence missing' }],
}
const scheduled = (votes: Array<Pick<typeof reader, 'plate' | 'width' | 'role'> & { model: string | null }>) =>
  votes.map(({ plate, width, model, role }) => ({ plate, width, model, role }))
const requested = [390, 1280].flatMap(width => [{ ...reader, slot: 'historic', model: null, width }, { ...editor, width }])
const solo = { ...panel, revision: 'c'.repeat(64), decision: 'accept', keeper: 'accept', retries: 0,
  votes: requested, required: scheduled(requested) }
const report = { ...pointer, run: 'one', phase: 'history', scan, panels: [solo, panel], panels_unavailable: false, omitted: 0 }
const refresh = vi.fn()
function mount(version: unknown = pointer, active = instance, id = 'one', history?: unknown,
  progress = { step: 'review', kind: 'checking', headline: 'Checking' }, earlierClosed = false) {
  const row = { kind: 'value', lane_id: 'studio/entries', observed_at: 100, subject_id: id,
    fields: { run: id, topic: 'Rope', workshop: { schema: 'masc.lane.workshop.v1', checks: version,
      ...progress, detail: 'Source material' } } }
  const rows = history ? [row, { ...row, observed_at: 90, subject_id: 'older',
    fields: { run: 'older', topic: 'Earlier', workshop: { ...row.fields.workshop, checks: history,
      ...(earlierClosed ? { step: 'result', kind: 'closed' } : {}) } } }] : [row]
  return html`<${AddonWorkshop} instance=${active} epoch=${sessionEpoch.peek()} enabled=${true}
      offer=${offer} rows=${rows} unavailable=${null} showSettings=${vi.fn()} refresh=${refresh} />`
}

const defaultCatalogPayload = {
  runtimes: [
    {
      id: 'agy.neon-high',
      provider: 'Antigravity',
      provider_id: 'agy',
      model: 'gemini-4-neon-high',
      review_model: {
        model_identity: 'gemini-4-neon',
        display_label: 'gemini-4-neon high',
        effective_effort: 'high',
        is_antigravity: true,
        status: 'eligible',
      },
    },
    {
      id: 'agy.neon-low',
      provider: 'Antigravity',
      provider_id: 'agy',
      model: 'gemini-4-neon-low',
      review_model: {
        model_identity: 'gemini-4-neon',
        display_label: 'gemini-4-neon low',
        effective_effort: 'low',
        is_antigravity: true,
        status: 'eligible',
      },
    },
  ],
  reviewModelCatalog: {
    families: [
      {
        model_identity: 'gemini-4-neon',
        variant_model_ids: ['gemini-4-neon-low', 'gemini-4-neon-medium', 'gemini-4-neon-high', 'gemini-4-neon-xhigh'],
      },
    ],
    unspecified_models: ['default', 'auto'],
  },
}

type Reply = (req: RequestInit) => Promise<Response>
let respond: Reply
let respondCatalog: () => Promise<Response>
const fetch = vi.fn(async (url: string, req: RequestInit) =>
  isRuntimeResolvedGqlUrl(url) ? respondCatalog() : respond(req))
const operatorCalls = () => fetch.mock.calls.filter(([url]) => !isRuntimeResolvedGqlUrl(url))
const catalogCalls = () => fetch.mock.calls.filter(([url]) => isRuntimeResolvedGqlUrl(url))
const answer = (result: unknown) => Response.json({ status: 'confirmed', result })
beforeEach(() => {
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  authSession.value = makeSignedInSession()
  respond = async () => answer(report)
  respondCatalog = async () => Response.json(runtimeResolvedGqlBody(defaultCatalogPayload))
  vi.stubGlobal('fetch', fetch)
})
afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})
const show = () => fireEvent.click(screen.getByRole('button', { name: '사전 검사와 모델별 판정' }))

function rounds() {
  const before = [{ ...reader, verdict: 'partial' }, { ...reader, width: 1280 },
    { ...editor, verdict: 'revise' }, { ...editor, width: 1280 }]
  const after = [{ ...editor, width: 1280 }, { ...reader, width: 1280 }, reader, { ...editor, slot: 'another.slot' }]
    .map(row => ({ ...row, comparable: true }))
  const first = { ...panel, votes: before, required: scheduled(before) }
  const next = { ...first, decision: 'accept', votes: after, required: scheduled(after), revision: 'd'.repeat(64), revises: first.revision }
  return { first, next }
}

it('shows the same model and screen across a correction even when replies arrive out of order', async () => {
  const { first, next } = rounds()
  respond = async () => answer({ ...report, panels: [first, next] })
  render(mount())
  show()
  fireEvent.click(await screen.findByRole('button', { name: '모델별 판정' }))
  const reviews = within(screen.getByRole('region', { name: '모델별 판정' }))
  fireEvent.click(reviews.getByRole('button', { name: '판정 변경 2' }))
  expect(reviews.getByText(/수정 → 동의/)).toBeTruthy()
  expect(reviews.getByText(/일부 확인 → 동의/)).toBeTruthy()
  expect(reviews.queryByText(/1280px/)).toBeNull()
  expect(reviews.getByText('최종 판정 미확인')).toBeTruthy()
  fireEvent.change(reviews.getByRole('combobox'), { target: { value: '1' } })
  expect(reviews.queryByRole('button', { name: /판정 변경/ })).toBeNull()
  expect(reviews.getAllByText(/1280px/).length).toBeGreaterThan(0)
})

it('never pairs unlinked, retired, unsigned, unknown or unfinished review targets', () => {
  const { first, next } = rounds()
  const compared = (panels: unknown[]) => {
    const result = decodeEvidence({ ...report, panels }, report.run, pointer)!
    expect(result).toBeTruthy()
    const current = result.panels.find(p => p.revision === next.revision)!
    return previousVotes(current, result.panels)
  }
  expect(compared([first, next]).size).toBe(4)
  for (const comparable of [false, undefined, 1, 'yes']) {
    const votes = next.votes.map(v => ({ ...v, comparable }))
    expect(compared([first, { ...next, votes }]).size).toBe(0)
  }
  for (const history of [
    [first, { ...next, revises: undefined }], [next], [next, first], [first, first, next], [first, next, next],
    [{ ...first, required: [] }, next], [{ ...first, archived: true }, next], [first, { ...next, archived: true }],
    [first, { ...next, revises: 'a'.repeat(64) }], [first, { ...next, revises: next.revision }],
  ]) expect(compared(history).size).toBe(0)
  for (const change of [{ model: null }, { model: 'other', slot: 'other.slot' }, { plate: 'other' }, { width: 800 },
    { verdict: 'pending', slot: null }, { verdict: 'blocked' }]) {
    const votes = first.votes.map((v, i) => i === 0 ? { ...v, ...change } : v)
    const paired = compared([{ ...first, votes, required: scheduled(votes) }, next])
    expect(paired.size).toBe(3)
    expect([...paired.keys()].some(v => v.role === 'reader' && v.width === 390)).toBe(false)
  }
})

it('surfaces the current editorial question separately from failed checks', async () => {
  const before = { ...scan.previous, review_tip: 'Previous brief' }
  const current = { ...scan.current, review_tip: 'Can the reader follow the change without the labels?' }
  respond = async () => answer({ ...report, scan: { ...scan, previous: before, current } })
  render(mount())
  show()
  const area = within(await screen.findByRole('region', { name: '초안 사전 검사' }))
  expect(area.getByText(current.review_tip).closest('details')?.open).toBe(true)
  expect(area.queryByText(before.review_tip)).toBeNull()
  expect(area.getByText('수정 필요 0건')).toBeTruthy()
  const broken = { ...current, review_tip: { text: 'not a hint' } }
  const result = decodeEvidence({ ...report, scan: { ...scan, current: broken } }, report.run, pointer)
  expect(result?.scan?.current).toEqual(scan.current)
})

const moved = { viewport: '1180x900', before: 2, after: 0, total: 3 }
it('keeps a possible reading trade-off visible after all layout rules passed', async () => {
  const clear = { ...scan, previous: { ...scan.previous, ok: true, spread: { total: 25, passed: 25 }, faults: 0 },
    changes: [], movements: [moved, { ...moved, viewport: '1280x900', before: 1 }] }
  respond = async () => answer({ ...report, scan: clear })
  render(mount())
  show()
  const area = within(await screen.findByRole('region', { name: '초안 사전 검사' }))
  const changes = within(area.getByRole('complementary', { name: '보조 그림 위치 변화' }))
  expect(changes.getByText('1180 × 900')).toBeTruthy()
  expect(changes.getByText('2개 → 0개')).toBeTruthy()
  expect(changes.getByText('1개 → 0개')).toBeTruthy()
  expect(area.getAllByText('통과')).toHaveLength(2)
  expect(area.queryByRole('combobox')).toBeNull()
})
it('does not invent a movement from a duplicate size, impossible totals, the same draft or absent observations', () => {
  for (const rows of [[moved, moved], [{ ...moved, viewport: 'mobile' }], [{ ...moved, total: 1 }],
    [{ ...moved, after: -1 }], [{ ...moved, before: 0 }], [{ ...moved, after: '0' }]]) {
    const original = { ...report, scan: { ...scan, movements: rows } }
    const result = decodeEvidence(original, report.run, pointer)
    expect(result?.scan).toEqual(scan)
    expect(result?.panels).toHaveLength(2)
  }
  for (const current of [{ ...scan.current, source: scan.previous.source }, { ...scan.current, spread: null }]) {
    const result = decodeEvidence({ ...report, scan: { ...scan, current, movements: [moved] } }, report.run, pointer)
    expect(result?.scan).toEqual({ ...scan, current })
  }
})

it('announces progress changes without including interactive private records in the live region', async () => {
  const view = render(mount())
  const card = within(screen.getByRole('region', { name: '진행 상황' }))
  const status = card.getByRole('status')
  expect(status.getAttribute('aria-live')).toBe('polite')
  expect(status.getAttribute('aria-atomic')).toBe('true')
  expect(status.textContent).toContain('Checking')
  expect(status.textContent).toContain('검수 중')
  view.rerender(mount(pointer, instance, 'one', undefined, { step: 'make', kind: 'repair', headline: 'Repairing' }))
  expect(card.getByRole('status')).toBe(status)
  expect(status.textContent).toContain('Repairing')
  expect(status.textContent).toContain('제작')
  expect(status.textContent).toContain('수정 중')
  show()
  await screen.findByRole('region', { name: '초안 사전 검사' })
  expect(status.querySelector('button, a, select, details, input')).toBeNull()
  expect(status.textContent).not.toContain('Missing mobile')
})

it('opens a comparison on demand via the private operator, navigates a missing screen and preserves dissent', async () => {
  render(mount())
  expect(fetch).not.toHaveBeenCalled()
  show()
  const area = within(await screen.findByRole('region', { name: '초안 사전 검사' }))
  expect(operatorCalls()).toHaveLength(1)
  expect(catalogCalls()).toHaveLength(1)
  const [url, req] = operatorCalls()[0]!
  expect(new URL(url, location.href).pathname).toBe('/api/v1/lane-addons/operator')
  expect(req).toMatchObject({ method: 'POST', cache: 'no-store' })
  expect(JSON.parse(String(req.body))).toEqual({ mode: 'invoke', instance_id: 'studio', expected_incarnation: 'active',
    arguments: { tool: 'workshop_checks_v1', arguments: { operation: 'inspect', run: 'one', expected_revision: pointer.revision } } })
  expect(area.getByText(/390 × 844 Missing mobile/, { selector: 'strong' })).toBeTruthy()
  expect(area.getByText('재확인 안 됨 1건')).toBeTruthy()
  fireEvent.change(area.getByRole('combobox'), { target: { value: '1' } })
  expect(area.getAllByRole('img')).toHaveLength(2)
  expect(area.getByText('open')).toBeTruthy()
  expect(area.getByText('최대 겹침 31.2 × 57.4 px')).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  const reviews = within(screen.getByRole('region', { name: '모델별 판정' }))
  expect(reviews.getByText('Evidence missing')).toBeTruthy()
  expect(reviews.getAllByText('one', { selector: 'b' })).toHaveLength(1)
  expect(reviews.getAllByText('Readable')).toHaveLength(2)
  expect(reviews.queryByText('승인')).toBeNull()
  const filters = within(reviews.getByRole('group', { name: '판정 필터' }))
  fireEvent.click(filters.getByRole('button', { name: '확인 필요 1' }))
  expect(reviews.queryByText('Readable')).toBeNull()
  expect(reviews.getByText('Evidence missing')).toBeTruthy()
  fireEvent.click(filters.getByRole('button', { name: '전체 3' }))
  expect(reviews.getAllByText('Readable')).toHaveLength(2)
  fireEvent.change(reviews.getByRole('combobox'), { target: { value: '1' } })
  expect(reviews.getByText('승인')).toBeTruthy()
  expect(reviews.getByText('모델명 미기록')).toBeTruthy()
  expect(reviews.getByText('historic')).toBeTruthy()
  expect(operatorCalls()).toHaveLength(1)
  expect(catalogCalls()).toHaveLength(1)
})

it('uses the original control labels and allows repeated findings to be selected separately', async () => {
  const button = { ...finding, actions: ['open · label → key', 'close · top → key', 'next · side → box', 'more · left → top'],
    labels: ['첫 번째 열기', '닫기', '다음', '더 보기'] }
  const repeated = { ...scan, current: { ...scan.current, ok: false, faults: 2 },
    changes: [button, { ...button, title: 'Second observation' }].map(f => ({ before: f, after: f, change: 'repeated' })) }
  respond = async () => answer({ ...report, scan: repeated })
  render(mount())
  show()
  const result = within(await screen.findByRole('region', { name: '초안 사전 검사' }))
  expect(result.getAllByText('첫 번째 열기').length).toBeGreaterThan(0)
  expect(result.getAllByText('더 보기').length).toBeGreaterThan(0)
  expect(result.getAllByText('more · left → top').length).toBeGreaterThan(0)
  fireEvent.change(result.getByRole('combobox'), { target: { value: '1' } })
  expect(result.getByText(/Second observation/, { selector: 'strong' })).toBeTruthy()
  fireEvent.change(result.getByRole('combobox'), { target: { value: '0' } })
  expect(result.queryByText(/Second observation/, { selector: 'strong' })).toBeNull()
})

it('groups faults by button without merging distinct controls with the same caption', async () => {
  const item = { ...finding, actions: ['a · seam → top', 'a · 보조 그림 순서 확인', 'b · edge → box', 'c · left → note'],
    labels: ['열기', '열기', '열기', '접기'] }
  respond = async () => answer({ ...report, scan: { ...scan, previous: { ...scan.previous, faults: 1, spread: null },
    changes: [{ change: 'cleared', before: item, after: pass }] } })
  render(mount())
  show()
  const area = within(await screen.findByRole('region', { name: '초안 사전 검사' }))
  expect(area.getAllByText('열기')).toHaveLength(2)
  expect(area.getByText('지적 2건')).toBeTruthy()
  expect(area.getByText('a')).toBeTruthy()
  expect(area.getByText('b')).toBeTruthy()
  expect(area.getByText('a · 보조 그림 순서 확인')).toBeTruthy()
  expect(area.queryByText('조작 1개 더 보기')).toBeNull()
})

it('keeps checks private when the user, worker, or descriptor is ineligible', () => {
  const view = render(mount(null))
  expect(screen.queryByRole('button', { name: /모델별/ })).toBeNull()
  for (const target of [{ ...pointer, revision: 'bad' }, { ...pointer, schema: 'unknown' }]) {
    view.rerender(mount(target))
    expect(screen.queryByRole('button', { name: /모델별/ })).toBeNull()
  }
  view.rerender(mount(pointer, { ...instance, stopping: true }))
  expect(screen.queryByRole('button', { name: /모델별/ })).toBeNull()
  authSession.value = makeSignedInSession({ role: 'worker' })
  view.rerender(mount())
  expect(screen.queryByRole('button', { name: /모델별/ })).toBeNull()
  expect(fetch).not.toHaveBeenCalled()
})

it('discards a late reply on a new revision and clears the view when the installation changes', async () => {
  let release!: (r: Response) => void
  respond = () => new Promise(resolve => { release = resolve })
  const view = render(mount())
  show()
  await waitFor(() => expect(operatorCalls()).toHaveLength(1))
  const revised = { ...pointer, revision: '7'.repeat(64) }
  respond = async () => answer({ ...report, ...revised, scan: { ...scan, changes: [scan.changes[0]],
    previous: { ...scan.previous, faults: 1, spread: null } } })
  view.rerender(mount(revised))
  await screen.findByText('open')
  await act(async () => { release(answer(report)) })
  expect(screen.queryByText('재확인 안 됨 1건')).toBeNull()
  view.rerender(mount(revised, { ...instance, incarnation: 'new' }))
  expect(screen.queryByText('open')).toBeNull()
  expect(operatorCalls()).toHaveLength(2)
  expect(catalogCalls()).toHaveLength(1)
})

it('never shows old details after closing a disclosure, changing account or switching run', async () => {
  const view = render(mount())
  show()
  await screen.findByRole('region', { name: '초안 사전 검사' })
  show()
  expect(screen.queryByRole('region', { name: '초안 사전 검사' })).toBeNull()
  view.rerender(mount(pointer, instance, 'different'))
  show()
  await screen.findByRole('alert')
  expect(screen.queryByRole('region', { name: '초안 사전 검사' })).toBeNull()
  bumpSessionEpoch()
  view.rerender(mount())
  expect(screen.queryByRole('alert')).toBeNull()
})

it.each(['history', 'row'])('aborts a private read when the enclosing %s closes and waits for explicit reopening', async level => {
  let release!: (r: Response) => void
  respond = () => new Promise(resolve => { release = resolve })
  const renderHistory = (version: typeof pointer) => mount(pointer, instance, 'one', version, undefined, level === 'history')
  const view = render(renderHistory(pointer))
  const history = screen.queryByText(/종료한 작업/, { selector: 'summary' })
  if (level === 'history') fireEvent.click(history!)
  const openRow = async () => {
    const title = await screen.findByText('Earlier')
    fireEvent.click(title.closest('summary')!)
    return within(title.closest('li')!)
  }
  const first = await openRow()
  const toggle = '사전 검사와 모델별 판정'
  fireEvent.click(await first.findByRole('button', { name: toggle }))
  await waitFor(() => expect(operatorCalls()).toHaveLength(1))
  const signal = operatorCalls()[0]![1].signal
  fireEvent.click(level === 'history' ? history! : first.getByText('Earlier').closest('summary')!)
  await waitFor(() => expect(signal?.aborted).toBe(true))
  const next = { ...pointer, revision: 'f'.repeat(64) }
  view.rerender(renderHistory(next))
  await act(async () => { release(answer({ ...report, run: 'older' })) })
  expect(operatorCalls()).toHaveLength(1)
  expect(screen.queryByText('재확인 안 됨 1건')).toBeNull()

  if (level === 'history') fireEvent.click(history!)
  const reopened = await openRow()
  const button = await reopened.findByRole('button', { name: toggle })
  expect(button.getAttribute('aria-expanded')).toBe('false')
  expect(operatorCalls()).toHaveLength(1)
  respond = async () => answer({ ...report, ...next, run: 'older' })
  fireEvent.click(button)
  await reopened.findByRole('region', { name: '초안 사전 검사' })
  expect(operatorCalls()).toHaveLength(2)
  expect(JSON.parse(String(operatorCalls()[1]![1].body)).arguments.arguments).toMatchObject({
    run: 'older', expected_revision: next.revision,
  })
})

it('keeps the chosen scene and review by identity, reading only the new evidence on refresh', async () => {
  const view = render(mount())
  show()
  const draft = await screen.findByRole('region', { name: '초안 사전 검사' })
  fireEvent.change(within(draft).getByRole('combobox'), { target: { value: '1' } })
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  const votes = screen.getByRole('region', { name: '모델별 판정' })
  fireEvent.change(within(votes).getByRole('combobox'), { target: { value: '1' } })
  expect(within(votes).getByText('승인')).toBeTruthy()

  const next = { ...pointer, revision: '7'.repeat(64) }
  const updated = {
    ...report, ...next,
    panels: [{ ...solo, keeper: 'revise' }, panel, { ...panel, revision: '8'.repeat(64) }],
    scan: {
      previous: { ...scan.previous, faults: 3, spread: null },
      current: { ...scan.current, source: '9'.repeat(64) },
      changes: [...scan.changes, { change: 'missing', before: { ...absent, id: 'a'.repeat(64) }, after: null }],
    },
  }
  let release!: (r: Response) => void
  respond = () => new Promise(resolve => { release = resolve })
  view.rerender(mount(next))
  await waitFor(() => expect(operatorCalls()).toHaveLength(2))
  expect(screen.queryByText('승인')).toBeNull()
  expect(screen.queryByRole('region', { name: '모델별 판정' })).toBeNull()
  await act(async () => { release(answer(updated)) })
  const recent = within(await screen.findByRole('region', { name: '모델별 판정' }))
  expect(recent.getByText('수정 요청')).toBeTruthy()
  expect(recent.getByRole('combobox')).toHaveProperty('value', '2')
  fireEvent.click(screen.getByRole('button', { name: '수정 전후' }))
  const scenes = within(screen.getByRole('region', { name: '초안 사전 검사' }))
  expect(scenes.getByText(/Label collision/, { selector: 'strong' })).toBeTruthy()
  expect(scenes.getByRole('combobox')).toHaveProperty('value', '2')

  const last = { ...next, revision: 'd'.repeat(64) }
  respond = async () => answer({ ...report, ...last, panels: [panel], omitted: 2,
    scan: { ...scan, changes: [scan.changes[1]], previous: { ...scan.previous, faults: 1, spread: null } } })
  view.rerender(mount(last))
  await screen.findByText(/Missing mobile/, { selector: 'strong' })
  expect(screen.queryByText(/Label collision/)).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  expect(screen.getByText('Evidence missing')).toBeTruthy()
  expect(screen.queryByText('수정 요청')).toBeNull()

  respond = async () => answer({ ...report, run: 'other' })
  view.rerender(mount(pointer, instance, 'other'))
  show()
  await screen.findByText(/Missing mobile/, { selector: 'strong' })
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  expect(screen.getByText('Evidence missing')).toBeTruthy()
  expect(screen.queryByText('승인')).toBeNull()
})

it('does not reinterpret a stale receipt as an approval or a command to retry the commission', async () => {
  respond = async () => Response.json({ status: 'failed_before_effect', result: { code: 'stale_checks' } })
  render(mount())
  show()
  await screen.findByRole('alert')
  expect(screen.queryByText('승인')).toBeNull()
  respond = async () => answer(report)
  fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
  await screen.findByRole('region', { name: '초안 사전 검사' })
  expect(refresh).toHaveBeenCalledOnce()
  expect(operatorCalls().every(([url]) => url.endsWith('/operator'))).toBe(true)
})

it('discards only malformed optional frame pointers while preserving valid findings and a rejection', () => {
  const valid = 'e'.repeat(64)
  const response = { ...report, panels: [panel], scan: { ...scan,
    previous: { ...scan.previous, frames: 'invalid' },
    current: { ...scan.current, frames: { '390x844': 'missing', '1180x900': valid, malformed: valid } },
  } }
  const result = decodeEvidence(response, report.run, pointer)
  expect(result?.scan?.previous?.frames).toBeUndefined()
  expect(result?.scan?.current.frames).toEqual({ '1180x900': valid })
  expect(result?.scan?.changes).toEqual(scan.changes)
  expect(result?.panels[0]?.decision).toBe('revise')
  expect(response.scan.current.frames['390x844']).toBe('missing')
})

it('validates each target, count, source and vote before exposing a decision', () => {
  expect(checkPointer(pointer)).toEqual(pointer)
  expect(decodeEvidence(report, report.run, pointer)).toBeTruthy()
  for (const bad of [
    { run: 'other' }, { revision: '0'.repeat(64) }, { omitted: -1 }, { phase: 'edit' }, { panels: [] },
    { panels: [{ ...panel, decision: 'accept' }] }, { panels: [{ ...panel, keeper: 'accept' }] },
    { panels: [{ ...panel, votes: [{ ...reader, slot: null }] }] },
    { scan: { ...scan, current: { ...scan.current, faults: 5 } } }, { scan: { ...scan, changes: [] } },
    { scan: { ...scan, current: { ...scan.current, spread: { passed: 21, total: 12 } } } },
    { scan: { ...scan, changes: [{ ...scan.changes[0], before: absent }, scan.changes[1]] } },
    { scan: { ...scan, changes: [{ ...scan.changes[0], before: { ...finding, layout: { ...finding.layout, main: [1,2,3,NaN] } } }, scan.changes[1]] } },
  ]) expect(decodeEvidence({ ...report, ...bad }, report.run, pointer)).toBeNull()
})

it('requires resolved reader and editor responses for every scene before a page approval', () => {
  const objection = { ...reader, verdict: 'partial' }
  const checked = { ...solo, decision: 'cross_check', votes: [objection, editor], required: scheduled([objection, editor]) }
  const decode = (review: unknown) => decodeEvidence({ ...report, panels: [review] }, report.run, pointer)
  for (const keeper of ['accept', 'revise', 'missing', null]) {
    expect(decode({ ...checked, keeper })).toBeTruthy()
  }
  expect(decode({ ...checked, votes: [reader, { ...editor, verdict: 'blocked' }] })).toBeTruthy()
  const extra = [objection, editor, { ...editor, model: 'second', slot: 'other' }]
  expect(decode({ ...checked, votes: extra, required: scheduled(extra) })).toBeTruthy()
  expect(decode({ ...checked, votes: extra })).toBeNull()
  expect(decode({ ...solo, votes: requested.filter(v => v.width === 390) })).toBeNull()
  expect(decode({ ...solo, required: undefined })).toBeNull()
  expect(decode({ ...solo, votes: [...requested].reverse() })).toBeTruthy()
  for (const votes of [
    [], [objection], [objection, { ...editor, width: 1280 }],
    [objection, { ...editor, verdict: 'pending', slot: null }],
    [objection, { ...editor, verdict: 'blocked', slot: null }],
    [objection, editor, { ...reader, width: 1280 }],
    [objection, editor, editor], [reader, editor],
    [objection, { ...reader, model: 'second', slot: 'other' }, editor],
  ]) expect(decode({ ...checked, votes })).toBeNull()
  expect(decode({ ...solo, votes: [reader] })).toBeNull()
  expect(decode({ ...solo, keeper: 'missing' })).toBeNull()
})

it('fetches RuntimeResolvedQuery on a cold cache to reject duplicate same-family effort-variant votes and render server labels', async () => {
  const neonHigh = { ...reader, model: 'gemini-4-neon-high', slot: 'agy.neon-high' }
  const neonLow = { ...reader, model: 'gemini-4-neon-low', slot: 'agy.neon-low' }
  const duplicateVotes = [neonHigh, neonLow, editor]
  const duplicatePanel = {
    ...solo,
    decision: 'accept',
    votes: duplicateVotes,
    required: scheduled(duplicateVotes),
  }
  const modelsOnly = { ...pointer, draft: false, models: true }
  respond = async () => answer({ ...report, ...modelsOnly, scan: null, panels: [duplicatePanel] })
  const view = render(mount(modelsOnly))
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  const alert = await screen.findByRole('alert')
  expect(alert.textContent).toContain('대조하지 못했어요')
  expect(screen.queryByText('승인')).toBeNull()
  expect(catalogCalls()).toHaveLength(1)

  // Valid vote renders server-projected display_label from the same catalog snapshot.
  const validVotes = [neonHigh, editor]
  const validPanel = { ...solo, decision: 'accept', votes: validVotes, required: scheduled(validVotes) }
  const nextPointer = { ...modelsOnly, revision: 'e'.repeat(64) }
  respond = async () => answer({ ...report, ...nextPointer, scan: null, panels: [validPanel] })
  view.rerender(mount(nextPointer))
  const region = within(await screen.findByRole('region', { name: '모델별 판정' }))
  expect(region.getByText('gemini-4-neon high', { selector: 'b' })).toBeTruthy()
  expect(region.queryByText('gemini-4-neon-high', { selector: 'b' })).toBeNull()
  expect(catalogCalls()).toHaveLength(1)
})

it('fails closed when RuntimeResolvedQuery fails or lacks review_model_catalog', async () => {
  const modelsOnly = { ...pointer, draft: false, models: true }
  const validVotes = [{ ...reader, model: 'gemini-4-neon-high', slot: 'agy.neon-high' }, editor]
  const validPanel = { ...solo, decision: 'accept', votes: validVotes, required: scheduled(validVotes) }
  respond = async () => answer({ ...report, ...modelsOnly, scan: null, panels: [validPanel] })

  // 1. Failing RuntimeResolvedQuery must fail closed instead of decoding without identities.
  respondCatalog = async () => new Response('boom', { status: 500 })
  render(mount(modelsOnly))
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  const failedAlert = await screen.findByRole('alert')
  expect(failedAlert.textContent).toContain('불러오지 못했습니다')
  expect(screen.queryByRole('region', { name: '모델별 판정' })).toBeNull()

  // 2. Cached RuntimeResolvedPayload lacking review_model_catalog also fails closed.
  cleanup()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  const withoutCatalog: RuntimeResolvedPayload = {
    generated_at_iso: '2026-12-24T00:00:00Z',
    config_path: 'config/runtime.toml',
    default_route: null,
    spare_lane: null,
    default_runtime: null,
    runtimes: [],
    lanes: [],
    exact_lanes: { state: 'read', lanes: [] },
    assignments: [],
  }
  await resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, async () => ok(withoutCatalog))
  render(mount(modelsOnly))
  fireEvent.click(screen.getByRole('button', { name: '모델별 판정' }))
  const missingAlert = await screen.findByRole('alert')
  expect(missingAlert.textContent).toContain('불러오지 못했습니다')
  expect(screen.queryByRole('region', { name: '모델별 판정' })).toBeNull()
})
