// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { SshPool } from './sandboxes-model'
import { FirecrackerWorkspaces } from './firecracker-workspaces'
import { WorkspaceConsole } from './workspace-console'
import { WorkspaceInventory } from './workspace-inventory-view'
import type { Target, TerminalStatus } from './workspace-pty'
import { addPoint, inventory, selectGroups } from './workspace-inventory'
import { additionalGuests, withheld } from './workspace-capacity'
import { bucketHistory } from './workspace-history'
import type { LinkedWorker, PoolView, RunningWorker, WorkspaceCapacity, WorkspaceGuest, WorkspaceHistory } from './workspace-pool'

const channel = vi.hoisted(() => ({ attach: vi.fn(), key: vi.fn(), dispose: vi.fn() }))
vi.mock('./workspace-pty', () => ({ attach: channel.attach }))

const host = { cpus: 2, memory: 3072 * 2 ** 20, disk: 32 * 2 ** 30 } as const
const metrics = {
  cpu_percent: 20, memory_total: 2048, memory_available: 1200, disk_total: 8192, disk_available: 2048,
}
const alpha: WorkspaceGuest = {
  id: 'vm-active', keeper: 'alpha', generation: 'a', state: 'running', cpus: 1, memory: 512 * 2 ** 20,
  users: 1, cpu_cores: 0, rss_bytes: 42, age_sec: 350,
}
const other: WorkspaceGuest = {
  keeper: 'archive', generation: 'b', id: 'lab-experiment', state: 'running',
  cpus: 4, memory: 2 ** 31, cpu_cores: 0.25, rss_bytes: 1024, age_sec: 20,
}
const linked: LinkedWorker = {
  ...host, name: 'linux-lab', state: 'running', endpoints: ['lab', 'alias'],
  usage: { ...metrics, guests: [other, { ...other, keeper: 'old', generation: 'c', id: 'closed', state: 'stopped' }] },
}
const managed: RunningWorker = {
  ...host, name: 'linux-managed', state: 'running', local_shim: true, linked: [linked],
  usage: { ...metrics, max_cpus: 2, max_memory_mib: 1024, guest_cpus: 1, guest_memory_mib: 512,
    idle_sec: 30, shim_source: 'current', guests: [alpha] },
}
const base: PoolView = {
  selection: 'default', endpoint: 'pool', revision: 'rev', source: 'current', worker: managed,
  worker_memory: { mib: 3072, linux_mib: 1024, declared: false }, internet: false,
  observed_at: 100, refreshing: false, operation: null,
}
function pool(name: string, channel: SshPool['channel'], keepers: string[]): SshPool {
  return {
    name, channel, keepers, host: '127.0.0.1', port: 5678, user: 'test', remoteRoot: null, note: null,
    maxSessions: 88, reachability: null, shim: { kind: 'not_asked' }, lastDispatch: { kind: 'unseen' },
    keeperDispatches: [],
  }
}
const pools = [
  pool('pool', 'FIRECRACKER_DEFAULT', ['alpha', 'idle']),
  pool('lab', 'SHELL', ['beta']), pool('alias', 'SHELL', []), pool('different', 'SHELL', ['archive']),
]

const capacity: WorkspaceCapacity = {
  max_cpus: 2, max_memory_mib: 1024, guest_cpus: 1, guest_memory_mib: 512,
  available_cpus: 0, available_memory_mib: 0, reserved_cpus: 1, reserved_memory_mib: 512,
  busy: 1, starting: 0, releasing: 0, unconfirmed: 0, idle: 0, stopping: false,
  queued_jobs: 1, running_jobs: 0, releasing_jobs: 0,
}
const hour = 3600
const at = hour * 500000
const history: WorkspaceHistory = {
  since: at - 30 * hour + 100, interrupted: at - 25 * hour, as_of: at + 200,
  hours: [
    { at: at - 24 * hour, boots: 3, requests: 1, probes: 9, wait_ms: 710, busy_ms: 10000, idle_ms: 30000 },
    { at: at - 23 * hour, boots: 2, requests: 2, probes: 1, wait_ms: 20, busy_ms: 1500, idle_ms: 3000 },
    { at, boots: 1, requests: 1, probes: 0, wait_ms: 70, busy_ms: 1500, idle_ms: 0 },
  ],
}

