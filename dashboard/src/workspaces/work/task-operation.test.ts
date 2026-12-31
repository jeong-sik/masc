// @vitest-environment happy-dom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { makeSignedInSession } from '../../test-support/auth-session'
import { cancelTask, linkGoal, submitVerdict, taskWriteFailure } from './task-operation'

const workspace = { base_path: '/home/example', masc_root: '/home/example/.masc' }
const task = { ok: true, task_id: 'a' }
const answer = { ...task, verification_id: 'v2', verdict: 'reject', noop: false }

beforeEach(() => {
  resetAuthStateForTests()
  mutationOutbox.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  vi.unstubAllGlobals()
  mutationOutbox.clearAll()
  resetAuthStateForTests()
})

function reply(data: unknown) {
  const post = vi.fn(async (_url: RequestInfo | URL, _init?: RequestInit) => Response.json(data))
  vi.stubGlobal('fetch', post)
  return post
}

it('binds a verdict to the reviewed submission and does not retry a contradictory reply', async () => {
  for (const body of [
    { ok: true }, null, { ...answer, ok: false }, { ...answer, error: 'uncertain' },
    { ...answer, verification_id: 'v1' }, { ...answer, task_id: 'b' }, { ...answer, verdict: 'approve' },
    { ...answer, noop: true }, { ...answer, noop: 'false' },
  ]) {
    mutationOutbox.clearAll()
    const post = reply(body)
    const result = await submitVerdict('a', 'v2', 'reject', 'check units')
    expect(result.ok).toBe(false)
    if (!result.ok) {
      expect(result.error.kind).toBe('decode')
      expect(taskWriteFailure('판정', result.error).reread).toBe(true)
    }
    expect(post).toHaveBeenCalledTimes(1)
  }
  mutationOutbox.clearAll()
  const post = reply(answer)
  expect(await submitVerdict('a', 'v2', 'reject', 'check units')).toEqual({ ok: true, value: 'reject' })
  expect(JSON.parse(String(post.mock.calls[0]?.[1]?.body))).toEqual({
    task_id: 'a', verification_id: 'v2', verdict: 'reject', reason: 'check units',
  })
})

it('keeps the workspace precondition and distinguishes a cancellation from a no-op', async () => {
  const cancel = { ...task, action: 'cancel' }
  reply({ ...cancel, noop: false })
  expect(await cancelTask('a', '', workspace)).toEqual({ ok: true, value: 'cancelled' })
  const post = reply({ ...cancel, noop: true })
  expect(await cancelTask('a', 'duplicate', workspace)).toEqual({ ok: true, value: 'already_cancelled' })
  expect(JSON.parse(String(post.mock.calls[0]?.[1]?.body))).toEqual({
    task_id: 'a', expected_workspace: workspace, reason: 'duplicate',
  })
  for (const body of [cancel, answer, { ...cancel, noop: 0 }, { ...cancel, task_id: 'b', noop: false }]) {
    mutationOutbox.clearAll()
    reply(body)
    expect((await cancelTask('a', '', workspace)).ok).toBe(false)
  }
})

it('accepts a Goal link only for this Task and Goal', async () => {
  reply({ ...task, goal_id: 'go' })
  expect(await linkGoal('a', 'go', workspace)).toEqual({ ok: true, value: 'go' })
  expect((await linkGoal('a', 'stop', workspace)).ok).toBe(false)
  expect((await linkGoal('b', 'go', workspace)).ok).toBe(false)
})
