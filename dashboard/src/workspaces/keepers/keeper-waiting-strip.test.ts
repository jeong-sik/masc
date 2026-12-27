import { html } from '../../lib/html'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { apiGet, apiMutate } from '../../core/transport'
import { err, ok } from '../../lib/result'
import { fetchKeeperWaitingInventoryApi } from './keeper-waiting-inventory-api'
import { compactWaitingPreviewText, groupMembers, groupWaitingRows, KeeperWaitingStrip } from './keeper-waiting-strip'
import type { KeeperWaitingInventoryData, KeeperWaitingRow } from './types'

vi.mock(import('../../core/transport'), async (importOriginal) => ({
  ...(await importOriginal()),
  apiGet: vi.fn(),
  apiMutate: vi.fn(),
}))

function row(
  source: string,
  waitingOn: string,
  what: string,
  since: number | null,
  extra: Partial<KeeperWaitingRow> = {},
): KeeperWaitingRow {
  return {
    source, waiting_on: waitingOn, what,
    since, due_at: null, next_action: 'keeper_drain_event_queue', detail_lines: [], events: [],
    ...extra,
  }
}

function inventory(rows: readonly KeeperWaitingRow[]): KeeperWaitingInventoryData {
  return {
    total_row_count: rows.length,
    oldest_age_seconds: null,
    rows,
  }
}

describe('groupWaitingRows', () => {
  it('collapses rows of one kind into a group with a count and the earliest since', () => {
    const rows = [
      ...Array.from({ length: 123 }, (_, i) => row('event_queue_pending', 'board_signal', 'Board 알림 대기 (즉시)', 1000 + i)),
      row('event_queue_pending', 'keeper_delegate_completed', 'mother의 답 도착 (즉시)', 500),
    ]
    const groups = groupWaitingRows(rows)
    expect(groups.map((g) => [g.waitingOn, g.rows.length, g.earliestSince, g.sharedWhat])).toEqual([
      ['board_signal', 123, 1000, 'Board 알림 대기 (즉시)'],
      ['keeper_delegate_completed', 1, 500, 'mother의 답 도착 (즉시)'],
    ])
    expect(groups[0]!.nextActions).toEqual(['keeper_drain_event_queue'])
    expect(groupMembers(groups[0]!)).toEqual([])
  })

  it('has no shared sentence when the rows of a kind say different things', () => {
    const groups = groupWaitingRows([
      row('event_queue_pending', 'keeper_delegate_completed', 'mother의 답 도착', 10),
      row('event_queue_pending', 'keeper_delegate_completed', 'sister의 답 도착', null),
    ])
    expect(groups).toHaveLength(1)
    expect(groups[0]!.sharedWhat).toBeNull()
    expect(groups[0]!.earliestSince).toBe(10)
  })

  it('keeps the same waiting_on from different sources apart', () => {
    const groups = groupWaitingRows([
      row('event_queue_pending', 'x', 'a', null),
      row('schedule_waiting', 'x', 'a', null),
    ])
    expect(groups).toHaveLength(2)
  })

  // The server sends since = null for a reservation whose time has not come
  // and since = due_at once it is due (server_keeper_waiting_inventory.ml).
  it('counts a reservation group only from reservations that are due', () => {
    const future = row('schedule_waiting', 'keeper_wake', '예약 실행 · weekly', null, { due_at: 9_000 })
    const due = row('schedule_waiting', 'keeper_wake', '예약 실행 · weekly', 5_000, { due_at: 5_000 })
    expect(groupWaitingRows([future])[0]!.earliestSince).toBeNull()
    expect(groupWaitingRows([due])[0]!.earliestSince).toBe(5_000)
    expect(groupWaitingRows([future, due])[0]!.earliestSince).toBe(5_000)
  })
})

