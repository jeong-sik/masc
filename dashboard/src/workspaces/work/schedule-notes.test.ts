// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import {
  authSession, bumpSessionEpoch, canWriteWorkspaceContent, currentSessionEpoch, resetAuthStateForTests,
} from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { rereadMountedViews } from '../../core/observer'
import { isRecord } from '../../lib/type-guards'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ScheduleNotesPanel } from './schedule-notes-panel'
import { confirmsScheduleNote, readNotesPage } from './schedule-notes'

const target = { schedule_id: 'meeting', expected_schedule_instance_id: 'm1' }
const earlier = {
  note_id: '1', schedule_id: 'meeting', author_id: 'desk', author_kind: 'automated_actor',
  created_at: 123, body: 'Initial agreement',
}
const recent = { ...earlier, note_id: '2', created_at: 124, body: 'Updated <b>reason</b>' }
const added = { ...earlier, note_id: '3', created_at: 125, body: 'Next\nstep', author_kind: 'human_operator' }
const latest = {
  status: 'ok', schedule_id: 'meeting', limit: 50, total_count: 2, has_more_older: true,
  next_before_note_id: '2', notes: [recent],
}
const oldest = { ...latest, has_more_older: false, next_before_note_id: null, notes: [earlier] }
const saved = { status: 'ok', note_count: 3, note: added }
const afterSave = { ...latest, total_count: 3, next_before_note_id: '3', notes: [added] }
type Call = { readonly name: string; readonly arguments: Record<string, unknown> }
type Reply = {
  readonly data: unknown
  readonly status?: number
  readonly error?: boolean
  readonly failureClass?: string
  readonly facts?: Readonly<Record<string, unknown>>
  readonly envelope?: Readonly<Record<string, unknown>>
}
let calls: Call[]
let respond: (call: Call) => Reply | Promise<Reply>

function receipt({ data, error, failureClass, facts, envelope }: Reply, args: Record<string, unknown>) {
  return {
    ok: !error,
    ...(!error ? { submission_id: args.submission_id } : {}),
    message: error ? 'No receipt' : 'Saved',
    result: {
      tool_name: 'masc_schedule_note_add', disposition: error ? 'failed' : 'completed',
      ...(failureClass ? { failure_class: failureClass } : {}),
      data: !error && isRecord(data) ? { schedule_instance_id: args.expected_schedule_instance_id, ...data } : data,
      ...facts,
    },
    ...envelope,
  }
}

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ accountId: 'desk' })
  calls = []
  respond = () => ({ data: latest })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).endsWith('/api/v1/tools/masc_schedule_note_add') && init?.method === 'POST') {
      const call: Call = { name: 'masc_schedule_note_add', arguments: JSON.parse(String(init.body)) }
      calls.push(call)
      const reply = await respond(call)
      return Response.json(receipt(reply, call.arguments), { status: reply.status ?? (reply.error ? 400 : 200) })
    }
    if (!String(input).endsWith('/mcp')) return Response.json({})
    const rpc: { id: string; params: Call } = JSON.parse(String(init?.body))
    calls.push(rpc.params)
    const { data, error } = await respond(rpc.params)
    return Response.json({
      jsonrpc: '2.0', id: rpc.id,
      result: {
        isError: error === true,
        content: [{ type: 'text', text: JSON.stringify(data) }],
      },
    })
  }))
})

