// @vitest-environment happy-dom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { makeSignedInSession } from '../../test-support/auth-session'
import { deleteTask } from './task-deletion'
import { cancelTask, linkGoal, submitVerdict, taskWriteFailure } from './task-operation'

const workspace = { base_path: '/home/example', masc_root: '/home/example/.masc' }
const task = { ok: true, task_id: 'a' }
const answer = { ...task, workspace, verification_id: 'v2', verdict: 'reject', noop: false }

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

function reply(data: unknown, status = 200) {
  const post = vi.fn(async (_url: RequestInfo | URL, _init?: RequestInit) => Response.json(data, { status }))
  vi.stubGlobal('fetch', post)
  return post
}

it('binds a verdict to the reviewed submission and does not retry a contradictory reply', async () => {
  for (const body of [
    { ok: true }, null, { ...answer, ok: false }, { ...answer, error: 'uncertain' },
    { ...answer, verification_id: 'v1' }, { ...answer, task_id: 'b' }, { ...answer, verdict: 'approve' },
    { ...answer, workspace: undefined }, { ...answer, workspace: { ...workspace, masc_root: '/other' } },
    { ...answer, noop: true }, { ...answer, noop: 'false' },
  ]) {
    mutationOutbox.clearAll()
    const post = reply(body)
    const result = await submitVerdict('a', 'v2', 'reject', 'check units', workspace)
    expect(result.ok).toBe(false)
    if (!result.ok) {
      expect(result.error.kind).toBe('decode')
      expect(taskWriteFailure('판정', result.error).reread).toBe(true)
    }
    expect(post).toHaveBeenCalledTimes(1)
  }
  mutationOutbox.clearAll()
  const post = reply(answer)
  expect(await submitVerdict('a', 'v2', 'reject', 'check units', workspace)).toEqual({ ok: true, value: 'reject' })
  expect(JSON.parse(String(post.mock.calls[0]?.[1]?.body))).toEqual({
    task_id: 'a', verification_id: 'v2', verdict: 'reject', reason: 'check units', expected_workspace: workspace,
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

it('requires a terminal response for the task, workspace and cleanup', async () => {
  const removed = { ...task, task_deleted: true, workspace, status: 'deleted', errors: [] }
  for (const body of [
    { errors: [] }, { ...removed, task_id: 'b' }, { ...removed, task_deleted: false }, { ...removed, ok: false },
    { ...removed, error: 'denied' }, { ...removed, workspace: undefined },
    { ...removed, workspace: { ...workspace, masc_root: '/another/.masc' } },
    { ...removed, workspace: { ...workspace, base_path: '/another' } },
    { ...removed, status: 'pending' }, { ...removed, errors: ['unchecked'] },
    { ...removed, status: 'cleanup_failed', ok: false }, { ...removed, status: 'cleanup_failed', ok: false, errors: [' '] },
  ]) {
    mutationOutbox.clearAll()
    const post = reply(body)
    expect(await deleteTask('a', workspace)).toMatchObject({ ok: false, error: { kind: 'decode' } })
    expect(mutationOutbox.isTargetReconciling('task', 'a')).toBe(true)
    expect(post).toHaveBeenCalledTimes(1)
  }
  const post = reply(removed)
  expect(await deleteTask('a', workspace)).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
  expect(post).not.toHaveBeenCalled()
  expect(await deleteTask('a', workspace, { confirmRetry: true })).toEqual({
    ok: true, value: { status: 'deleted', unfinished: [] },
  })
  expect(JSON.parse(String(post.mock.calls[0]?.[1]?.body))).toEqual({ task_id: 'a', expected_workspace: workspace })
})

it('cannot clear a cancellation or a different workspace by confirming deletion', async () => {
  const res = { ...task, task_deleted: true, workspace, status: 'deleted', errors: [] }
  const post = reply(res, 202)
  await deleteTask('a', workspace)
  expect(await deleteTask('a', { ...workspace, base_path: '/other' }, { confirmRetry: true }))
    .toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
  mutationOutbox.clearAll()
  await cancelTask('a', '', workspace)
  expect(await deleteTask('a', workspace, { confirmRetry: true }))
    .toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
  expect(post).toHaveBeenCalledTimes(2)
})

it('does not turn accepted-but-pending writes into task results', async () => {
  reply(answer, 202)
  expect((await submitVerdict('a', 'v2', 'reject', 'check units', workspace)).ok).toBe(false)
  reply({ ...task, task_id: 'b', action: 'cancel', noop: false }, 202)
  expect((await cancelTask('b', '', workspace)).ok).toBe(false)
  reply({ ...task, goal_id: 'go' }, 202)
  expect((await linkGoal('a', 'go', workspace)).ok).toBe(false)
})

it('accepts a Goal link only for this Task and Goal', async () => {
  reply({ ...task, goal_id: 'go' })
  expect(await linkGoal('a', 'go', workspace)).toEqual({ ok: true, value: 'go' })
  expect((await linkGoal('a', 'stop', workspace)).ok).toBe(false)
  expect((await linkGoal('b', 'go', workspace)).ok).toBe(false)
})
