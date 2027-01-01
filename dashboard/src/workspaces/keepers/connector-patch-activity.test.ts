import { cleanup, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { inJack, outJack } from '../../lib/patchbay-address'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { useConnectorPatchActivity } from './connector-patch-activity'

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  authSession.value = makeSignedInSession({ role: 'admin' })
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('keeps the observed queue and delivery failure when another queue cannot be read', async () => {
  const fromJack = outJack('domain:tasks', 'task_done')
  const toJack = inJack('group:team', 'broadcast')
  const fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (graphqlOperation(input, init) !== 'ConnectorPatchActivityQuery') throw new Error('Unexpected request')
    return Response.json({ data: { patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: ['ash'], oldestAt: 100, unreadableLineCount: 2 },
      patches: [{ id: 'news', name: '소식', revision: 'c'.repeat(64), cables: [{
        id: 'sent', fromJack, toJack, lastFiredAt: null, passage: {
          waiting: { rowCount: 7, oldestAt: 120 },
          undelivered: [
            { reason: 'GATE_SHUT', count: 11, lastAt: 130 },
            { reason: 'WRITER_FILTERED', count: 5, lastAt: 140 },
            { reason: 'GROUP_MEMBERS_UNREAD', count: 2, lastAt: 150 },
          ],
        },
      }] }],
    } } })
  })
  vi.stubGlobal('fetch', fetch)
  const { result } = renderHook(() => useConnectorPatchActivity())
  await waitFor(() => expect(result.current.read.kind).toBe('ready'))
  expect(result.current.read).toMatchObject({ kind: 'ready', value: {
    issue: expect.stringContaining('ash'),
    rows: [
      { patchId: 'news', from: fromJack, to: toJack, outcome: 'pending', ts: 120, status: '대기열에 남은 사건 7건',
        savedRevision: 'c'.repeat(64), retainedFrom: 100, unreadableLines: 2 },
      { patchId: 'news', from: fromJack, to: toJack, outcome: 'attention', ts: 150, status: '그룹 구성원을 읽지 못함 · 2건',
        savedRevision: 'c'.repeat(64), retainedFrom: 100, unreadableLines: 2 },
    ],
  } })
  expect(fetch).toHaveBeenCalledTimes(1)
})

it('an activity view without a patch source can open and refresh without requesting it', () => {
  const fetch = vi.fn()
  vi.stubGlobal('fetch', fetch)
  const { result } = renderHook(() => useConnectorPatchActivity(false))
  result.current.refresh()
  expect(result.current.read).toEqual({ kind: 'ready', value: { rows: [], issue: null } })
  expect(fetch).not.toHaveBeenCalled()
})
