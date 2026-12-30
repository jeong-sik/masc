// @vitest-environment jsdom

import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isSandboxesFleetGqlUrl, sandboxesFleetFromLegacy } from '../../test-support/sandboxes-graphql'
import { InfraWorkspace } from './index'
import type { InternetAccess } from './keeper-internet-access'
import type { DockerKeeper, MicroVmGuest } from './sandboxes-model'
import { DockerTable, MicroVmTable } from './sandboxes-tables'
import { sortByPriority, toneRank } from './sandboxes-keyboard'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

async function flushUi(ms = 20): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

function makeGuest(overrides: Partial<MicroVmGuest> & { readonly keeper: string }): MicroVmGuest {
  return {
    guestName: `${overrides.keeper}-vm`,
    presence: { kind: 'known', code: 'running' },
    socket: { status: { kind: 'known', code: 'socket_present' }, pathBasename: 'agent.sock', fileKind: null },
    shim: { status: { kind: 'known', code: 'matched' }, buildIdentity: 'b1', shimIdentity: null, serverIdentity: null, detail: null },
    backend: { kind: 'known', code: 'apple_container' },
    network: { kind: 'known', code: 'none' },
    cpus: 2,
    memoryMib: 2048,
    ...overrides,
  }
}

const SAMPLE_FLEET = {
  probe_state: { kind: 'fresh', measured_at_unix: 1_760_000_000, error: null },
  summary: { ssh_keepers: 1 },
  shim_parity: { status: 'matched', build_identity: 'build-abc' },
  microvm_guests: [
    {
      keeper: 'healthy-vm',
      guest_name: 'vm-healthy',
      presence: 'running',
      backend: 'apple_container',
      network_mode: 'none',
      guest_size: { cpus: 2, memory_mib: 2048 },
      agent_socket: { status: 'socket_present', path_basename: 'healthy.sock' },
      shim_parity: { status: 'matched', build_identity: 'build-abc' },
    },
    {
      keeper: 'warn-vm',
      guest_name: 'vm-warn',
      presence: 'unavailable',
      backend: 'microsandbox',
      network_mode: 'policy',
      guest_size: { cpus: 4, memory_mib: 4096 },
      agent_socket: { status: 'socket_present', path_basename: 'warn.sock' },
      shim_parity: { status: 'matched', build_identity: 'build-abc' },
    },
    {
      keeper: 'bad-vm',
      guest_name: 'vm-bad',
      presence: 'running',
      backend: 'nerdctl_kata',
      network_mode: 'inherit',
      guest_size: { cpus: 1, memory_mib: 1024 },
      agent_socket: { status: 'non_socket', file_kind: 'fifo' },
      shim_parity: { status: 'mismatch', shim_identity: 'old', server_identity: 'new' },
    },
  ],
  ssh_pools: [
    {
      pool_name: 'tokyo-pool',
      host: 'tokyo.example.internal',
      port: 2222,
      unix_user: 'ops',
      remote_root: '/srv/masc',
      note: 'primary pool',
      max_sessions: 8,
      active_sessions: 1,
      reachability: { status: 'reachable', rtt_ms: 4.2, measured_at_unix: 1_760_000_000 },
      keeper_sessions: [{ keeper: 'ssh-alpha' }],
    },
  ],
  ssh_unbound_keepers: [
    {
      keeper: 'unbound-beta',
      binding_state: 'endpoint_unknown',
      remote_endpoint: 'missing-ep',
    },
  ],
  docker_keepers: [
    { keeper: 'docker-healthy', network_mode: 'none' },
    { keeper: 'docker-warn', network_mode: 'bridge' },
  ],
  unobserved_reasons: [],
}

describe('sandboxes-keyboard helpers', () => {
  it('orders bad before warn before neutral and preserves relative order', () => {
    expect(toneRank('bad')).toBe(0)
    expect(toneRank('warn')).toBe(1)
    expect(toneRank('ok')).toBe(2)
    expect(toneRank('muted')).toBe(2)
    const items = [
      { id: 'ok-1', tone: 'ok' as const },
      { id: 'warn-1', tone: 'warn' as const },
      { id: 'bad-1', tone: 'bad' as const },
      { id: 'warn-2', tone: 'warn' as const },
      { id: 'bad-2', tone: 'bad' as const },
    ]
    expect(sortByPriority(items, (x) => toneRank(x.tone)).map((x) => x.id)).toEqual([
      'bad-1',
      'bad-2',
      'warn-1',
      'warn-2',
      'ok-1',
    ])
  })
})

