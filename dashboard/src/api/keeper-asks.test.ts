// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { mutationOutbox } from '../core/mutation-outbox'
import { makeSignedInSession } from '../test-support/auth-session'
import { answerReceipt } from '../test-support/keeper-answer'
import { askTarget, decodeAskAnswerRefusal, recordKeeperAnswer } from './keeper-asks'

const target = { keeper: 'writer', askId: 'a1' }
const first = { question_id: 'one', response: { kind: 'skipped' } } as const
const answers = [first, { question_id: 'two', response: { kind: 'wrote', text: 'Go ahead' } }] as const

function serve(patch: Record<string, unknown>, status = 200) {
  const posts: unknown[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const body = JSON.parse(String(init?.body))
    posts.push([String(input), init?.method, body])
    return Response.json({ ...answerReceipt(body, 'writer-owner'), ...patch }, { status })
  }))
  return posts
}

describe('Keeper Ask receipts', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ accountId: 'writer-owner' })
    mutationOutbox.clearAll()
  })

  afterEach(() => {
    vi.unstubAllGlobals()
    mutationOutbox.clearAll()
    resetAuthStateForTests()
  })

  it.each([0, 2, null])('checks the set of accepted question IDs independently of remaining count %s', async remaining => {
    const posts = serve({ answered_question_ids: ['two', 'one'], open_remaining: remaining })
    expect((await recordKeeperAnswer(target, answers)).ok).toBe(true)
    expect(posts).toEqual([['/api/v1/keepers/ask-answer', 'POST', { name: 'writer', ask_id: 'a1', answers }]])
  })

  it('sends and checks the original Ask, question and choice IDs including Unicode spaces', async () => {
    const posts = serve({})
    const askId = '\u00a0'
    const submitted = [
      { question_id: '\u00a0', response: { kind: 'chose', choice_ids: ['\u00a0'] } },
      { question_id: ' one ', response: { kind: 'skipped' } },
    ] as const
    expect((await recordKeeperAnswer({ ...target, askId }, submitted)).ok).toBe(true)
    expect(posts).toEqual([['/api/v1/keepers/ask-answer', 'POST', { name: target.keeper, ask_id: askId, answers: submitted }]])
  })

  it('does not send an answer without a signed-in actor', async () => {
    const posts = serve({})
    resetAuthStateForTests()
    expect(await recordKeeperAnswer(target, answers)).toMatchObject({
      ok: false, error: { code: 'invalid_answer_target' },
    })
    expect(posts).toEqual([])
  })

  it('rejects missing and duplicate questions before sending', async () => {
    const posts = serve({})
    for (const args of [[], [first, first], [{ ...first, question_id: ' ' }]]) {
      expect((await recordKeeperAnswer(target, args)).ok).toBe(false)
    }
    expect(posts).toEqual([])
  })

  it('holds a second answer to the same question after an incomplete or mismatched reply', async () => {
    const mismatches = [
      { ask_id: 'another' }, { keeper: 'another' }, { actor: 'another' }, { actor: undefined },
      { answer_count: 1 }, { answered_question_ids: ['two', 'two'] }, { answered_question_ids: ['two', 'third'] },
      { answered_question_ids: undefined }, { recorded: false }, { state: 'answered' }, { ok: false },
      { error: 'lost' }, { success: false }, { open_remaining: undefined }, { open_remaining: -1 },
      { open_remaining: 1.5 }, { open_remaining: '0' },
    ]
    for (const invalid of [...mismatches, null]) {
      mutationOutbox.clearAll()
      const posts = serve(invalid ?? {}, invalid === null ? 202 : 200)
      expect((await recordKeeperAnswer(target, answers)).ok).toBe(false)
      expect(mutationOutbox.isTargetReconciling('approval', askTarget(target))).toBe(true)
      expect(await recordKeeperAnswer(target, answers)).toMatchObject({
        ok: false, error: { code: 'outbox_reconciling' },
      })
      expect(posts).toHaveLength(1)
    }
  })

  it.each([
    [409, 'answered', true],
    [409, 'withdrawn', false],
    [500, 'recording_unconfirmed', true],
    [503, 'keeper_shutting_down', false],
  ])('reads HTTP %i explicit %s for the submitted Ask', (status, state, recorded) => {
    expect(decodeAskAnswerRefusal(status, { ask_id: 'a1', state, recorded }, 'a1')).toBe(state)
    expect(decodeAskAnswerRefusal(status, { ask_id: 'a2', state, recorded }, 'a1')).toBeNull()
  })

  it('does not decide what happened from a generic conflict or mismatched state', () => {
    expect(decodeAskAnswerRefusal(409, { error: 'conflict' }, 'a1')).toBeNull()
    expect(decodeAskAnswerRefusal(409, { ask_id: 'a1', state: 'withdrawn', recorded: true }, 'a1')).toBeNull()
    expect(decodeAskAnswerRefusal(500, { ask_id: 'a1', state: 'keeper_shutting_down', recorded: false }, 'a1')).toBeNull()
  })
})