describe('groupMembers', () => {
  it('keeps every reason when rows of one kind share a sentence', () => {
    const [group] = groupWaitingRows([
      row('event_queue_pending', 'completion_authority_rejected', '완료 거절됨', 1, { detail_lines: ['거절 이유: 시험 없음'] }),
      row('event_queue_pending', 'completion_authority_rejected', '완료 거절됨', 2, { detail_lines: ['거절 이유: 증거 링크 없음'] }),
      row('event_queue_pending', 'completion_authority_rejected', '완료 거절됨', 3),
    ])
    expect(group!.sharedWhat).toBe('완료 거절됨')
    expect(groupMembers(group!).map((member) => [member.label, member.details])).toEqual([
      [null, ['거절 이유: 시험 없음']],
      [null, ['거절 이유: 증거 링크 없음']],
    ])
  })

  it('keeps each row sentence and its reasons when the sentences differ', () => {
    const [group] = groupWaitingRows([
      row('runtime_quota_spent', 'quota_window', 'a 경로 소진', 1, { detail_lines: ['a · rate_limit · 복귀 10:00'] }),
      row('runtime_quota_spent', 'quota_window', 'b 경로 소진', 2, { detail_lines: ['b · rate_limit · 복귀 11:00'] }),
    ])
    expect(groupMembers(group!).map((member) => [member.label, member.details])).toEqual([
      ['a 경로 소진', ['a · rate_limit · 복귀 10:00']],
      ['b 경로 소진', ['b · rate_limit · 복귀 11:00']],
    ])
  })
})

