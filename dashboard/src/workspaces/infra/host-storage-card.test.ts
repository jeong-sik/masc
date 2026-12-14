import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import {
  getRelayEnvironment,
  RelayTransportError,
  resetRelayEnvironmentForTest,
} from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { ObserverFrame } from '../../core/observer'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import {
  diskPressureSummary,
  installHostDiskObservation,
  mapRelayHostDiskObservation,
  resetShellStateForTests,
  updateHostDiskObservation,
} from '../../shell/shell-state'
import { TopBar } from '../../shell/top-bar'
import {
  HostStorageCard,
  mapRelayRuntimeObservablesStores,
  preloadHostStorageObservables,
} from './host-storage-card'

const GIB = 1024 * 1024 * 1024

const frameListeners = new Set<(frame: ObserverFrame) => void>()
const reconnectListeners = new Set<() => void>()

// Failed-read retries get delays no other timer here uses, so the test can
// tell them apart from the read's GET deadline (DEFAULT_GET_TIMEOUT_MS).
// Hoisted with the mock: modules imported above read these constants first.
const { RETRY_DELAY_BASE_MS, RETRY_JITTER_MS } = vi.hoisted(() => ({
  RETRY_DELAY_BASE_MS: 3_600_000,
  RETRY_JITTER_MS: 1_000,
}))
vi.mock('../../config/constants', async () => ({
  ...await vi.importActual<typeof import('../../config/constants')>('../../config/constants'),
  TRANSPORT_RETRY_BASE_MS: RETRY_DELAY_BASE_MS,
  TRANSPORT_RETRY_MAX_MS: RETRY_DELAY_BASE_MS * 4,
  TRANSPORT_RETRY_JITTER_MS: RETRY_JITTER_MS,
}))

vi.mock('../../core/observer', async () => {
  const actual = await vi.importActual<typeof import('../../core/observer')>('../../core/observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    },
    subscribeObserverReconnect: (listener: () => void) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    },
  }
})

/** The frame the server sends when it has published a rebuilt Shell. */
function observation(topic: string): ObserverFrame {
  const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['workspace'] }
  return { id: null, event: 'message', data, raw: JSON.stringify(data) }
}

function makeObservablesPayload(storeCount: number) {
  const stores = Array.from({ length: storeCount }, (_, i) => ({
    store: `store-${i + 1}`,
    observedAt: 1_700_000_000,
    read: {
      __typename: 'RuntimeStoreComplete',
      bytes: String((i + 1) * 10 * 1024 * 1024),
      files: (i + 1) * 3,
    },
  }))
  return {
    data: {
      runtimeObservables: {
        stores,
      },
    },
  }
}

