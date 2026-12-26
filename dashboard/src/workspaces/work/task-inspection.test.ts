import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { readTaskInspection } from './task-inspection'

const OP = 'TaskInspectionQuery'

/** A Task as `Query.taskInspection` sends it, with the fields the list reads. */
function task(fields: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    id: btoa('Task:task-9'),
    taskId: 'task-9',
    title: 'Old work',
    description: '',
    priority: 2,
    createdAt: '',
    lastTransitionAt: '',
    goalId: null,
    contract: null,
    lifecycle: { __typename: 'TaskDone', assigneeName: 'sangsu' },
    unansweredRejection: null,
    flawRejections: [],
    handoff: null,
    ...fields,
  }
}

function answer(taskInspection: unknown): { data: { taskInspection: unknown } } {
  return { data: { taskInspection } }
}

function graphqlAnswer(body: unknown): { fetchImpl: typeof fetch; urls: string[] } {
  const urls: string[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls }
}

async function read(body: unknown, taskId = 'task-9') {
  const { fetchImpl } = graphqlAnswer(body)
  return readTaskInspection(taskId, { fetchImpl })
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('readTaskInspection', () => {
  it('asks Query.taskInspection for the id as it was given', async () => {
    const { fetchImpl, urls } = graphqlAnswer(answer({ __typename: 'TaskInspectionNotObserved', taskId: 'task-9' }))
    await readTaskInspection(' task-9 ', { fetchImpl })
    expect(urls).toHaveLength(1)
    expect(urls[0]).toContain(`operationName=${OP}`)
    expect(JSON.parse(new URL(urls[0]!, 'http://localhost').searchParams.get('variables')!)).toEqual({ taskId: ' task-9 ' })
  })

  it.each([
    ['TaskInspectionBacklog', 'backlog'],
    ['TaskInspectionArchive', 'archive'],
  ] as const)('reads the task %s holds the way the list reads a row', async (typename, observation) => {
    const res = await read(answer({ __typename: typename, taskId: 'task-9', task: task() }))
    expect(res).toEqual({
      ok: true,
      value: {
        observation,
        task: {
          id: 'task-9',
          title: 'Old work',
          description: null,
          criteria: null,
          priority: 2,
          status: 'Done',
          assignee: 'sangsu',
          goalId: null,
          verificationId: null,
          createdAt: null,
          updatedAt: null,
          cancelledBy: null,
          cancelReason: null,
          unansweredRejection: null,
          flawRejections: { kind: 'read', rows: [] },
          handoff: { kind: 'absent' },
        },
      },
    })
  })

  it('reads the archived criteria without requiring a verification submission', async () => {
    const res = await read(answer({
      __typename: 'TaskInspectionArchive',
      taskId: 'task-9',
      task: task({ contract: { completionContract: ['reopen', 'compare'], requiredEvidence: ['saved file'] } }),
    }))
    expect(res).toMatchObject({
      ok: true, value: { task: { criteria: { kind: 'read', completion: ['reopen', 'compare'], evidence: ['saved file'] } } },
    })
  })

  it('reads the rejection nobody answered on a found task', async () => {
    const res = await read(answer({
      __typename: 'TaskInspectionArchive',
      taskId: 'task-9',
      task: task({
        lifecycle: { __typename: 'TaskInProgress', assigneeName: 'sangsu' },
        unansweredRejection: { committedAt: '2026-12-01T00:00:00Z', delivery: 'DELIVERED' },
      }),
    }))
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value).toMatchObject({
      task: { unansweredRejection: { kind: 'read', committedAtMs: Date.parse('2026-12-01T00:00:00Z'), delivery: 'delivered' } },
    })
  })

  it('keeps a rejection whose time or delivery does not read, and does not time it', async () => {
    for (const unansweredRejection of [
      { committedAt: 'not a time', delivery: 'DELIVERED' },
      { committedAt: '', delivery: 'AWAITING_DELIVERY' },
      { committedAt: '2026-12-01T00:00:00Z', delivery: 'READ' },
    ]) {
      const res = await read(answer({
        __typename: 'TaskInspectionBacklog',
        taskId: 'task-9',
        task: task({ lifecycle: { __typename: 'TaskInProgress', assigneeName: 'sangsu' }, unansweredRejection }),
      }))
      if (!res.ok) throw new Error(res.error.message)
      expect(res.value).toMatchObject({ task: { unansweredRejection: { kind: 'unreadable' } } })
    }
  })

  it.each([
    ['REQUIRED', 'required'],
    ['VERIFIED', 'verified'],
  ] as const)('reads a deletion record whose cleanup is %s', async (cleanup, word) => {
    const res = await read(answer({
      __typename: 'TaskInspectionDeletionRecorded', taskId: 'task-9', requestedAt: 'last week', cleanup,
    }))
    expect(res).toEqual({ ok: true, value: { observation: 'deletion_recorded', requestedAt: 'last week', cleanup: word } })
  })

  it('reads a task the workspace does not hold', async () => {
    expect(await read(answer({ __typename: 'TaskInspectionNotObserved', taskId: 'task-9' })))
      .toEqual({ ok: true, value: { observation: 'not_observed' } })
  })

  it('takes the answer for the id as the server trims it', async () => {
    for (const blank of [' ', '\t', '\n', '\f', '\r']) {
      const res = await read(answer({ __typename: 'TaskInspectionArchive', taskId: 'task-9', task: task() }), `${blank}task-9${blank}`)
      expect(res.ok && res.value.observation).toBe('archive')
    }
    // OCaml's String.trim leaves a no-break space, so the server looks up the
    // longer id and answers with it.
    const longer = '\u00a0task-9'
    expect(await read(answer({ __typename: 'TaskInspectionNotObserved', taskId: longer }), longer))
      .toEqual({ ok: true, value: { observation: 'not_observed' } })
    expect((await read(answer({ __typename: 'TaskInspectionArchive', taskId: 'task-9', task: task() }), longer)).ok)
      .toBe(false)
  })

  it.each([
    ['TaskInspectionInvalidRequest', 'task_id is required', 'task_inspection_invalid_request'],
    ['TaskInspectionUnavailable', 'task detail unavailable', 'task_inspection_unavailable'],
  ])('fails with the words of %s', async (typename, detail, code) => {
    const res = await read(answer({ __typename: typename, detail }))
    expect(res).toEqual({ ok: false, error: expect.objectContaining({ code, message: detail }) })
  })

  it.each([
    ['an answer about another task', answer({ __typename: 'TaskInspectionNotObserved', taskId: 'task-10' })],
    ['a found row that is another task', answer({
      __typename: 'TaskInspectionBacklog', taskId: 'task-9', task: task({ id: btoa('Task:task-10'), taskId: 'task-10' }),
    })],
    ['a found row in a state this build does not know', answer({
      __typename: 'TaskInspectionArchive', taskId: 'task-9', task: task({ lifecycle: { __typename: 'TaskParked' } }),
    })],
    ['a deletion with a blank request time', answer({
      __typename: 'TaskInspectionDeletionRecorded', taskId: 'task-9', requestedAt: ' ', cleanup: 'VERIFIED',
    })],
    ['a deletion with an unknown cleanup', answer({
      __typename: 'TaskInspectionDeletionRecorded', taskId: 'task-9', requestedAt: '2026-12-01T00:00:00Z', cleanup: 'PENDING',
    })],
    ['a location this build does not know', answer({ __typename: 'TaskInspectionRecoveryCopy', taskId: 'task-9' })],
    ['no answer', answer(null)],
  ])('refuses %s', async (_label, body) => {
    expect(await read(body)).toEqual({ ok: false, error: expect.objectContaining({ code: 'decode_failed' }) })
  })
})