describe('KeeperWaitingStrip', () => {
  let host: HTMLDivElement | null = null

  afterEach(() => {
    if (host) {
      render(null, { container: host })
      host.remove()
      host = null
    }
    vi.useRealTimers()
  })

  function mount(rows: readonly KeeperWaitingRow[]): HTMLDivElement {
    host = document.createElement('div')
    document.body.appendChild(host)
    render(html`<${KeeperWaitingStrip} inventory=${inventory(rows)} />`, { container: host })
    return host
  }

  it('separates unread records from actual waits and keeps each failure available on expansion', () => {
    const root = mount([
      row('read_error', 'owner', 'owner lookup failed', null),
      row('read_error', 'approval', 'approval lookup failed', null),
      row('event_queue_pending', 'message', '신규 업무', 2),
    ])
    const preview = root.querySelector('summary')!
    expect(preview.textContent).toContain('조회 오류 2건')
    expect(preview.textContent).toContain('대기 1건')
    expect(preview.textContent).toContain('신규 업무')
    expect(preview.textContent).not.toContain('lookup failed')
    root.querySelector('details')!.open = true
    const list = root.querySelector('[role=region]')!
    expect(list.textContent).toContain('owner lookup failed')
    expect(list.textContent).toContain('approval lookup failed')
  })

  it('counts blocked runtimes separately from work and keeps their causes in the expanded group', () => {
    const root = mount([
      row('event_queue_pending', 'message', '새 메시지', 1),
      row('schedule_waiting', 'due', '아침 예약', null, { due_at: 20_000 }),
      row('runtime_quota_spent', 'quota', '모든 후보 결제 거절', null, { due_at: 50_000 }),
    ])
    const preview = root.querySelector('summary')!
    expect(preview.textContent).toContain('모델 제한 1건')
    expect(preview.textContent).toContain('대기 1건 · 예약 1건')
    expect(preview.textContent).not.toContain('결제 거절')
    expect(root.querySelector('[data-waiting-source="runtime_quota_spent"]')?.textContent).toContain('모든 후보 결제 거절')
  })

  it('keeps unavailable observations out of the queue and exposes the explanation on demand', () => {
    const root = mount([row('observation_unavailable', 'operator_pending_confirm_observer', '초기화 중', null)])
    const preview = root.querySelector('summary')!
    expect(preview.textContent).toContain('관측 불가')
    expect(preview.textContent).not.toMatch(/대기 [01]건/)
    expect(preview.textContent).not.toContain('초기화 중')
    expect(root.querySelector('[role=region]')!.textContent).toContain('초기화 중')
  })

  it('does not infer a backlog of zero from an unread inventory', () => {
    const root = mount([row('read_error', 'owner', 'owner lookup failed', null)])
    const preview = root.querySelector('summary')!
    expect(preview.textContent).toContain('조회 오류 1건')
    expect(preview.textContent).not.toMatch(/대기 [01]건/)
  })

  it('shows the reason of every row in a group of two', () => {
    const root = mount([
      row('event_queue_pending', 'completion_authority_rejected', '완료 거절됨', 1, { detail_lines: ['거절 이유: 시험 없음'] }),
      row('event_queue_pending', 'completion_authority_rejected', '완료 거절됨', 2, { detail_lines: ['거절 이유: 증거 링크 없음'] }),
    ])
    const text = root.querySelector('[data-testid="chat-waiting-groups"]')!.textContent ?? ''
    expect(text).toContain('거절 이유: 시험 없음')
    expect(text).toContain('거절 이유: 증거 링크 없음')
  })

  it('shows no age for a reservation whose time has not come', () => {
    const root = mount([
      row('schedule_waiting', 'keeper_wake', '예약 실행 · weekly', null, { due_at: 20_000 }),
    ])
    expect(root.querySelector('.kp-waiting-age')).toBeNull()
    expect(root.querySelector('summary')?.textContent).toContain('예약 1건')
    expect(root.querySelector('summary')?.textContent).not.toContain('대기 1건')
  })

  it('moves the age on while nothing else on the chat changes', () => {
    vi.useFakeTimers()
    vi.setSystemTime(10_000_000)
    const root = mount([row('event_queue_pending', 'message', '신규 업무', 10_000 - 60)])
    const age = () => root.querySelector('[data-testid="chat-waiting-groups"]')!.textContent
    const first = age()
    act(() => { vi.advanceTimersByTime(120_000) })
    expect(age()).not.toBe(first)
  })

  it('makes the scrolling list a named region the keyboard can focus', () => {
    const root = mount([row('event_queue_pending', 'board_signal', 'Board 알림 대기 (즉시)', 500)])
    const region = root.querySelector<HTMLElement>('[data-testid="chat-waiting-groups"]')!
    expect(region.getAttribute('role')).toBe('region')
    expect(region.getAttribute('aria-label')).toBe('대기 목록')
    expect(region.tabIndex).toBe(0)
    root.querySelector('details')!.open = true
    region.focus()
    expect(document.activeElement).toBe(region)
  })

  it('shortens standalone raw kmsg hex and UUID IDs in the 1-line collapsed summary without corrupting hyphen-attached tokens', () => {
    expect(compactWaitingPreviewText('kmsg-3eaadf3614a39bbead227330958bddc1 (즉시) 외 3건'))
      .toBe('kmsg-3eaadf36… (즉시) 외 3건')
    // Dashboard-minted UUID operation IDs
    expect(compactWaitingPreviewText('kmsg-3eaadf36-14a3-4bbe-ad22-7330958bddc1 (즉시)'))
      .toBe('kmsg-3eaadf36… (즉시)')
    // Hyphen-attached tokens must NOT be corrupted mid-token
    expect(compactWaitingPreviewText('foo-kmsg-3eaadf3614a39bbead227330958bddc1'))
      .toBe('foo-kmsg-3eaadf3614a39bbead227330958bddc1')
    expect(compactWaitingPreviewText('kmsg-3eaadf3614a39bbead227330958bddc1-retry'))
      .toBe('kmsg-3eaadf3614a39bbead227330958bddc1-retry')
    const root = mount([
      row('event_queue_pending', 'keeper_msg', 'kmsg-3eaadf3614a39bbead227330958bddc1 (즉시)', 500),
      row('event_queue_pending', 'keeper_msg', 'kmsg-9999999914a39bbead227330958bddc2 (즉시)', 600),
    ])
    expect(root.querySelector('.kp-block-preview')?.textContent).toContain('kmsg-3eaadf36…')
    expect(root.querySelector('[data-testid="chat-waiting-groups"]')?.textContent)
      .toContain('kmsg-3eaadf3614a39bbead227330958bddc1')
  })
})

