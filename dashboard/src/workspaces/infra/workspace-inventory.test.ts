// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { SshPool } from './sandboxes-model'
import { FirecrackerWorkspaces } from './firecracker-workspaces'
import { WorkspaceConsole } from './workspace-console'
import { addPoint, inventory, selectGroups } from './workspace-inventory'
import type { LinkedWorker, PoolView, RunningWorker, WorkspaceGuest } from './workspace-pool'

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

describe('Firecracker VM accounting', () => {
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