describe('Firecracker VM accounting', () => {
  it('fits the configured VM size to both free resources after priority reservations', () => {
    expect(withheld(2, 1, 0, false)).toEqual({ queued: 1, closed: 0 })
    expect(withheld(2, 1, 0, true)).toEqual({ queued: 0, closed: 1 })
    expect(withheld(2, 4, 0, false)).toEqual({ queued: 0, closed: 0 })
    expect(additionalGuests(capacity)).toBe(0)
    expect(additionalGuests({ ...capacity, available_cpus: 2, available_memory_mib: 511 })).toBe(0)
    expect(additionalGuests({ ...capacity, available_cpus: 2, available_memory_mib: 768 })).toBe(1)
    expect(additionalGuests({ ...capacity, guest_cpus: 2, available_cpus: 1, available_memory_mib: 1024 })).toBe(0)
  })

  it('uses the worker clock and distinguishes unrecorded, quiet and partial hours', () => {
    const day = bucketHistory(history, 24)
    expect(day).toMatchObject({ totals: { boots: 3, requests: 3, wait_ms: 90, probes: 1 }, interrupted: false })
    expect(day.groups[1]).toMatchObject({ recorded: true, values: { boots: 0, requests: 0 } })
    expect(day.groups.at(-1)).toMatchObject({ from: at, until: at + 200, values: { requests: 1 } })
    const week = bucketHistory(history, 168)
    expect(week).toMatchObject({ totals: { boots: 6, requests: 4, wait_ms: 800 }, interrupted: true, incomplete: true })
    expect(week.groups[0]?.recorded).toBe(false)
    expect(week.groups.at(-2)).toMatchObject({ recorded: true, from: history.since, values: { boots: 3 } })
  })

  it('counts each running guest once and leaves a nonmatching name unassigned', () => {
    const data = inventory(base, pools, true)
    expect(data).toMatchObject({ total: 2, linked: 1, unmatched: 1, partial: false })
    expect(data.managed?.assigned).toBe(2)
    const unresolved = selectGroups(data.groups, { filter: 'unmatched', order: 'state', text: '' })
    expect(unresolved.map(g => g.routes.map(r => [r.keeper, r.binding]))).toEqual([[['archive', null]]])
    const byCpu = selectGroups(data.groups, { filter: 'running', order: 'cpu_cores', text: '' })
    expect(byCpu.flatMap(g => g.routes.map(r => r.keeper))).toEqual(['archive', 'alpha'])
    expect(selectGroups(data.groups, { filter: 'all', order: 'state', text: 'ALIAS' })
      .flatMap(g => g.routes.map(r => r.keeper))).toEqual(['archive', 'beta', 'old'])
    expect(inventory(base, pools, false).unmatched).toBe(2)
    expect(inventory(base, [pool('pool', 'SHELL', ['alpha'])], true).managed?.assigned).toBeNull()
  })

  it('keeps a linked label distinct from a verified local assignment even if it has the same name', () => {
    const data = inventory(base, [...pools.filter(p => p.name !== 'lab'), pool('lab', 'SHELL', ['archive'])], true)
    const row = data.groups.find(g => !g.managed)?.routes.find(r => r.keeper === 'archive')
    expect(row?.kind).toBe('label')
    expect(row?.binding?.pool.name).toBe('lab')
    expect(data.unmatched).toBe(1)
    const check = { ...alpha, keeper: '.install' }
    const data2 = inventory({ ...base, worker: { ...managed, usage: { ...managed.usage, guests: [check] } } }, pools, true)
    expect(data2).toMatchObject({ total: 2, unmatched: 1, checks: 1 })
  })

  it('never converts a missing inventory, unverified key or failed registry into an all-clear', () => {
    for (const lost of [null, [{ state: 'unverified', endpoints: ['lab'] }],
      [{ ...linked, usage: { ...linked.usage, guests: null } }]] as const) {
      const data = inventory({ ...base, worker: { ...managed, linked: lost } }, pools, true)
      expect(data).toMatchObject({ total: 1, linkedPartial: true, partial: true, measured: 1 })
    }
    expect(inventory({ ...base, worker: { state: 'unavailable', linked: [linked] } }, pools, true))
      .toMatchObject({ total: 1, linked: 1, partial: true })
  })

  it('preserves observation gaps, coalesces the same sample and discards old history', () => {
    const first = { at: 10, total: 0, partial: false, locations: [] }
    const next = { at: 184, total: 1, partial: true, locations: ['linux-lab · archive'] }
    const samples = addPoint(addPoint([first], first), next)
    expect(samples).toEqual([first, next])
    expect(addPoint(samples, { ...first, at: 320 })[0]).toBe(next)
    expect(addPoint(samples, first)).toEqual([first])
  })
})