describe('taking events out of the queue', () => {
  const queued = (id: string) => ({ source_ref: id.repeat(64), source_incarnation: '7' })
  const waitingMessage = {
    source: 'event_queue_pending', waiting_on: 'connector_attention', what: '외부 메시지 도착', next_action: 'none',
    since: 1, due_at: null,
  }
  let host: HTMLDivElement | null = null

  function unmount() {
    if (host) render(null, { container: host })
    host?.remove()
    host = null
  }

  afterEach(() => {
    unmount()
    vi.mocked(apiGet).mockReset()
    vi.mocked(apiMutate).mockReset()
  })

  function mount(rows: readonly KeeperWaitingRow[], cancel?: { isTurnRunning: boolean; onDone: () => void }) {
    unmount()
    host = document.createElement('div')
    document.body.appendChild(host)
    render(html`
      <${KeeperWaitingStrip}
        inventory=${inventory(rows)}
        cancel=${cancel && { keeperName: 'sangsu', ...cancel }}
      />
    `, { container: host })
    return [...host.querySelectorAll('button')]
  }

  /** The rows as the server's answer gives them. */
  async function read(rows: readonly unknown[]): Promise<readonly KeeperWaitingRow[]> {
    vi.mocked(apiGet).mockImplementation(async (_path, opts) =>
      ok(opts!.decode!({ rows, total_row_count: rows.length, oldest_age_seconds: null }, 200)) as never)
    const answer = await fetchKeeperWaitingInventoryApi('sangsu')
    if (!answer.ok) throw new Error(answer.error.message)
    return answer.value.rows
  }

  it('asks for each event a line stands for, then reads the list again', async () => {
    const rows = await read([
      { ...waitingMessage, detail: { ...queued('a'), group_count: 2, group_members: [queued('a'), queued('b')] } },
      { ...waitingMessage, source: 'schedule_waiting', waiting_on: 'keeper_wake', what: '예약', detail: {} },
    ])
    vi.mocked(apiMutate).mockResolvedValue(ok({}) as never)
    const onDone = vi.fn()
    const buttons = mount(rows, { isTurnRunning: false, onDone })
    expect(buttons).toHaveLength(1)
    fireEvent.click(buttons[0]!)
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1))
    expect(vi.mocked(apiMutate).mock.calls.map(([method, path, body]) => [method, path, body])).toEqual(
      [queued('a'), queued('b')].map((event) => [
        'POST',
        '/api/v1/keepers/sangsu/events/operator',
        expect.objectContaining({ schema: 'keeper_event_queue.operator.request.v2', action: 'cancel', ...event }),
      ]),
    )
    const ids = vi.mocked(apiMutate).mock.calls.map(([, , body]) => (body as { operator_operation_id: string }).operator_operation_id)
    expect(new Set(ids).size).toBe(2)
  })

  it('takes out one of two different messages and leaves the other', async () => {
    vi.mocked(apiMutate).mockResolvedValue(ok({}) as never)
    const onDone = vi.fn()
    const buttons = mount([
      row('event_queue_pending', 'workspace_message', 'mother의 메시지', 1, { events: [queued('a')] }),
      row('event_queue_pending', 'workspace_message', 'sister의 메시지', 2, { events: [queued('b')] }),
    ], { isTurnRunning: false, onDone })
    fireEvent.click(buttons.find((button) => button.getAttribute('aria-label')?.startsWith('sister'))!)
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1))
    expect(vi.mocked(apiMutate).mock.calls.map(([, , body]) => body)).toEqual([expect.objectContaining(queued('b'))])
  })

  it('stops at a refusal, says why and reads the list again', async () => {
    vi.mocked(apiMutate).mockResolvedValue(
      err({ kind: 'conflict_cas', status: 409, code: null, message: 'keeper owner is busy', retryable: false }) as never,
    )
    const onDone = vi.fn()
    const [button] = mount(
      [row('event_queue_pending', 'message', '새 메시지', 1, { events: [queued('a'), queued('b')] })],
      { isTurnRunning: false, onDone },
    )
    fireEvent.click(button!)
    await waitFor(() => expect(host!.querySelector('[role=alert]')?.textContent).toContain('keeper owner is busy'))
    expect(apiMutate).toHaveBeenCalledTimes(1)
    expect(onDone).toHaveBeenCalledTimes(1)
    expect(button!.disabled).toBe(false)
  })

  it('offers nothing to one who may not, and waits while a turn runs', () => {
    const rows = [row('event_queue_pending', 'message', '새 메시지', 1, { events: [queued('a')] })]
    expect(mount(rows)).toEqual([])
    expect(mount(rows, { isTurnRunning: true, onDone: vi.fn() })[0]!.disabled).toBe(true)
  })
})
