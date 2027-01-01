import { html } from '../../lib/html'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { fetchKeeperWaitingInventoryApi } from './keeper-waiting-inventory-api'
import { compactWaitingPreviewText, groupMembers, groupWaitingRows, KeeperWaitingStrip } from './keeper-waiting-strip'
import type { KeeperWaitingInventoryData, KeeperWaitingRow } from './types'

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
    keeper_name: 'sangsu', source: 'event_queue_pending', waiting_on: 'connector_attention', what: '외부 메시지 도착', next_action: 'none',
    since: 1, due_at: null,
  }
  let host: HTMLDivElement | null = null

  function unmount() {
    if (host) render(null, { container: host })
    host?.remove()
    host = null
  }

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'test' })
  })

  afterEach(() => {
    unmount()
    resetShellStateForTests()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
  })

  type Operation = { action: string; source_ref: string; source_incarnation: string; operator_operation_id: string }
  function receipt({ action, source_ref, source_incarnation, operator_operation_id }: Operation) {
    return {
      schema: 'keeper_event_queue.operator.result.v1', ok: true, keeper_name: 'sangsu',
      operation: { action, source_ref, source_incarnation, operator_operation_id },
      result: { status: 'applied', transition_id: 'transition-' + source_ref },
      audit: { recorded: true },
    }
  }
  function serve(reply: (op: Operation, count: number) => Response | Promise<Response> = op => Response.json(receipt(op))) {
    const sent: [string | undefined, string, Operation][] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = JSON.parse(String(init?.body)) as Operation
      sent.push([init?.method, String(input), op])
      return reply(op, sent.length)
    }))
    return sent
  }

  function mount(rows: readonly KeeperWaitingRow[], cancel?: { isTurnRunning: boolean; onDone: () => void }) {
    unmount()
    host = document.createElement('div')
    document.body.appendChild(host)
    render(html`
      <${KeeperWaitingStrip}
        inventory=${inventory(rows)}
        cancel=${cancel && { keeperName: 'sangsu', refreshing: false, ...cancel }}
      />
    `, { container: host })
    return [...host.querySelectorAll('button')]
  }

  /** The rows as the server's answer gives them. */
  async function read(rows: readonly unknown[]): Promise<readonly KeeperWaitingRow[]> {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ rows, total_row_count: rows.length, oldest_age_seconds: null })))
    const answer = await fetchKeeperWaitingInventoryApi('sangsu')
    if (!answer.ok) throw new Error(answer.error.message)
    return answer.value.rows
  }

  it('asks for each event a line stands for, then reads the list again', async () => {
    const rows = await read([
      { ...waitingMessage, detail: { ...queued('a'), group_count: 2, group_members: [queued('a'), queued('b')] } },
      { ...waitingMessage, source: 'schedule_waiting', waiting_on: 'keeper_wake', what: '예약', detail: {} },
    ])
    const sent = serve()
    const onDone = vi.fn()
    const buttons = mount(rows, { isTurnRunning: false, onDone })
    expect(buttons).toHaveLength(1)
    fireEvent.click(buttons[0]!)
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1))
    expect(sent).toEqual(
      [queued('a'), queued('b')].map((event) => [
        'POST',
        '/api/v1/keepers/sangsu/events/operator',
        expect.objectContaining({ schema: 'keeper_event_queue.operator.request.v2', action: 'cancel', ...event }),
      ]),
    )
    const ids = sent.map(([, , body]) => body.operator_operation_id)
    expect(new Set(ids).size).toBe(2)
  })

  it('takes out one of two different messages and leaves the other', async () => {
    const sent = serve()
    const onDone = vi.fn()
    const buttons = mount([
      row('event_queue_pending', 'workspace_message', 'mother의 메시지', 1, { events: [queued('a')] }),
      row('event_queue_pending', 'workspace_message', 'sister의 메시지', 2, { events: [queued('b')] }),
    ], { isTurnRunning: false, onDone })
    fireEvent.click(buttons.find((button) => button.getAttribute('aria-label')?.startsWith('sister'))!)
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1))
    expect(sent.map(([, , body]) => body)).toEqual([expect.objectContaining(queued('b'))])
  })

  it('stops at a refusal, says why and reads the list again', async () => {
    const sent = serve(() => Response.json({ error: 'keeper owner is busy' }, { status: 409 }))
    const onDone = vi.fn()
    const [button] = mount(
      [row('event_queue_pending', 'message', '새 메시지', 1, { events: [queued('a'), queued('b')] })],
      { isTurnRunning: false, onDone },
    )
    fireEvent.click(button!)
    await waitFor(() => expect(host!.querySelector('[role=alert]')?.textContent).toContain('keeper owner is busy'))
    expect(sent).toHaveLength(1)
    expect(onDone).toHaveBeenCalledTimes(1)
  })

  const three = () => [
    row('event_queue_pending', 'message', '새 메시지', 1,
      { events: [queued('a'), queued('b'), queued('c')] }),
  ]

  it.each([
    ['another Keeper', { keeper_name: 'other', detail: queued('a') }],
    ['a bad member', { detail: { ...queued('a'), group_count: 2, group_members: [queued('a'), {}] } }],
    ['a missing member', { detail: { ...queued('a'), group_count: 2, group_members: [queued('a')] } }],
    ['no member list', { detail: { ...queued('a'), group_count: 3 } }],
    ['a duplicated member', { detail: { ...queued('a'), group_count: 2, group_members: [queued('a'), queued('a')] } }],
    ['no selected member', { detail: { ...queued('a'), group_count: 2, group_members: [queued('b'), queued('c')] } }],
    ['a rounded revision', { detail: { ...queued('a'), source_incarnation: Number('9223372036854775807') } }],
    ['a nondecimal revision', { detail: { ...queued('a'), source_incarnation: '0x10' } }],
    ['an overflowing revision', { detail: { ...queued('a'), source_incarnation: '9223372036854775808' } }],
    ['a padded source', { detail: { ...queued('a'), source_ref: ' ' + queued('a').source_ref } }],
  ] as const)('rejects a list containing %s before offering cancellation', async (_why, override) => {
    await expect(read([{ ...waitingMessage, ...override }])).rejects.toThrow()
    expect(globalThis.fetch).toHaveBeenCalledTimes(1)
  })

  it('keeps the full revision and proceeds after an exact replay receipt', async () => {
    const event = { ...queued('a'), source_incarnation: '9223372036854775807' }
    const rows = await read([{ ...waitingMessage, detail: { ...event, group_count: 2, group_members: [event, queued('b')] } }])
    const sent = serve(op => {
      const body = receipt(op)
      return Response.json({ ...body, result: { ...body.result, status: 'already_applied' } })
    })
    const onDone = vi.fn()
    const [button] = mount(rows, { isTurnRunning: false, onDone })
    fireEvent.click(button!)
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1))
    expect(sent.map(([, , body]) => body.source_incarnation)).toEqual([event.source_incarnation, '7'])
    expect(shellToasts.value.at(-1)?.message).toContain('이전에 적용된 요청 2건을 다시 확인했습니다.')
  })

  it.each([
    'missing', 'accepted', 'keeper', 'operation', 'action', 'source', 'incarnation',
    'transition', 'failed', 'projection', 'audit', 'connection',
  ])('stops at a partial or unconfirmed %s and never resends a committed prefix', async why => {
    const sent = serve((op, count) => {
      const body = receipt(op)
      if (count !== 2) return Response.json(body)
      switch (why) {
        case 'connection': throw new TypeError('connection closed')
        case 'missing': return Response.json({})
        case 'accepted': return Response.json(body, { status: 202 })
        case 'keeper': body.keeper_name = 'another'; break
        case 'operation': body.operation.operator_operation_id = 'another'; break
        case 'action': body.operation.action = 'transfer'; break
        case 'source': body.operation.source_ref = queued('a').source_ref; break
        case 'incarnation': body.operation.source_incarnation = '6'; break
        case 'transition': body.result.transition_id = ''; break
        case 'failed': body.ok = false; break
        case 'projection': body.result.status = 'committed_followup_failed'; break
        case 'audit': body.audit.recorded = false; break
      }
      return Response.json(body)
    })
    const onDone = vi.fn()
    const [button] = mount(three(), { isTurnRunning: false, onDone })
    fireEvent.click(button!)
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1))
    expect(sent.map(([, , body]) => body.source_ref)).toEqual([queued('a').source_ref, queued('b').source_ref])
    const message = host!.querySelector('[role="alert"]')?.textContent
    expect(message).toContain(why === 'projection' ? '후속 처리' : why === 'audit' ? '감사 기록' : '결과를 확인하지 못했습니다')
    expect(message).toContain('나머지 1건')
  })

  it.each(['unmount', 'session', 'turn'] as const)('does not send the next cancellation after %s', async cause => {
    let answer!: () => void
    const sent = serve(op => new Promise<Response>(resolve => {
      answer = () => resolve(Response.json(receipt(op)))
    }))
    const onDone = vi.fn()
    const rows = three()
    const [button] = mount(rows, { isTurnRunning: false, onDone })
    fireEvent.click(button!)
    await waitFor(() => expect(sent).toHaveLength(1))
    if (cause === 'unmount') unmount()
    else if (cause === 'session') act(() => { bumpSessionEpoch() })
    else render(html`<${KeeperWaitingStrip} inventory=${inventory(rows)}
      cancel=${{ keeperName: 'sangsu', refreshing: false, isTurnRunning: true, onDone }} />`, { container: host! })
    await act(async () => { answer() })
    expect(sent).toHaveLength(1)
    expect(onDone).toHaveBeenCalledTimes(cause === 'turn' ? 1 : 0)
  })

  it('offers nothing to one who may not, and waits while a turn runs', () => {
    const rows = [row('event_queue_pending', 'message', '새 메시지', 1, { events: [queued('a')] })]
    expect(mount(rows)).toEqual([])
    expect(mount(rows, { isTurnRunning: true, onDone: vi.fn() })[0]!.disabled).toBe(true)
  })
})