afterEach(() => {
  cleanup()
  bumpSessionEpoch()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

function openPanel(instance = 'm1', scheduleId = 'meeting') {
  const before = calls.length
  const view = render(html`<${ScheduleNotesPanel} epoch=${currentSessionEpoch()} scheduleId=${scheduleId} instance=${instance}
    current=${true} canWrite=${canWriteWorkspaceContent(authSession.peek())} targetStillCurrent=${() => true} />`)
  expect(calls).toHaveLength(before)
  fireEvent.click(view.getByRole('button', { name: '예약 메모 보기' }))
  return view
}

// The draft can contain the same text. Only a returned history row has
// the server's text and timestamp together, even on a multi-note page.
async function expectAddedNote(view: ReturnType<typeof openPanel>) {
  await waitFor(() => {
    const rows = view.getAllByRole('article').filter(row =>
      within(row).queryByText(added.body, { normalizer: text => text }) !== null)
    expect(rows).toHaveLength(1)
    const timestamp = rows[0]?.querySelector('time')?.getAttribute('datetime')
    expect(timestamp).toBe(new Date(added.created_at * 1000).toISOString())
  })
}

it('reads byte-limited pages using the exclusive anchor and offers no write in a shared view', async () => {
  authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
  respond = call => ({ data: call.arguments.before_note_id === '2' ? oldest : latest })
  const view = openPanel()
  await view.findByText(recent.body)
  expect(view.container.querySelector('article b')).toBeNull()
  expect(view.queryByRole('textbox')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '이전 메모 보기' }))
  await view.findByText(earlier.body)
  expect(view.queryByText(recent.body)).toBeNull()
  expect(view.queryByRole('button', { name: '이전 메모 보기' })).toBeNull()
  act(() => rereadMountedViews())
  await waitFor(() => expect(calls).toHaveLength(3))
  const anchor = { ...target, before_note_id: '2' }
  expect(calls[2]?.arguments).toEqual(anchor)
  await waitFor(() => expect((view.getByRole('button', { name: '최근 메모 다시 읽기' }) as HTMLButtonElement).disabled).toBe(false))
  expect(view.queryByText(recent.body)).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '최근 메모 다시 읽기' }))
  await view.findByText(recent.body)
  expect(calls.map(c => c.arguments)).toEqual([target, anchor, anchor, target])
  expect(calls.every(c => c.name === 'masc_schedule_notes_list')).toBe(true)
})

it('keeps a blank note as the page boundary and shows the readable notes on both sides', async () => {
  const blank = { ...recent, author_id: 'handoff', body: '　\u00a0\ufeff' }
  const newest = { ...latest, total_count: 3, notes: [blank, added] }
  respond = call => ({ data: call.arguments.before_note_id === '2' ? { ...oldest, total_count: 3 } : newest })
  const view = openPanel()
  await expectAddedNote(view)
  const rows = view.getAllByRole('article')
  expect(rows).toHaveLength(2)
  expect(rows[1]?.textContent).toContain('handoff')
  expect(rows[1]?.querySelector('time')?.getAttribute('datetime')).toBe(new Date(recent.created_at * 1000).toISOString())
  expect(view.getByRole('note').closest('article')).toBe(rows[1])
  expect(view.getByText('전체 3건')).toBeTruthy()
  const input = { ...target, body: blank.body, submission_id: 'test' }
  expect(confirmsScheduleNote(receipt({ data: { ...saved, note: blank } }, input), input,
    makeSignedInSession({ accountId: blank.author_id, role: 'worker' }))).toBe(false)
  fireEvent.click(view.getByRole('button', { name: '이전 메모 보기' }))
  await view.findByText(earlier.body)
  expect(calls[1]?.arguments).toEqual({ ...target, before_note_id: '2' })
  expect(view.queryByRole('note')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '최근 메모 다시 읽기' }))
  await view.findByRole('note')
  expect(calls[2]?.arguments).toEqual(target)
  expect(calls.every(call => call.name === 'masc_schedule_notes_list')).toBe(true)
})

function noteState(index: number) {
  const sent = calls.filter(call => call.name === 'masc_schedule_note_add')[index]!.arguments
  return mutationOutbox.entryForTarget('schedule', `${sent.schedule_id}:${sent.submission_id}`)?.state.kind
}

it('retains the unsent draft if it cannot allocate a submission ID', async () => {
  const view = openPanel()
  await view.findByText(recent.body)
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  const source = vi.spyOn(globalThis.crypto, 'getRandomValues').mockImplementationOnce(() => { throw new Error('unavailable') })
  try {
    fireEvent.submit(input.closest('form')!)
    await view.findByRole('alert')
    expect(input.value).toBe(added.body)
    expect(calls.map(call => call.name)).toEqual(['masc_schedule_notes_list'])
  } finally {
    source.mockRestore()
  }
})

