import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { MasterDetail } from '../../components/primitives/master-detail'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { AddonWorkshop, workshopDecisions } from './addon-workshop'
import { matchesQuestion, previewSchema, readReceipt, submissionNote, workshopRuns, type QuestionRequest } from './addon-workshop-model'

const preview = { schema: previewSchema, revision: 'a'.repeat(64) }
const instance = { instance_id: 'studio', incarnation: 'first', run_id: 'server', addon_id: 'guide', title: 'Guide',
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, revision: 'rev', observation_seq: 2, rows_count: 1 }
const offer = { scope: 'external_review_and_submit', max: 200, title: 'Draw a guide', intro: 'Ask', example: null, otherActions: null }
const delivery = { page: true, service: 'enabled', gate: 'passed', review: 'failed', upload: 'uploaded',
  publication: 'unconfirmed', job_url: 'https://example.invalid/jobs/one' }
const page = 'https://example.invalid/public/one'
const progress = { schema: 'masc.lane.workshop.v1', step: 'result', kind: 'closed', headline: 'Uploaded',
  detail: 'Fix the labels', preview, delivery, public_url: page }
const row = { kind: 'value', lane_id: 'studio/runs', observed_at: 100, subject_id: 'one',
  fields: { run: 'one', topic: '기어의 방향은 어떻게 바뀔까?', status: 'review-fail', publication: 'uploaded', dry: false, workshop: progress } }
const activeRow = { ...row, subject_id: 'later', fields: { run: 'later', topic: '회전 방향',
  workshop: { ...progress, step: 'plan', kind: 'checking', headline: '원고 점검', preview: undefined, delivery: {
    ...delivery, page: false, gate: 'pending', review: 'pending', service: 'disabled',
    upload: 'disabled', publication: 'none', job_url: null } } } }
const source = '<!doctype html><html lang="ko"><body><button>축 회전</button></body></html>'
const reply = { ...preview, run: 'one', encoding: 'base64', data: Buffer.from(source).toString('base64'),
  sha256: '92b62c9d11d3a49ca3b3e358ccd7438d1c86e4ee05c46cfae82752b361186475' }
const answer = (result: unknown) => Response.json({ status: 'confirmed', result })
const refresh = vi.fn()
const request = vi.fn(async (_url: string, _req: RequestInit) => answer(reply))
const mount = (rows: readonly unknown[] = [row], worker = instance, scope = offer.scope) => html`
  <${AddonWorkshop} instance=${worker} epoch=${sessionEpoch.peek()} enabled=${true}
      offer=${{ ...offer, scope }} rows=${rows} unavailable=${null} showSettings=${vi.fn()} refresh=${refresh} />`
const show = () => fireEvent.click(screen.getByRole('button', { name: '전체 페이지 미리보기' }))
const close = () => fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: '닫기' }))
const openFrame = () => screen.findByTitle('전체 페이지 미리보기')

beforeEach(() => {
  // The same session keeps receipts across unmounts. Start each scenario with a new one.
  resetAuthStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession()
  vi.stubGlobal('fetch', request)
})
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

it('shows the saved page independently of approval, upload and publication', () => {
  const view = render(mount())
  const card = within(screen.getByRole('region', { name: '진행 상황' }))
  expect(card.getByText('완성본 검수를 통과하지 못했습니다')).toBeTruthy()
  expect(card.getByRole('button', { name: '전체 페이지 미리보기' })).toBeTruthy()
  expect(card.getByRole('link', { name: /서버 작업 기록/ }).getAttribute('href')).toBe(delivery.job_url)
  expect(card.queryByRole('link', { name: /공개 페이지/ })).toBeNull()
  expect(card.getByText('결과 전송 완료')).toBeTruthy()
  expect(card.queryByText('미리보기 전송')).toBeNull()
  expect(card.getByText('미확인')).toBeTruthy()
  view.rerender(mount([activeRow], instance, 'external_review_only'))
  expect(screen.getByText('제작 전')).toBeTruthy()
  expect(screen.getByText('조사·설계 검토 중')).toBeTruthy()
  expect(screen.queryByRole('button', { name: '전체 페이지 미리보기' })).toBeNull()
  expect(screen.getByText(/서버 제출 꺼짐/)).toBeTruthy()
  expect(request).not.toHaveBeenCalled()
})