describe('Infra > Sandboxes priority sort and / filter UX', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const rowTexts = (testId: string) =>
    Array.from(container.querySelectorAll(`[data-testid="${testId}"] tbody tr`)).map((tr) => tr.textContent ?? '')

  const setFilter = async (value: string) => {
    const input = container.querySelector<HTMLInputElement>('[data-testid="sandbox-filter-input"]')!
    input.value = value
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
  }

  it('sorts bad then warn then healthy rows first by default in MicroVmTable and DockerTable', () => {
    const guests: MicroVmGuest[] = [
      makeGuest({
        keeper: 'alpha-ok',
        socket: { status: { kind: 'known', code: 'socket_present' }, pathBasename: 'a.sock', fileKind: null },
      }),
      makeGuest({
        keeper: 'beta-warn',
        presence: { kind: 'known', code: 'unavailable' },
        socket: { status: { kind: 'known', code: 'socket_present' }, pathBasename: 'b.sock', fileKind: null },
      }),
      makeGuest({
        keeper: 'gamma-bad',
        socket: { status: { kind: 'known', code: 'non_socket' }, pathBasename: null, fileKind: 'fifo' },
      }),
      makeGuest({
        keeper: 'delta-ok',
        socket: { status: { kind: 'known', code: 'socket_present' }, pathBasename: 'd.sock', fileKind: null },
      }),
    ]
    const docker: DockerKeeper[] = [
      { keeper: 'dk-ok', network: { kind: 'known', code: 'none' } },
      { keeper: 'dk-warn', network: { kind: 'unknown', raw: 'bridge' } },
      { keeper: 'dk-ok-2', network: { kind: 'known', code: 'inherit' } },
    ]
    const access: InternetAccess = { choices: new Map(), choose: vi.fn() }
    render(
      html`
        <div>
          <${MicroVmTable} guests=${guests} access=${access} onOpen=${vi.fn()} />
          <${DockerTable} keepers=${docker} access=${access} onOpen=${vi.fn()} />
        </div>
      `,
      { container },
    )

    const vmRows = rowTexts('sandbox-microvm')
    expect(vmRows.map((t) => ['gamma-bad', 'beta-warn', 'alpha-ok', 'delta-ok'].find((k) => t.includes(k)))).toEqual([
      'gamma-bad',
      'beta-warn',
      'alpha-ok',
      'delta-ok',
    ])

    const dockerRows = rowTexts('sandbox-docker')
    expect(dockerRows.map((t) => ['dk-warn', 'dk-ok-2', 'dk-ok'].find((k) => t.includes(k)))).toEqual([
      'dk-warn',
      'dk-ok',
      'dk-ok-2',
    ])
  })

  it('shows the declared default and manual pools without inferring guest liveness from SSH', async () => {
    const [pool] = SAMPLE_FLEET.ssh_pools
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return jsonResponse(sandboxesFleetFromLegacy({
        ...SAMPLE_FLEET,
        ssh_pools: [
          { ...pool, pool_name: 'firecracker-in-name', channel: 'SHELL' },
          {
            ...pool, pool_name: 'lab', channel: 'FIRECRACKER_DEFAULT',
            shim_probe: {
              status: 'answered', observed_at_unix: 1_760_000_005,
              shim_parity: { status: 'mismatch', shim_identity: 'old/clean', server_identity: 'new/clean' },
            },
            keeper_sessions: [
              { keeper: 'ran-later', last_dispatch: {
                __typename: 'SandboxPayloadFinished', atUnix: 1_760_000_009, processStatus: 'EXITED', code: 0,
              } },
              { keeper: 'failed-earlier', last_dispatch: {
                __typename: 'SandboxDispatchFailed', atUnix: 1_760_000_008, failure: 'REMOTE_TIMEOUT',
              } },
            ],
          },
          { ...pool, pool_name: 'manual-box', channel: 'FIRECRACKER_POOL', keeper_sessions: [] },
        ],
      }))
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(rowTexts('sandbox-ssh-pools')).toHaveLength(3))
    const summary = container.querySelector('section[aria-label="Firecracker 작업 공간"]')!
    const [primary, manual] = summary.querySelectorAll('.sbx-fc-row')
    expect(summary.textContent).not.toContain('firecracker-in-name')
    expect(primary?.textContent).toContain('새 Keeper 기본')
    expect(primary?.textContent).toContain('배정 Keeper 2')
    expect(primary?.textContent).toContain('동시 요청 한도 8')
    const latest = primary?.querySelector('.sbx-fc-evidence .sbx-inline')
    expect(latest?.textContent).toContain('ran-later')
    expect(latest?.textContent).toContain('명령 정상 종료')
    expect(latest?.textContent).not.toContain('failed-earlier')
    const warnings = primary?.querySelector('details')
    warnings?.querySelector('summary')?.click()
    expect(warnings?.open).toBe(true)
    expect(warnings?.querySelector('li')?.textContent).toMatch(/failed-earlier\s+명령 전달 오류/)
    expect(warnings?.querySelector('li')?.textContent).toContain('원격 대기 시간 초과')
    expect(warnings?.textContent).not.toContain('ran-later')
    expect(primary?.textContent).toContain('마지막 게스트 점검 응답')
    expect(primary?.textContent).toContain('마지막 점검에서 본 빌드 불일치')
    expect(primary?.textContent).not.toContain('실행 중')
    expect(manual?.textContent).toContain('직접 선택')
    expect(manual?.textContent).toContain('배정 Keeper 0')
    expect(manual?.textContent).toContain('배정된 Keeper가 없습니다')
    expect(manual?.querySelector('.sbx-fc-evidence .sbx-word')?.getAttribute('data-tone')).toBe('muted')
    expect(manual?.textContent).toContain('게스트 응답 확인 전')
    expect(manual?.querySelector('.sbx-fc-evidence time')).toBeNull()
    expect(manual?.querySelector('.sbx-fc-evidence')?.textContent).not.toContain('마지막 점검에서 본 빌드')
    const guide = summary.querySelector<HTMLDetailsElement>('.sbx-fc-guide')!
    guide.querySelector('summary')!.click()
    expect(guide.open).toBe(true)
    expect(warnings?.open).toBe(true)
    expect(guide.textContent).toContain('--workspace-pool status')
    await setFilter('새 Keeper 기본')
    expect(rowTexts('sandbox-ssh-pools')).toHaveLength(1)
    expect(summary.textContent).not.toContain('manual-box')
    expect(summary.textContent).toContain('lab')
  })

  it.each([
    ['exit', { __typename: 'SandboxPayloadFinished', atUnix: 1_760_000_300, processStatus: 'EXITED', code: 12 }, '명령 종료 코드 12'],
    ['dispatch', { __typename: 'SandboxDispatchFailed', atUnix: 1_760_000_300, failure: 'SHIM_REFUSED' }, '명령 전달 오류'],
    ['unseen', null, '확인된 명령 기록이 없습니다'],
  ] as const)('separates %s from a successful worker connection', async (_, last_dispatch, label) => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return jsonResponse(sandboxesFleetFromLegacy({
        ...SAMPLE_FLEET,
        ssh_pools: [{ ...SAMPLE_FLEET.ssh_pools[0], channel: 'FIRECRACKER_POOL',
          keeper_sessions: [{ keeper: 'experiment', last_dispatch }] }],
      }))
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('.sbx-fc-row')?.textContent).toContain(label))
    const content = container.querySelector('.sbx-fc-row')!.textContent
    expect(content).toContain('워커 SSH')
    expect(content).not.toContain('명령 정상 종료')
    const warnings = container.querySelector('.sbx-fc-row')!.querySelector('details')
    if (!last_dispatch) {
      expect(warnings).toBeNull()
      return
    }
    warnings!.querySelector('summary')!.click()
    expect(warnings!.open).toBe(true)
    const row = warnings!.querySelector('li')!
    const time = row.querySelector('time')!.textContent
    const outcome = row.querySelector('.sbx-word')!.textContent
    expect(time).toBeTruthy()
    expect(outcome).toContain(label)
    expect(row.textContent?.trim().replace(/\s+/g, ' ')).toBe(`experiment ${outcome} ${time}`)
  })

  it('keeps an undated failure on a partial read without claiming the full count or a timestamp', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return jsonResponse(sandboxesFleetFromLegacy({
        ...SAMPLE_FLEET,
        unobserved_reasons: [{ scope: 'keeper:unknown', reason: 'cannot read Keeper' }],
        ssh_pools: [{ ...SAMPLE_FLEET.ssh_pools[0], channel: 'FIRECRACKER_POOL',
          keeper_sessions: [{ keeper: 'partial', last_dispatch: {
            __typename: 'SandboxDispatchFailed', atUnix: 0, failure: 'TRANSPORT_FAILED',
          } }] }],
      }))
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('.sbx-fc-row details')).not.toBeNull())
    const row = container.querySelector('.sbx-fc-row')!
    expect(row.textContent).toContain('배정 목록 미확인')
    const warnings = row.querySelector('details')!
    expect(warnings.querySelector('summary')?.textContent).toContain('확인한 기록 중 1건')
    warnings.querySelector('summary')!.click()
    expect(warnings.open).toBe(true)
    expect(warnings.querySelector('li')?.textContent).toMatch(/partial.*연결 오류.*시각 미확인/s)
    expect(warnings.querySelector('time')).toBeNull()
  })

  it.each(['SHELL', 'FIRECRACKER_POOL'])('avoids zero assignments on incomplete %s inventory', async (channel) => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return jsonResponse(sandboxesFleetFromLegacy({
        ...SAMPLE_FLEET,
        unobserved_reasons: [{ scope: 'keeper:unknown', reason: 'cannot read Keeper' }],
        ssh_pools: [{ ...SAMPLE_FLEET.ssh_pools[0], channel, keeper_sessions: [] }],
      }))
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(rowTexts('sandbox-ssh-pools')).toHaveLength(1))
    const row = container.querySelector('.sbx-fc-row')
    if (channel === 'SHELL') {
      expect(row).toBeNull()
      expect(container.querySelector('.sbx-fc-help')).toBeNull()
    } else {
      expect(row?.textContent).toContain('배정 Keeper 확인 필요')
      expect(row?.textContent).toContain('최근 실행 확인 필요')
      expect(row?.textContent).not.toContain('배정된 Keeper가 없습니다')
    }
  })

  it('offers the setup guide with a complete shell-only inventory, without inventing a pool', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) =>
      jsonResponse(isSandboxesFleetGqlUrl(String(input)) ? sandboxesFleetFromLegacy(SAMPLE_FLEET) : {}),
    ) as typeof fetch
    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('.sbx-fc-help summary')).not.toBeNull())
    expect(container.querySelector('.sbx-fc-row')).toBeNull()
    container.querySelector<HTMLElement>('.sbx-fc-help summary')!.click()
    expect(container.querySelector('.sbx-fc-help details')?.hasAttribute('open')).toBe(true)
    await setFilter('tokyo-pool')
    expect(container.querySelector('.sbx-fc-help')).toBeNull()
  })

  it('says which SSH server runs another shim, and which machine folder kept its old one', async () => {
    const [pool] = SAMPLE_FLEET.ssh_pools
    const server = (pool_name: string, shim_parity: Record<string, unknown>) =>
      ({ ...pool, pool_name, shim_probe: { status: 'answered', shim_parity } })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!isSandboxesFleetGqlUrl(String(input))) return jsonResponse({})
      return jsonResponse(sandboxesFleetFromLegacy({
        ...SAMPLE_FLEET,
        ssh_pools: [
          server('current-box', { status: 'matched', build_identity: 'build-abc' }),
          server('behind-box', { status: 'mismatch', shim_identity: 'build-old', server_identity: 'build-abc' }),
        ],
        ssh_shims_not_placed: [{ folder: 'behind-folder', reason: 'the new shim refuses its config' }],
      }))
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(rowTexts('sandbox-ssh-pools')).toHaveLength(2))

    const tones = Object.fromEntries(
      Array.from(container.querySelectorAll('[data-testid="sandbox-ssh-pools"] tbody tr')).map((row) => [
        ['current-box', 'behind-box'].find((name) => row.textContent?.includes(name)),
        row.querySelector('.sbx-pill')?.getAttribute('data-tone'),
      ]),
    )
    expect(tones).toEqual({ 'current-box': 'ok', 'behind-box': 'warn' })

    const notice = container.querySelector('[data-testid="sandbox-ssh-shims-not-placed"]')?.textContent
    expect(notice).toContain('behind-folder')
    expect(notice).toContain('the new shim refuses its config')
  })

  it('focuses filter on /, guards IME/modifiers/modals/editable targets, filters all 4 tables, and clears/blurs on Escape', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isSandboxesFleetGqlUrl(String(input))) return jsonResponse(sandboxesFleetFromLegacy(SAMPLE_FLEET))
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${InfraWorkspace} subroute="sandboxes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="sandbox-filter-input"]')).not.toBeNull())

    const input = container.querySelector<HTMLInputElement>('[data-testid="sandbox-filter-input"]')!
    expect(input.getAttribute('data-shortcut-search')).toBe('true')
    expect(container.querySelector('[data-testid="sandbox-filter-count"]')?.textContent?.trim()).toBe('전체 7')

    // Verify default unhealthy-first order on live tab too.
    expect(rowTexts('sandbox-microvm').map((t) => ['bad-vm', 'warn-vm', 'healthy-vm'].find((k) => t.includes(k)))).toEqual([
      'bad-vm',
      'warn-vm',
      'healthy-vm',
    ])
    expect(rowTexts('sandbox-docker').map((t) => ['docker-warn', 'docker-healthy'].find((k) => t.includes(k)))).toEqual([
      'docker-warn',
      'docker-healthy',
    ])

    // Guards: defaultPrevented, IME composition, modifiers, editable target, open modal.
    const prevented = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    prevented.preventDefault()
    window.dispatchEvent(prevented)
    expect(document.activeElement).not.toBe(input)

    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', isComposing: true, bubbles: true }))
    expect(document.activeElement).not.toBe(input)

    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', ctrlKey: true, bubbles: true }))
    expect(document.activeElement).not.toBe(input)

    const otherInput = document.createElement('input')
    document.body.appendChild(otherInput)
    otherInput.focus()
    otherInput.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true }))
    expect(document.activeElement).toBe(otherInput)
    otherInput.remove()

    const modal = document.createElement('div')
    modal.setAttribute('aria-modal', 'true')
    document.body.appendChild(modal)
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true }))
    expect(document.activeElement).not.toBe(input)
    modal.remove()

    // Unmodified / focuses the filter bar.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true }))
    expect(document.activeElement).toBe(input)

    // Filter MicroVM by spec/socket/shim word.
    await setFilter('microsandbox')
    expect(container.querySelector('[data-testid="sandbox-filter-count"]')?.textContent?.trim()).toBe('1 / 7')
    expect(rowTexts('sandbox-microvm')).toHaveLength(1)
    expect(rowTexts('sandbox-microvm')[0]).toContain('warn-vm')
    expect(container.querySelector('[data-testid="sandbox-docker"]')?.textContent).toContain('검색 결과 없음')

    // Filter SSH pool by host/bound keeper.
    await setFilter('ssh-alpha')
    expect(container.querySelector('[data-testid="sandbox-filter-count"]')?.textContent?.trim()).toBe('1 / 7')
    expect(rowTexts('sandbox-ssh-pools')).toHaveLength(1)
    expect(rowTexts('sandbox-ssh-pools')[0]).toContain('tokyo-pool')

    // Filter Docker Keeper by network word.
    await setFilter('bridge')
    expect(container.querySelector('[data-testid="sandbox-filter-count"]')?.textContent?.trim()).toBe('1 / 7')
    expect(rowTexts('sandbox-docker')).toHaveLength(1)
    expect(rowTexts('sandbox-docker')[0]).toContain('docker-warn')

    // Filter Unbound Keeper by reason word.
    await setFilter('endpoint_unknown')
    expect(container.querySelector('[data-testid="sandbox-filter-count"]')?.textContent?.trim()).toBe('1 / 7')
    expect(rowTexts('sandbox-ssh-unbound')).toHaveLength(1)
    expect(rowTexts('sandbox-ssh-unbound')[0]).toContain('unbound-beta')

    // IME composing Escape does not clear.
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', keyCode: 229, bubbles: true }))
    await flushUi()
    expect(input.value).toBe('endpoint_unknown')

    // First Escape clears query and keeps focus; second Escape blurs.
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    await flushUi()
    expect(input.value).toBe('')
    expect(document.activeElement).toBe(input)
    expect(container.querySelector('[data-testid="sandbox-filter-count"]')?.textContent?.trim()).toBe('전체 7')

    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    await flushUi()
    expect(document.activeElement).not.toBe(input)
  })
})
