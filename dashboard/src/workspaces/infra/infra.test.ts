import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
import { renderInShell } from '../../test-support/relay-shell'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  activeViewStreamKey,
  authSession,
  registerWorkspaceTargets,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
  selectWorkspace,
  setObserverSseInstanceId,
} from '../../core'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { observerConnected, startObserverStream } from '../../core/observer'
import { OBSERVER_INSTANCE_HEADER, OBSERVER_IDLE_TIMEOUT_HEADER } from '../../lib/observer-protocol'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { navigate, resetRouterForTests } from '../../routes/router'
import { HOST_STORAGE_PATH } from '../../routes/paths'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { isSandboxesFleetGqlUrl, sandboxesFleetFromLegacy } from '../../test-support/sandboxes-graphql'
import { isLogsReadGqlUrl, logsReadFromLegacy, logsReadVariables } from '../../test-support/logs-read-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { InfraWorkspace, type WorkspaceInspectPayload } from './index'
import type { KeeperCleanup } from './sandboxes-model'
import { ReposTab } from './repos-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function isReposGql(url: string): boolean {
  return graphqlOperation(url) === 'ReposReadsRepositoriesQuery'
}

function sandboxesGqlResponse(data: Record<string, unknown>, cleanup?: KeeperCleanup): Response {
  return jsonResponse(sandboxesFleetFromLegacy(data, cleanup))
}

function isPullsGql(url: string): boolean {
  return graphqlOperation(url) === 'ReposReadsRepositoryPullsQuery'
}

function gqlReposResponse(repositories: readonly unknown[]): Response {
  return jsonResponse({ data: { repositories } })
}

function gqlPullsResponse(repositories: readonly unknown[] = []): Response {
  return jsonResponse({
    data: {
      repositoryPulls: {
        reader: { __typename: 'PullsReaderReady', ready: true },
        keepers: { __typename: 'PullsKeepersListed', listed: true },
        repositoriesError: null,
        repositories,
      },
    },
  })
}

const TEST_LOG_INSTANCE = 'inst-live-infra.9'

function logsSseHeaders(idleTimeoutMs = 30_000): Record<string, string> {
  return {
    'Content-Type': 'text/event-stream',
    [OBSERVER_INSTANCE_HEADER]: TEST_LOG_INSTANCE,
    [OBSERVER_IDLE_TIMEOUT_HEADER]: String(idleTimeoutMs),
  }
}

function pendingSseResponse(): Response {
  const stream = new ReadableStream<Uint8Array>({
    start() { /* hold open until aborted */ },
  })
  return new Response(stream, {
    status: 200,
    headers: logsSseHeaders(),
  })
}

async function flushUi(ms = 30): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