it('sends one append without claiming an author and clears the input on a matching receipt', async () => {
  const view = openPanel()
  await view.findByText(recent.body)
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  const form = input.closest('form')!
  for (const value of ['  ', '　\u00a0\ufeff']) {
    fireEvent.change(input, { target: { value } })
    fireEvent.submit(form)
  }
  expect(calls).toHaveLength(1)
  let finish!: (reply: Reply) => void
  respond = () => new Promise(resolve => { finish = resolve })
  fireEvent.change(input, { target: { value: '  Next\nstep ' } })
  fireEvent.submit(form)
  fireEvent.submit(form)
  await waitFor(() => expect(calls).toHaveLength(2))
  const writes = vi.mocked(fetch).mock.calls.filter(([path]) =>
    String(path).endsWith('/api/v1/tools/masc_schedule_note_add'))
  expect(writes).toHaveLength(1)
  expect(calls[1]?.name).toBe('masc_schedule_note_add')
  expect(calls[1]?.arguments).toEqual({ ...target, body: added.body, submission_id: expect.any(String) })
  expect(input.value).toBe('  Next\nstep ')
  respond = () => ({ data: afterSave })
  await act(async () => finish({ data: saved }))
  await expectAddedNote(view)
  expect(input.value).toBe('')
  expect(calls.map(c => c.name)).toEqual(['masc_schedule_notes_list', 'masc_schedule_note_add', 'masc_schedule_notes_list'])
})

it.each([
  { failureClass: 'policy_rejection', facts: { effect_disposition: 'proven_pre_effect' }, refused: true },
  { failureClass: 'workflow_rejection', refused: false },
  { failureClass: 'runtime_failure', refused: false },
  { failureClass: 'workflow_rejection', facts: { effect_disposition: 'effect_outcome_unknown' }, refused: false },
  { facts: { effect_disposition: 'proven_post_effect' }, refused: false },
  { facts: { effect_disposition: 'proven_pre_effect' }, envelope: { submission_id: 'recorded' }, refused: false },
  { facts: { effect_disposition: 'proven_pre_effect', data: saved }, refused: false },
  { facts: { effect_disposition: 'proven_pre_effect' }, refused: true },
])('distinguishes a refusal from an unknown outcome with identical error text %#', async ({ refused, ...metadata }) => {
  const view = openPanel()
  await view.findByText(recent.body)
  respond = call => call.name === 'masc_schedule_note_add'
    ? { error: true, data: { error: 'No receipt' }, ...metadata }
    : { data: afterSave }
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.submit(input.closest('form')!)
  await view.findByRole('alert')
  expect(input.value).toBe(added.body)
  if (refused) {
    expect(view.getByText(recent.body)).toBeTruthy()
    expect(calls).toHaveLength(2)
  } else {
    await expectAddedNote(view)
    expect(calls[2]).toMatchObject({ name: 'masc_schedule_notes_list', arguments: target })
  }
  const next = view.getByRole('button', { name: refused ? '메모 남기기' : '같은 번호로 다시 보내기' })
  await waitFor(() => expect(next.hasAttribute('disabled')).toBe(false))
  respond = call => ({ data: call.name === 'masc_schedule_note_add' ? saved : afterSave })
  fireEvent.click(next)
  await waitFor(() => expect(input.value).toBe(''))
  const writes = calls.filter(c => c.name === 'masc_schedule_note_add')
  expect(writes).toHaveLength(2)
  expect(writes[1]?.arguments.submission_id === writes[0]?.arguments.submission_id).toBe(!refused)
})

