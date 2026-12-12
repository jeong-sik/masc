// @vitest-environment jsdom
import { act, cleanup, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { AddonsTab } from './addons-tab'

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('refreshes the selected installation after a start or stop at the same revision, even during an earlier read', async () => {
  authSession.value = makeSignedInSession()
  const events = new Set<observer.ObserverListener>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(f => {
    events.add(f)
    return () => events.delete(f)
  })
  const addon = { installationId: 'studio', workerRevision: 'rev' }
  const folder = { name: 'audio', path: '/test/audio', revision: 'v1', directoryVerified: true, grants: [], laneGrants: [] }
  let reads = 0
  let sequence = 0
  let phase: 'inactive' | 'starting' | 'applied' = 'inactive'
  const worker = {
    instance_id: 'current', incarnation: 'run', addon_id: 'shared-folders', run_id: 'demo',
    title: 'Shared folders', revision: 'pkg', runtime_presence: 'live', phase: { kind: 'attached' },
    configuration: { id: addon.installationId, revision: addon.workerRevision },
    rows_count: 0, action_schema: null, binding: { sources: [] }, visibility: { kind: 'operator' },
  }
  const inventory = (active: boolean) => Response.json({ data: {
    sharedStorage: [folder], sharedStorageAddons: active ? [addon] : [],
  } })
  let release!: (response: Response) => void
  const oldRead = new Promise<Response>(resolve => { release = resolve })
  vi.stubGlobal('fetch', async (request: RequestInfo | URL) => {
    const url = new URL(String(request), 'http://localhost')
    const enabled = phase !== 'inactive'
    if (url.pathname === '/api/v1/lane-addons') return Response.json({
      configuration: { directory: '/config', complete: true, issues: [], declarations: [{
        id: addon.installationId, source_path: '/config/studio.toml', enabled,
        package: { shared_storage: true }, desired_revision: addon.workerRevision,
        source_revision: 'source', instance_id: enabled ? worker.instance_id : null,
        application: phase === 'applied' ? { kind: phase, instance_id: worker.instance_id } : { kind: phase },
      }] },
      rows: [], coverage: [], instances: enabled ? [{ ...worker, observation_seq: sequence }] : [],
    })
    if (url.searchParams.get('operationName') === 'SharedStorageQuery') {
      reads++
      return phase === 'starting' ? oldRead : inventory(phase === 'applied')
    }
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    return Response.json({})
  })
  const notify = async () => {
    const data = { type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: worker.instance_id }
    const frame = { event: 'message', data, raw: '{}', id: null }
    await act(async () => {
      resourceCache.invalidateTopics(observer.extractObserverTopics(frame))
      for (const listener of events) listener(frame)
      await vi.runOnlyPendingTimersAsync()
    })
  }
  render(html`<${AddonsTab} subroute="addons" entityId="studio" onInspect=${vi.fn()} onNavigate=${vi.fn()} />`)
  const connect = () => screen.queryByRole('button', { name: 'audio 폴더 연결' })
  await screen.findByText('/test/audio')
  expect(connect()).toBeNull()
  vi.useFakeTimers()
  phase = 'starting'
  await notify()
  expect(reads).toBe(2)
  phase = 'applied'
  await notify()
  expect(connect()).toBeTruthy()
  await act(async () => release(inventory(false)))
  sequence++
  await notify()
  expect(reads).toBe(3)
  expect(connect()).toBeTruthy()
  phase = 'inactive'
  await notify()
  expect(connect()).toBeNull()
  expect(reads).toBe(4)
})