it('requires a confirmed file receipt to identify an uploaded preview, even with a saved local page', () => {
  const sent = (patch: Record<string, unknown>, fields: Record<string, unknown> = {}) => ({
    ...row, fields: { ...row.fields, ...fields, workshop: { ...progress, delivery: { ...delivery, preview_bytes: 1024, ...patch } } },
  })
  const view = render(mount([sent({})]))
  expect(screen.getByText('미리보기 전송')).toBeTruthy()
  expect(screen.getByText('1,024바이트')).toBeTruthy()
  expect(screen.getByText('완성본 검수를 통과하지 못했습니다')).toBeTruthy()
  expect(screen.queryByRole('link', { name: /공개 페이지/ })).toBeNull()
  const invalid = [undefined, 0, -1, '1024', true, 1.75, Number.MAX_SAFE_INTEGER + 1].map(preview_bytes => sent({ preview_bytes }))
  for (const entry of [...invalid, sent({ page: false }), sent({ job_url: null }), sent({ job_url: 'file:///offline' }),
    sent({ upload: 'unconfirmed' }, { publication: 'unconfirmed' }), sent({}, { dry: true }), sent({}, { dry: undefined })]) {
    view.rerender(mount([entry]))
    expect(screen.queryByText('미리보기 전송')).toBeNull()
    expect(screen.queryByText('1,024바이트')).toBeNull()
  }
  expect(submissionNote('external_review_and_submit')).toContain('검수에서 반려돼도')
  expect(submissionNote('external_review_only')).not.toContain('미리보기 파일')
  expect(request).not.toHaveBeenCalled()
})

it.each([
  ['published', 'not_submitted', 'none'], ['uploaded', 'not_submitted', 'none'],
  ['published', 'uploaded', 'unconfirmed'], ['uploaded', 'pending', 'none'],
  ['unconfirmed', 'not_submitted', 'none'], ['not_submitted', 'unconfirmed', 'unconfirmed'],
])('withholds inconsistent %s versus %s / %s delivery, without losing local work', (publication, upload, visible) => {
  const workshop = { ...progress, delivery: { ...delivery, review: 'passed', upload, publication: visible } }
  const fields = { ...row.fields, status: 'ok', publication, workshop }
  const selected = workshopRuns('studio', [{ ...row, fields }])[0]!
  expect(selected.progress.href).toBeNull()
  expect(selected.progress.delivery).toBeUndefined()
  expect(selected.progress.preview).toBe(preview.revision)
  const ask: QuestionRequest = { instance_id: 'studio', expected_incarnation: 'first', request_id: 'x',
    action: { kind: 'ask', topic: row.fields.topic, confirm: 'external_review_and_submit' } }
  expect(matchesQuestion(selected, ask)).toBe(false)
  expect(readReceipt({ ...ask, incarnation: 'first', state: 'confirmed', result: fields }, ask).state).toBe('unverified')
})

it('checks the server outcome and distinguishes a published URL from a job receipt', () => {
  const ok = { ...delivery, publication: 'published', review: 'passed' }
  const result = { ...row.fields, status: 'ok', publication: 'published', workshop: { ...progress, delivery: ok } }
  const read = (fields: unknown) => workshopRuns('studio', [{ ...row, fields }])[0]!.progress
  expect(read(result).href).toBe(page)
  for (const fields of [
    { ...result, dry: true }, { ...result, status: 'gate-fail' }, { ...result, publication: 'uploaded' },
    { ...result, status: 'future_outcome' },
    { ...result, workshop: { ...progress, delivery: { ...ok, service: 'disabled' } } },
    { ...result, workshop: { ...progress, delivery: { ...ok, job_url: page } } },
    { ...result, workshop: { ...progress, delivery: { ...ok, gate: 'failed' } } },
  ]) expect(read(fields).href).toBeNull()
  for (const job_url of ['https://id:password@example.invalid', 'javascript:invalid', 'file:///local', page]) {
    const info = read({ ...row.fields, workshop: { ...progress, delivery: { ...delivery, job_url } } })
    expect(info.href).toBeNull()
    if (job_url !== page) expect(info.delivery?.job).toBeNull()
  }
  const ask: QuestionRequest = { instance_id: 'studio', expected_incarnation: 'first', request_id: 'x',
    action: { kind: 'ask', topic: row.fields.topic, confirm: 'external_review_only' } }
  const receipt = { ...ask, incarnation: ask.expected_incarnation, state: 'confirmed', result: {
    run: 'one', workshop: { ...progress, kind: 'checking', step: 'review' } } }
  expect(readReceipt(receipt, ask).state).toBe('unverified')
  for (const invalid of [null, { service: 'enabled' }, delivery]) {
    const fields = { ...receipt.result, topic: ask.action.topic, dry: true,
      workshop: { ...receipt.result.workshop, delivery: invalid } }
    const current = workshopRuns('studio', [{ ...row, fields }])[0]!
    expect(current.progress.deliveryUnreadable).toBe(true)
    expect(matchesQuestion(current, ask)).toBe(false)
    expect(readReceipt({ ...receipt, result: fields }, ask).state).toBe('unverified')
  }
})