it.each([
  { data: { error: 'Replaced' }, error: true },
  { data: saved, status: 202 },
  { data: { ...saved, success: false } },
  { data: { ...saved, schedule_id: 'other' } },
  { data: { ...saved, submission_id: 'other' } },
  { data: saved, facts: { tool_name: 'masc_schedule_create' } },
  { data: saved, facts: { disposition: 'deferred' } },
  { data: saved, facts: { effect_disposition: 'effect_outcome_unknown' } },
  { data: saved, facts: { error: 'storage' } },
  { data: saved, envelope: { error_code: 'failed' } },
  { data: saved, envelope: { submission_id: undefined } },
  { data: saved, envelope: { submission_id: 'another' } },
  { data: { ...saved, schedule_instance_id: 'earlier' } },
  { data: { ...saved, note: { ...added, author_id: 'someone else' } } },
  { data: { ...saved, note: { ...added, author_kind: 'automated_actor' } } },
  { data: { ...saved, error: 'rejected' } },
  { data: { ...saved, note: { ...added, schedule_id: 'another' } } },
  { data: { ...saved, note: earlier } },
  { data: { status: 'ok', blob: 'out of line' } },
])('keeps the original text and never retries an unconfirmed append %#', async reply => {
  const view = openPanel()
  await view.findByText(recent.body)
  respond = call => call.name === 'masc_schedule_note_add' ? reply : { data: afterSave }
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.submit(input.closest('form')!)
  await view.findByRole('alert')
  await expectAddedNote(view)
  expect(input.value).toBe(added.body)
  expect(noteState(0)).toBe('reconciling')
  expect(calls.map(c => c.name)).toEqual(['masc_schedule_notes_list', 'masc_schedule_note_add', 'masc_schedule_notes_list'])
})

it('keeps the same submission after a lost reply, a refusal and a fresh read of the definition', async () => {
  const writes: Record<string, unknown>[] = []
  respond = call => {
    if (call.name === 'masc_schedule_notes_list') return { data: latest }
    writes.push(call.arguments)
    if (writes.length === 1) return { data: { status: 'ok', note_count: 3 } }
    if (writes.length === 2) return {
      data: { error: 'stale' }, error: true, failureClass: 'workflow_rejection',
      facts: { effect_disposition: 'proven_pre_effect' },
    }
    return { data: saved }
  }
  const first = openPanel()
  await first.findByText(recent.body)
  const text = first.getByRole('textbox')
  fireEvent.change(text, { target: { value: added.body } })
  fireEvent.click(first.getByRole('button', { name: '메모 남기기' }))
  await first.findByRole('alert')
  const retry = first.getByRole('button', { name: '같은 번호로 다시 보내기' })
  await waitFor(() => expect(retry.hasAttribute('disabled')).toBe(false))
  fireEvent.click(retry)
  await first.findByRole('alert')
  expect(writes).toHaveLength(2)
  expect(writes[0]).toEqual({ ...target, body: added.body, submission_id: expect.any(String) })
  expect(writes[1]).toEqual(writes[0])
  expect(noteState(1)).toBe('reconciling')
  first.unmount()

  const next = openPanel('m2')
  await next.findByText(recent.body)
  fireEvent.click(next.getByText('저장을 확인하지 못한 메모'))
  const restore = next.getByRole('button', { name: '메모 불러오기' })
  const input = next.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: 'Another draft' } })
  expect(restore.hasAttribute('disabled')).toBe(true)
  fireEvent.change(input, { target: { value: '' } })
  fireEvent.click(restore)
  expect(input.value).toBe(added.body)
  expect(writes).toHaveLength(2)
  fireEvent.click(next.getByRole('button', { name: '같은 번호로 다시 보내기' }))
  await waitFor(() => expect(input.value).toBe(''))
  expect(writes[2]).toEqual({ ...writes[0], expected_schedule_instance_id: 'm2' })
  expect(noteState(2)).toBe('confirmed')
  await next.findByText(recent.body)
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.click(next.getByRole('button', { name: '메모 남기기' }))
  await waitFor(() => expect(writes).toHaveLength(4))
  await waitFor(() => expect(input.value).toBe(''))
  expect(writes[3]?.submission_id).not.toBe(writes[2]?.submission_id)
})

