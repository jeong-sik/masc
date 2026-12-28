// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import {
  authSession, bumpSessionEpoch, canWriteWorkspaceContent, currentSessionEpoch, resetAuthStateForTests,
} from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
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
type Reply = { readonly data: unknown; readonly error?: boolean; readonly failureClass?: string; readonly facts?: unknown }
let calls: Call[]
let respond: (call: Call) => Reply | Promise<Reply>

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession()
  calls = []
  respond = () => ({ data: latest })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (!String(input).endsWith('/mcp')) return Response.json({})
    const rpc: { id: string; params: Call } = JSON.parse(String(init?.body))
    calls.push(rpc.params)
    const { data, error, failureClass, facts } = await respond(rpc.params)
    return Response.json({
      jsonrpc: '2.0', id: rpc.id,
      result: {
        isError: error === true,
        content: [{ type: 'text', text: JSON.stringify(data) }],
        structuredContent: facts,
        _meta: failureClass && {
          'com.github.yousleepwhen.masc/call': { tool: rpc.params.name, failure_class: failureClass },
        },
      },
    })
  }))
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

function openPanel() {
  const view = render(html`<${ScheduleNotesPanel} epoch=${currentSessionEpoch()} scheduleId="meeting" instance="m1"
    current=${true} canWrite=${canWriteWorkspaceContent(authSession.peek())} targetStillCurrent=${() => true} />`)
  expect(calls).toHaveLength(0)
  fireEvent.click(view.getByRole('button', { name: '예약 메모 보기' }))
  return view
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
  await view.findByText('Next step')
  const rows = view.getAllByRole('article')
  expect(rows).toHaveLength(2)
  expect(rows[1]?.textContent).toContain('handoff')
  expect(rows[1]?.querySelector('time')?.getAttribute('datetime')).toBe(new Date(recent.created_at * 1000).toISOString())
  expect(view.getByRole('note').closest('article')).toBe(rows[1])
  expect(view.getByText('전체 3건')).toBeTruthy()
  expect(confirmsScheduleNote({ ...saved, note: blank }, 'meeting', blank.body)).toBe(false)
  fireEvent.click(view.getByRole('button', { name: '이전 메모 보기' }))
  await view.findByText(earlier.body)
  expect(calls[1]?.arguments).toEqual({ ...target, before_note_id: '2' })
  expect(view.queryByRole('note')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '최근 메모 다시 읽기' }))
  await view.findByRole('note')
  expect(calls[2]?.arguments).toEqual(target)
  expect(calls.every(call => call.name === 'masc_schedule_notes_list')).toBe(true)
})

it('sends one append without claiming an author and rereads only after the matching receipt', async () => {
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
  expect(calls[1]?.name).toBe('masc_schedule_note_add')
  expect(calls[1]?.arguments).toEqual({ ...target, body: added.body })
  expect(input.value).toBe('  Next\nstep ')
  respond = () => ({ data: afterSave })
  await act(async () => finish({ data: saved }))
  await view.findByText('Next step')
  expect(input.value).toBe('')
  expect(calls.map(c => c.name)).toEqual(['masc_schedule_notes_list', 'masc_schedule_note_add', 'masc_schedule_notes_list'])
})

it.each([
  { failureClass: 'policy_rejection', refused: true },
  { failureClass: 'workflow_rejection', refused: true },
  { failureClass: 'runtime_failure', refused: false },
  { failureClass: 'workflow_rejection', facts: { effect_disposition: 'effect_outcome_unknown' }, refused: false },
  { facts: { effect_disposition: 'proven_pre_effect' }, refused: true },
])('distinguishes a refusal from an unknown outcome with identical error text %#', async ({ refused, ...metadata }) => {
  const view = openPanel()
  await view.findByText(recent.body)
  respond = () => ({ error: true, data: { error: 'No receipt' }, ...metadata })
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.submit(input.closest('form')!)
  const alert = await view.findByRole('alert')
  expect(alert.textContent?.includes('다시 보내기 전')).toBe(!refused)
  expect(input.value).toBe(added.body)
  respond = () => ({ data: refused ? latest : afterSave })
  fireEvent.click(view.getByRole('button', { name: '최근 메모 다시 읽기' }))
  if (!refused) await view.findByText('Next step')
  await waitFor(() => expect(calls.map(c => c.name)).toEqual([
    'masc_schedule_notes_list', 'masc_schedule_note_add', 'masc_schedule_notes_list',
  ]))
})

it.each([
  { data: { error: 'Replaced' }, error: true },
  { data: { ...saved, note: { ...added, schedule_id: 'another' } } },
  { data: { ...saved, note: earlier } },
  { data: { status: 'ok', blob: 'out of line' } },
])('keeps the original text and never retries an unconfirmed append %#', async reply => {
  const view = openPanel()
  await view.findByText(recent.body)
  respond = () => reply
  const input = view.getByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(input, { target: { value: added.body } })
  fireEvent.submit(input.closest('form')!)
  await view.findByRole('alert')
  expect(input.value).toBe(added.body)
  expect(calls.map(c => c.name)).toEqual(['masc_schedule_notes_list', 'masc_schedule_note_add'])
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