it('keeps a conflicting submission record visible without claiming nothing left the device', () => {
  const disabled = activeRow.fields.workshop.delivery
  const conflict = { ...activeRow, fields: { ...activeRow.fields, publication: 'uploaded' } }
  const view = render(mount([conflict]))
  expect(screen.queryByText(/전송하지 않습니다/)).toBeNull()
  expect(screen.getByText(/제출 설정과 전송 기록이 다릅니다/)).toBeTruthy()
  expect(screen.getByText('서버 기록과 대조할 작업 번호').closest('details')?.textContent).toContain(activeRow.subject_id)
  expect(screen.getByText('조사·설계 검토 중')).toBeTruthy()
  const closed = { ...row, fields: { ...row.fields,
    workshop: { ...progress, delivery: { ...disabled, page: true } } } }
  view.rerender(mount([closed]))
  expect(screen.getByText('완성본 검수를 통과하지 못했습니다')).toBeTruthy()
  expect(screen.getByText(/제출 설정과 전송 기록이 다릅니다/)).toBeTruthy()
  expect(screen.getByRole('button', { name: '전체 페이지 미리보기' })).toBeTruthy()
  expect(screen.queryByRole('link')).toBeNull()
  expect(screen.queryByLabelText('페이지와 서버 기록')).toBeNull()
  const dry = { ...row, fields: { ...row.fields, dry: true } }
  const [history] = workshopRuns('studio', [dry])
  expect(history?.scope).toBe('conflict')
  expect(history?.progress.delivery).toBeUndefined()
  expect(history?.progress.href).toBeNull()
  expect(request).not.toHaveBeenCalled()
})

it('opens a matched receipt page without requiring controls or a recent row', async () => {
  request.mockImplementationOnce(async (_url, init) => {
    const ask = JSON.parse(String(init.body))
    return Response.json({ ...ask, incarnation: ask.expected_incarnation, state: 'confirmed',
      result: { ...row.fields, stage: 'filed', reused: true } })
  })
  const view = render(mount([]))
  fireEvent.input(screen.getByRole('textbox'), { target: { value: row.fields.topic } })
  fireEvent.click(screen.getByRole('button', { name: /의뢰 내용 확인/ }))
  fireEvent.click(screen.getByRole('button', { name: /동의하고 의뢰/ }))
  fireEvent.click(await screen.findByRole('button', { name: '전체 페이지 미리보기' }))
  await openFrame()
  expect(JSON.parse(String(request.mock.calls[1]![1].body)).arguments.arguments).toEqual(
    { operation: 'read', run: 'one', expected_revision: preview.revision })
  close()
  const local = { ...row.fields, workshop: { ...progress, delivery: { upload: 'unreadable' } } }
  view.rerender(mount([{ ...row, fields: local }]))
  expect(screen.getByText(/업로드·게시 상태를 읽지 못했습니다/)).toBeDefined()
  expect(screen.queryByRole('link')).toBeNull()
  show()
  await openFrame()
  close()
  view.rerender(mount([{ ...row, fields: { ...local, topic: '다른 질문' } }]))
  expect(screen.queryByRole('button', { name: '전체 페이지 미리보기' })).toBeNull()
})

