import { describe, expect, it } from 'vitest'
import { keeperStatusSentence, type KeeperStatusReading } from './keeper-status-sentence'

const running: KeeperStatusReading['keeper'] = {
  phase: 'running',
  health: 'healthy',
  paused: false,
  declaration: null,
  directory_issue: null,
  runtime_blocker_summary: null,
  last_failure: null,
  runtime_path_rest: null,
  operator_disposition: 'pass',
  operator_disposition_reason: 'healthy',
  active_turn: null,
}

const read = (
  keeper: Partial<KeeperStatusReading['keeper']>,
  rest: Partial<Omit<KeeperStatusReading, 'keeper'>> = {},
) => keeperStatusSentence({ keeper: { ...running, ...keeper }, turnStatus: 'value', restartButton: 'none', ...rest })

describe('the Keeper status sentence', () => {
  it.each([null, 'pass', 'operator_action_required', 'retry_later'])(
    'asks for the current effect check with a %s receipt',
    operator_disposition => {
      const current = {
        health: 'failing',
        last_failure: { cause: 'effect_review_required', at_unix: null },
        operator_disposition,
        operator_disposition_reason: 'authorization_refused',
      }
      const review = read({ operator_disposition: 'effect_review_required' })
      expect(review.tone).toBe('bad')
      expect(review.next).not.toBeNull()
      expect(read(current)).toEqual(review)
      expect(read({ ...current, paused: true })).toEqual(read({ paused: true }))
    },
  )

  it('reports a current route limit without treating an earlier failure as one or hiding active work', () => {
    const waiting_summary = {
      state: 'waiting' as const, count: 1, heads: [], due_at: null, primary_reason: null,
      diagnostics: { read_error: 0, observation_unavailable: 0, runtime_quota_spent: 1 },
    }
    expect(read({ waiting_summary }).tone).toBe('warn')
    expect(read({ waiting_summary }, { turnStatus: 'failed' }).tone).toBe('unknown')
    expect(read({ waiting_summary, active_turn: { lane: 'autonomous', started_at_unix: 300 } }).tone).toBe('ok')
    expect(read({ operator_disposition: 'retry_later', operator_disposition_reason: 'provider_runtime_error' }).tone).toBe('ok')
  })

  it('asks a person for a step only when the Keeper needs one, and names the step the reading points to', () => {
    expect(read({})).toEqual({ tone: 'ok', says: '켜져 있고 다음 일을 기다립니다.', next: null })
    // The server words for a turn that retries by itself ask nothing of a person.
    expect(read({ operator_disposition: 'retry_later', operator_disposition_reason: 'transient_runtime_retry' }).next).toBeNull()
    expect(read({ operator_disposition: 'operator_action_required', operator_disposition_reason: 'authorization_refused' }))
      .toEqual({ tone: 'bad', says: '모델 제공자가 권한을 이유로 요청을 거절했습니다.', next: '「설정」의 「모델 순서」에서 다른 순서를 고르세요.' })
    // A personal Keeper goes by one model, and by no order.
    expect(read({
      ownership: { kind: 'person', ownerAccountId: 'someone' },
      operator_disposition: 'operator_action_required', operator_disposition_reason: 'authorization_refused',
    }).next).toBe('이 Keeper의 주인이 「Personal」의 「이 Keeper의 모델」에서 다른 모델을 골라야 합니다.')
    expect(read({ health: 'failing' })).toMatchObject({ tone: 'bad', next: '아래 디버깅용 세부 정보에서 최근 오류를 읽어 주세요.' })
    // The step names the lifecycle button only when this viewer has it.
    expect(read({ phase: 'stopped' }, { restartButton: 'boot' })).toEqual({ tone: 'warn', says: '꺼져 있습니다.', next: '「켜기」를 눌러 주세요.' })
    expect(read({ phase: 'stopped' }).next).toBeNull()
  })

  it('sends a Keeper that never started to its start button unless its declaration does not read', () => {
    const start = read({ phase: 'stopped' }, { restartButton: 'boot' }).next
    // The server lists both checks for every such Keeper, whatever their state.
    const checks = ['runtime_check_required', 'sandbox_check_required'] as const
    expect(read({ declaration: { requirements: checks } }, { restartButton: 'boot' }).next).toBe(start)
    expect(read({ declaration: { requirements: ['declaration_invalid', ...checks] } }, { restartButton: 'boot' }).next).not.toBe(start)
  })

  it('points at the model settings while the server has none, and never at a start button', () => {
    const runtime_path_rest = { status: 'not_loaded' as const, runtime_id: null, release_at: null, release_basis: null }
    const running = read({ runtime_path_rest })
    expect(running.tone).toBe('bad')
    expect(running.next).not.toBeNull()
    expect(read({ phase: 'stopped', runtime_path_rest }, { restartButton: 'boot' })).toEqual(running)
    expect(read({ paused: true, runtime_path_rest }, { restartButton: 'resume' })).toEqual(running)
  })

  it('says it does not know when a reading is missing or outside the words the server writes', () => {
    expect(read({ phase: 'idle' })).toEqual({ tone: 'unknown', says: '지금 상태를 읽지 못했습니다.', next: null })
    expect(read({ health: 'degraded' }).tone).toBe('unknown')
    expect(read({ operator_disposition: '' })).toEqual(read({ operator_disposition: 'unknown' }))
    expect(read({ operator_disposition: 'fresh_new_word' })).toEqual({ tone: 'unknown', says: '마지막 턴이 어떻게 끝났는지 알 수 없습니다.', next: null })
    expect(read({}, { turnStatus: 'failed' })).toEqual({ tone: 'unknown', says: '켜져 있지만 지금 일하는지는 읽지 못했습니다.', next: null })
  })
})
