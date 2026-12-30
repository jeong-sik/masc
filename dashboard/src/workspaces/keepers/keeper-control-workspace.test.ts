// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import {
  bootKeeperAction, clearKeeperHistoryAction, deleteKeeperAction, pauseKeeperAction, prepareKeeperDeletion,
  resetKeeperAction, resumeKeeperAction, shutdownKeeperAction,
} from './keeper-lifecycle-api'
import { setUpKeeperScreens } from './keeper-screens.test-fixture'

function recordChanges(read: () => Response) {
  const calls: { path: string; body: Record<string, unknown> }[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    if (isWorkspacePathsRead(input, init)) return read()
    if (init?.method === 'POST') {
      calls.push({ path: String(input), body: JSON.parse(String(init.body)) })
    }
    return Response.json({ error: 'missing response' }, { status: 502 })
  })
  return calls
}

describe('Keeper controls in the current workspace', () => {
  setUpKeeperScreens()

  it('includes both effective paths in each control, including purge', async () => {
    const calls = recordChanges(() => workspacePathsReply('/active'))
    await bootKeeperAction('alpha')
    await pauseKeeperAction('alpha')
    await resumeKeeperAction('alpha')
    await shutdownKeeperAction('alpha')
    await clearKeeperHistoryAction('alpha', 'operator')
    await resetKeeperAction('alpha')
    const target = await prepareKeeperDeletion('alpha', 'offline')
    if (!target.ok) throw new Error(target.error.message)
    await deleteKeeperAction(target.value, () => true)
    const expected_workspace = { base_path: '/active', masc_root: '/active/.masc' }
    expect(calls).toEqual([
      { path: '/api/v1/keepers/alpha/boot', body: { expected_workspace } },
      { path: '/api/v1/keepers/alpha/directive', body: { action: 'pause', expected_workspace } },
      { path: '/api/v1/keepers/alpha/directive',
        body: { action: 'resume', operator_operation_id: expect.any(String), expected_workspace } },
      { path: '/api/v1/keepers/alpha/shutdown', body: { expected_workspace } },
      { path: '/api/v1/keepers/alpha/clear', body: { reason: 'operator', expected_workspace } },
      { path: '/api/v1/keepers/alpha/reset', body: { expected_workspace } },
      { path: '/api/v1/dashboard/agents/purge', body: {
        agent_name: 'alpha', expected_target_kind: 'keeper', expected_workspace,
      } },
    ])
  })

  it.each(['failed', 'relative', 'account', 'workspace', 'server', 'epoch'] as const)(
    'sends no write if the workspace read is unsafe (%s)', async condition => {
      const calls = recordChanges(() => {
        switch (condition) {
          case 'failed': return Response.json({}, { status: 503 })
          case 'relative': return workspacePathsReply('relative')
          case 'account': authSession.value = makeSignedInSession({ accountId: 'other' }); break
          case 'workspace': authSession.value = makeSignedInSession({ workspaceId: 'other' }); break
          case 'server': authSession.value = { ...makeSignedInSession(), reportedWorkspaceId: 'other' }; break
          case 'epoch': bumpSessionEpoch(); break
        }
        return workspacePathsReply('/old')
      })
      const result = condition === 'relative' ? await prepareKeeperDeletion('alpha', 'offline') : await resetKeeperAction('alpha')
      expect(result).toMatchObject({ ok: false, error: { kind: 'validation', code: 'workspace_unavailable' } })
      expect(calls).toEqual([])
    },
  )

  it('a workspace refusal cannot settle a lost resume in the intended workspace', async () => {
    const seen: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/intended')
      seen.push(JSON.parse(String(init?.body)).operator_operation_id)
      if (seen.length === 2) return Response.json({ code: 'workspace_precondition_failed' }, { status: 409 })
      return Response.json({}, { status: 502 })
    })
    await resumeKeeperAction('alpha')
    const refused = await resumeKeeperAction('alpha')
    expect(refused).toMatchObject({ ok: false, error: { code: 'workspace_precondition_failed' } })
    await resumeKeeperAction('alpha')
    expect(seen).toHaveLength(3)
    expect(seen[0]).toBeTruthy()
    expect(new Set(seen).size).toBe(1)
  })

  it('does not carry a lost resume operation across workspaces', async () => {
    let path = '/first'
    const calls = recordChanges(() => workspacePathsReply(path))
    await resumeKeeperAction('alpha')
    resourceCache.clearAll()
    path = '/second'
    await resumeKeeperAction('alpha')
    expect(calls).toHaveLength(2)
    expect(calls[1]?.body.expected_workspace).toEqual({ base_path: path, masc_root: path + '/.masc' })
    expect(calls[1]?.body.operator_operation_id).not.toBe(calls[0]?.body.operator_operation_id)
  })
})