it('keeps the original submission choice separate from the choice for new requests', () => {
  const view = render(mount([activeRow, row]))
  expect(screen.getByText('새 의뢰 · 서버 제출 켜짐')).toBeTruthy()
  expect(screen.getByText(/진행 기록과 결과를 서버에 전송하지 않습니다/)).toBeTruthy()
  expect(screen.getByText(/종료한 작업 1건 · 제작본 1건/)).toBeTruthy()
  view.rerender(mount([row], instance, 'external_review_only'))
  expect(screen.getByRole('link', { name: /서버 작업 기록/ })).toBeTruthy()
  fireEvent.input(screen.getByRole('textbox'), { target: { value: '이것은 어떻게 움직이나요?' } })
  fireEvent.click(screen.getByRole('button', { name: /의뢰 내용 확인/ }))
  expect(screen.getByRole('region', { name: '의뢰 확인' }).textContent).toContain('진행 기록과 결과물이 외부 서비스에 올라가지 않으며')
  expect(request).not.toHaveBeenCalled()
})

it('keeps archived reports visible when private reads are not available', () => {
  const view = render(mount([row], { ...instance, stopping: true }))
  expect(screen.queryByRole('button', { name: '전체 페이지 미리보기' })).toBeNull()
  expect(screen.getByRole('link', { name: /서버 작업 기록/ })).toBeTruthy()
  for (const change of [{ preview: { ...preview, schema: 'other' } }, { preview: { ...preview, revision: 'stale' } },
    { delivery: { ...delivery, page: false } }]) {
    view.rerender(mount([{ ...row, fields: { ...row.fields, workshop: { ...progress, ...change } } }]))
    expect(screen.queryByRole('button', { name: '전체 페이지 미리보기' })).toBeNull()
  }
  expect(request).not.toHaveBeenCalled()
})

it('links only an unambiguous open question from the current installation to the reviewed run', () => {
  const ask = { declaration_id: 'guide', title: 'Guide', ask_id: 'publish-1', asked_at: 1, keeper: null, context: null, questions: [] }
  const old = { kind: 'review', ok: false, steps: 3, failed_steps: 3 }
  const approved = { kind: 'review', ok: true, steps: 0, failed_steps: 0 }
  const waiting = { ...row, fields: { ...row.fields, status: undefined, publication: null,
    workshop: { ...progress, kind: 'waiting', ask_id: ask.ask_id, rounds: [old, approved],
      delivery: { ...delivery, review: 'passed', job_url: null, upload: 'pending', publication: 'none' } } } }
  const runs = workshopRuns('studio', [waiting])
  expect(runs[0]!.progress.rounds?.map(item => [item.ok, item.failed])).toEqual([[false, 3], [true, 0]])
  expect(workshopDecisions('guide', [ask], runs).get(ask.ask_id)?.run.id).toBe('one')
  expect(workshopDecisions('unrelated', [ask], runs).size).toBe(0)
  expect(workshopDecisions('guide', [{ ...ask, ask_id: 'other' }], runs).size).toBe(0)
  expect(workshopDecisions('guide', [ask], [...runs, { ...runs[0]!, id: 'another' }]).size).toBe(0)
  const conflict = { ...waiting, fields: { ...waiting.fields, dry: true } }
  expect(workshopDecisions('guide', [ask], workshopRuns('studio', [conflict])).size).toBe(0)
  const failed = { ...waiting, fields: { ...waiting.fields, workshop: { ...waiting.fields.workshop, delivery } } }
  expect(workshopDecisions('guide', [ask], workshopRuns('studio', [failed])).size).toBe(0)
})

it('requests only the selected view and refuses a reply from another view of the same revision', async () => {
  const entry = { ...row, fields: { ...row.fields, workshop: { ...progress, preview: { ...preview, view_count: 2 } } } }
  request.mockImplementationOnce(async () => answer({ ...reply, view_count: 2, view: 0 }))
    .mockImplementationOnce(async () => answer({ ...reply, view_count: 2, view: 0 }))
  render(mount([entry]))
  fireEvent.click(screen.getByRole('button', { name: /전체 페이지 미리보기/ }))
  await openFrame()
  fireEvent.click(screen.getByRole('button', { name: '다음 그림' }))
  await screen.findByRole('alert')
  expect(screen.queryByTitle('전체 페이지 미리보기')).toBeNull()
  expect(request.mock.calls.map(([, init]) => JSON.parse(String(init.body)).arguments.arguments)).toEqual(
    [0, 1].map(view => ({ operation: 'read', run: 'one', expected_revision: preview.revision, view })))
})