describe('VM inventory on the administrator screen', () => {
  let snapshot: PoolView
  let calls: string[]
  const navigate = vi.fn()
  const renderView = (refreshKey: number) => html`<${WorkspaceConsole} refreshKey=${refreshKey}
    onSettled=${vi.fn()} pools=${pools} complete=${true} onOpen=${navigate} />`
  const click = async (name: string) => fireEvent.click(await screen.findByRole('button', { name }))
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    calls = []
    navigate.mockClear()
    snapshot = base
    vi.stubGlobal('fetch', vi.fn(async (_url: unknown, init?: RequestInit) => {
      calls.push(init?.method ?? 'GET')
      return new Response(JSON.stringify({ schema_version: 1, data: snapshot }), {
        headers: { 'content-type': 'application/json' },
      })
    }))
  })
  afterEach(() => { cleanup(); vi.unstubAllGlobals(); resetAuthStateForTests() })

  const refresh = vi.fn()
  const inventoryWith = (overrides: Partial<WorkspaceGuest> = {}, fresh = true,
    revision = base.revision, complete = true) => {
    const guest = { ...alpha, operator_console: true, ...overrides }
    const usage = { ...managed.usage, guests: [guest], worker_current: true }
    const view = { ...base, terminal_revision: revision, revision: 'setup-only', worker: { ...managed, usage } }
    return html`<${WorkspaceInventory} view=${view} fresh=${fresh} refresh=${refresh} pools=${pools} complete=${complete} />`
  }

  it('requires a measured operator VM and new consent after an assignment or generation change', async () => {
    // Keep the observation request open until the user leaves watch mode.
    // A pool JSON response would disconnect the reader and schedule retries.
    const readers = new Set<AbortSignal>()
    vi.mocked(fetch).mockImplementation((url, init) => {
      expect(String(url)).toContain('/dashboard/execute-output/alpha')
      calls.push(init?.method ?? 'GET')
      const signal = init?.signal
      if (!signal) throw new Error('expected an abortable output stream')
      readers.add(signal)
      return new Promise<Response>((_, reject) => {
        signal.addEventListener('abort', () => {
          readers.delete(signal)
          reject(new DOMException('closed', 'AbortError'))
        }, { once: true })
      })
    })
    channel.attach.mockClear().mockImplementation((_host: HTMLElement, _target: Target, update: (s: TerminalStatus) => void) => {
      update({ kind: 'ready' })
      return channel
    })
    channel.dispose.mockClear()
    channel.key.mockClear()
    refresh.mockClear()
    const open = 'alpha VM 터미널 열기'
    const ui = render(inventoryWith({ operator_console: false }))
    expect(screen.queryByRole('button', { name: /VM 터미널 열기/ })).toBeNull()
    ui.rerender(inventoryWith({}, false))
    await click(open)
    expect(readers.size).toBe(1)
    const start = () => screen.getByRole<HTMLButtonElement>('button', { name: '직접 입력' })
    expect(start().disabled).toBe(true)
    ui.rerender(inventoryWith({ terminal: true }))
    expect(screen.getByText('운영자 터미널 사용 중')).toBeTruthy()
    expect(screen.getByText('처리 중인 Keeper 요청 없음')).toBeTruthy()
    expect(start().disabled).toBe(true)
    ui.rerender(inventoryWith())
    await click('직접 입력')
    await click('취소')
    expect(document.activeElement).toBe(start())
    expect(channel.attach).not.toHaveBeenCalled()
    await click('직접 입력')
    ui.rerender(inventoryWith({ terminal: true }))
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '이 VM에서 입력 허용' }).disabled).toBe(true)
    ui.rerender(inventoryWith())
    await click('이 VM에서 입력 허용')
    await screen.findByText('직접 입력 중')
    expect(readers.size).toBe(0)
    expect(channel.attach).toHaveBeenCalledWith(expect.any(HTMLElement), {
      keeper: alpha.keeper, worker: managed.name, generation: alpha.generation, revision: base.revision,
    }, expect.any(Function))
    const gap: PoolView = { ...base, revision: 'after-verify', terminal_revision: base.revision,
      worker: { state: 'unavailable' } }
    ui.rerender(html`<${WorkspaceInventory} view=${gap} fresh=${false} pools=${pools} complete=${true} />`)
    expect(screen.queryByRole('button', { name: open })).toBeNull()
    expect(screen.getByText('직접 입력 중')).toBeTruthy()
    expect(channel.dispose).not.toHaveBeenCalled()
    ui.rerender(inventoryWith({}, true, base.revision, false))
    expect(screen.queryByRole('button', { name: open })).toBeNull()
    expect(screen.getByText('직접 입력 중')).toBeTruthy()
    await click('Ctrl+C')
    expect(channel.key).toHaveBeenCalledWith('\x03')
    ui.rerender(inventoryWith({ terminal: true }))
    expect(channel.dispose).not.toHaveBeenCalled()
    expect(channel.attach).toHaveBeenCalledTimes(1)
    await click('연결 종료')
    expect(refresh).toHaveBeenCalledTimes(1)
    expect(document.activeElement).toBe(screen.getByRole('button', { name: '터미널 닫기' }))
    expect(channel.dispose).toHaveBeenCalledTimes(1)
    expect(start().disabled).toBe(true)
    ui.rerender(inventoryWith())
    await click('직접 입력')
    await click('이 VM에서 입력 허용')
    await screen.findByText('직접 입력 중')
    ui.rerender(inventoryWith({ generation: 'new-vm' }))
    expect(channel.dispose).toHaveBeenCalledTimes(2)
    expect(screen.queryByRole('dialog')).toBeNull()
    await click(open)
    await click('직접 입력')
    ui.rerender(inventoryWith({ generation: 'new-vm' }, true, 'new-configuration'))
    ui.rerender(inventoryWith({ generation: 'new-vm' }))
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(channel.attach).toHaveBeenCalledTimes(2)
    await click(open)
    await click('직접 입력')
    await click('이 VM에서 입력 허용')
    await screen.findByText('직접 입력 중')
    act(() => { bumpSessionEpoch() })
    expect(channel.dispose).toHaveBeenCalledTimes(3)
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(calls.every(method => method === 'GET')).toBe(true)
    expect(readers.size).toBe(0)
  })

  it('only links exact managed requests and makes the matching Task, Goal and tool searchable', async () => {
    const call = { tool: 'Read', task_id: 'task-9', goal_ids: ['goal-1', 'goal-2'], turn_kind: 'direct', at } as const
    const usage = { ...managed.usage, guests: [{ ...alpha, requests: [call] }] }
    const foreign = { ...linked, usage: { ...linked.usage, guests: [{ ...other, users: 1,
      requests: [{ ...call, task_id: 'another-task' }] }] } }
    snapshot = { ...base, worker: { ...managed, linked: [foreign], usage } }
    const ui = render(renderView(0))
    const task = await screen.findByRole('link', { name: 'task-9' })
    expect(task.getAttribute('href')).toBe('#/work/tasks/task-9')
    expect(screen.getByRole('link', { name: 'goal-2' }).getAttribute('href')).toBe('#/work/goals/goal-2')
    expect(screen.queryByRole('link', { name: 'another-task' })).toBeNull()
    for (const value of ['TASK-9', 'goal-2', 'READ']) {
      fireEvent.change(screen.getByRole('searchbox'), { target: { value } })
      expect(screen.queryByRole('button', { name: 'archive VM 상세' })).toBeNull()
      expect(screen.getByRole('button', { name: 'alpha VM 상세' })).toBeTruthy()
    }
    snapshot = { ...base, worker: { ...managed, usage: { ...usage,
      guests: [{ ...alpha, users: 0, idle_left_sec: 25, requests: [], last_request: call }] } } }
    ui.rerender(renderView(1))
    await screen.findByText('마지막 실행 연결')
    snapshot = base
    ui.rerender(renderView(2))
    await waitFor(() => expect(screen.queryByRole('link', { name: 'task-9' })).toBeNull())
    expect(calls).toEqual(['GET', 'GET', 'GET'])
  })

  it('keeps a confirmed request addressable without granting an unverified Keeper settings shortcut', async () => {
    const call = { tool: 'Read', task_id: 'task-49', goal_ids: null, turn_kind: 'direct', at } as const
    const guest = { ...alpha, keeper: 'unlisted', requests: [call] }
    snapshot = { ...base, worker: { ...managed, usage: { ...managed.usage, guests: [guest] } } }
    render(renderView(0))
    await click('unlisted VM 상세')
    expect(screen.getByRole('link', { name: 'task-49' }).getAttribute('href')).toBe('#/work/tasks/task-49')
    expect(screen.queryByRole('button', { name: 'unlisted Keeper 샌드박스 설정' })).toBeNull()
    expect(navigate).not.toHaveBeenCalled()
    expect(calls).toEqual(['GET'])
  })

  it('keeps admission and hourly usage independent of VM counts, even if the list becomes unavailable', async () => {
    const busy = { ...capacity, workspace_queue: { waiting: 2, limit: 4 } }
    snapshot = { ...base, worker: { ...managed, usage: { ...managed.usage, scheduler: { capacity: busy, history } } } }
    const ui = render(renderView(0))
    const admission = await screen.findByRole('region', { name: '관리 풀 예약과 가용 자원' })
    expect(within(admission).getByText('0대')).toBeTruthy()
    const waiting = within(admission).getByRole('meter', { name: 'VM 배정 대기' }) as HTMLMeterElement
    expect([waiting.value, waiting.max]).toEqual([2, 4])
    const usage = screen.getByRole('region', { name: '관리 워커 사용 기록' })
    expect(within(usage).getByText('30 ms')).toBeTruthy()
    const slider = within(usage).getByRole('slider') as HTMLInputElement
    fireEvent.change(slider, { target: { value: '0' } })
    expect(slider.getAttribute('aria-valuetext')).toContain('기동 2회')
    await click('7일')
    expect(slider.max).toBe('6')
    expect(slider.value).toBe('6')
    expect(within(usage).getByText('200 ms')).toBeTruthy()
    fireEvent.change(slider, { target: { value: '0' } })
    expect(slider.getAttribute('aria-valuetext')).toContain('기록 시작 전')
    expect(calls).toEqual(['GET'])
    const free = { ...capacity, queued_jobs: 0, available_cpus: 1, available_memory_mib: 512 }
    snapshot = { ...base, worker: { ...managed, usage: { ...managed.usage,
      guests: null, scheduler: { capacity: free, history: null } } } }
    ui.rerender(renderView(1))
    await within(admission).findByText('1대')
    expect(within(admission).queryByRole('meter', { name: 'VM 배정 대기' })).toBeNull()
    expect(screen.queryByRole('slider')).toBeNull()
    expect(screen.queryByRole('meter', { name: '실행 중인 VM' })).toBeNull()
    expect(calls).toEqual(['GET', 'GET'])
  })

  it('filters and opens real bindings locally without contacting a VM or changing fleet totals', async () => {
    render(renderView(0))
    const managedMeter = await screen.findByRole('meter', { name: '실행 중인 VM' }) as HTMLMeterElement
    expect(managedMeter.value).toBe(1)
    await click('실행 중 2')
    expect(screen.queryByRole('button', { name: 'beta Keeper 샌드박스 설정' })).toBeNull()
    await click('배정 확인 필요 1')
    const details = await screen.findByRole('button', { name: 'archive VM 상세' })
    expect(screen.queryByRole('button', { name: 'archive Keeper 샌드박스 설정' })).toBeNull()
    fireEvent.click(details)
    const region = document.getElementById(details.getAttribute('aria-controls')!)!
    expect(region.hidden).toBe(false)
    expect(within(region).getByText('lab-experiment')).toBeTruthy()
    expect(managedMeter.value).toBe(1)
    const search = screen.getByRole('searchbox')
    fireEvent.change(search, { target: { value: 'not-an-instance' } })
    expect(screen.queryByRole('button', { name: 'archive VM 상세' })).toBeNull()
    await click('필터 초기화')
    await click('beta Keeper 샌드박스 설정')
    expect(navigate).toHaveBeenCalledWith('beta')
    fireEvent.change(search, { target: { value: 'CLOSED' } })
    await click('old VM 상세')
    fireEvent.keyDown(search, { key: 'Escape' })
    expect((search as HTMLInputElement).value).toBe('')
    expect(calls).toEqual(['GET'])
  })

  it('orders actual usage and keeps the filter when a second sample retires a VM', async () => {
    const ui = render(renderView(0))
    const sort = await screen.findByRole('combobox', { name: 'VM 정렬' })
    fireEvent.change(sort, { target: { value: 'rss_bytes' } })
    const order = () => screen.getAllByRole('region', { name: /^Linux 워커 / }).map(r => r.getAttribute('aria-label'))
    expect(order()[0]).toBe('Linux 워커 linux-lab')
    fireEvent.change(sort, { target: { value: 'age_sec' } })
    expect(order()[0]).toBe('Linux 워커 linux-managed')
    await click('실행 중 2')
    snapshot = { ...base, observed_at: 130, worker: { ...managed, linked: [] } }
    ui.rerender(renderView(1))
    await waitFor(() => expect(screen.getByRole('button', { name: '실행 중 1' }).getAttribute('aria-pressed')).toBe('true'))
    expect(order()).toEqual(['Linux 워커 linux-managed'])
    await click('VM 대수 측정 기록')
    const history = screen.getByRole('button', { name: 'VM 대수 측정 기록' })
    const log = document.getElementById(history.getAttribute('aria-controls')!)!
    const [last, earlier] = within(log).getAllByRole('listitem')
    expect(earlier?.textContent).toContain('archive')
    expect(last?.textContent).not.toContain('archive')
    expect(calls).toEqual(['GET', 'GET'])
  })

  it('retires a confirmation when the managed worker changes but its selection stays the same', async () => {
    const ui = render(renderView(0))
    await click('실행 점검')
    const confirm = screen.getByRole('button', { name: '점검 시작' })
    snapshot = { ...base, worker: { ...managed, name: 'linux-replacement' } }
    ui.rerender(renderView(1))
    await screen.findByRole('region', { name: 'Linux 워커 linux-replacement' })
    expect(confirm.isConnected).toBe(false)
    expect(calls).toEqual(['GET', 'GET'])
  })

  it('keeps the operator pool read-only while its verified local workers remain searchable', async () => {
    snapshot = { ...base, selection: 'operator', worker: { state: 'operator', linked: [linked] } }
    render(renderView(0))
    await click('실행 중 1')
    await click('archive VM 상세')
    expect(screen.queryByRole('button', { name: '실행 점검' })).toBeNull()
    expect(screen.queryByRole('button', { name: '기본 배정 끄기' })).toBeNull()
    expect(calls).toEqual(['GET'])
  })

  it('keeps two distinct sample times and the VM selection during sandbox search and an undated refresh', async () => {
    const panel = (refreshKey: number, filtering = false) => html`<${FirecrackerWorkspaces}
      refreshKey=${refreshKey} onSettled=${vi.fn()} pools=${pools} complete=${true}
      onOpen=${navigate} filtering=${filtering} visiblePools=${filtering ? [] : pools} />`
    const ui = render(panel(0))
    await click('실행 중 2')
    snapshot = { ...base, observed_at: 145, worker: { ...managed, linked: [] } }
    ui.rerender(panel(1))
    await screen.findByRole('button', { name: '실행 중 1' })
    await click('VM 대수 측정 기록')
    const history = screen.getByRole('button', { name: 'VM 대수 측정 기록' })
    const log = document.getElementById(history.getAttribute('aria-controls')!)!
    ui.rerender(panel(1, true))
    expect(history.isConnected).toBe(true)
    expect(screen.getByRole('button', { name: 'alpha Keeper 샌드박스 설정' })).toBeTruthy()
    ui.rerender(panel(1))
    expect(history.getAttribute('aria-expanded')).toBe('true')
    expect(screen.getByRole('button', { name: '실행 중 1' }).getAttribute('aria-pressed')).toBe('true')
    snapshot = { ...base, observed_at: null }
    ui.rerender(panel(2))
    await screen.findByRole('button', { name: '실행 중 2' })
    const positions = Array.from(history.querySelectorAll('rect'), r => Number(r.getAttribute('x')))
    expect(positions[0]).toBeLessThan(positions[1]!)
    expect(within(log).getAllByRole('listitem')).toHaveLength(2)
    expect(calls).toEqual(['GET', 'GET', 'GET'])
  })

  it('keeps known VMs available for inspection when a different worker times out', async () => {
    snapshot = { ...base, worker: { ...managed, linked: [
      { state: 'unavailable', endpoints: ['other'], reason: 'timeout' },
    ] } }
    render(renderView(0))
    await click('실행 중 1')
    await click('alpha VM 상세')
    const summary = screen.getByRole('group', { name: 'Firecracker 실행 현황' })
    expect(within(summary).getByText('최소 1대', { selector: 'strong' })).toBeTruthy()
    expect(screen.queryByRole('button', { name: 'beta Keeper 샌드박스 설정' })).toBeNull()
    expect(calls).toEqual(['GET'])
  })
})
