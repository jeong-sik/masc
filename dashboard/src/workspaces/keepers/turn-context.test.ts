import { describe, expect, it } from 'vitest'
import {
  decodeRecentTurns,
  decodeTurnPreparation,
  decodeTurnWorkContext,
  decodeWaitingSummary,
  decodeWaitingUnavailable,
  isWaitingUnavailable,
  preparationHaltedLabel,
  preparationPhaseLabel,
  startReasonLabel,
  waitingCounts,
  waitingRowDetailLines,
} from './turn-context'

const head = (extra: Record<string, unknown> = {}) => ({
  source: 'operation_queue', waiting_on: 'keeper_turn', what: '진행 중인 대화 요청',
  wake_producer: 'keeper_owner', since: 100, due_at: null, next_action: 'keeper_owner_settle_operation', ...extra,
})

describe('keeper turn context', () => {
  it('reads how a preparation ended, and words one that halted', () => {
    const rejected = decodeTurnPreparation({ phase: 'context', state: 'rejected', turn_ref: null })
    expect(rejected).toEqual({ phase: 'context', state: 'rejected', started_at_unix: null })
    expect(preparationHaltedLabel({ phase: 'context', state: 'rejected', started_at_unix: null })).toBe('컨텍스트 준비 거절')
    expect(decodeTurnPreparation({ phase: 'tools', state: 'exploded' })).toBeNull()
  })

  it('reads since when a preparation step has run, and no time from a frame that does not say', () => {
    const step = { phase: 'workspace_memory', turn_ref: null, state: 'active', finished_at_unix: null, elapsed_ns: null }
    expect(decodeTurnPreparation({ ...step, started_at_unix: 40.5 })).toEqual({
      phase: 'workspace_memory', state: 'active', started_at_unix: 40.5,
    })
    expect(decodeTurnPreparation(step)?.started_at_unix).toBeNull()
    expect(decodeTurnPreparation({ ...step, started_at_unix: '40' })?.started_at_unix).toBeNull()
    expect(decodeTurnPreparation({ ...step, started_at_unix: Number.POSITIVE_INFINITY })?.started_at_unix).toBeNull()
  })

  it('says a preparation phase in its word, and one it has no word for as the server wrote it', () => {
    expect(preparationPhaseLabel('workspace_memory')).toBe('작업공간 메모리')
    expect(preparationPhaseLabel('wiki')).toBe('위키')
    expect(preparationPhaseLabel('phase_from_a_newer_server')).toBe('phase_from_a_newer_server')
  })

  it('reads why a turn started and its task', () => {
    expect(decodeTurnWorkContext({ task_id: 'task-4085', start_reasons: ['scheduled_automation_due', 'task_backlog'] }))
      .toEqual({ task_id: 'task-4085', start_reasons: ['scheduled_automation_due', 'task_backlog'] })
    expect(decodeTurnWorkContext({ task_id: null, start_reasons: [] })).toEqual({ task_id: null, start_reasons: [] })
    expect(decodeTurnWorkContext({ task_id: 3, start_reasons: [] })).toBeNull()
    expect(startReasonLabel('scheduled_automation_due')).toBe('예약 작업 도래')
    expect(startReasonLabel('something_new')).toBe('something_new')
  })

  it('shows the operator sentence and never an action name as the due time', () => {
    const summary = decodeWaitingSummary({
      keeper_name: 'wkbl-growth', state: 'busy', waiting_count: 4, sources: { operation_queue: 3, schedule_waiting: 1 },
      state_holding_count: 3,
      since: 100, due_at: null, waiting_heads: [head()],
    })
    expect(summary?.primary_reason).toBe('진행 중인 대화 요청')
    expect(summary?.due_at).toBeNull()
    expect(summary?.heads[0]?.next_action).toBe('keeper_owner_settle_operation')
    expect(summary?.state).toBe('busy')
    expect(summary?.state_holding_count).toBe(3)
    expect(decodeWaitingSummary({ state: 'busy', waiting_count: 1, state_holding_count: 2, waiting_heads: [] })).toBeNull()
  })

  it('turns a due time into an instant', () => {
    const summary = decodeWaitingSummary({
      state: 'deferred', waiting_count: 1, due_at: 1_795_700_000, waiting_heads: [head({ due_at: 1_795_700_000 })],
    })
    expect(summary?.due_at).toBe(new Date(1_795_700_000_000).toISOString())
    expect(summary?.heads[0]?.due_at).toBe(new Date(1_795_700_000_000).toISOString())
  })

  it('uses source counts rather than one representative failure per source for the backlog', () => {
    const raw = {
      state: 'waiting', waiting_count: 9, state_holding_count: 5,
      sources: { read_error: 2, observation_unavailable: 1, schedule_waiting: 5, event_queue_pending: 1 },
      waiting_heads: [head({ source: 'read_error' }), head({ source: 'observation_unavailable' })],
    }
    const summary = decodeWaitingSummary(raw)!
    const labels = waitingCounts(summary)!
    expect(labels).toContain('대기 2')
    expect(labels).toContain('예약 4')
    expect(labels).toContain('조회 오류 2')
    expect(labels).toContain('관측 불가 1')
    const legacy = decodeWaitingSummary({ ...raw, sources: undefined })!
    expect(waitingCounts(legacy)).toContain('조회 오류')
    expect(waitingCounts(legacy)).not.toMatch(/대기 [0-9]/)
    const inconsistent = decodeWaitingSummary({ ...raw, sources: { read_error: 6, schedule_waiting: 3 } })!
    expect(waitingCounts(inconsistent)).toContain('목록 9건')
    expect(waitingCounts(inconsistent)).not.toMatch(/대기 [0-9]/)
  })

  it('uses verified route counts and never infers a queue length from the examples', () => {
    const raw = {
      state: 'waiting', waiting_count: 7, state_holding_count: 3,
      sources: { runtime_quota_spent: 1, event_queue_pending: 2, schedule_waiting: 4 },
      waiting_heads: [head({ source: 'runtime_quota_spent' })],
    }
    const current = decodeWaitingSummary(raw)!
    expect(waitingCounts(current)).toBe('모델 제한 1 · 대기 2 · 예약 4')
    expect(waitingCounts({ ...current, heads: [] })).toBe(waitingCounts(current))
    const legacy = decodeWaitingSummary({ ...raw, sources: undefined })!
    expect(waitingCounts(legacy)).toBe('모델 제한 · 예약 4')
    const inconsistent = decodeWaitingSummary({ ...raw, sources: { runtime_quota_spent: 4, schedule_waiting: 3 } })!
    expect(waitingCounts(inconsistent)).toBe('모델 제한 · 목록 7건')
    const blocked = decodeWaitingSummary({
      state: 'waiting', waiting_count: 1, state_holding_count: 1,
      sources: { runtime_quota_spent: 1 }, waiting_heads: [],
    })!
    expect(waitingCounts(blocked)).toBe('모델 제한 1')
    expect(waitingRowDetailLines({ candidates: [
      { runtime_id: 'a', cause: 'payment_refused', resets_at: null },
      { runtime_id: 'b', cause: 'provider_quota_refused', resets_at: null },
      { runtime_id: 'c', cause: 'usage_read', resets_at: null },
    ] })).toEqual([
      'a · 결제 거절 · 초기화 시각 미확인',
      'b · 한도 소진으로 요청 거절 · 초기화 시각 미확인',
      'c · 사용량 조회로 한도 소진 확인 · 초기화 시각 미확인',
    ])
  })

  it('keeps an older idle inventory accessible without guessing how many rows are scheduled', () => {
    const inventory = decodeWaitingSummary({ state: 'idle', waiting_count: 3, waiting_heads: [head()] })!
    expect(waitingCounts(inventory)).toBe('목록 3건')
  })

  it('keeps an unreadable waiting inventory apart from nothing waiting', () => {
    expect(decodeWaitingUnavailable([])).toBeNull()
    const unavailable = decodeWaitingUnavailable([head({ what: 'approval queue read failed' })])
    expect(unavailable).toEqual({ unavailable: true, reason: 'approval queue read failed' })
    expect(isWaitingUnavailable(unavailable)).toBe(true)
    expect(decodeWaitingSummary({ state: 'mystery', waiting_count: 1, waiting_heads: [] })).toBeNull()
  })

  it('says why a waiting row is blocked', () => {
    expect(waitingRowDetailLines({
      route: 'haiku-then-glm',
      candidates: [
        { runtime_id: 'claude_code_a', cause: 'seven_day', resets_at: '2026-11-30T00:00:00Z' },
        { runtime_id: 'claude_code_b', cause: 'five_hour', resets_at: null },
      ],
    })).toEqual([
      `claude_code_a · seven_day · 초기화 예정 ${new Date('2026-11-30T00:00:00Z').toLocaleString()}`,
      'claude_code_b · five_hour · 초기화 시각 미확인',
    ])
    expect(waitingRowDetailLines({ failure_stage: 'joining_lanes', failure_detail: 'lane 3 did not stop' }))
      .toEqual(['종료 막힘: joining_lanes · lane 3 did not stop'])
    expect(waitingRowDetailLines({ rejection_reason: 'no evidence' })).toEqual(['거절 이유: no evidence'])
    expect(waitingRowDetailLines(null)).toEqual([])
  })

  it('sums recent turns with their causes, or says nothing when a slot is off', () => {
    const slot = { starts_at: 0, ok: 2, rested: 1, failed: 4, scheduled: 3, reacted: 2, chat: 1, own: 1, unknown: 0 }
    const recent = (slots: readonly unknown[]) => ({ known_since: 0, slots })
    expect(decodeRecentTurns(recent([slot, { ...slot, starts_at: 1800 }]))).toEqual({
      ok: 4, rested: 2, failed: 8,
      causes: { scheduled: 6, reacted: 4, chat: 2, own: 2, unknown: 0 },
    })
    expect(decodeRecentTurns(recent([{ ...slot, unknown: 1 }]))).toBeNull()
    expect(decodeRecentTurns(recent([{ starts_at: 0, ok: 1, rested: 0, failed: 0 }]))).toBeNull()
    expect(decodeRecentTurns(recent([slot, slot]))).toBeNull()
    expect(decodeRecentTurns(recent([{ ...slot, starts_at: 60 }]))).toBeNull()
    expect(decodeRecentTurns({ slots: [slot] })).toBeNull()
    expect(decodeRecentTurns(recent([]))).toEqual({
      ok: 0, rested: 0, failed: 0, causes: { scheduled: 0, reacted: 0, chat: 0, own: 0, unknown: 0 },
    })
  })
})