describe('HostStorageCard & TopBar disk pressure telemetry', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resetShellStateForTests()
    resetRouterForTests()
    frameListeners.clear()
    reconnectListeners.clear()
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resetShellStateForTests()
    resetRouterForTests()
  })

  it('colors the capacity bar by the server\'s judgement, keeps mount metadata in its tooltip, and sorts .masc stores', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeObservablesPayload(3))))

    const view = render(html`
      <${HostStorageCard}
        hostStorage=${{
          masc_root: '/srv/.masc',
          mode: 'observation_only',
          status: 'ok',
          storage_space_exhaustion_observations_total: 0,
          last_storage_space_exhaustion_ts: null,
          filesystem: {
            path: '/srv/.masc',
            filesystem: '/dev/disk3s5',
            mounted_on: '/System/Volumes/Data',
            total_bytes: 500 * GIB,
            used_bytes: 420 * GIB,
            available_bytes: 80 * GIB,
            capacity_percent: 84.0,
            available_percent: 16.0,
          },
        }}
      />
    `)

    // 16% free is fine by the server's measure, though 84% used crossed the old
    // screen-side 80% line: the badge says what the server says.
    expect(view.getByTestId('host-storage-status-badge').getAttribute('data-tone')).toBe('ok')
    expect(view.getByTestId('host-storage-capacity').textContent).toContain('80.0 GiB 사용 가능 / 500.0 GiB 전체')
    expect(view.getByTestId('host-storage-capacity').textContent).toContain('84.0%')
    // Mount and device paths stay off the card and show on hover.
    const capacity = view.getByTestId('host-storage-capacity')
    expect(capacity.textContent).not.toContain('/System/Volumes/Data')
    expect(capacity.textContent).not.toContain('/dev/disk3s5')
    expect(capacity.getAttribute('title')).toContain('/System/Volumes/Data')
    expect(capacity.getAttribute('title')).toContain('/dev/disk3s5')
    expect(view.container.textContent).not.toContain('observation_only')
    expect(view.queryByTestId('host-storage-enospc-alert')).toBeNull()

    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-3')
    })
    // Sorted descending by bytes: store-3 (30 MiB) appears before store-1 (10 MiB)
    const rows = Array.from(view.container.querySelectorAll('.hst-store-table tbody tr'))
    expect(rows).toHaveLength(3)
    expect(rows[0]!.textContent).toContain('store-3')
    expect(rows[2]!.textContent).toContain('store-1')
  })

  it('withdraws the total and percentages when a refresh observes incomplete stores', async () => {
    const observedAt = 1_700_000_060
    const next = {
      data: {
        runtimeObservables: {
          stores: [
            { store: 'tool_calls', observedAt, read: { __typename: 'RuntimeStoreComplete', bytes: '0', files: 0 } },
            { store: 'telemetry', observedAt, read: { __typename: 'RuntimeStorePartial', observedBytes: '128', observedFiles: 1, reasons: ['DEPTH_LIMIT'] } },
            { store: 'logs', observedAt, read: { __typename: 'RuntimeStoreMissing', missing: true } },
            { store: 'keepers', observedAt, read: { __typename: 'RuntimeStoreUnavailable', reason: 'ROOT_READ_FAILED' } },
          ],
        },
      },
    }
    const fetcher = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(Response.json(makeObservablesPayload(1)))
      .mockResolvedValueOnce(Response.json(next))
    vi.stubGlobal('fetch', fetcher)
    const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
    const toggle = view.getByTestId('host-storage-stores-toggle')
    await waitFor(() => expect(toggle.textContent).toContain('10.0 MiB'))
    expect(view.getByText('100%')).toBeTruthy()
    expect(view.getByRole('columnheader', { name: /비중/ })).toBeTruthy()

    fireEvent.click(view.getByRole('button', { name: '런타임 저장소 새로고침' }))
    await waitFor(() => expect(toggle.textContent).toContain('4개 중 2개 집계 미완료'))
    expect(view.getByText('부분 집계 · 128 B')).toBeTruthy()
    expect(view.getByText('탐색 깊이 제한')).toBeTruthy()
    expect(view.getByText('경로 없음')).toBeTruthy()
    expect(view.getByText('저장소 경로 읽기 실패')).toBeTruthy()
    expect(view.getByText('0 B')).toBeTruthy()
    expect(view.queryByText('100%')).toBeNull()
    expect(view.queryByRole('columnheader', { name: /비중/ })).toBeNull()
    expect(view.getByRole('rowheader', { name: 'telemetry' })).toBeTruthy()
    expect(view.queryByText('store-1')).toBeNull()
  })

  it('omits unavailable usage and raw data, but reports an observed zero as a meter', () => {
    const inspect = vi.fn()
    const card = (hostStorage: Record<string, unknown> | null) => html`
      <${HostStorageCard} hostStorage=${hostStorage} fetchObservables=${false} onInspect=${inspect} />
    `
    const view = render(card(null))
    expect(view.queryByTestId('sandbox-host-storage-toggle')).toBeNull()
    view.rerender(card({ status: 'ok', filesystem: { available_bytes: 4 * GIB } }))
    expect(view.queryByRole('meter')).toBeNull()
    const disk = { status: 'ok', filesystem: { capacity_percent: 0 } }
    view.rerender(card(disk))
    expect(view.getByRole('meter').getAttribute('aria-valuenow')).toBe('0')
    expect(view.queryByTestId('sandbox-host-storage-body')).toBeNull()
    fireEvent.click(view.getByTestId('sandbox-host-storage-toggle'))
    const body = view.getByTestId('sandbox-host-storage-body')
    expect(body.textContent).toContain('capacity_percent')
    fireEvent.click(view.getByRole('button', { name: '패널에서 열기' }))
    expect(inspect).toHaveBeenCalledWith(expect.objectContaining({ data: disk, kind: 'host_storage' }))
  })

  it('renders ENOSPC alert banner when the server judges the exhaustion recent and collapses >5 store rows by default', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeObservablesPayload(7))))
    const recentTs = Math.floor(Date.now() / 1000) - 60

    const view = render(html`
      <${HostStorageCard}
        hostStorage=${{
          status: 'error',
          health_status: 'exhausted_enospc',
          status_reasons: ['enospc observed'],
          storage_space_exhaustion_observations_total: 2,
          last_storage_space_exhaustion_ts: recentTs,
          filesystem: {
            path: '/srv/.masc',
            filesystem: '/dev/nvme0n1',
            mounted_on: '/',
            total_bytes: 100 * GIB,
            used_bytes: 95 * GIB,
            available_bytes: 5 * GIB,
            capacity_percent: 95.0,
            available_percent: 5.0,
          },
        }}
      />
    `)

    expect(view.getByTestId('host-storage-status-badge').getAttribute('data-tone')).toBe('bad')
    expect(view.getByTestId('host-storage-enospc-alert').textContent).toContain('ENOSPC')
    expect(view.getByTestId('host-storage-enospc-alert').textContent).toContain('2')
    // A reason this build does not know shows as the server wrote it.
    expect(view.getByTestId('host-storage-reasons').textContent).toContain('enospc observed')

    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-toggle').textContent).toContain('7개 · 280.0 MiB')
    })
    expect(view.getByTestId('host-storage-stores-toggle').getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByTestId('host-storage-stores-body')).toBeNull()

    fireEvent.click(view.getByTestId('host-storage-stores-toggle'))
    expect(view.getByTestId('host-storage-stores-body').querySelectorAll('tbody tr')).toHaveLength(7)
  })

  it('downgrades stale ENOSPC cumulative observations to non-alert history when filesystem is healthy', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeObservablesPayload(2))))
    const staleTs = Math.floor(Date.now() / 1000) - 7200
    const recoveredPayload = {
      status: 'ok',
      health_status: 'healthy',
      storage_space_exhaustion_observations_total: 3,
      last_storage_space_exhaustion_ts: staleTs,
      filesystem: {
        path: '/srv/.masc',
        filesystem: '/dev/nvme0n1',
        mounted_on: '/',
        total_bytes: 100 * GIB,
        used_bytes: 42 * GIB,
        available_bytes: 58 * GIB,
        capacity_percent: 42.0,
        available_percent: 58.0,
      },
    }

    updateHostDiskObservation(recoveredPayload)
    expect(diskPressureSummary.value.level).toBe('ok')

    const topBarView = render(html`<${TopBar} />`)
    expect(topBarView.queryByTestId('topbar-disk-pressure-pill')).toBeNull()
    topBarView.unmount()

    const cardView = render(html`<${HostStorageCard} hostStorage=${recoveredPayload} />`)
    expect(cardView.getByTestId('host-storage-status-badge').getAttribute('data-tone')).toBe('ok')
    expect(cardView.queryByTestId('host-storage-enospc-alert')).toBeNull()
    expect(cardView.getByTestId('host-storage-enospc-history').textContent).toContain('3')
  })


  it('follows the server on whether an ENOSPC is recent, not the browser clock', () => {
    const lastExhaustionTs = Math.floor(Date.now() / 1000) - 885
    const disk = (health_status: string, status: string) => ({
      status,
      health_status,
      storage_space_exhaustion_observations_total: 2,
      last_storage_space_exhaustion_ts: lastExhaustionTs,
      filesystem: { capacity_percent: 42.0 },
    })

    // The server ended the window by its own clock; the browser's says 885 s.
    updateHostDiskObservation(disk('healthy', 'ok'))
    expect(diskPressureSummary.value.level).toBe('ok')

    // The server still counts it as recent even if the browser's clock is ahead.
    updateHostDiskObservation({ ...disk('exhausted_enospc', 'error'), last_storage_space_exhaustion_ts: 1 })
    expect(diskPressureSummary.value.level).toBe('exhausted')
    expect(diskPressureSummary.value.label).toBe('ENOSPC ×2')
  })

  it('uses server critical status below 80% and refreshes recovery without mounting Pulse', async () => {
    resetRouterForTests('/infra/sandboxes')
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    authSession.value = makeSignedInSession({ role: 'admin' })
    const gqlDiskShell = (
      status: 'OK' | 'WARNING' | 'CRITICAL' | 'ERROR' | 'UNAVAILABLE',
      capacityPercent: number,
      totalBytes = 8 * GIB,
      availableBytes = 1.8 * GIB,
    ) => ({
      data: {
        dashboardShell: {
          diskObservation: {
            mascRoot: '/srv/.masc',
            status,
            healthStatus: status === 'CRITICAL' ? 'CRITICAL_SPACE' : 'HEALTHY',
            statusReasons: status === 'CRITICAL' ? ['CRITICAL_DISK_SPACE'] : [],
            exhaustionTotal: 0,
            lastExhaustionTs: null,
            filesystem: {
              __typename: 'DashboardShellDiskFilesystemMeasured',
              path: '/srv/.masc',
              filesystem: '/dev/nvme0n1',
              mountedOn: '/',
              totalBytes: String(totalBytes),
              usedBytes: String(Math.max(0, totalBytes - availableBytes)),
              availableBytes: String(availableBytes),
              capacityPercent,
              availablePercent: 100 - capacityPercent,
            },
          },
        },
      },
    })
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(Response.json(gqlDiskShell('CRITICAL', 77.5)))
      .mockImplementationOnce(async () => Response.json(gqlDiskShell('OK', 40)))

    const stop = installHostDiskObservation(fetchImpl)
    try {
      const view = render(html`<${TopBar} />`)
      const pill = await view.findByTestId('topbar-disk-pressure-pill')
      expect(pill.getAttribute('data-disk-level')).toBe('critical')
      const firstUrl = String(fetchImpl.mock.calls[0]?.[0] ?? '')
      expect(firstUrl.startsWith('/graphql?')).toBe(true)
      expect(firstUrl).toContain('operationName=ShellStateHostDiskObservationQuery')

      document.dispatchEvent(new Event('visibilitychange'))
      await waitFor(() => expect(view.queryByTestId('topbar-disk-pressure-pill')).toBeNull())
      expect(fetchImpl).toHaveBeenCalledTimes(2)
    } finally {
      stop()
    }
  })

  it('reads the disk again when the server publishes a rebuilt Shell, not on a timer', async () => {
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    authSession.value = makeSignedInSession({ role: 'admin' })
    // The level is the server's: each reading carries the status it would send.
    const shell = (capacityPercent: number, status: 'OK' | 'WARNING' | 'CRITICAL' = 'OK') =>
      Response.json({
        data: {
          dashboardShell: {
            diskObservation: {
              mascRoot: '/srv/.masc',
              status,
              healthStatus: status === 'CRITICAL' ? 'CRITICAL_SPACE' : status === 'WARNING' ? 'LOW_SPACE' : 'HEALTHY',
              statusReasons: [],
              exhaustionTotal: 0,
              lastExhaustionTs: null,
              filesystem: {
                __typename: 'DashboardShellDiskFilesystemMeasured',
                path: '/srv/.masc',
                filesystem: '/dev/nvme0n1',
                mountedOn: '/',
                totalBytes: String(100 * GIB),
                usedBytes: String(Math.round(capacityPercent) * GIB),
                availableBytes: String(Math.round(100 - capacityPercent) * GIB),
                capacityPercent,
                availablePercent: 100 - capacityPercent,
              },
            },
          },
        },
      })
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(shell(40))
      .mockResolvedValueOnce(shell(86, 'WARNING'))
      .mockResolvedValueOnce(shell(92, 'CRITICAL'))
    const intervals = vi.spyOn(globalThis, 'setInterval')
    const timeouts = vi.spyOn(globalThis, 'setTimeout')
    const stop = installHostDiskObservation(fetchImpl)
    expect(intervals).not.toHaveBeenCalled()
    // The only timer is the open read's deadline, cleared when it answers.
    expect(timeouts.mock.calls.map(([, ms]) => ms)).toEqual([DEFAULT_GET_TIMEOUT_MS])
    intervals.mockRestore()
    timeouts.mockRestore()
    try {
      await waitFor(() => expect(diskPressureSummary.value.label).toBe('디스크 40%'))
      for (const listener of frameListeners) listener(observation('tool_metrics'))
      await Promise.resolve()
      expect(fetchImpl).toHaveBeenCalledTimes(1)

      for (const listener of frameListeners) listener(observation('runtime_resolved'))
      await waitFor(() => expect(diskPressureSummary.value.level).toBe('warning'))
      expect(fetchImpl).toHaveBeenCalledTimes(2)

      // A reconnect may have dropped an announcement.
      for (const listener of reconnectListeners) listener()
      await waitFor(() => expect(diskPressureSummary.value.level).toBe('critical'))
      expect(fetchImpl).toHaveBeenCalledTimes(3)
    } finally {
      stop()
    }
    expect(frameListeners.size).toBe(0)
    expect(reconnectListeners.size).toBe(0)
  })

  /**
   * Holds failed-read retries and read deadlines instead of starting them,
   * and notes which were cancelled.
   */
  function holdRetries() {
    const realSetTimeout = globalThis.setTimeout
    const realClearTimeout = globalThis.clearTimeout
    type Held = { id: number, run: () => void, ms: number, cancelled: boolean }
    const owed: Held[] = []
    const deadlines: Held[] = []
    let nextId = 1_000_000
    const hold = (into: Held[], run: () => void, ms: number) => {
      const id = nextId
      nextId += 1
      into.push({ id, run, ms, cancelled: false })
      return id as unknown as ReturnType<typeof setTimeout>
    }
    const timeouts = vi.spyOn(globalThis, 'setTimeout').mockImplementation(((run: () => void, ms?: number) => {
      if (ms !== undefined && ms >= RETRY_DELAY_BASE_MS) return hold(owed, run, ms)
      if (ms === DEFAULT_GET_TIMEOUT_MS) return hold(deadlines, run, ms)
      return realSetTimeout(run, ms)
    }) as typeof setTimeout)
    const clears = vi.spyOn(globalThis, 'clearTimeout').mockImplementation(((id?: ReturnType<typeof setTimeout>) => {
      const entry = [...owed, ...deadlines].find(o => (o.id as unknown) === id)
      if (entry) entry.cancelled = true
      else realClearTimeout(id)
    }) as typeof clearTimeout)
    return { owed, deadlines, restore: () => { timeouts.mockRestore(); clears.mockRestore() } }
  }

  // The level is the server's: each reading carries the status it would send.
  const diskShell = (capacityPercent: number, status: 'OK' | 'WARNING' | 'CRITICAL' = 'OK') =>
    Response.json({
      data: {
        dashboardShell: {
          diskObservation: {
            mascRoot: '/srv/.masc',
            status,
            healthStatus: status === 'CRITICAL' ? 'CRITICAL_SPACE' : status === 'WARNING' ? 'LOW_SPACE' : 'HEALTHY',
            statusReasons: [],
            exhaustionTotal: 0,
            lastExhaustionTs: null,
            filesystem: {
              __typename: 'DashboardShellDiskFilesystemMeasured',
              path: '/srv/.masc',
              filesystem: '/dev/nvme0n1',
              mountedOn: '/',
              totalBytes: String(100 * GIB),
              usedBytes: String(Math.round(capacityPercent) * GIB),
              availableBytes: String(Math.round(100 - capacityPercent) * GIB),
              capacityPercent,
              availablePercent: 100 - capacityPercent,
            },
          },
        },
      },
    })
  const busy = () => new Response('busy', { status: 503 })
  const announce = () => { for (const listener of frameListeners) listener(observation('runtime_resolved')) }

  it('retries a failed disk read with the transport backoff, capped, and starts again after a success', async () => {
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    vi.spyOn(Math, 'random').mockReturnValue(0.5)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(diskShell(40))
      .mockResolvedValueOnce(busy())
      .mockResolvedValueOnce(busy())
      .mockResolvedValueOnce(busy())
      .mockResolvedValueOnce(busy())
      .mockResolvedValueOnce(diskShell(95, 'CRITICAL'))
      .mockResolvedValueOnce(busy())
    const { owed, restore } = holdRetries()
    const stop = installHostDiskObservation(fetchImpl)
    const jitter = RETRY_JITTER_MS / 2
    try {
      await waitFor(() => expect(diskPressureSummary.value.label).toBe('디스크 40%'))
      expect(owed).toHaveLength(0)

      announce()
      await waitFor(() => expect(owed).toHaveLength(1))
      expect(diskPressureSummary.value.label).toBe('디스크 40%')
      for (let n = 1; n < 4; n += 1) {
        owed[n - 1]!.run()
        await waitFor(() => expect(owed).toHaveLength(n + 1))
      }
      // Doubling from BASE, held at MAX (4 × BASE), each plus the jitter.
      expect(owed.map(o => o.ms)).toEqual([1, 2, 4, 4].map(k => k * RETRY_DELAY_BASE_MS + jitter))

      owed[3]!.run()
      await waitFor(() => expect(diskPressureSummary.value.level).toBe('critical'))
      expect(owed).toHaveLength(4)

      announce()
      await waitFor(() => expect(owed).toHaveLength(5))
      expect(owed[4]!.ms).toBe(RETRY_DELAY_BASE_MS + jitter)
      expect(fetchImpl).toHaveBeenCalledTimes(7)
    } finally {
      stop()
      restore()
    }
  })

  it('does not retry a read the server refuses for good', async () => {
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(diskShell(40))
      .mockResolvedValueOnce(new Response('gone', { status: 404 }))
    const { owed, restore } = holdRetries()
    const stop = installHostDiskObservation(fetchImpl)
    try {
      await waitFor(() => expect(diskPressureSummary.value.label).toBe('디스크 40%'))
      announce()
      await waitFor(() => expect(fetchImpl).toHaveBeenCalledTimes(2))
      await new Promise(resolve => setTimeout(resolve, 0))
      expect(owed).toHaveLength(0)
    } finally {
      stop()
      restore()
    }
  })

  it('retries a read that passes its deadline', async () => {
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(diskShell(40))
      .mockImplementationOnce(() => new Promise<Response>(() => {}))
      .mockResolvedValueOnce(diskShell(95, 'CRITICAL'))
    const { owed, deadlines, restore } = holdRetries()
    const stop = installHostDiskObservation(fetchImpl)
    const open = () => deadlines.filter(d => !d.cancelled)
    try {
      await waitFor(() => expect(diskPressureSummary.value.label).toBe('디스크 40%'))
      announce()
      await waitFor(() => expect(open()).toHaveLength(1))
      expect(owed).toHaveLength(0)

      open()[0]!.run()
      await waitFor(() => expect(owed).toHaveLength(1))
      owed[0]!.run()
      await waitFor(() => expect(diskPressureSummary.value.level).toBe('critical'))
      expect(fetchImpl).toHaveBeenCalledTimes(3)
    } finally {
      stop()
      restore()
    }
  })

  it('cancels an owed retry when the observation stops', async () => {
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(diskShell(40))
      .mockResolvedValueOnce(busy())
    const { owed, restore } = holdRetries()
    const stop = installHostDiskObservation(fetchImpl)
    try {
      await waitFor(() => expect(diskPressureSummary.value.label).toBe('디스크 40%'))
      announce()
      await waitFor(() => expect(owed).toHaveLength(1))
      expect(owed[0]!.cancelled).toBe(false)
    } finally {
      stop()
      restore()
    }
    expect(owed[0]!.cancelled).toBe(true)
  })

  it('reads once more after a read that announcements arrived during', async () => {
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    authSession.value = makeSignedInSession({ role: 'admin' })
    let answerFirst: (response: Response) => void = () => {}
    const fetchImpl = vi.fn<typeof fetch>()
      .mockImplementationOnce(() => new Promise<Response>(resolve => { answerFirst = resolve }))
      .mockResolvedValueOnce(diskShell(86, 'WARNING'))
    const stop = installHostDiskObservation(fetchImpl)
    try {
      await waitFor(() => expect(fetchImpl).toHaveBeenCalledTimes(1))
      announce()
      announce()
      expect(fetchImpl).toHaveBeenCalledTimes(1)
      answerFirst(diskShell(40))
      await waitFor(() => expect(diskPressureSummary.value.level).toBe('warning'))
      await new Promise(resolve => setTimeout(resolve, 0))
      expect(fetchImpl).toHaveBeenCalledTimes(2)
    } finally {
      stop()
    }
  })

  it('keeps TopBar completely silent when healthy and shows clickable warning pill when pressured', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    updateHostDiskObservation({
      status: 'ok',
      storage_space_exhaustion_observations_total: 0,
      filesystem: { capacity_percent: 45.0, available_bytes: 55 * GIB, total_bytes: 100 * GIB },
    })
    expect(diskPressureSummary.value.level).toBe('ok')

    const view = render(html`<${TopBar} />`)
    expect(view.queryByTestId('topbar-disk-pressure-pill')).toBeNull()

    updateHostDiskObservation({
      status: 'warning',
      storage_space_exhaustion_observations_total: 0,
      filesystem: { capacity_percent: 86.0, available_bytes: 14 * GIB, total_bytes: 100 * GIB },
    })
    expect(diskPressureSummary.value.level).toBe('warning')

    const pill = await view.findByTestId('topbar-disk-pressure-pill')
    expect(pill.getAttribute('data-disk-level')).toBe('warning')
    expect(pill.textContent).toContain('86%')

    fireEvent.click(pill)
    expect(currentRoute.value.workspace).toBe('observability')
    expect(currentRoute.value.subroute).toBe('sandboxes')
    expect(currentRoute.value.query.section).toBe('storage')
  })

  it('reports low space to workers without offering a locked admin route', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    updateHostDiskObservation({ status: 'warning', filesystem: { capacity_percent: 91 } })
    const view = render(html`<${TopBar} />`)
    const notice = await view.findByTestId('topbar-disk-pressure-pill')
    expect(notice.getAttribute('role')).toBe('status')
    expect(notice.textContent).toContain('91%')
    expect(notice.tabIndex).toBe(-1)
    const before = currentRoute.value
    fireEvent.click(notice)
    expect(currentRoute.value).toBe(before)
  })

  it('follows the server when it says the disk is fine, whatever the used share', async () => {
    const view = render(html`<${TopBar} />`)
    updateHostDiskObservation({
      status: 'warning',
      storage_space_exhaustion_observations_total: 0,
      filesystem: { capacity_percent: 86.0, available_bytes: 14 * GIB, total_bytes: 100 * GIB },
    })
    await view.findByTestId('topbar-disk-pressure-pill')

    updateHostDiskObservation({
      status: 'ok',
      health_status: 'healthy',
      storage_space_exhaustion_observations_total: 0,
      filesystem: { capacity_percent: 84.0, available_bytes: 16 * GIB, total_bytes: 100 * GIB },
    })
    expect(diskPressureSummary.value.level).toBe('ok')
    expect(diskPressureSummary.value.label).toBe('디스크 84%')
    await waitFor(() => expect(view.queryByTestId('topbar-disk-pressure-pill')).toBeNull())
  })

  it('reads a judgement it does not know, or none, as unread whatever the used share', () => {
    updateHostDiskObservation({ status: 'warming', filesystem: { capacity_percent: 95.0 } })
    expect(diskPressureSummary.value.level).toBe('unavailable')
    expect(diskPressureSummary.value.detail).toContain('warming')

    updateHostDiskObservation({ filesystem: { capacity_percent: 95.0 } })
    expect(diskPressureSummary.value.level).toBe('unavailable')
    expect(diskPressureSummary.value.label).toBe('디스크 상태 미확인')
  })

  it('rejects non-decimal or unsafe-integer byte strings and unknown Relay store tags', () => {
    const expectDecodeError = (fn: () => unknown) => {
      try {
        fn()
        throw new Error('expected RelayTransportError')
      } catch (err) {
        expect(err).toBeInstanceOf(RelayTransportError)
        expect((err as RelayTransportError).apiError.kind).toBe('decode')
        expect((err as RelayTransportError).apiError.retryable).toBe(false)
      }
    }

    expectDecodeError(() => mapRelayRuntimeObservablesStores([
      { store: 'logs', observedAt: 1, read: { __typename: 'RuntimeStoreComplete', bytes: '-1', files: 0 } },
    ]))
    expectDecodeError(() => mapRelayRuntimeObservablesStores([
      { store: 'logs', observedAt: 1, read: { __typename: 'RuntimeStoreComplete', bytes: '9007199254740992', files: 0 } },
    ]))
    expectDecodeError(() => mapRelayRuntimeObservablesStores([
      { store: 'logs', observedAt: 1, read: { __typename: 'RuntimeStorePartial', observedBytes: '12', observedFiles: 1, reasons: ['%future added value'] } },
    ]))
    expectDecodeError(() => mapRelayRuntimeObservablesStores([
      { store: 'logs', observedAt: 1, read: { __typename: 'RuntimeStoreUnavailable', reason: '%future added value' } },
    ]))
    expectDecodeError(() => mapRelayRuntimeObservablesStores([
      { store: 'logs', observedAt: 1, read: { __typename: '%other' } },
    ]))
  })

  it('preloadHostStorageObservables fires GET /graphql before mount and HostStorageCard consumes it with 1 total fetch', async () => {
    const fetcher = vi.fn<typeof fetch>(async () => Response.json(makeObservablesPayload(2)))
    vi.stubGlobal('fetch', fetcher)

    preloadHostStorageObservables()

    expect(fetcher).toHaveBeenCalledTimes(1)
    const firstUrl = String(fetcher.mock.calls[0]?.[0] ?? '')
    expect(firstUrl).toContain('/graphql?query=')

    const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-2')
    })
    expect(view.container.querySelectorAll('.hst-store-table tbody tr')).toHaveLength(2)
    expect(fetcher).toHaveBeenCalledTimes(1)
  })

  it('updates rendered rows live when commitLocalUpdate mutates runtimeObservables.stores with 0 network requests', async () => {
    const fetcher = vi.fn<typeof fetch>(async () => Response.json(makeObservablesPayload(2)))
    vi.stubGlobal('fetch', fetcher)

    const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-2')
    })
    expect(fetcher).toHaveBeenCalledTimes(1)

    act(() => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const observables = store.getRoot().getLinkedRecord('runtimeObservables')
        const stores = observables?.getLinkedRecords('stores')
        const firstStore = stores?.[0]
        const read = firstStore?.getLinkedRecord('read')
        firstStore?.setValue('store-mutated-live', 'store')
        read?.setValue(String(500 * 1024 * 1024), 'bytes')
        read?.setValue(77, 'files')
      })
    })

    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-mutated-live')
    })
    const rows = Array.from(view.container.querySelectorAll('.hst-store-table tbody tr'))
    expect(rows[0]!.textContent).toContain('store-mutated-live')
    expect(rows[0]!.textContent).toContain('500.0 MiB')
    expect(fetcher).toHaveBeenCalledTimes(1)
  })

  it('keeps existing rows mounted during in-flight refresh without Suspense unmount and updates on resolve', async () => {
    let resolveSecond!: (response: Response) => void
    const secondPayload = {
      data: {
        runtimeObservables: {
          stores: [
            {
              store: 'store-refreshed',
              observedAt: 1_700_000_999,
              read: { __typename: 'RuntimeStoreComplete', bytes: String(42 * 1024 * 1024), files: 9 },
            },
          ],
        },
      },
    }
    const fetcher = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(Response.json(makeObservablesPayload(2)))
      .mockImplementationOnce(() => new Promise<Response>((resolve) => { resolveSecond = resolve }))
    vi.stubGlobal('fetch', fetcher)

    const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-2')
    })
    const tableBeforeRefresh = view.container.querySelector('.hst-store-table')
    expect(tableBeforeRefresh).not.toBeNull()

    const refreshBtn = view.getByRole('button', { name: '런타임 저장소 새로고침' })
    refreshBtn.focus()
    fireEvent.click(refreshBtn)

    await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(2))
    // Existing table and rows stay mounted in-place while refresh is in-flight.
    expect(view.container.querySelector('.hst-store-table')).toBe(tableBeforeRefresh)
    expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-2')
    expect(view.container.textContent).not.toContain('런타임 스토어 통계 수집 중…')
    expect(refreshBtn.getAttribute('aria-disabled')).toBe('true')
    expect(document.activeElement).toBe(refreshBtn)
    fireEvent.click(refreshBtn)
    expect(fetcher).toHaveBeenCalledTimes(2)

    resolveSecond(Response.json(secondPayload))

    await waitFor(() => {
      expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-refreshed')
    })
    expect(view.getByTestId('host-storage-stores-body').textContent).toContain('42.0 MiB')
    expect(refreshBtn.getAttribute('aria-disabled')).toBe('false')
  })

  it('keeps measured zero distinct from small shares and reserves 100% for all the measured bytes', async () => {
    const payload = makeObservablesPayload(3)
    for (const [i, row] of payload.data.runtimeObservables.stores.entries()) {
      row.read.bytes = ['0', '1', '9999'][i]!
    }
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(payload)))
    const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
    await view.findByText('>99%')
    expect(view.getByText('<1%')).toBeTruthy()
    expect(view.getAllByText('0%')).toHaveLength(1)
    expect(view.queryByText('100%')).toBeNull()
  })

  it('bounds the first store read, retry and refresh and accepts another press after a timeout', async () => {
    const clock = holdRetries()
    const silent = vi.spyOn(console, 'error').mockImplementation(() => {})
    const stalled = () => new Response(new ReadableStream(), { headers: { 'Content-Type': 'application/json' } })
    const fetcher = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(stalled())
      .mockResolvedValueOnce(stalled())
      .mockResolvedValueOnce(Response.json(makeObservablesPayload(2)))
      .mockResolvedValueOnce(stalled())
      .mockResolvedValueOnce(Response.json(makeObservablesPayload(1)))
    vi.stubGlobal('fetch', fetcher)
    try {
      const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
      const button = view.getByRole('button', { name: '런타임 저장소 새로고침' })
      const timeOut = async () => {
        expect(button.getAttribute('aria-busy')).toBe('true')
        expect(button.getAttribute('aria-disabled')).toBe('true')
        const before = fetcher.mock.calls.length
        fireEvent.click(button)
        expect(fetcher).toHaveBeenCalledTimes(before)
        const pending = clock.deadlines.filter(timer => !timer.cancelled)
        expect(pending).toHaveLength(1)
        await act(async () => { pending[0]!.run() })
        await waitFor(() => expect(button.getAttribute('aria-busy')).toBe('false'))
      }
      await timeOut()
      fireEvent.click(button)
      await timeOut()
      fireEvent.click(button)
      await view.findByText('store-2')
      fireEvent.click(button)
      await timeOut()
      expect(view.getByTestId('host-storage-refresh-error')).toBeTruthy()
      fireEvent.click(button)
      await waitFor(() => expect(view.queryByText('store-2')).toBeNull())
      expect(view.getByText('store-1')).toBeTruthy()
      expect(view.queryByTestId('host-storage-refresh-error')).toBeNull()
      expect(fetcher).toHaveBeenCalledTimes(5)
    } finally {
      silent.mockRestore()
      clock.restore()
    }
  })

  it('recovers StoresErrorBoundary and resets mid-refresh state when sessionEpoch advances', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const epoch2Payload = {
      data: {
        runtimeObservables: {
          stores: [
            {
              store: 'store-epoch-2',
              observedAt: 1_700_001_000,
              read: { __typename: 'RuntimeStoreComplete', bytes: String(12 * 1024 * 1024), files: 4 },
            },
          ],
        },
      },
    }
    const epoch3Payload = {
      data: {
        runtimeObservables: {
          stores: [
            {
              store: 'store-epoch-3',
              observedAt: 1_700_002_000,
              read: { __typename: 'RuntimeStoreComplete', bytes: String(24 * 1024 * 1024), files: 8 },
            },
          ],
        },
      },
    }
    const fetcher = vi.fn<typeof fetch>()
      // Epoch 1: initial GraphQL failure caught by StoresErrorBoundary
      .mockResolvedValueOnce(Response.json({ errors: [{ message: 'epoch-1 store error' }] }))
      // Epoch 2: succeeds cleanly after sessionEpoch bump
      .mockResolvedValueOnce(Response.json(epoch2Payload))
      // Epoch 2 mid-refresh: hangs until aborted by epoch 3 transition
      .mockImplementationOnce(() => new Promise<Response>(() => {}))
      // Epoch 3: loads fresh data and button stays enabled
      .mockResolvedValueOnce(Response.json(epoch3Payload))
    vi.stubGlobal('fetch', fetcher)

    try {
      const view = render(html`<${HostStorageCard} hostStorage=${null} />`)
      await waitFor(() => {
        expect(view.getByTestId('host-storage-stores-toggle').textContent).toContain('epoch-1 store error')
      })

      // Advancing sessionEpoch remounts StoresErrorBoundary and loads epoch 2 cleanly.
      act(() => {
        bumpSessionEpoch()
      })
      await waitFor(() => {
        expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-epoch-2')
      })

      // Start an in-flight refresh in epoch 2, then switch epoch mid-refresh.
      const refreshBtn = view.getByRole('button', { name: '런타임 저장소 새로고침' }) as HTMLButtonElement
      fireEvent.click(refreshBtn)
      await waitFor(() => expect(refreshBtn.getAttribute('aria-disabled')).toBe('true'))

      act(() => {
        bumpSessionEpoch()
      })
      await waitFor(() => {
        expect(view.getByTestId('host-storage-stores-body').textContent).toContain('store-epoch-3')
      })
      expect(refreshBtn.getAttribute('aria-disabled')).toBe('false')
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('disposes preloaded query on unmount and refetches fresh store sizes on tab re-entry remount', async () => {
    const secondPayload = {
      data: {
        runtimeObservables: {
          stores: [
            {
              store: 'store-reentered',
              observedAt: 1_700_003_000,
              read: { __typename: 'RuntimeStoreComplete', bytes: String(88 * 1024 * 1024), files: 15 },
            },
          ],
        },
      },
    }
    const fetcher = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(Response.json(makeObservablesPayload(2)))
      .mockResolvedValueOnce(Response.json(secondPayload))
    vi.stubGlobal('fetch', fetcher)

    const firstMount = render(html`<${HostStorageCard} hostStorage=${null} />`)
    await waitFor(() => {
      expect(firstMount.getByTestId('host-storage-stores-body').textContent).toContain('store-2')
    })
    expect(fetcher).toHaveBeenCalledTimes(1)

    firstMount.unmount()

    // Re-entering Infra Sandboxes triggers preload before remount; must fire a fresh GET /graphql.
    preloadHostStorageObservables()
    expect(fetcher).toHaveBeenCalledTimes(2)

    const secondMount = render(html`<${HostStorageCard} hostStorage=${null} />`)
    await waitFor(() => {
      expect(secondMount.getByTestId('host-storage-stores-body').textContent).toContain('store-reentered')
    })
    expect(secondMount.getByTestId('host-storage-stores-body').textContent).toContain('88.0 MiB')
    expect(fetcher).toHaveBeenCalledTimes(2)
  })

  it('recovers automatically on unmount and remount after an initial GET /graphql failure without manual refresh', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const recoveredPayload = {
      data: {
        runtimeObservables: {
          stores: [
            {
              store: 'store-recovered',
              observedAt: 1_700_004_000,
              read: { __typename: 'RuntimeStoreComplete', bytes: String(64 * 1024 * 1024), files: 12 },
            },
          ],
        },
      },
    }
    const fetcher = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(Response.json({ errors: [{ message: 'initial transient failure' }] }))
      .mockResolvedValueOnce(Response.json(recoveredPayload))
    vi.stubGlobal('fetch', fetcher)

    try {
      const failedMount = render(html`<${HostStorageCard} hostStorage=${null} />`)
      await waitFor(() => {
        expect(failedMount.getByTestId('host-storage-stores-toggle').textContent).toContain('initial transient failure')
      })
      expect(fetcher).toHaveBeenCalledTimes(1)

      failedMount.unmount()

      const recoveredMount = render(html`<${HostStorageCard} hostStorage=${null} />`)
      await waitFor(() => {
        expect(recoveredMount.getByTestId('host-storage-stores-body').textContent).toContain('store-recovered')
      })
      expect(recoveredMount.getByTestId('host-storage-stores-body').textContent).toContain('64.0 MiB')
      expect(fetcher).toHaveBeenCalledTimes(2)
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('maps GraphQL DashboardShellDiskObservation unions and enums exhaustively', () => {
    expect(mapRelayHostDiskObservation(null)).toBeNull()

    const measured = mapRelayHostDiskObservation({
      mascRoot: '/srv/.masc',
      status: 'ERROR',
      healthStatus: 'EXHAUSTED_ENOSPC',
      statusReasons: ['LOW_DISK_SPACE', 'STORAGE_SPACE_EXHAUSTED_ENOSPC', '%future added value'],
      exhaustionTotal: 4,
      lastExhaustionTs: 1_700_000_000,
      filesystem: {
        __typename: 'DashboardShellDiskFilesystemMeasured',
        path: '/srv/.masc',
        filesystem: '/dev/nvme0n1',
        mountedOn: '/',
        totalBytes: String(100 * GIB),
        usedBytes: String(95 * GIB),
        availableBytes: String(5 * GIB),
        capacityPercent: 95.0,
        availablePercent: 5.0,
      },
    })
    expect(measured).toEqual({
      mascRoot: '/srv/.masc',
      status: { kind: 'known', code: 'error' },
      healthStatus: 'exhausted_enospc',
      statusReasons: [
        { kind: 'known', code: 'low_disk_space' },
        { kind: 'known', code: 'storage_space_exhausted_enospc' },
        { kind: 'unknown', raw: '%future added value' },
      ],
      exhaustionTotal: 4,
      lastExhaustionTs: 1_700_000_000,
      filesystem: {
        path: '/srv/.masc',
        filesystem: '/dev/nvme0n1',
        mountedOn: '/',
        totalBytes: 100 * GIB,
        usedBytes: 95 * GIB,
        availableBytes: 5 * GIB,
        capacityPercent: 95.0,
        availablePercent: 5.0,
        error: null,
      },
    })

    const probeError = mapRelayHostDiskObservation({
      mascRoot: '/srv/.masc',
      status: 'UNAVAILABLE',
      healthStatus: 'PROBE_UNAVAILABLE',
      statusReasons: ['DISK_PROBE_UNAVAILABLE'],
      exhaustionTotal: 0,
      lastExhaustionTs: null,
      filesystem: {
        __typename: 'DashboardShellDiskFilesystemProbeError',
        error: 'statvfs failed',
      },
    })
    expect(probeError?.filesystem?.error).toBe('statvfs failed')
    expect(probeError?.status).toEqual({ kind: 'known', code: 'unavailable' })

    const unknownBranch = mapRelayHostDiskObservation({
      mascRoot: '/srv/.masc',
      status: '%future added value',
      healthStatus: '%future added value',
      statusReasons: [],
      exhaustionTotal: 0,
      lastExhaustionTs: null,
      filesystem: { __typename: '%other' },
    })
    expect(unknownBranch?.status).toEqual({ kind: 'unknown', raw: '%future added value' })
    expect(unknownBranch?.filesystem?.error).toContain('Unknown DashboardShellDiskFilesystem union member')
  })
})