describe('workspaces/infra', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    // Provide deterministic viewport height for @tanstack/virtual-core in happy-dom
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist') || this.classList.contains('dtable-scroll')) return 460
      return 0
    })
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist') || this.classList.contains('dtable-scroll')) return 1100
      return 0
    })
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetShellStateForTests()
    resetRouterForTests()
    releaseAllViewStreams()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    releaseAllViewStreams()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it.each(['pending', 'failed'] as const)('reads the measured inventory on a completion event after %s', async initial => {
    let inventoryReady = false
    let controller!: ReadableStreamDefaultController<Uint8Array>
    const stream = startObserverStream({ fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: c => { controller = c } }),
        { headers: observerHeaders }) })
    globalThis.fetch = vi.fn(async () => !inventoryReady && initial === 'failed'
      ? jsonResponse({ error: { code: 'store_unavailable', message: 'probe failed' } }, 503)
      : sandboxesGqlResponse(inventoryReady
        ? { probe_state: { kind: 'fresh', measured_at_unix: 1700000000 },
            summary: { microvm_declared: 0, microvm_running: 0, microvm_sockets_present: 0,
              microvm_shim_mismatch: 0, ssh_pools: 0, ssh_keepers: 0, ssh_unbound_keepers: 0,
              ssh_active_sessions: null, ssh_max_sessions: 0, docker_keepers: 0 },
            shim_parity: { status: 'undeclared' } }
        : { observation: 'pending' })) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    try {
      await vi.waitFor(() => {
        if (initial === 'failed') expect(container.querySelector('[role="alert"]')).not.toBeNull()
        else expect(container.textContent).toContain('샌드박스 관측 대기 중')
      })
      expect(container.querySelector('.ov-kpis')).toBeNull()
      inventoryReady = true
      controller.enqueue(new TextEncoder().encode('data: {"type":"tui_v2_dataset_changed","dataset":"infra_sandboxes"}\n\n'))
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="sandbox-probe-state"]')?.textContent).toContain('최신 측정')
      })
    } finally {
      controller.close()
      await stream
    }
  })

  it('reads the sandboxes again when the server reports a disk change', async () => {
    let controller!: ReadableStreamDefaultController<Uint8Array>
    const stream = startObserverStream({ fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: c => { controller = c } }),
        { headers: observerHeaders }) })
    // The tab mounts on a live stream, so its first read is the only one before the change.
    await vi.waitFor(() => expect(observerConnected.value).toBe(true))
    const sandboxReads = vi.fn()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isSandboxesFleetGqlUrl(String(input))) {
        sandboxReads()
        return sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1700000000 },
          summary: { ssh_keepers: 0 },
          shim_parity: { status: 'undeclared' },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    try {
      await vi.waitFor(() => expect(sandboxReads).toHaveBeenCalledTimes(1))
      await flushUi(40)
      expect(sandboxReads).toHaveBeenCalledTimes(1)
      controller.enqueue(new TextEncoder().encode(
        'data: {"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"host_disk","scope":["workspace"]}\n\n'))
      await vi.waitFor(() => expect(sandboxReads).toHaveBeenCalledTimes(2))
    } finally {
      controller.close()
      await stream
    }
  })

  it('unwraps V2Envelope on Sandboxes, renders shim_parity, unobserved_reasons, null ssh_active_sessions as "미보고", and triggers probe POST', async () => {
    const calls: { url: string; method: string }[] = []
    const gcObservedAt = Math.floor(Date.now() / 1000) - 3 * 3600
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = init?.method ?? 'GET'
      calls.push({ url, method })

      if (isSandboxesFleetGqlUrl(url) && method === 'GET') {
        return sandboxesGqlResponse({
            probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_000 },
            summary: {
              microvm_declared: 2,
              microvm_running: 2,
              microvm_sockets_present: 2,
              microvm_shim_mismatch: 0,
              ssh_pools: 1,
              ssh_keepers: 3,
              ssh_unbound_keepers: 0,
              ssh_active_sessions: null,
              ssh_max_sessions: 8,
              docker_keepers: 1,
            },
            shim_parity: {
              status: 'matched',
              build_identity: 'sha-abc123',
              shim_identity: 'sha-abc123',
              server_identity: 'sha-abc123',
            },
            microvm_guests: [{ keeper: 'sangsu', backend: 'apple_container', presence: 'present', shim_parity: { status: 'matched' } }],
            ssh_pools: [{
              pool_name: 'pool-a',
              host: 'ssh.internal',
              port: 22,
              active_sessions: null,
              max_sessions: 8,
              reachability: { status: 'reachable', rtt_ms: 14, measured_at_unix: 1_700_000_000 },
              keeper_sessions: [{ keeper: 'sangsu', last_dispatch: null }],
            }],
            ssh_unbound_keepers: [],
            docker_keepers: [{ keeper: 'dreamer', backend: 'docker', network_mode: 'inherit' }],
            volume_gc_report: {
              observed_at: gcObservedAt,
              outcome: 'reported',
              answer: {
                executed: false,
                image_given: true,
                foreign_volumes: [],
                keepers: [],
                unlisted_keepers: [],
                summary: { kept: 5, reclaim_candidates: 2, reclaimed: 0, reclaim_failed: 0 },
              },
            },
            host_storage: { masc_root: '/srv/.masc', mode: 'observation_only', status: 'ok', health_status: 'healthy' },
            unobserved_reasons: [{ scope: 'ssh_active_sessions', reason: 'multiplexer telemetry disabled' }],
          }, {
            pass: {
              startedAt: gcObservedAt, owners: 4, scheduled: 2, stillRunning: ['slow-keeper'], unreadable: [],
              steps: [
                { step: 'GUEST_BUILDS', enabled: true, selected: 1 },
                { step: 'REMOTE_WORKSPACE', enabled: false, selected: 0 },
              ],
            },
            results: [{
              keeper: 'sangsu', step: 'GUEST_BUILDS', outcome: 'FAILED', reason: 'exit=1: traceback',
              needsLook: true, removed: null, notRemoved: null, kept: null, freedBytes: null,
              availableBytes: null, finishedAt: gcObservedAt, reclaimedAt: null,
            }],
          })
      }
      if (url === '/api/v1/infra/sandboxes/probe' && method === 'POST') {
        return jsonResponse({ ok: true })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="sandbox-probe-state"]')).not.toBeNull()
    })

    const probeState = container.querySelector('[data-testid="sandbox-probe-state"]')!
    expect(probeState.textContent).toContain('최신 측정')
    expect(probeState.getAttribute('title')).toBe('fresh')
    expect(container.querySelector('[data-testid="sandbox-shim-parity"]')!.textContent).toContain('일치')
    // A scope and a reason this build does not know show as the server wrote them.
    const unobserved = container.querySelector('[data-testid="sandbox-unobserved-reasons"]')!.textContent
    expect(unobserved).toContain('ssh_active_sessions')
    expect(unobserved).toContain('multiplexer telemetry disabled')
    // ssh_active_sessions: null MUST display "미보고", never "0"
    expect(container.textContent).toContain('미보고 / 8')

    // Shim Parity starts collapsed when matched; expands on click to show identities
    const parityToggle = container.querySelector('[data-testid="sandbox-shim-parity-toggle"]') as HTMLButtonElement
    expect(parityToggle.getAttribute('aria-expanded')).toBe('false')
    expect(container.querySelector('[data-testid="sandbox-shim-parity-body"]')).toBeNull()
    parityToggle.click()
    await flushUi(10)
    expect(parityToggle.getAttribute('aria-expanded')).toBe('true')
    expect(container.querySelector('[data-testid="sandbox-shim-parity-body"]')?.textContent).toContain('sha-abc123')

    // Volume GC and Host Storage start collapsed. The GC line says what the
    // last pass counted and how long ago, never the epoch; the raw JSON opens on click.
    const volToggle = container.querySelector('[data-testid="sandbox-volume-gc-toggle"]') as HTMLButtonElement
    const hostToggle = container.querySelector('[data-testid="sandbox-host-storage-toggle"]') as HTMLButtonElement
    expect(volToggle.getAttribute('aria-expanded')).toBe('false')
    expect(volToggle.textContent).toContain('회수 후보 2 · 유지 5')
    expect(volToggle.textContent).toContain('3시간 전')
    expect(volToggle.textContent).not.toContain(String(gcObservedAt))
    expect(container.querySelector('[data-testid="sandbox-volume-gc-body"]')).toBeNull()
    expect(hostToggle.getAttribute('aria-expanded')).toBe('false')
    expect(hostToggle.textContent).not.toContain('masc_root')
    expect(container.querySelector('[data-testid="sandbox-host-storage-body"]')).toBeNull()
    volToggle.click()
    await flushUi(10)
    expect(container.querySelector('[data-testid="sandbox-volume-gc-body"] pre')?.textContent).toContain('"reclaim_candidates": 2')

    // A cleanup to look at opens by itself and names the Keeper and the reason.
    expect(container.querySelector('[data-testid="sandbox-cleanup-toggle"]')?.getAttribute('aria-expanded')).toBe('true')
    const cleanup = container.querySelector('[data-testid="sandbox-cleanup-body"]')!.textContent
    expect(cleanup).toContain('slow-keeper')
    expect(cleanup).toContain('exit=1: traceback')

    const probeBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('지금 프로브 실행'),
    ) as HTMLButtonElement
    probeBtn.click()
    await flushUi(30)

    expect(calls.some((c) => c.url === '/api/v1/infra/sandboxes/probe' && c.method === 'POST')).toBe(true)
    expect(shellToasts.value.some((t) => t.tone === 'success' && t.message.includes('샌드박스 프로브'))).toBe(true)
  })

  it('renders authoritative OCaml sandboxes wire objects without [object Object] for microvm_guests, ssh_pools, and docker_keepers', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isSandboxesFleetGqlUrl(url)) {
        return sandboxesGqlResponse({
            probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_100 },
            summary: {
              microvm_declared: 1,
              microvm_running: 1,
              microvm_sockets_present: 1,
              microvm_shim_mismatch: 1,
              ssh_pools: 2,
              ssh_keepers: 2,
              ssh_unbound_keepers: 0,
              ssh_active_sessions: null,
              ssh_max_sessions: 10,
              docker_keepers: 1,
            },
            shim_parity: {
              status: 'mismatch',
              shim_identity: 'sha-shim-1',
              server_identity: 'sha-srv-2',
            },
            microvm_guests: [
              {
                keeper: 'e-masc-the-leader',
                backend: 'apple_container',
                guest_name: 'masc-vm-e-masc-the-leader',
                presence: 'running',
                agent_socket: {
                  status: 'socket_present',
                  exists: true,
                  path_basename: 'agent.sock',
                },
                shim_parity: {
                  status: 'mismatch',
                  shim_identity: 'sha-shim-1',
                  server_identity: 'sha-srv-2',
                },
                network_mode: 'none',
                guest_size: { cpus: 2, memory_mib: 2048 },
                volume: { name: 'masc-work-leader', status: 'declared' },
              },
            ],
            ssh_pools: [
              {
                pool_name: 'mac-worker-1',
                host: '127.0.0.1',
                port: 2222,
                unix_user: 'dancer',
                remote_root: '/srv/masc',
                private_home: true,
                max_sessions: 8,
                active_sessions: null,
                reachability: { status: 'reachable', rtt_ms: 1.4, measured_at_unix: 1_700_000_100 },
                accounts: [{ unix_user: 'dancer', active_sessions: null, max_sessions: 8, keepers: ['alpha', 'beta'] }],
                keeper_sessions: [
                  { keeper: 'alpha', last_dispatch: null },
                  { keeper: 'beta', last_dispatch: null },
                ],
              },
              {
                pool_name: 'mac-worker-2',
                host: '127.0.0.1',
                port: 2223,
                unix_user: 'dancer',
                max_sessions: 2,
                active_sessions: null,
                reachability: { status: 'unreachable', detail: 'Connection refused', measured_at_unix: 1_700_000_100 },
                accounts: [{ unix_user: 'dancer', active_sessions: null, max_sessions: 2, keepers: [] }],
                keeper_sessions: [],
              },
            ],
            ssh_unbound_keepers: [],
            docker_keepers: [
              { keeper: 'dock-bot', backend: 'docker', network_mode: 'bridge' },
            ],
            volume_gc_report: null,
            host_storage: null,
            unobserved_reasons: [{ scope: 'remote_ssh_sessions', reason: 'ssh_active_sessions_unreported' }],
          })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(container.textContent ?? '').toContain('e-masc-the-leader')
    })

    const text = container.textContent ?? ''
    expect(text).not.toContain('[object Object]')
    // MicroVM OCaml wire fields rendered cleanly
    expect(text).toContain('e-masc-the-leader')
    expect(text).toContain('소켓 파일 있음')
    expect(text).not.toContain('소켓 정상')
    expect(text).toContain('불일치')
    expect(text).toContain('Apple 컨테이너 · 2코어 · 2048MiB · 네트워크 없음')
    // SSH pool OCaml wire fields rendered cleanly
    expect(text).toContain('mac-worker-1')
    expect(text).toContain('dancer@127.0.0.1:2222')
    expect(text).toContain('1.4ms')
    expect(text).toContain('mac-worker-2')
    expect(text).toContain('연결 불가')
    expect(text).toContain('미보고 / 8')
    // Docker OCaml wire fields rendered cleanly. `bridge` is no network mode
    // the server writes, so it shows as written, in the warning tone.
    expect(text).toContain('dock-bot')
    expect(container.querySelector('[data-testid="sandbox-docker"] .sbx-word[data-tone="warn"]')?.textContent).toContain('bridge')
    // Codes stay in tooltips; the screen says them in words.
    for (const code of ['apple_container', 'socket_present', 'mismatch', 'remote_ssh_sessions', 'ssh_active_sessions_unreported']) {
      expect(text).not.toContain(code)
    }
    const uncounted = container.querySelector('[data-testid="sandbox-unobserved-uncounted"]')?.textContent ?? ''
    expect(uncounted).toContain('SSH 활성 세션')
    expect(uncounted).toContain('서버가 아직 세지 않습니다')
    // One unit per tile: running over declared, then pools and their Keepers apart.
    expect(container.querySelector('[data-testid="sandbox-kpi-microvm"] .ov-kpi-v')?.textContent).toBe('1 / 1')
    expect(container.querySelector('[data-testid="sandbox-kpi-ssh-pools"] .ov-kpi-v')?.textContent).toBe('2')
    expect(container.querySelector('[data-testid="sandbox-kpi-ssh-keepers"] .ov-kpi-v')?.textContent).toBe('2')
    // Shim Parity mismatch auto-expands to expose mismatching identities
    expect(container.querySelector('[data-testid="sandbox-shim-parity-toggle"]')?.getAttribute('aria-expanded')).toBe('true')
    expect(container.querySelector('[data-testid="sandbox-shim-parity-body"]')?.textContent).toContain('sha-shim-1')
  })

  it('puts a disk warning first, says a shared column once above its table, and draws an empty table as one line', async () => {
    const GIB = 1024 * 1024 * 1024
    const guest = (keeper: string) => ({
      keeper,
      backend: 'apple_container',
      guest_name: `masc-vm-${keeper}`,
      presence: 'present',
      agent_socket: { status: 'socket_present', exists: true, path_basename: 'agent.sock' },
      shim_parity: { status: 'matched', build_identity: 'sha-1' },
      network_mode: 'inherit',
      guest_size: { cpus: 2, memory_mib: 2048 },
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_300 },
          summary: { ssh_keepers: 0 },
          shim_parity: { status: 'matched', build_identity: 'sha-1' },
          microvm_guests: [guest('alpha'), guest('beta')],
          ssh_pools: [],
          ssh_unbound_keepers: [],
          docker_keepers: [],
          volume_gc_report: null,
          host_storage: {
            masc_root: '/srv/.masc',
            status: 'warning',
            health_status: 'low_space',
            status_reasons: ['low_disk_space'],
            mode: 'observation_only',
            storage_space_exhaustion_observations_total: 0,
            last_storage_space_exhaustion_ts: null,
            filesystem: {
              path: '/srv/.masc',
              filesystem: '/dev/disk3s5',
              mounted_on: '/System/Volumes/Data',
              total_bytes: 500 * GIB,
              used_bytes: 430 * GIB,
              available_bytes: 70 * GIB,
              capacity_percent: 86,
              available_percent: 14,
            },
          },
          unobserved_reasons: [],
        })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="sandbox-disk-warning"]')).not.toBeNull())

    // The disk warning is the first line of the tab's body, with a bar.
    const warning = container.querySelector('[data-testid="sandbox-disk-warning"]')!
    expect(container.querySelector('.sbx-body')?.firstElementChild).toBe(warning)
    expect(warning.querySelector('[role="progressbar"]')?.getAttribute('aria-valuenow')).toBe('86')
    expect(warning.textContent).toContain('여유 공간이 적음')
    expect(warning.getAttribute('title')).toContain('low_disk_space')
    const text = container.textContent ?? ''
    for (const raw of ['low_disk_space', 'observation_only', '/System/Volumes/Data', '/dev/disk3s5']) {
      expect(text).not.toContain(raw)
    }

    // Both guests agree on state, socket, shim and spec: those columns leave
    // the table and are said once above it.
    const same = container.querySelector('[data-testid="sandbox-microvm-same"]')!.textContent
    expect(same).toContain('상태')
    expect(same).toContain('컨테이너 있음')
    expect(same).toContain('Shim')
    expect(same).toContain('일치')
    expect(same).toContain('2/2')
    const headers = [...container.querySelectorAll('[data-testid="sandbox-microvm"] th')].map((th) => th.textContent ?? '')
    expect(headers.some((header) => header.includes('게스트 / Keeper'))).toBe(true)
    for (const gone of ['상태', '소켓', 'Shim', '백엔드']) {
      expect(headers.some((header) => header.includes(gone))).toBe(false)
    }

    // An empty table is one line, without a header row.
    for (const id of ['sandbox-ssh-pools', 'sandbox-docker']) {
      const line = container.querySelector(`[data-testid="${id}"]`)!
      expect(line.querySelector('table, th')).toBeNull()
    }
    expect(container.querySelector('[data-testid="sandbox-docker"]')?.textContent).toContain('Docker 샌드박스를 쓰는 Keeper 없음')

    // Moving the single card keeps its disclosure, rows and query alive.
    const card = container.querySelector('[data-testid="sandbox-host-storage"]')!
    const heading = card.querySelector('h2')!
    warning.querySelector('button')!.click()
    await vi.waitFor(() => expect(document.activeElement).toBe(heading))
    expect(container.querySelector('.sbx-body')?.firstElementChild).toBe(card)
    expect(container.querySelector('[data-testid="sandbox-disk-warning"]')).toBeNull()
    expect(container.querySelectorAll('[data-testid="sandbox-host-storage"]')).toHaveLength(1)
    const next = card.querySelector('button')!
    next.focus()
    navigate(HOST_STORAGE_PATH)
    await vi.waitFor(() => expect(document.activeElement).toBe(heading))

    const palette = document.createElement('div')
    palette.setAttribute('aria-modal', 'true')
    palette.setAttribute('role', 'dialog')
    const input = palette.appendChild(document.createElement('input'))
    document.body.appendChild(palette)
    try {
      input.focus()
      await act(async () => { navigate(HOST_STORAGE_PATH) })
      await new Promise<void>(resolve => requestAnimationFrame(() => resolve()))
      expect(document.activeElement).toBe(input)
    } finally {
      palette.remove()
    }
  })

  it('ends a stalled body read, retries and removes the previous admin view even if a 403 body stalls', async () => {
    const pending = (status: number) => new Response(new ReadableStream(), { status, headers: { 'Content-Type': 'application/json' } })
    const calls = [
      pending(200),
      sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_300 },
          summary: { ssh_keepers: 0 }, shim_parity: { status: 'matched' },
          microvm_guests: [], ssh_pools: [], ssh_unbound_keepers: [], docker_keepers: [],
          volume_gc_report: null, unobserved_reasons: [],
          host_storage: { status: 'ok', filesystem: { capacity_percent: 40 } },
        }),
      pending(403),
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) =>
      isSandboxesFleetGqlUrl(String(input)) ? calls.shift()! : jsonResponse({ data: { runtimeObservables: { stores: [] } } }))
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      resetRouterForTests(HOST_STORAGE_PATH)
      render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
      const refresh = container.querySelector<HTMLButtonElement>('.refresh-btn')!
      const card = () => container.querySelector('[data-testid="sandbox-host-storage"]')
      const advance = async () => act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS) })
      await advance()
      expect(container.querySelector('[role="alert"]')).not.toBeNull()
      expect(card()).toBeNull()
      refresh.focus()
      refresh.click()
      await advance()
      expect(card()).not.toBeNull()
      expect(document.activeElement).toBe(refresh)
      refresh.click()
      await advance()
      expect(card()).toBeNull()
      expect(container.querySelector('[role="alert"]')).not.toBeNull()
      expect(calls).toHaveLength(0)
    } finally {
      vi.useRealTimers()
    }
  })

  it('says a value the server does not count yet in a quiet line, not in the warning box', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_300 },
          summary: { ssh_keepers: 1 },
          shim_parity: { status: 'matched' },
          microvm_guests: [],
          ssh_pools: [{
            pool_name: 'studio', host: 'studio.local', port: 22, unix_user: 'masc', remote_root: '/srv',
            max_sessions: 4, active_sessions: null,
            reachability: { status: 'reachable', rtt_ms: 18 },
            keeper_sessions: [{ keeper: 'sangsu' }],
          }],
          ssh_unbound_keepers: [],
          docker_keepers: [],
          volume_gc_report: null,
          host_storage: null,
          unobserved_reasons: [{ scope: 'remote_ssh_sessions', reason: 'ssh_active_sessions_unreported' }],
        })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="sandbox-unobserved-uncounted"]')).not.toBeNull())

    expect(container.querySelector('[data-testid="sandbox-unobserved-reasons"]')).toBeNull()
    const line = container.querySelector('[data-testid="sandbox-unobserved-uncounted"]')!
    expect(line.textContent).toContain('SSH 활성 세션')
    expect(line.textContent).toContain('서버가 아직 세지 않습니다')
    expect(container.textContent).toContain('미보고 / 4')
  })

  it('keeps a pool column whose rows read alike but explain apart on hover', async () => {
    const pool = (name: string, root: string, detail: string) => ({
      pool_name: name, host: 'studio.local', port: 22, unix_user: 'masc', remote_root: root,
      max_sessions: 4, active_sessions: null,
      reachability: { status: 'unreachable', rtt_ms: null, detail },
      keeper_sessions: [],
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_300 },
          summary: { ssh_keepers: 0 },
          shim_parity: { status: 'matched' },
          microvm_guests: [],
          ssh_pools: [
            pool('a', '/srv/a', 'Connection refused'),
            pool('b', '/srv/b', 'TCP connect timed out after 1.5s'),
          ],
          ssh_unbound_keepers: [],
          docker_keepers: [],
          volume_gc_report: null,
          host_storage: null,
          unobserved_reasons: [{ scope: 'remote_ssh_sessions', reason: 'ssh_active_sessions_unreported' }],
        })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="sandbox-ssh-pools"] th')).not.toBeNull())

    // Both read 연결 불가 at studio.local, but each failed for its own reason
    // under its own root: those columns stay, so every row keeps its tooltip.
    const headers = [...container.querySelectorAll('[data-testid="sandbox-ssh-pools"] th')].map((th) => th.textContent ?? '')
    expect(headers.some((header) => header.includes('호스트'))).toBe(true)
    expect(headers.some((header) => header.includes('RTT / 도달성'))).toBe(true)
    const titles = [...container.querySelectorAll('[data-testid="sandbox-ssh-pools"] [title]')].map((node) => node.getAttribute('title'))
    expect(titles).toEqual(expect.arrayContaining(['Connection refused', 'TCP connect timed out after 1.5s', '/srv/a', '/srv/b']))
    // The session cell and the empty Keeper list do agree, and fold.
    expect(container.querySelector('[data-testid="sandbox-ssh-pools-same"]')?.textContent).toContain('세션')
  })

  it('reads the SSH counts as unknown when the server could not read the endpoint settings', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_300 },
          summary: { ssh_keepers: 0 },
          shim_parity: { status: 'matched' },
          microvm_guests: [],
          ssh_pools: [],
          ssh_unbound_keepers: [],
          docker_keepers: [],
          volume_gc_report: null,
          host_storage: null,
          unobserved_reasons: [{ scope: 'remote_ssh_endpoints', reason: 'endpoints file is not valid TOML' }],
        })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="sandbox-kpi-ssh-pools"]')).not.toBeNull())

    expect(container.querySelector('[data-testid="sandbox-unobserved-reasons"]')?.textContent).toContain('endpoints file is not valid TOML')
    expect(container.querySelector('[data-testid="sandbox-kpi-ssh-pools"]')?.textContent).toContain('미관측')
    expect(container.querySelector('[data-testid="sandbox-kpi-ssh-keepers"]')?.textContent).toContain('미관측')
    const poolLine = container.querySelector('[data-testid="sandbox-ssh-pools"]')?.textContent ?? ''
    expect(poolLine).toContain('엔드포인트 설정을 읽지 못해 알 수 없음')
    expect(poolLine).not.toContain('등록된 풀 없음')
  })

  it('renders ssh_unbound_keepers and wires sandbox/keeper settings deep links', async () => {
    const navCalls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isSandboxesFleetGqlUrl(url)) {
        return sandboxesGqlResponse({
            probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_200 },
            summary: {
              microvm_declared: 1,
              microvm_running: 1,
              microvm_sockets_present: 1,
              microvm_shim_mismatch: 0,
              ssh_pools: 1,
              ssh_keepers: 1,
              ssh_unbound_keepers: 1,
              ssh_active_sessions: null,
              ssh_max_sessions: 4,
              docker_keepers: 0,
            },
            shim_parity: { status: 'matched' },
            microvm_guests: [{ keeper: 'vm-bot', backend: 'apple_container', presence: 'present' }],
            ssh_pools: [{
              pool_name: 'apple-wkbl',
              host: '127.0.0.1',
              port: 22267,
              unix_user: 'masc-ssh',
              max_sessions: 4,
              active_sessions: null,
              keeper_sessions: [{ keeper: 'wkbl-front', last_dispatch: null }],
            }],
            ssh_unbound_keepers: [{
              keeper: 'orphan-ssh',
              backend: 'remote_ssh',
              binding_state: 'unbound',
              remote_endpoint: null,
            }],
            docker_keepers: [],
            volume_gc_report: null,
            host_storage: null,
            unobserved_reasons: [],
          })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(40)

    const unboundSec = container.querySelector('[data-testid="sandbox-ssh-unbound"]')
    expect(unboundSec).not.toBeNull()
    expect(unboundSec?.textContent).toContain('orphan-ssh')

    const settingsBtn = container.querySelector<HTMLButtonElement>('[data-testid="sandbox-settings-btn"]')!
    settingsBtn.click()
    const unboundCfgBtn = [...unboundSec!.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.includes('키퍼 설정'))!
    unboundCfgBtn.click()
    const poolChip = container.querySelector<HTMLButtonElement>('.v2-sandbox-keeper-btn')!
    poolChip.click()

    expect(navCalls).toEqual([
      '/settings?section=sandbox',
      '/keepers/orphan-ssh/config?section=sandbox',
      '/keepers/wkbl-front/config?section=sandbox',
    ])
  })

  it('opens runtime settings for a catalog failure with an existing Keeper assignment', async () => {
    const navigateTo = vi.fn()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return sandboxesGqlResponse({
        probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_301 },
        summary: { ssh_keepers: 0 },
        ssh_unbound_keepers: [{
          keeper: 'builder', backend: 'remote_ssh', binding_state: 'catalog_unavailable', remote_endpoint: 'team-dev',
        }],
        unobserved_reasons: [{ scope: 'remote_ssh_endpoints', reason: 'runtime.toml unavailable' }],
      })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${navigateTo} onInspect=${vi.fn()} />`, { container })
    const table = () => container.querySelector('[data-testid="sandbox-ssh-unbound"]')
    await vi.waitFor(() => expect(table()?.textContent).toContain('team-dev'))
    expect(table()?.textContent).toContain('엔드포인트 설정을 읽지 못함')
    const action = table()?.querySelector<HTMLButtonElement>('button.v2-sandbox-row-btn')
    expect(action?.textContent).toContain('runtime.toml')
    action?.click()
    expect(navigateTo).toHaveBeenCalledWith('/settings?section=toml')
  })

  it('names the endpoint a Keeper asks for when the endpoint settings do not have it', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return sandboxesGqlResponse({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_300 },
          summary: { ssh_keepers: 0 },
          shim_parity: { status: 'matched' },
          microvm_guests: [],
          ssh_pools: [],
          ssh_unbound_keepers: [{ keeper: 'ssh-lost', backend: 'remote_ssh', binding_state: 'endpoint_unknown', remote_endpoint: 'nowhere' }],
          docker_keepers: [],
          volume_gc_report: null,
          host_storage: null,
          unobserved_reasons: [{ scope: 'remote_ssh_sessions', reason: 'ssh_active_sessions_unreported' }],
        })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="sandbox-ssh-unbound"]')).not.toBeNull())

    const unbound = container.querySelector('[data-testid="sandbox-ssh-unbound"]')?.textContent ?? ''
    expect(unbound).toContain('ssh-lost')
    expect(unbound).toContain('설정에 없는 엔드포인트')
    expect(unbound).toContain('nowhere')
    expect(container.textContent).not.toContain('endpoint_unknown')
  })

  it('handles absent and malformed/whitespace ssh_unbound_keepers rows safely without crashing or emitting broken routes', async () => {
    const navCalls: string[] = []
    let payloadMode: 'absent' | 'malformed' = 'absent'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isSandboxesFleetGqlUrl(url)) {
        const base = {
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_250 },
          summary: {
            microvm_declared: 0,
            microvm_running: 0,
            microvm_sockets_present: 0,
            microvm_shim_mismatch: 0,
            ssh_pools: 1,
            ssh_keepers: 1,
            ssh_unbound_keepers: payloadMode === 'absent' ? 0 : 2,
            ssh_active_sessions: null,
            ssh_max_sessions: 4,
            docker_keepers: 0,
          },
          shim_parity: { status: 'matched' },
          microvm_guests: [{ keeper: '   ', guest_name: 'vm-blank', presence: 'present' }],
          ssh_pools: [{
            pool_name: 'pool-dedupe',
            host: '127.0.0.1',
            max_sessions: 4,
            active_sessions: null,
            keeper_sessions: [{ keeper: ' dup-keeper ' }, { keeper: 'dup-keeper' }, { keeper: '   ' }],
          }],
          docker_keepers: [],
          volume_gc_report: null,
          host_storage: null,
          unobserved_reasons: [],
        }
        return sandboxesGqlResponse(payloadMode === 'absent'
            ? base
            : {
                ...base,
                ssh_unbound_keepers: [
                  { keeper: '   ', binding_state: '', remote_endpoint: '' },
                  { keeper: ' valid-ssh ', binding_state: 'unbound', remote_endpoint: '' },
                ],
              })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(40)
    expect(container.querySelector('[data-testid="sandbox-ssh-unbound"]')).toBeNull()
    // Duplicate / whitespace keepers in pool deduped to single chip
    const chips = container.querySelectorAll('.v2-sandbox-keeper-btn')
    expect(chips).toHaveLength(1)
    expect(chips[0]?.textContent?.trim()).toBe('dup-keeper')

    // Reload with malformed unbound rows -> blank row has no broken action button; trimmed valid row navigates cleanly
    payloadMode = 'malformed'
    resourceCache.clearAll()
    render(null, { container })
    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(40)

    const unboundSec = container.querySelector('[data-testid="sandbox-ssh-unbound"]')!
    expect(unboundSec).not.toBeNull()
    expect(unboundSec.textContent).toContain('없음')
    expect(unboundSec.textContent).toContain('미지정')
    const cfgBtns = [...unboundSec.querySelectorAll<HTMLButtonElement>('button')].filter((b) =>
      b.textContent?.includes('키퍼 설정'),
    )
    expect(cfgBtns).toHaveLength(1)
    cfgBtns[0]!.click()
    expect(navCalls).toEqual(['/keepers/valid-ssh/config?section=sandbox'])
  })

  it('pushes success shell toast on repository sync without inline banner jump', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isReposGql(url)) {
        return gqlReposResponse([{
          repositoryId: 'repo-masc',
          name: 'masc',
          resolvedLocalPath: '/workspace/masc',
          status: 'ACTIVE',
          errorMessage: null,
          autoSync: true,
          syncInterval: 300,
          updatedAt: 1_700_000_000,
        }])
      }
      if (isPullsGql(url)) return gqlPullsResponse()
      if (url === '/api/v1/repositories/repo-masc/sync' && init?.method === 'POST') {
        // What the server answers: the row, and what the sync did to the working tree.
        return jsonResponse({ id: 'repo-masc', status: 'active', branches: [], advance: { state: 'already_current' } })
      }
      if (url.startsWith('/api/v1/ide/repository-activity')) {
        return jsonResponse({ ok: true, data: { repo_id: 'repo-masc', window_hours: 24, incomplete: 0, unattributed: 0, changes: [] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    const syncBtn = () => [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
      b.textContent?.trim() === '동기화',
    )
    await vi.waitFor(() => {
      expect(syncBtn()).toBeDefined()
    })
    const notices = () => [...container.querySelectorAll('.rp-detail .rp-notice')].map((n) => n.textContent)
    const beforeSync = notices()
    syncBtn()!.click()

    // The toast names the repository as the table does, and says what the sync did.
    await vi.waitFor(() => {
      expect(shellToasts.value.some((t) => t.tone === 'success' && t.message === 'masc 동기화 완료. 작업 트리가 이미 원격과 같습니다.')).toBe(true)
    })
    expect(notices()).toEqual(beforeSync)
  })

  it('keeps the open form and what is typed in it when a refresh fails', async () => {
    let fails = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isReposGql(String(input))) return fails ? jsonResponse({ error: 'server restarting' }, 503) : gqlReposResponse([])
      return isPullsGql(String(input)) ? gqlPullsResponse() : jsonResponse({})
    }) as typeof fetch
    const view = render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    const nameBox = () => container.querySelector<HTMLInputElement>('.rp-form input')
    await vi.waitFor(() => expect(nameBox()).not.toBeNull())
    fireEvent.input(nameBox()!, { target: { value: 'draft-name' } })
    fails = true
    fireEvent.click(view.getByRole('button', { name: /새로고침/ }))
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(nameBox()?.value).toBe('draft-name')
  })

  it('reports repository access failure instead of an empty registration list', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'repository access denied' }, 403)) as typeof fetch
    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('저장소 목록 조회 실패: repository access denied')
    })
    expect(container.textContent).not.toContain('등록된 저장소가 없습니다.')
  })

  it('fetches Repos and ALWAYS passes repo_id to /api/v1/ide/repository-activity (OkData), rendering diff & inspect drawer', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (isReposGql(url)) {
        return gqlReposResponse([{
          repositoryId: 'repo-masc',
          name: 'masc',
          resolvedLocalPath: '/workspace/masc',
          status: 'ACTIVE',
          errorMessage: null,
          autoSync: true,
          syncInterval: 300,
          updatedAt: 1_700_000_000,
        }])
      }
      if (isPullsGql(url)) return gqlPullsResponse()
      if (url.startsWith('/api/v1/ide/repository-activity')) {
        return jsonResponse({
          ok: true,
          data: {
            repo_id: 'repo-masc',
            window_hours: 24,
            incomplete: 0,
            unattributed: 0,
            changes: [{
              at: 1_700_000_123,
              keeper: 'code-reviewer-sister',
              turn: 42,
              task_id: 'task-7',
              execution_id: 'exec-1',
              line_evidence: null,
              location: { path: 'lib/example.ml' },
              change: { before: 'let x = 1\n', after: 'let x = 2\n' },
              succeeded: true,
            }],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const inspected: WorkspaceInspectPayload[] = []
    render(
      html`<${ReposTab} title="Git 저장소" onInspect=${(p: WorkspaceInspectPayload) => inspected.push(p)} />`,
      { container },
    )
    // The list, the selection and the activity read are three hops; wait for the last one.
    const fileLine = () => container.querySelector<HTMLButtonElement>('.rp-file-toggle')
    await vi.waitFor(() => {
      expect(fileLine()?.textContent).toContain('example.ml')
    })
    expect(seenUrls).toContain('/api/v1/ide/repository-activity?repo_id=repo-masc&window_hours=24')
    expect(fileLine()!.getAttribute('title')).toBe('lib/example.ml')
    // A file is one closed line; its writes and their diffs open on request.
    expect(container.textContent).not.toContain('+let x = 2')
    fileLine()!.click()
    await vi.waitFor(() => {
      expect(container.textContent).toContain('+let x = 2')
    })

    const inspectBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('전체 Diff'),
    ) as HTMLButtonElement
    inspectBtn.click()

    expect(inspected).toHaveLength(1)
    expect(inspected[0]!.kind).toBe('repo_diff')
    expect(inspected[0]!.title).toBe('lib/example.ml')
  })

  it.each([
    { status: 200, label: 'SNAPSHOT' },
    { status: 403, label: 'UNAVAILABLE' },
  ])('uses the authorized Logs snapshot read when observer stream is not yet live (HTTP $status)', async ({ status, label }) => {
    authSession.value = makeSignedInSession({
      accountId: 'operator-1',
      email: 'operator@example.com',
      displayName: 'Operator',
      role: 'admin',
      csrfToken: 'fixture-csrf',
    })
    const request = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/whoami') {
        return jsonResponse({ principal: { kind: 'human', id: 'operator-1' }, role: 'admin' })
      }
      return status === 200
        ? jsonResponse(logsReadFromLegacy({ entries: [{ seq: 1, message: 'Log snapshot row' }] }))
        : jsonResponse({ error: 'Log access refused' }, status)
    })
    globalThis.fetch = request as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="logs-stream-status"]')?.textContent).toContain(label)
    })

    expect(activeViewStreamKey.value).toBeNull()
    const logCalls = request.mock.calls.filter(([u]) => isLogsReadGqlUrl(String(u)))
    expect(logCalls).toHaveLength(1)
    expect(logsReadVariables(String(logCalls[0]![0]))).toEqual({ limit: 200, installation: null })
    expect(request).toHaveBeenCalledWith(logCalls[0]![0], expect.objectContaining({ credentials: 'same-origin' }))
    expect(container.querySelector('[role="alert"]')?.textContent ?? null)
      .toBe(status === 200 ? null : '로그 조회 실패: Log access refused')
    if (status === 200) expect(container.textContent).toContain('Log snapshot row')
    else expect(container.textContent).not.toContain('표시할 로그가 없습니다.')
  })

  it('keeps the chosen log view in the address, and names what it shows', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'operator-1',
      email: 'operator@example.com',
      displayName: 'Operator',
      role: 'admin',
      csrfToken: 'fixture-csrf',
    })
    setObserverSseInstanceId('inst-log-views')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => String(input).includes('/dashboard/logs/stream')
      ? pendingSseResponse()
      : jsonResponse(logsReadFromLegacy({ entries: [] }))) as typeof fetch
    navigate('/observability/logs')
    const view = renderInShell(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const tab = (name: string) => view.getByRole('tab', { name })

    expect(view.getAllByRole('heading', { level: 1 }).map((heading) => heading.textContent)).toEqual(['로그'])
    expect(tab('서버 로그').getAttribute('aria-selected')).toBe('true')
    expect(view.queryByTestId('merged-activity-panel')).toBeNull()
    await vi.waitFor(() => expect(activeViewStreamKey.value).toBe('infra-logs'))

    await act(async () => { tab('활동 기록').click() })
    expect(window.location.hash).toBe('#/observability/logs?mode=activity')
    expect(tab('활동 기록').getAttribute('aria-selected')).toBe('true')
    expect(view.getByTestId('merged-activity-panel')).toBeTruthy()
    expect(view.queryByTestId('logs-stream-status')).toBeNull()
    expect(activeViewStreamKey.value).toBeNull()

    await act(async () => { tab('서버 로그').click() })
    expect(window.location.hash).toBe('#/observability/logs')
    expect(view.getByTestId('logs-stream-status')).toBeTruthy()

    // A link opens its view directly.
    await act(async () => { navigate('/observability/logs?mode=activity') })
    expect(tab('활동 기록').getAttribute('aria-selected')).toBe('true')
    expect(view.getByTestId('merged-activity-panel')).toBeTruthy()
  })

  it('virtualizes 300+ Activity & Logs rows under <1,000 DOM nodes and holds single infra-logs view stream', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const entries = Array.from({ length: 300 }, (_, i) => ({
      seq: 1000 - i,
      ts: new Date(1_700_000_000_000 - i * 1000).toISOString(),
      level: i % 5 === 0 ? 'ERROR' : 'INFO',
      source: 'structured',
      module: 'keeper_runtime',
      keeper_name: 'sangsu',
      turn_id: i,
      message: `Log line #${i}`,
      details: { index: i, phase: 'turn' },
      category: 'turn',
    }))

    registerWorkspaceTargets([{ id: 'ws-ops', label: 'Ops', baseUrl: '/ws/ops' }])
    selectWorkspace('ws-ops')
    setObserverSseInstanceId('inst-live-infra.9')

    const seenStreamCalls: { url: string; instanceHeader: string | undefined }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/logs/stream')) {
        const hdrs = (init?.headers ?? {}) as Record<string, string>
        seenStreamCalls.push({ url, instanceHeader: hdrs[OBSERVER_INSTANCE_HEADER] })
        return pendingSseResponse()
      }
      if (isLogsReadGqlUrl(url)) {
        return jsonResponse(logsReadFromLegacy({ entries }))
      }
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )
    await flushUi(50)

    expect(activeViewStreamKey.value).toBe('infra-logs')
    expect(seenStreamCalls).toEqual([
      { url: '/ws/ops/api/v1/dashboard/logs/stream?limit=200', instanceHeader: 'inst-live-infra.9' },
    ])
    // VirtualList MUST keep DOM strictly under 1,000 nodes even for 300+ log rows!
    expect(container.querySelectorAll('*').length).toBeLessThan(1000)
    const renderedLogRows = container.querySelectorAll('.v2-logs-row').length
    expect(renderedLogRows).toBeGreaterThan(0)
    expect(renderedLogRows).toBeLessThan(60)

    // Clicking a row opens K/V detail inspector in QuickPeekDrawer via onInspect
    // without rendering a duplicate inline bottom K/V card inside the logs tab
    ;(container.querySelector('.v2-logs-row') as HTMLElement).click()
    await flushUi(15)
    expect(container.querySelector('[data-testid="logs-kv-inspector"]')).toBeNull()
    expect(onInspect).toHaveBeenCalledTimes(1)
    const inspectPayload = onInspect.mock.calls[0]?.[0] as { render?: () => unknown } | undefined
    const drawerHost = document.createElement('div')
    render(html`${inspectPayload?.render?.()}`, { container: drawerHost })
    expect(drawerHost.querySelector('[data-testid="logs-kv-inspector"]')).not.toBeNull()
    expect(drawerHost.textContent).toContain('Structured K/V Details')
    expect(drawerHost.textContent).toMatch(/keeper=sangsu · turn=\d+/)

    // Pause toggle pauses live updates and buffers incoming events until resumed
    const pauseBtn = container.querySelector('[data-testid="logs-pause-toggle"]') as HTMLButtonElement
    expect(pauseBtn).not.toBeNull()
    expect(pauseBtn.getAttribute('aria-pressed')).toBe('false')
    pauseBtn.click()
    await flushUi(10)
    expect(pauseBtn.getAttribute('aria-pressed')).toBe('true')
    expect(container.querySelector('[data-testid="logs-stream-status"]')?.textContent).toContain('PAUSED')

    pauseBtn.click()
    await flushUi(10)
    expect(pauseBtn.getAttribute('aria-pressed')).toBe('false')

    // PopoverMenu dropdown filters (종류 & 레벨) render accessible menuitemradio options and filter rows
    const levelTrigger = container.querySelector('[data-testid="logs-level-filter"]') as HTMLButtonElement
    expect(levelTrigger).not.toBeNull()
    expect(levelTrigger.textContent).toContain('레벨: ALL')
    levelTrigger.click()
    await flushUi(10)
    const errOpt = container.querySelector('[data-testid="logs-level-option-ERROR"]') as HTMLButtonElement
    expect(errOpt.getAttribute('role')).toBe('menuitemradio')
    expect(errOpt.getAttribute('aria-checked')).toBe('false')
    errOpt.click()
    await flushUi(15)
    expect(levelTrigger.textContent).toContain('레벨: ERROR')
    expect(container.textContent).toContain('60 / 300')

    const kindTrigger = container.querySelector('[data-testid="logs-kind-filter"]') as HTMLButtonElement
    expect(kindTrigger.textContent).toContain('종류: LOGS')
    kindTrigger.click()
    await flushUi(10)
    const eventsOpt = container.querySelector('[data-testid="logs-kind-option-EVENTS"]') as HTMLButtonElement
    expect(eventsOpt.getAttribute('role')).toBe('menuitemradio')
    eventsOpt.click()
    await flushUi(15)
    expect(kindTrigger.textContent).toContain('종류: EVENTS')
    expect(container.textContent).toContain('0 / 0')
  })

  it('keeps log lines through an event burst, shows events when chosen, and writes the viewer\'s clock', async () => {
    // CI runs on UTC; nine hours off it, only the viewer's clock gives 09:00:01.
    const zone = process.env.TZ
    process.env.TZ = 'Asia/Seoul'
    let controller!: ReadableStreamDefaultController<Uint8Array>
    const stream = startObserverStream({ fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: c => { controller = c } }),
        { headers: observerHeaders }) })
    await vi.waitFor(() => expect(observerConnected.value).toBe(true))
    const logTs = '2026-11-25T00:00:01Z'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/logs/stream')) return pendingSseResponse()
      if (isLogsReadGqlUrl(url)) {
        return jsonResponse(logsReadFromLegacy({ entries: [{ seq: 1, ts: logTs, level: 'INFO', module: 'keeper_runtime', message: 'the only log line' }] }))
      }
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    try {
      await vi.waitFor(() => expect(container.textContent).toContain('the only log line'))
      const burst = Array.from({ length: 1_200 }, (_, i) => `data: {"type":"keeper_turn","summary":"burst event ${i}"}\n\n`).join('')
      controller.enqueue(new TextEncoder().encode(burst))
      const kindTrigger = container.querySelector<HTMLButtonElement>('[data-testid="logs-kind-filter"]')!
      kindTrigger.click()
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="logs-kind-option-EVENTS"]')?.textContent).toContain('1000개')
      })

      // The burst filled only the event buffer: the log line is held and shown first.
      expect(kindTrigger.textContent).toContain('종류: LOGS')
      expect(container.querySelector('[data-testid="logs-kind-option-LOGS"]')?.textContent).toContain('1개')
      expect(container.textContent).toContain('1 / 1')
      expect(container.textContent).not.toContain('burst event')
      expect(container.querySelector('.v2-logs-row .tnum')?.textContent?.trim()).toBe('09:00:01')

      // The burst lands in a few milliseconds; the last event to arrive is on top.
      container.querySelector<HTMLButtonElement>('[data-testid="logs-kind-option-EVENTS"]')!.click()
      await vi.waitFor(() => expect(container.textContent).toContain('burst event'))
      expect(container.textContent).toContain('1000 / 1000')
      expect(container.textContent).not.toContain('the only log line')
      expect(container.querySelector('.v2-logs-row')?.textContent).toContain('burst event 1199')

      // The full event buffer holds nothing before its oldest event, so ALL
      // starts there and leaves the older log line to LOGS.
      kindTrigger.click()
      await vi.waitFor(() => expect(container.querySelector('[data-testid="logs-kind-option-ALL"]')).not.toBeNull())
      container.querySelector<HTMLButtonElement>('[data-testid="logs-kind-option-ALL"]')!.click()
      await vi.waitFor(() => expect(container.querySelector('[data-testid="logs-all-floor"]')).not.toBeNull())
      expect(container.textContent).toContain('1000 / 1000')
      expect(container.textContent).not.toContain('the only log line')
    } finally {
      controller.close()
      await stream
      if (zone === undefined) delete process.env.TZ
      else process.env.TZ = zone
    }
  })

  it('keeps two events without an id that land in one millisecond', async () => {
    // The id no longer leans on chance: a repeating random source changes nothing.
    vi.spyOn(Math, 'random').mockReturnValue(0.5)
    let controller!: ReadableStreamDefaultController<Uint8Array>
    const stream = startObserverStream({ fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: c => { controller = c } }),
        { headers: observerHeaders }) })
    await vi.waitFor(() => expect(observerConnected.value).toBe(true))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/logs/stream')) return pendingSseResponse()
      if (isLogsReadGqlUrl(url)) return jsonResponse(logsReadFromLegacy({ entries: [] }))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    try {
      // The tab listens for events once its first read has been drawn.
      await vi.waitFor(() => expect(container.textContent).toContain('표시할 로그가 없습니다.'))
      controller.enqueue(new TextEncoder().encode(
        ['twin one', 'twin two'].map((summary) => `data: {"type":"keeper_turn","summary":"${summary}"}\n\n`).join(''),
      ))
      container.querySelector<HTMLButtonElement>('[data-testid="logs-kind-filter"]')!.click()
      await vi.waitFor(() => {
        expect(container.querySelector('[data-testid="logs-kind-option-EVENTS"]')?.textContent).toContain('2개')
      })
    } finally {
      controller.close()
      await stream
    }
  })

  describe('Activity & Logs read overlap', () => {
    const oldLog = { seq: 10, ts: '2026-11-25T00:00:00Z', message: 'retired fixture row' }
    const liveLog = { seq: 11, ts: '2026-11-25T00:00:01Z', message: 'current fixture row' }

    function openTimeline(snapshot: Promise<Response>, idleTimeoutMs?: number) {
      authSession.value = makeSignedInSession({ role: 'admin' })
      setObserverSseInstanceId(TEST_LOG_INSTANCE)
      let controller!: ReadableStreamDefaultController<Uint8Array>
      const makeStream = () => new ReadableStream<Uint8Array>({ start: current => { controller = current } })
      let stream = makeStream()
      let streamRequests = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        if (String(input).includes('/api/v1/dashboard/logs/stream')) {
          if (streamRequests++ > 0) stream = makeStream()
          return new Response(stream, { headers: logsSseHeaders(idleTimeoutMs) })
        }
        return snapshot
      }) as typeof fetch
      render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      return {
        streamRequests: () => streamRequests,
        send: (reset: boolean, entries: readonly object[]) => {
          controller.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ reset, entries })}\n\n`))
        },
        close: () => controller.close(),
      }
    }

    it('uses the stream after its first sample and keeps one row per log sequence', async () => {
      let finishSnapshot!: (response: Response) => void
      const timeline = openTimeline(new Promise(resolve => { finishSnapshot = resolve }))

      timeline.send(true, [liveLog])
      await vi.waitFor(() => expect(container.textContent).toContain(liveLog.message))
      finishSnapshot(jsonResponse(logsReadFromLegacy({ entries: [oldLog] })))
      timeline.send(false, [
        { seq: 12, ts: '2026-11-25T00:00:02Z', message: 'next fixture row' },
        liveLog,
      ])
      timeline.close()

      await vi.waitFor(() => expect(container.textContent).toContain('next fixture row'))
      await flushUi()
      expect(container.textContent).not.toContain(oldLog.message)
      const rows = Array.from(container.querySelectorAll('.v2-logs-row'))
      expect(rows.filter(row => row.textContent?.includes(liveLog.message))).toHaveLength(1)
      expect(container.querySelector('[data-testid="logs-stream-status"] time')?.getAttribute('datetime')).toBeTruthy()
    })

    it('keeps the lines the stream sent while a refresh was out', async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      setObserverSseInstanceId(TEST_LOG_INSTANCE)
      let controller!: ReadableStreamDefaultController<Uint8Array>
      const stream = new ReadableStream<Uint8Array>({ start: current => { controller = current } })
      const snapshots: Array<(response: Response) => void> = []
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        if (String(input).includes('/api/v1/dashboard/logs/stream')) {
          return new Response(stream, { headers: logsSseHeaders() })
        }
        return new Promise<Response>(resolve => { snapshots.push(resolve) })
      }) as typeof fetch
      render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const send = (reset: boolean, entries: readonly object[]) => {
        controller.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ reset, entries })}\n\n`))
      }

      send(true, [oldLog, liveLog])
      await vi.waitFor(() => expect(container.textContent).toContain(liveLog.message))
      container.querySelector<HTMLButtonElement>('[data-testid="logs-refresh-btn"]')!.click()
      await vi.waitFor(() => expect(snapshots).toHaveLength(2))
      send(false, [{ seq: 12, ts: '2026-11-25T00:00:02Z', message: 'line while refreshing' }])
      await vi.waitFor(() => expect(container.textContent).toContain('line while refreshing'))

      // The refresh answers with what the server held when it was asked.
      snapshots[1]!(jsonResponse(logsReadFromLegacy({ entries: [oldLog, liveLog] })))
      await flushUi()

      expect(container.textContent).toContain('line while refreshing')
      expect(container.textContent).toContain(liveLog.message)
      controller.close()
    })

    it('applies a buffered stream reset even when no rows follow it', async () => {
      const timeline = openTimeline(Promise.resolve(jsonResponse(logsReadFromLegacy({ entries: [oldLog] }))))
      await vi.waitFor(() => expect(container.textContent).toContain(oldLog.message))
      const pause = container.querySelector<HTMLButtonElement>('[data-testid="logs-pause-toggle"]')!
      pause.click()
      await vi.waitFor(() => expect(pause.getAttribute('aria-pressed')).toBe('true'))

      timeline.send(true, [])
      await flushUi()
      expect(container.textContent).toContain(oldLog.message)
      pause.click()
      await flushUi()

      expect(container.textContent).not.toContain(oldLog.message)
      timeline.close()
    })

    it('requires a log sample before LIVE and lets an idle stream be retried', async () => {
      const timeline = openTimeline(Promise.resolve(jsonResponse(logsReadFromLegacy({ entries: [oldLog] }))), 250)
      const status = () => container.querySelector('[data-testid="logs-stream-status"]')?.textContent
      const retry = () => [...container.querySelectorAll('button')].find(button => button.textContent?.includes('다시 연결'))

      await vi.waitFor(() => expect(timeline.streamRequests()).toBe(1))
      expect(status()).toContain('CONNECTING')
      await vi.waitFor(() => expect(retry()).toBeDefined())
      expect(status()).toContain('SNAPSHOT')
      expect(container.textContent).toContain(oldLog.message)
      retry()!.click()
      await vi.waitFor(() => expect(timeline.streamRequests()).toBe(2))
      expect(status()).toContain('CONNECTING')

      timeline.send(true, [liveLog])
      await vi.waitFor(() => expect(status()).toContain('LIVE SSE'))
      expect(container.textContent).toContain(liveLog.message)
      expect(container.textContent).not.toContain(oldLog.message)
      await vi.waitFor(() => expect(retry()).toBeDefined())
      expect(status()).toContain('SNAPSHOT')
      expect(container.textContent).toContain(liveLog.message)
    })
  })

  it('stabilizes Logs pause button width with tnum and tolerates omitted repository activity arrays', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isReposGql(url)) {
        return gqlReposResponse([{
          repositoryId: 'repo-masc',
          name: 'masc',
          resolvedLocalPath: '/workspace/masc',
          status: 'ACTIVE',
          errorMessage: null,
          autoSync: true,
          syncInterval: 300,
          updatedAt: 1_700_000_000,
        }])
      }
      if (isPullsGql(url)) return gqlPullsResponse()
      if (url.startsWith('/api/v1/ide/repository-activity')) {
        return jsonResponse({ ok: true, data: { repo_id: 'repo-masc' } })
      }
      if (isLogsReadGqlUrl(url)) {
        return jsonResponse(logsReadFromLegacy({ entries: [] }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    const pauseBtn = container.querySelector<HTMLButtonElement>('[data-testid="logs-pause-toggle"]')!
    expect(pauseBtn).not.toBeNull()
    expect(pauseBtn.classList.contains('tnum')).toBe(true)
    expect(pauseBtn.style.minWidth).toBe('124px')

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Keeper가 이 저장소에 쓴 파일이 없습니다')
    })
  })

  it('surfaces explicit decode errors for malformed non-array Repos activity and Sandboxes payloads', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isReposGql(url)) {
        return gqlReposResponse([{
          repositoryId: 'repo-masc',
          name: 'masc',
          resolvedLocalPath: '/workspace/masc',
          status: 'ACTIVE',
          errorMessage: null,
          autoSync: true,
          syncInterval: 300,
          updatedAt: 1_700_000_000,
        }])
      }
      if (isPullsGql(url)) return gqlPullsResponse()
      if (url.startsWith('/api/v1/ide/repository-activity')) {
        return jsonResponse({ ok: true, data: { repo_id: 'repo-masc', changes: {} } })
      }
      if (isSandboxesFleetGqlUrl(url)) {
        return jsonResponse({
          data: {
            sandboxes: {
              ...sandboxesFleetFromLegacy({
                probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_000 },
                summary: { ssh_keepers: 0 },
                shim_parity: { status: 'matched' },
              }).data.sandboxes,
              microvmGuests: 'oops',
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Keeper가 쓴 파일 조회 실패')
      expect(container.textContent).toContain('changes')
    })
    expect(container.textContent).not.toContain('쓴 파일이 없습니다')

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('샌드박스 조회 실패')
      expect(container.textContent).toContain('microvmGuests')
    })
    expect(container.textContent).not.toContain('선언된 게스트 없음')

    // Reject non-object elements inside sandbox arrays (e.g. microvm_guests: [null])
    globalThis.fetch = vi.fn(async () => jsonResponse({
      data: {
        sandboxes: {
          ...sandboxesFleetFromLegacy({
            probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_000 },
            summary: { ssh_keepers: 0 },
            shim_parity: { status: 'matched' },
          }).data.sandboxes,
          microvmGuests: [null],
        },
      },
    })) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('샌드박스 조회 실패')
      expect(container.textContent).toContain('microvmGuests[0]')
    })

    // Reject malformed null or missing-id/name rows in Query.repositories instead of silently filtering to 0
    for (const badRepos of [
      [null],
      [{ repositoryId: 'repo-only-id', name: null }],
    ]) {
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (isReposGql(url)) return gqlReposResponse(badRepos)
        if (isPullsGql(url)) return gqlPullsResponse()
        return jsonResponse({})
      }) as typeof fetch
      render(null, { container })
      resourceCache.clearAll()
      render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => {
        const alert = container.querySelector('[role="alert"]')
        expect(alert?.textContent).toContain('저장소 목록 조회 실패')
        expect(alert?.textContent).toContain('repositories[0]')
      })
    }
  })

  it('denies Repos for players and gates CanAdmin Repos activity, Logs, and Sandboxes for workers', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (isReposGql(url)) {
        return gqlReposResponse([{
          repositoryId: 'repo-1',
          name: 'masc',
          resolvedLocalPath: '/ws/masc',
          status: 'ACTIVE',
          errorMessage: null,
          autoSync: true,
          syncInterval: 300,
          updatedAt: 1_700_000_000,
        }])
      }
      if (isPullsGql(url)) return gqlPullsResponse()
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch

    // 1. Player on Repos: denied (0x fetches)
    authSession.value = makePlayerSession()
    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(container.querySelector('[data-testid="infra-repos-mode-notice"]')).not.toBeNull()
    expect(seenUrls).toEqual([])

    // 2. Worker on Repos: reads Workspace_read list, pull requests, and git status
    //    while locking CanAdmin activity/add/sync
    authSession.value = makeSignedInSession({
      accountId: 'worker-infra',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls).toContain('/api/v1/git/status?repo_id=repo-1')
      expect(container.querySelector('[data-testid="infra-repo-activity-admin-locked"]')).not.toBeNull()
    })
    const normalizedUrls = [...new Set(seenUrls.map((u) =>
      isReposGql(u)
        ? 'GraphQL:ReposReadsRepositoriesQuery'
        : isPullsGql(u)
          ? 'GraphQL:ReposReadsRepositoryPullsQuery'
          : u,
    ))].sort()
    expect(normalizedUrls).toEqual([
      '/api/v1/git/status?repo_id=repo-1',
      'GraphQL:ReposReadsRepositoriesQuery',
      'GraphQL:ReposReadsRepositoryPullsQuery',
    ])
    const actionBtns = [...container.querySelectorAll('button')].map((b) => b.textContent?.trim() ?? '')
    expect(actionBtns.some((t) => t.includes('저장소 추가') || t === '동기화')).toBe(false)

    // 3. Worker makes zero Logs or Sandboxes fetches (Admin-only)
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(container.querySelector('[data-testid="logs-stream-status"]')?.textContent).toContain('ADMIN ONLY')
    expect(container.querySelector('[data-testid="logs-admin-locked"]')).not.toBeNull()
    expect(container.textContent).not.toContain('로그 불러오는 중…')
    expect(seenUrls).toEqual([])

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(container.querySelector('[data-testid="sandboxes-admin-locked"]')).not.toBeNull()
    expect(seenUrls).toEqual([])

    // 4. Admin can manually refresh LogsTab after clearing buffer
    authSession.value = makeSignedInSession({
      accountId: 'admin-infra',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-admin',
    })
    let logFetchCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLogsReadGqlUrl(url)) {
        logFetchCount += 1
        return jsonResponse(logsReadFromLegacy({
          entries: [{ seq: logFetchCount, ts: '2026-11-27T01:00:00Z', level: 'INFO', module: 'http', message: `log-${logFetchCount}` }],
        }))
      }
      return jsonResponse({})
    }) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(logFetchCount).toBe(1)
    })
    const refreshBtn = container.querySelector<HTMLButtonElement>('[data-testid="logs-refresh-btn"]')
    expect(refreshBtn).not.toBeNull()
    expect(refreshBtn!.disabled).toBe(false)
    refreshBtn!.click()
    await vi.waitFor(() => {
      expect(logFetchCount).toBe(2)
    })
  })

  it('renders SSH endpoint note on pool rows and supports Repos workspace scan and unregister', async () => {
    const calls: string[] = []
    let repos = [{
      id: 'repo-1',
      name: 'masc',
      url: 'https://example.invalid/masc.git',
      codebase: 'masc',
      local_path: '/srv/masc',
      default_branch: 'main',
      status: 'active',
      auto_sync: false,
      sync_interval: 300,
      created_at: 1700000000,
      updated_at: 1700000000,
    }]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      calls.push(`${method} ${url}`)
      if (isSandboxesFleetGqlUrl(url)) {
        return sandboxesGqlResponse({
            probe_state: { kind: 'fresh', measured_at_unix: 1700000000 },
            summary: { microvm_running: 0, microvm_total: 0, docker_total: 0, ssh_pools: 1, ssh_keepers: 0, ssh_unbound_keepers: 0 },
            shim_parity: { status: 'matched' },
            microvm_guests: [],
            docker_keepers: [],
            ssh_pools: [{
              pool_name: 'studio',
              host: 'studio.local',
              port: 22,
              unix_user: 'masc',
              remote_root: '/srv/studio',
              note: 'macOS arm64 builder',
              max_sessions: 4,
              active_sessions: null,
              reachability: { status: 'reachable', rtt_ms: 1.2 },
              keeper_sessions: [],
            }],
            ssh_unbound_keepers: [],
            volume_gc_report: null,
            host_storage: null,
            unobserved_reasons: [],
          })
      }
      if (url === '/api/v1/repositories/discover' && method === 'POST') {
        return jsonResponse({ repositories: repos })
      }
      if (url === '/api/v1/repositories/repo-1' && method === 'DELETE') {
        repos = []
        return jsonResponse({ ok: true })
      }
      if (isReposGql(url)) {
        return gqlReposResponse(repos.map((r) => ({
          repositoryId: r.id,
          name: r.name,
          resolvedLocalPath: r.local_path,
          status: r.status.toUpperCase(),
          errorMessage: null,
          autoSync: r.auto_sync,
          syncInterval: r.sync_interval,
          updatedAt: r.updated_at,
        })))
      }
      if (isPullsGql(url)) return gqlPullsResponse()
      if (url.includes('/api/v1/repositories/repo-1/')) return jsonResponse({ state: 'unavailable', error: 'none', changes: [] })
      return jsonResponse({})
    }) as typeof fetch

    authSession.value = makeSignedInSession({ role: 'admin' })
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="ssh-pool-note"]')?.textContent).toBe('macOS arm64 builder')
    })

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${ReposTab} title="Git 저장소" onInspect=${vi.fn()} />`, { container })
    const scanBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((b) => b.textContent?.includes('찾아 등록'))
      expect(btn).toBeTruthy()
      return btn!
    })
    scanBtn.click()
    await vi.waitFor(() => {
      expect(calls).toContain('POST /api/v1/repositories/discover')
    })
    const unregisterBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((b) => b.textContent?.trim() === '등록 해제')
      expect(btn).toBeTruthy()
      return btn!
    })
    unregisterBtn.click()
    const confirmBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((b) => b.textContent?.trim() === '해제 확인')
      expect(btn).toBeTruthy()
      return btn!
    })
    confirmBtn.click()
    await vi.waitFor(() => {
      expect(calls).toContain('DELETE /api/v1/repositories/repo-1')
    })
  })
})