it('keeps a submission and the service run separate from the live page and never exposes a verdict as a decision', () => {
  const entry = { ...row, fields: { ...row.fields, publication: 'published', status: 'ok',
    workshop: { ...progress, ask_id: 'closed-card', delivery: {
      ...delivery, review: 'passed', publication: 'published', run_url: 'https://example.invalid/runs/new',
    } } } }
  const run = workshopRuns('studio', [entry])[0]!
  expect(run.progress.askId).toBeUndefined()
  render(mount([entry]))
  for (const href of [page, 'https://example.invalid/runs/new', delivery.job_url]) {
    expect(screen.getAllByRole('link').some(link => link.getAttribute('href') === href)).toBe(true)
  }
})

it('loads only after an administrator clicks and verifies the exact target before isolating markup', async () => {
  const view = render(mount())
  expect(request).not.toHaveBeenCalled()
  show()
  const frame = await openFrame()
  const [endpoint, init] = request.mock.calls[0]!
  expect(String(endpoint)).toContain('/api/v1/lane-addons/operator')
  expect(init.cache).toBe('no-store')
  expect(JSON.parse(String(init.body))).toEqual({
    instance_id: 'studio', expected_incarnation: 'first', mode: 'invoke',
    arguments: { tool: 'workshop_preview_v1', arguments: { run: 'one', operation: 'read', expected_revision: preview.revision } },
  })
  expect(frame.getAttribute('sandbox')).toBe('allow-scripts')
  expect(frame.getAttribute('referrerpolicy')).toBe('no-referrer')
  const url = new URL((frame as HTMLIFrameElement).src)
  expect(url.origin).toBe(location.origin)
  expect(url.pathname).toBe('/dashboard/page-frame')
  expect(url.search).toBe('')
  expect(url.hash).toMatch(/^#[0-9a-f-]{36}$/)
  expect(frame.getAttribute('srcdoc')).toBeNull()
  expect(frame.outerHTML).not.toContain('축 회전')
  const sender = (frame as HTMLIFrameElement).contentWindow
  const port = { postMessage: vi.fn(), close: vi.fn() }
  const deliver = (id: string, origin: string, target: Window | null) => {
    const event = new Event('message')
    Object.assign(event, { source: target, origin, ports: [port], data: { kind: 'masc-page-frame-v1', id } })
    window.dispatchEvent(event)
  }
  const id = url.hash.slice(1)
  deliver(id, 'null', window)
  deliver('stale', 'null', sender)
  deliver(id, location.origin, sender)
  expect(port.postMessage).not.toHaveBeenCalled()
  deliver(id, 'null', sender)
  deliver(id, 'null', sender)
  expect(port.postMessage).toHaveBeenCalledOnce()
  expect(port.postMessage).toHaveBeenCalledWith(source)
  expect(port.close).toHaveBeenCalledOnce()
  fireEvent.click(screen.getByRole('button', { name: '모바일 크기' }))
  expect((frame as HTMLIFrameElement).src).toBe(url.href)
  expect(screen.queryByRole('button', { name: '축 회전' })).toBeNull()
  view.rerender(mount([{ ...row, observed_at: 124 }, activeRow], { ...instance, observation_seq: 3 }))
  expect(await openFrame()).toBe(frame)
  expect(request).toHaveBeenCalledOnce()
  close()
  expect(screen.queryByRole('dialog')).toBeNull()
  expect(screen.queryByTitle('전체 페이지 미리보기')).toBeNull()
})

it('cancels an operator read when the dialog closes and ignores its late reply', async () => {
  let release!: (r: Response) => void
  request.mockImplementationOnce(() => new Promise(r => { release = r }))
  render(mount())
  show()
  await waitFor(() => expect(request).toHaveBeenCalledOnce())
  close()
  expect(request.mock.calls[0]![1].signal?.aborted).toBe(true)
  await act(async () => { release(answer(reply)) })
  expect(screen.queryByTitle('전체 페이지 미리보기')).toBeNull()
  show()
  await openFrame()
  expect(request).toHaveBeenCalledTimes(2)
})

it('discards obsolete previews and does not open the replacement without another click', async () => {
  let release!: (r: Response) => void
  request.mockImplementationOnce(() => new Promise(r => { release = r }))
  const view = render(mount())
  show()
  await waitFor(() => expect(request).toHaveBeenCalledOnce())
  const revised = { ...progress, preview: { ...preview, revision: 'b'.repeat(64) } }
  view.rerender(mount([{ ...row, fields: { ...row.fields, workshop: revised } }]))
  expect(request.mock.calls[0]![1].signal?.aborted).toBe(true)
  await act(async () => { release(answer(reply)) })
  expect(screen.queryByTitle('전체 페이지 미리보기')).toBeNull()
  expect(request).toHaveBeenCalledOnce()
  view.rerender(mount())
  show()
  await openFrame()
  view.rerender(mount([row], { ...instance, run_id: 'new' }))
  expect(screen.queryByRole('dialog')).toBeNull()
  show()
  await openFrame()
  act(() => { bumpSessionEpoch() })
  expect(screen.queryByRole('dialog')).toBeNull()
  view.rerender(mount())
  show()
  await openFrame()
  act(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
  expect(screen.queryByRole('dialog')).toBeNull()
  expect(screen.queryByRole('button', { name: '전체 페이지 미리보기' })).toBeNull()
})

it('surfaces stale, missing and oversized previews and refuses mismatched or corrupt responses', async () => {
  render(mount())
  for (const code of ['stale_preview', 'preview_unavailable', 'preview_too_large']) {
    request.mockImplementationOnce(async () => Response.json({ status: 'failed_before_effect', result: { code } }))
    show()
    await screen.findByRole('alert')
    expect(screen.queryByTitle('전체 페이지 미리보기')).toBeNull()
    close()
  }
  for (const changes of [{ run: 'two' }, { revision: 'b'.repeat(64) }, { schema: 'invalid' },
    { data: 'http://example.invalid' }, { sha256: 'f'.repeat(64) }, { encoding: 'text' }]) {
    request.mockImplementationOnce(async () => answer({ ...reply, ...changes }))
    show()
    await screen.findByRole('alert')
    expect(screen.queryByTitle('전체 페이지 미리보기')).toBeNull()
    close()
  }
})

it('closes PageDialog on Escape without leaving MasterDetail detail pane and restores focus to opener on close and Escape/cancel', async () => {
  const { container } = render(html`
    <${MasterDetail}
      master=${html`<button type="button">항목 목록</button>`}
      detail=${mount()}
      hasSelection=${true}
      selectionKey="one"
      linkedKey="one"
      masterLabel="설치 목록"
      detailLabel="설치 상세"
    />
  `)
  const split = container.querySelector('.md-split')!
  expect(split.getAttribute('data-pane')).toBe('detail')

  const trigger = screen.getByRole('button', { name: '전체 페이지 미리보기' })
  trigger.focus()
  fireEvent.click(trigger)
  const dialog = screen.getByRole('dialog', { name: '페이지 미리보기' })
  expect(dialog.getAttribute('aria-modal')).toBe('true')
  await openFrame()

  // IME composition Escape must not close PageDialog or flip MasterDetail.
  fireEvent.keyDown(dialog, { key: 'Escape', isComposing: true })
  expect(screen.queryByRole('dialog', { name: '페이지 미리보기' })).not.toBeNull()
  expect(split.getAttribute('data-pane')).toBe('detail')

  // Normal Escape closes only PageDialog, keeps MasterDetail on detail, and restores focus to trigger.
  fireEvent.keyDown(dialog, { key: 'Escape' })
  expect(screen.queryByRole('dialog', { name: '페이지 미리보기' })).toBeNull()
  expect(split.getAttribute('data-pane')).toBe('detail')
  expect(document.activeElement).toBe(trigger)

  // Closing via 닫기 button restores focus to trigger.
  fireEvent.click(trigger)
  await openFrame()
  close()
  expect(screen.queryByRole('dialog', { name: '페이지 미리보기' })).toBeNull()
  expect(document.activeElement).toBe(trigger)

  // Closing via native cancel event restores focus to trigger.
  fireEvent.click(trigger)
  await openFrame()
  fireEvent(screen.getByRole('dialog', { name: '페이지 미리보기' }), new Event('cancel', { cancelable: true }))
  expect(screen.queryByRole('dialog', { name: '페이지 미리보기' })).toBeNull()
  expect(document.activeElement).toBe(trigger)
})
