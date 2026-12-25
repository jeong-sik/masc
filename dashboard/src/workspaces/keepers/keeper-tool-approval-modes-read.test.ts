// The Keeper header reads the tool approval modes again on the `tool_approval_mode` notice
// (RFC #60285 §3.4). A change to the approval waits or to the Gate queue does not read them.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ok } from '../../lib/result'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { followKeeperToolApprovalModes, loadKeeperToolApprovalModes } from './keeper-tool-approval-modes'

vi.mock(import('../../core/relay-environment'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchRelayQuery: vi.fn(),
}))

const notice = (topic: string, scope: unknown) =>
  ({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope })

describe('the tool approval modes read', () => {
  const frames = new Set<observer.ObserverListener>()
  const send = (data: unknown) => {
    for (const listener of [...frames]) listener({ id: null, event: 'message', raw: '', data })
  }
  const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length

  beforeEach(() => {
    resetAuthStateForTests()
    observer.resetObserverStateForTests()
    resourceCache.clearAll()
    vi.mocked(fetchRelayQuery).mockReset()
    vi.mocked(fetchRelayQuery).mockResolvedValue(ok({
      keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null },
    }) as never)
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frames.add(listener)
      return () => { frames.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(() => () => {})
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    frames.clear()
    resourceCache.clearAll()
  })

  it('reads once on a mode notice, and not on a waits or queue notice', async () => {
    const settle = () => new Promise((resolve) => setTimeout(resolve, 20))
    await loadKeeperToolApprovalModes('mount')
    expect(asked()).toBe(1)
    const stop = followKeeperToolApprovalModes()
    try {
      send(notice('tool_approval_waits', ['keeper', 'k1']))
      send(notice('gate_queue', ['workspace']))
      await settle()
      expect(asked()).toBe(1)
      send(notice('tool_approval_mode', ['keeper', 'k1']))
      await vi.waitFor(() => expect(asked()).toBe(2))
      await settle()
      expect(asked()).toBe(2)
    } finally {
      stop()
    }
    expect(frames.size).toBe(0)
  })
})
