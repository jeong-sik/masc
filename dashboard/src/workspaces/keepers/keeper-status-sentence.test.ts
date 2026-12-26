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

  it('asks a person for a step only when the Keeper needs one, and distinguishes personal vs operator ownership', () => {
    expect(read({})).toMatchObject({ tone: 'ok', next: null })
    // The server words for a turn that retries by itself ask nothing of a person.
    expect(read({ operator_disposition: 'retry_later', operator_disposition_reason: 'transient_runtime_retry' }).next).toBeNull()
    const operatorRefused = read({ operator_disposition: 'operator_action_required', operator_disposition_reason: 'authorization_refused' })
    expect(operatorRefused.tone).toBe('bad')
    expect(operatorRefused.next).not.toBeNull()
    // A personal Keeper goes by one model, and by no order.
    const personalRefused = read({
      ownership: { kind: 'person', ownerAccountId: 'someone' },
      operator_disposition: 'operator_action_required', operator_disposition_reason: 'authorization_refused',
    })
    expect(personalRefused.tone).toBe('bad')
    expect(personalRefused.next).not.toBeNull()
    expect(personalRefused.next).not.toBe(operatorRefused.next)
    expect(read({ health: 'failing' }).tone).toBe('bad')
    expect(read({ health: 'failing' }).next).not.toBeNull()
    // The step names the lifecycle button only when this viewer has it.
    const stoppedWithBoot = read({ phase: 'stopped' }, { restartButton: 'boot' })
    expect(stoppedWithBoot.tone).toBe('warn')
    expect(stoppedWithBoot.next).not.toBeNull()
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

  it('asks the owner for a model while a personal Keeper has none, whether or not a turn failed before', () => {
    const personal = { ownership: { kind: 'person' as const, ownerAccountId: 'someone' }, health: 'idle' }
    const runtime_path_rest = { status: 'unassigned' as const, runtime_id: null, release_at: null, release_basis: null }
    const without = read({ ...personal, runtime_path_rest })
    expect(without.tone).toBe('warn')
    expect(without.next).not.toBeNull()
    expect(read({ ...personal, health: 'failing', runtime_path_rest })).toEqual(without)
    // One that is off is switched on first.
    expect(read({ ...personal, phase: 'stopped', runtime_path_rest }, { restartButton: 'boot' }))
      .toEqual(read({ phase: 'stopped' }, { restartButton: 'boot' }))
    const assigned = { status: 'serving' as const, runtime_id: 'someone.fast', release_at: null, release_basis: null }
    expect(read({ ...personal, runtime_path_rest: assigned })).toMatchObject({ tone: 'ok', next: null })
  })

  it('says it does not know when a reading is missing or outside the words the server writes', () => {
    expect(read({ phase: 'idle' })).toMatchObject({ tone: 'unknown', next: null })
    expect(read({ health: 'degraded' }).tone).toBe('unknown')
    expect(read({ operator_disposition: '' })).toEqual(read({ operator_disposition: 'unknown' }))
    expect(read({ operator_disposition: 'fresh_new_word' })).toMatchObject({ tone: 'unknown', next: null })
    expect(read({}, { turnStatus: 'failed' })).toMatchObject({ tone: 'unknown', next: null })
  })
})