it('recovers two unchecked sends independently and forgets both on session change', async () => {
  respond = call => call.name === 'masc_schedule_notes_list' ? { data: latest } : { data: {} }
  const view = openPanel()
  await view.findByText(recent.body)
  const text = view.getByRole('textbox')
  for (const body of ['Packing list', 'Stock count', '  Packing list  ']) {
    fireEvent.change(text, { target: { value: body } })
    fireEvent.submit(text.closest('form')!)
    await view.findByRole('alert')
    await waitFor(() => expect(view.getByRole('button', { name: '최근 메모 다시 읽기' }).hasAttribute('disabled')).toBe(false))
  }
  const writes = calls.filter(call => call.name === 'masc_schedule_note_add').map(call => call.arguments)
  expect(writes).toHaveLength(3)
  expect(writes[1]?.submission_id).not.toBe(writes[0]?.submission_id)
  expect(writes[2]).toEqual(writes[0])
  view.unmount()
  act(() => { bumpSessionEpoch() })
  const back = openPanel()
  await back.findByText(recent.body)
  expect(back.queryByText('저장을 확인하지 못한 메모')).toBeNull()
  const next = back.getByRole('textbox')
  fireEvent.change(next, { target: { value: 'Packing list' } })
  fireEvent.submit(next.closest('form')!)
  await back.findByRole('alert')
  const sent = calls.filter(call => call.name === 'masc_schedule_note_add')
  expect(sent).toHaveLength(4)
  expect(sent[3]?.arguments.submission_id).not.toBe(writes[0]?.submission_id)
})

it('drops the old page on a lost response and keeps the submission even when the text reappears', async () => {
  const view = openPanel()
  await view.findByText(recent.body)
  respond = () => ({ data: oldest })
  fireEvent.click(view.getByRole('button', { name: '이전 메모 보기' }))
  await view.findByText(earlier.body)
  let finish!: (reply: Reply) => void
  respond = call => {
    if (call.name === 'masc_schedule_note_add') throw new TypeError('Connection closed')
    return new Promise(resolve => { finish = resolve })
  }
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.click(view.getByRole('button', { name: '메모 남기기' }))
  await waitFor(() => expect(calls).toHaveLength(4))
  expect(calls[3]?.name).toBe('masc_schedule_notes_list')
  expect(calls[3]?.arguments).toEqual(target)
  expect(view.queryByRole('article')).toBeNull()
  expect(view.queryByText('전체 2건')).toBeNull()
  await act(async () => finish({ data: afterSave }))
  await expectAddedNote(view)
  expect(input.value).toBe(added.body)
  expect(calls).toHaveLength(4)
  respond = call => ({ data: call.name === 'masc_schedule_note_add' ? saved : afterSave })
  fireEvent.click(view.getByRole('button', { name: '같은 번호로 다시 보내기' }))
  await waitFor(() => expect(input.value).toBe(''))
  expect(calls[4]).toEqual(calls[2])
})

it('does not claim an empty history when both the send and the following read lose their replies', async () => {
  respond = () => ({ data: { ...oldest, total_count: 0, notes: [] } })
  const view = openPanel()
  await view.findByText('남긴 메모가 없습니다.')
  respond = () => { throw new TypeError('Connection closed') }
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.click(view.getByRole('button', { name: '메모 남기기' }))
  await waitFor(() => expect(calls.map(c => c.name)).toEqual([
    'masc_schedule_notes_list', 'masc_schedule_note_add', 'masc_schedule_notes_list',
  ]))
  const reread = view.getByRole('button', { name: '최근 메모 다시 읽기' })
  await waitFor(() => expect(reread.hasAttribute('disabled')).toBe(false))
  expect(view.queryByText('남긴 메모가 없습니다.')).toBeNull()
  expect(view.queryByText('전체 0건')).toBeNull()
  expect(input.value).toBe(added.body)
  respond = () => ({ data: afterSave })
  fireEvent.click(reread)
  await expectAddedNote(view)
  expect(calls.filter(call => call.name === 'masc_schedule_note_add')).toHaveLength(1)
  expect(view.getByRole('button', { name: '같은 번호로 다시 보내기' })).toBeTruthy()
})

it.each(['same', 'other', 'new session'])('refreshes only the still-open schedule after a late reply (%s)', async which => {
  const first = openPanel()
  await first.findByText(recent.body)
  let finish!: (reply: Reply) => void
  respond = () => new Promise(resolve => { finish = resolve })
  fireEvent.change(first.getByRole('textbox'), { target: { value: added.body } })
  fireEvent.click(first.getByRole('button', { name: '메모 남기기' }))
  await waitFor(() => expect(calls).toHaveLength(2))
  first.unmount()
  if (which === 'new session') act(() => { bumpSessionEpoch() })
  const schedule = which === 'other' ? 'another' : target.schedule_id
  respond = () => ({ data: { ...latest, schedule_id: schedule, notes: [{ ...recent, schedule_id: schedule }] } })
  const back = openPanel('m2', schedule)
  await back.findByText(recent.body)
  const next = back.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(next, { target: { value: 'Something else' } })
  respond = () => ({ data: afterSave })
  await act(async () => finish({ data: saved }))
  if (which === 'same') {
    await expectAddedNote(back)
    expect(calls[3]?.arguments).toEqual({ ...target, expected_schedule_instance_id: 'm2' })
  } else {
    expect(calls).toHaveLength(3)
    expect(back.getByText(recent.body)).toBeTruthy()
  }
  expect(calls.filter(call => call.name === 'masc_schedule_note_add')).toHaveLength(1)
  expect(next.value).toBe('Something else')
})

it('checks a worker note against the signed-in account and its server role', () => {
  const input = { ...target, body: added.body, submission_id: 'mine' }
  const worker = makeSignedInSession({ accountId: 'desk', role: 'worker' })
  const workerNote = { ...added, author_kind: 'automated_actor' }
  const value = receipt({ data: { ...saved, note: workerNote } }, input)
  expect(confirmsScheduleNote(value, input, worker)).toBe(true)
  expect(confirmsScheduleNote(value, { ...input, submission_id: 'next' }, worker)).toBe(false)
  expect(confirmsScheduleNote(value, input, { ...worker, role: 'admin' })).toBe(false)
})

it('keeps a confirmed save distinct from a failed refresh', async () => {
  const view = openPanel()
  await view.findByText(recent.body)
  respond = c => c.name === 'masc_schedule_note_add' ? { data: saved } : { data: { blob: 'too large' } }
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.submit(input.closest('form')!)
  await view.findByRole('alert')
  expect(input.value).toBe('')
  expect(view.queryByText(recent.body)).toBeNull()
  expect(view.queryByText('남긴 메모가 없습니다.')).toBeNull()
  expect(calls.filter(c => c.name === 'masc_schedule_note_add')).toHaveLength(1)
})

it('ignores a prior session response and never submits from its panel', async () => {
  let finish!: (reply: Reply) => void
  respond = () => new Promise(resolve => { finish = resolve })
  const view = openPanel()
  await waitFor(() => expect(calls).toHaveLength(1))
  act(() => { bumpSessionEpoch() })
  await act(async () => finish({ data: latest }))
  expect(view.queryByText(recent.body)).toBeNull()
  const input = view.getByRole('textbox')
  fireEvent.change(input, { target: { value: 'older session' } })
  fireEvent.submit(input.closest('form')!)
  expect(calls).toHaveLength(1)
})

it('does not present a malformed or non-advancing page as history', () => {
  for (const page of [
    { ...latest, notes: [earlier, earlier] }, { ...latest, next_before_note_id: '1' },
    { ...latest, notes: [{ ...recent, created_at: Number.MAX_VALUE }] },
    { ...latest, notes: [{ ...recent, author_kind: 'other' }] },
    { ...latest, notes: [{ ...recent, body: null }] },
    { ...latest, notes: [{ ...recent, body: undefined }] },
    { ...latest, notes: [{ ...recent, body: 5 }] },
    { ...latest, notes: [{ ...recent, author_id: '　', body: '' }] },
    { ...latest, notes: [{ ...recent, body: '' }], next_before_note_id: 'other' },
    { ...latest, notes: [{ ...recent, schedule_id: 'other' }] },
    { ...latest, notes: [] }, { ...latest, total_count: 1 },
  ]) expect(readNotesPage(page, 'meeting', null)).toBeNull()
  expect(readNotesPage(oldest, 'meeting', '1')).toBeNull()
})
