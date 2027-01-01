// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { WorkspaceConsole } from './workspace-console'
import { formatUnixTs } from './types'
import type { PoolView } from './workspace-pool'

const preflight: PoolView = {
  selection: 'empty', endpoint: null, revision: 'initial', source: 'abc/clean',
  worker_memory: { mib: 3072, linux_mib: 1024, declared: false }, internet: false,
  operation: null, worker: { state: 'empty', local_shim: true },
  refreshing: false, observed_at: 1788504000,
}
const installed: PoolView = {
  ...preflight, selection: 'default', endpoint: 'managed', revision: 'installed',
  worker: {
    name: 'worker', state: 'running', local_shim: true, cpus: 2, memory: 3 * 2 ** 30, disk: 16 * 2 ** 30,
    usage: {
      cpu_percent: 0, memory_total: 2048, memory_available: 128, disk_total: 8192, disk_available: 0,
      max_cpus: 2, max_memory_mib: 1024, guest_cpus: 1, guest_memory_mib: 512, idle_sec: 30,
      shim_source: 'abc/clean', guests: [{ keeper: 'alpha', state: 'running', cpus: 1, memory: 512 * 2 ** 20 }],
    },
  },
}
const accepted = {
  id: 'initial', action: 'enable', phase: 'running', started_at: 1788504010, finished_at: null,
  progress: { step: 'kernel', received: 4096, total: 8192 },
} as const
const envelope = (data: unknown) => new Response(JSON.stringify({ data, schema_version: 1 }), {
  status: 200, headers: { 'Content-Type': 'application/json' },
})

const button = (name: string) => screen.findByRole('button', { name })
const click = async (name: string) => fireEvent.click(await button(name))

describe('Firecracker setup in the workspace', () => {
  const settled = vi.fn()
  const surface = (refreshKey: number) => html`<${WorkspaceConsole} refreshKey=${refreshKey} onSettled=${settled} />`
  let writes: unknown[]
  let view: PoolView

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    settled.mockClear()
    writes = []
    view = preflight
    vi.stubGlobal('fetch', vi.fn(async (_url: unknown, init: RequestInit) => {
      if (init?.method === 'POST') {
        const intent = JSON.parse(String(init.body))
        writes.push(intent)
        const operation = { ...accepted, action: intent.action, id: intent.revision }
        view = { ...view, revision: 'pending', operation,
          worker: String(intent.action).startsWith('internet_') ? view.worker : null }
        return envelope(operation)
      }
      return envelope(view)
    }))
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('previews without writes, sends one intent and waits for the worker receipt across remounts', async () => {
    const first = render(surface(0))
    await click('새 Keeper 기본으로 설정')
    await click('취소')
    expect(writes).toEqual([])
    await click('새 Keeper 기본으로 설정')
    const confirm = await button('설치하고 기본값 저장')
    fireEvent.click(confirm)
    fireEvent.click(confirm)
    const bar = await screen.findByRole('progressbar')
    expect(bar.getAttribute('value')).toBe('4096')
    expect(writes).toEqual([{ action: 'enable', revision: 'initial' }])
    expect(settled).not.toHaveBeenCalled()
    first.unmount()
    const next = render(surface(1))
    await screen.findByRole('progressbar')
    view = { ...installed, operation: { ...accepted, phase: 'succeeded', finished_at: 1788504100 } }
    next.rerender(surface(2))
    await button('기본 배정 끄기')
    expect(settled).toHaveBeenCalledOnce()
    expect(writes).toHaveLength(1)
  })

  it('counts actual guests and reads CPU, memory and disk independently, without waking a stopped worker', async () => {
    view = installed
    const ui = render(surface(0))
    const meter = async (name: string) => screen.findByRole('meter', { name })
    const guests = await meter('실행 중인 VM')
    expect(guests.getAttribute('max')).toBe('2')
    expect(guests.getAttribute('value')).toBe('1')
    expect((await meter('CPU')).getAttribute('value')).toBe('0')
    expect((await meter('메모리')).getAttribute('value')).toBe('1920')
    expect((await meter('디스크')).getAttribute('value')).toBe('8192')
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    view = { ...view, worker: { ...installed.worker, usage: { ...installed.worker.usage, guests: [], cpu_percent: null } } }
    ui.rerender(surface(1))
    await waitFor(() => expect(guests.getAttribute('value')).toBe('0'))
    expect(screen.queryByRole('meter', { name: 'CPU' })).toBeNull()
    view = { ...view, worker: { state: 'unavailable' } }
    ui.rerender(surface(2))
    await waitFor(() => expect(screen.queryByRole('meter', { name: '실행 중인 VM' })).toBeNull())
    expect(screen.queryByRole('button', { name: '실행 점검' })).toBeNull()
    view = { ...view, worker: { state: 'stopped', local_shim: true, name: 'worker', cpus: 2, memory: 1024, disk: 4096 } }
    ui.rerender(surface(3))
    await button('실행 점검')
    expect(writes).toEqual([])
    await click('기본 배정 끄기')
    await click('자동 배정만 끄기')
    await waitFor(() => expect(writes).toEqual([{ action: 'disable', revision: 'installed' }]))
  })

  it('offers the run check when the managed worker service is stopped', async () => {
    view = { ...installed, worker: { state: 'unavailable', reason: 'service' } }
    render(surface(0))
    await click('실행 점검')
    expect(writes).toEqual([])
    expect(screen.getByRole('group', { name: '적용 내용 확인' })).toBeTruthy()
  })

  it('offers a declared worker size through the run check and leaves an undeclared one alone', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    const running = installed.worker
    const four = { mib: 4096, linux_mib: 1024 }
    view = { ...installed, worker_memory: { ...four, declared: false } }
    const ui = render(surface(0))
    await button('실행 점검')
    expect(screen.queryByText(/설정대로면/)).toBeNull()
    view = { ...installed, worker_memory: { ...four, declared: true } }
    ui.rerender(surface(1))
    expect((await screen.findByText(/설정대로면/)).textContent).toContain('4.0 GiB')
    await click('실행 점검')
    expect((await screen.findByRole('group', { name: '적용 내용 확인' })).textContent).toContain('4.0 GiB')
    expect(writes).toEqual([])
    // The worker has the size, and its guests still have an earlier build's split.
    const resized = { ...running, memory: 4 * 2 ** 30 }
    view = { ...installed, revision: 'resized', worker: resized, worker_memory: { ...four, declared: true } }
    ui.rerender(surface(2))
    await waitFor(() => expect(screen.getByText(/설정대로면/).textContent).toContain('1.5 GiB'))
    view = { ...view, revision: 'split', worker: { ...resized,
      usage: { ...running.usage, max_memory_mib: 3072, guest_memory_mib: 1536 } } }
    ui.rerender(surface(3))
    await waitFor(() => expect(screen.queryByText(/설정대로면/)).toBeNull())
  })

  it('names a size it cannot read and keeps the other actions', async () => {
    view = { ...installed, worker_memory: { error: 'sandbox.firecracker_worker_memory: "1g" is too small' } }
    render(surface(0))
    expect((await screen.findByRole('alert')).textContent).toContain('"1g" is too small')
    await button('기본 배정 끄기')
  })

  it('blocks changes and does not report an empty worker when the resource sample is inconsistent', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    view = { ...installed, worker: { ...installed.worker, usage: { ...installed.worker.usage, disk_available: 99999 } } }
    render(surface(0))
    await screen.findByRole('alert')
    expect(screen.queryByRole('meter')).toBeNull()
    expect(screen.queryByRole('button', { name: '기본 배정 끄기' })).toBeNull()
    view = installed
    await click('상태 확인')
    await screen.findByRole('meter', { name: '디스크' })
    expect(writes).toEqual([])
  })

  it('keeps independent resource meters while the VM inventory is locked', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    view = { ...installed, worker: { ...installed.worker,
      usage: { ...installed.worker.usage, shim_source: 'older/clean', guests: null } } }
    const ui = render(surface(0))
    await screen.findByRole('meter', { name: '디스크' })
    expect(screen.queryByRole('meter', { name: '실행 중인 VM' })).toBeNull()
    expect(screen.getAllByRole('meter')).toHaveLength(3)
    expect(screen.queryByRole('button', { name: '게스트 실행 파일 업데이트' })).toBeNull()
    view = installed
    ui.rerender(surface(1))
    const meter = await screen.findByRole('meter', { name: '실행 중인 VM' })
    expect((meter as HTMLMeterElement).value).toBe(1)
    expect(writes).toEqual([])
  })

  it('retires reviewed service upgrades across package changes and submits one explicit intent', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    const w = installed.worker
    const idle = { ...w, usage: { ...w.usage, guests: [], worker_current: false, worker_hash: 'a'.repeat(64) } }
    const update = '워커 서비스와 게스트 업데이트'
    const confirm = '워커와 게스트 업데이트 후 점검'
    view = { ...installed, server_started_at: 1788504000, server_pid: 700,
      worker: { ...idle, usage: { ...idle.usage, guests: w.usage.guests } } }
    const ui = render(surface(0))
    await button('실행 점검')
    expect(screen.queryByRole('button', { name: update })).toBeNull()
    view = { ...view, worker: idle }
    ui.rerender(surface(1))
    await click(update)
    await button(confirm)
    expect(writes).toEqual([])
    view = { ...view, worker: { ...idle, usage: { ...idle.usage, worker_hash: 'b'.repeat(64) } } }
    ui.rerender(surface(2))
    await waitFor(() => expect(screen.queryByRole('button', { name: confirm })).toBeNull())
    await click(update)
    await button(confirm)
    view = { ...view, server_pid: 777 }
    ui.rerender(surface(3))
    await waitFor(() => expect(screen.queryByRole('button', { name: confirm })).toBeNull())
    expect(writes).toEqual([])
    await click(update)
    await click(confirm)
    await screen.findByRole('progressbar')
    expect(writes).toEqual([{ action: 'update_worker', revision: 'installed' }])
    view = { ...view, worker: idle, operation: { ...accepted, action: 'update_worker',
      id: 'installed', phase: 'failed', finished_at: 1788504030, progress: { step: 'replaced' } } }
    ui.rerender(surface(4))
    await screen.findByRole('alert')
    expect(screen.queryByRole('button', { name: confirm })).toBeNull()
    expect(writes).toHaveLength(1)
  })

  it('turns the internet of the VMs on and back off with one press each', async () => {
    view = installed
    const ui = render(surface(0))
    const internet = () => screen.findByRole('switch', { name: 'VM 인터넷' })
    expect((await internet()).getAttribute('aria-checked')).toBe('false')
    fireEvent.click(await internet())
    fireEvent.click(await internet())
    await waitFor(() => expect(writes).toEqual([{ action: 'internet_on', revision: 'installed' }]))
    expect((await internet()).getAttribute('aria-checked')).toBe('false')
    // What was measured stays in view while the setting is saved.
    expect(screen.getByRole('button', { name: '실행 점검' })).toBeTruthy()
    view = { ...installed, internet: true, revision: 'opened',
      operation: { ...accepted, action: 'internet_on', id: 'installed', phase: 'succeeded', finished_at: 1788504012,
        progress: { step: 'saving' } } }
    ui.rerender(surface(1))
    await waitFor(async () => expect((await internet()).getAttribute('aria-busy')).toBe('false'))
    expect((await internet()).getAttribute('aria-checked')).toBe('true')
    fireEvent.click(await internet())
    await waitFor(() => expect(writes[1]).toEqual({ action: 'internet_off', revision: 'opened' }))
  })

  it('cuts only the managed pool, waits for confirmation and never reopens it on a repeated press', async () => {
    view = { ...installed, selection: 'manual', internet: true }
    const ui = render(surface(0))
    const cut = await button('VM 인터넷 긴급 차단') as HTMLButtonElement
    const internet = screen.getByRole('switch', { name: 'VM 인터넷' })
    // Pausing metric samples must not hide the eventual worker confirmation.
    await click('자동 측정 일시정지')
    fireEvent.click(cut)
    fireEvent.click(cut)
    fireEvent.click(internet)
    const first = { action: 'internet_off', revision: 'installed' }
    await waitFor(() => expect(writes).toEqual([first]))
    expect(cut.disabled).toBe(true)
    expect(internet.getAttribute('aria-checked')).toBe('true')
    expect(internet.getAttribute('aria-busy')).toBe('true')

    // A failed worker change must not look like a cut, or replay itself.
    const change = { ...accepted, action: 'internet_off', progress: { step: 'worker' } } as const
    view = { ...view, revision: 'retry', operation: { ...change, id: 'installed', phase: 'failed', finished_at: 1788504012 } }
    ui.rerender(surface(1))
    await screen.findByRole('alert')
    expect(internet.getAttribute('aria-checked')).toBe('true')
    expect(cut.disabled).toBe(false)
    expect(writes).toEqual([first])
    fireEvent.click(cut)
    await waitFor(() => expect(writes).toEqual([first, { action: 'internet_off', revision: 'retry' }]))
    view = { ...view, internet: false, revision: 'offline',
      operation: { ...change, id: 'retry', phase: 'succeeded', finished_at: 1788504016 } }
    ui.rerender(surface(2))
    await waitFor(() => expect(internet.getAttribute('aria-checked')).toBe('false'))
    expect(internet.getAttribute('aria-busy')).toBe('false')
    const controls = within(screen.getByRole('group', { name: 'Firecracker VM 인터넷' }))
    expect(controls.getByRole('status').textContent).toContain(formatUnixTs(1788504016))
    expect(cut.disabled).toBe(true)
    fireEvent.click(cut)
    expect(writes).toHaveLength(2)
    fireEvent.click(internet)
    await waitFor(() => expect(writes[2]).toEqual({ action: 'internet_on', revision: 'offline' }))
  })

  it('retires the cutoff on a stale reading and never sends it to an operator-owned pool', async () => {
    view = { ...installed, internet: true }
    const ui = render(surface(0))
    const cut = await button('VM 인터넷 긴급 차단') as HTMLButtonElement
    vi.mocked(fetch).mockResolvedValueOnce(envelope({ ...view, internet: null }))
    ui.rerender(surface(1))
    await screen.findByRole('alert')
    expect(cut.disabled).toBe(true)
    fireEvent.click(cut)
    fireEvent.click(screen.getByRole('switch', { name: 'VM 인터넷' }))
    view = { ...view, selection: 'operator', endpoint: 'outside', revision: 'external' }
    ui.rerender(surface(2))
    await waitFor(() => expect(screen.queryByRole('button', { name: 'VM 인터넷 긴급 차단' })).toBeNull())
    expect(screen.queryByRole('switch', { name: 'VM 인터넷' })).toBeNull()
    expect(writes).toEqual([])
  })

  it('keeps a lost cutoff locked during reconciliation, then allows an explicit retry on the new revision', async () => {
    view = { ...installed, internet: true }
    let answer!: (response: Response) => void
    const reread = vi.fn(() => new Promise<Response>(resolve => { answer = resolve }))
    vi.stubGlobal('fetch', vi.fn(async (_url: unknown, init: RequestInit) => {
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        if (writes.length === 1) throw new TypeError('response lost')
        view = { ...view, revision: 'checking', operation: { ...accepted, id: 'new', action: 'internet_off' } }
        return envelope(view.operation)
      }
      return writes.length === 1 ? reread() : envelope(view)
    }))
    render(surface(0))
    const cut = await button('VM 인터넷 긴급 차단') as HTMLButtonElement
    const internet = screen.getByRole('switch', { name: 'VM 인터넷' })
    fireEvent.click(cut)
    await waitFor(() => expect(reread).toHaveBeenCalledOnce())
    expect(cut.disabled).toBe(true)
    expect(internet.getAttribute('aria-busy')).toBe('true')
    expect(internet.getAttribute('aria-checked')).toBe('true')
    fireEvent.click(cut)
    fireEvent.click(internet)
    // Another operator used the very same preview for a different command.
    answer(envelope({ ...view, revision: 'new', operation: {
      ...accepted, id: 'installed', action: 'verify', phase: 'succeeded', finished_at: 1788504101,
    } }))
    await waitFor(() => expect(cut.disabled).toBe(false))
    expect(settled).not.toHaveBeenCalled()
    expect(writes).toEqual([{ action: 'internet_off', revision: 'installed' }])
    fireEvent.click(cut)
    await waitFor(() => expect(writes[1]).toEqual({ action: 'internet_off', revision: 'new' }))
  })

  it('recognises a late cutoff receipt after a missing record and a different worker operation', async () => {
    view = { ...installed, internet: true }
    vi.stubGlobal('fetch', vi.fn(async (_url: unknown, init: RequestInit) => {
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        view = { ...installed, internet: false, revision: 'after' }
        throw new TypeError('response lost')
      }
      return envelope(view)
    }))
    const ui = render(surface(0))
    const cut = await button('VM 인터넷 긴급 차단') as HTMLButtonElement
    fireEvent.click(cut)
    const internet = screen.getByRole('switch', { name: 'VM 인터넷' })
    await waitFor(() => expect(internet.getAttribute('aria-checked')).toBe('false'))
    expect(cut.disabled).toBe(false)
    const other = { ...accepted, id: 'other', action: 'verify', progress: { step: 'worker' } } as const
    view = { ...view, operation: other }
    ui.rerender(surface(1))
    await screen.findByRole('progressbar')
    expect(cut.disabled).toBe(true)
    view = { ...view, operation: { ...other, phase: 'succeeded', finished_at: 1788504102 } }
    ui.rerender(surface(2))
    await waitFor(() => expect(screen.queryByRole('progressbar')).toBeNull())
    expect(cut.disabled).toBe(false)
    view = { ...view, operation: {
      ...accepted, id: 'installed', action: 'internet_off', phase: 'succeeded', finished_at: 1788504101,
    } }
    ui.rerender(surface(3))
    await waitFor(() => expect(cut.disabled).toBe(true))
    expect(internet.getAttribute('aria-busy')).toBe('false')
    expect(writes).toEqual([{ action: 'internet_off', revision: 'installed' }])
  })

  it('can reassert off when an attempt to open the worker failed with the file still off', async () => {
    view = { ...installed, internet: false, revision: 'unconfirmed', operation: {
      ...accepted, id: 'open', action: 'internet_on', phase: 'failed', finished_at: 1788504101,
      progress: { step: 'worker' },
    } }
    render(surface(0))
    await screen.findByRole('alert')
    expect(screen.getByRole('switch', { name: 'VM 인터넷' }).getAttribute('aria-checked')).toBe('false')
    await click('VM 인터넷 긴급 차단')
    await waitFor(() => expect(writes).toEqual([{ action: 'internet_off', revision: 'unconfirmed' }]))
  })

  it('never treats a verified rollback as a successful upgrade or repeats the previous request', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    const worker = { ...installed.worker, usage: { ...installed.worker.usage, guests: [],
      worker_hash: 'a'.repeat(64), worker_current: false } }
    view = { ...installed, worker, revision: 'fresh-confirmation', operation: { ...accepted, action: 'update_worker',
      id: 'old-intent', phase: 'failed', finished_at: 1788504050, progress: { step: 'restored' } } }
    render(surface(0))
    await screen.findByRole('alert')
    expect(screen.queryByRole('progressbar')).toBeNull()
    expect(screen.queryByRole('group', { name: '적용 내용 확인' })).toBeNull()
    expect(writes).toEqual([])
    await click('워커 서비스와 게스트 업데이트')
    await click('워커와 게스트 업데이트 후 점검')
    await waitFor(() => expect(writes).toEqual([{ action: 'update_worker', revision: 'fresh-confirmation' }]))
  })

  it('only offers an explicit shim update when the managed worker is idle and the matching binary is present', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    const w = installed.worker
    const old = { ...w, usage: { ...w.usage, shim_source: 'older/clean' } }
    const idle = { ...old, usage: { ...old.usage, guests: [] } }
    const update = '게스트 실행 파일 업데이트'
    const confirm = '업데이트 후 점검'
    const absent = () => expect(screen.queryByRole('button', { name: update })).toBeNull()
    view = { ...installed, worker: old }
    const ui = render(surface(0))
    const gauge = await screen.findByRole('meter', { name: '실행 중인 VM' })
    absent()
    view = { ...installed, worker: { ...idle, local_shim: false } }
    ui.rerender(surface(1))
    await waitFor(() => expect((gauge as HTMLMeterElement).value).toBe(0))
    absent()
    view = { ...installed, worker: idle }
    ui.rerender(surface(2))
    await click(update)
    await button(confirm)
    view = { ...installed, worker: old }
    ui.rerender(surface(3))
    await waitFor(() => expect(screen.queryByRole('button', { name: confirm })).toBeNull())
    absent()
    expect(writes).toEqual([])
    view = { ...installed, worker: idle }
    ui.rerender(surface(4))
    await click(update)
    await click(confirm)
    await waitFor(() => expect(writes).toEqual([{ action: 'update_shim', revision: 'installed' }]))
    await screen.findByRole('progressbar')
    view = { ...installed, worker: { ...idle, usage: { ...idle.usage, shim_source: 'abc/clean' } },
      revision: 'pending', operation: { ...accepted, action: 'update_shim', id: 'installed',
        phase: 'succeeded', finished_at: 1788504101, progress: { step: 'guest' } } }
    ui.rerender(surface(5))
    await button('실행 점검')
    absent()
    expect(settled).toHaveBeenCalledOnce()
    expect(writes).toHaveLength(1)
  })

  it('invalidates the review when a different endpoint takes over', async () => {
    const ui = render(surface(0))
    await click('새 Keeper 기본으로 설정')
    await button('설치하고 기본값 저장')
    view = { ...preflight, revision: 'changed', selection: 'operator', endpoint: 'elsewhere', worker: null }
    ui.rerender(surface(1))
    await waitFor(() => expect(screen.queryByRole('button', { name: '설치하고 기본값 저장' })).toBeNull())
    expect(screen.queryByRole('button', { name: '기본 배정 끄기' })).toBeNull()
    view = preflight
    ui.rerender(surface(2))
    await button('새 Keeper 기본으로 설정')
    expect(screen.queryByRole('button', { name: '설치하고 기본값 저장' })).toBeNull()
    expect(writes).toEqual([])
  })

  it('stops sampling across visibility changes and allows a fresh measurement on demand', async () => {
    if (installed.worker?.state !== 'running') throw new Error('fixture')
    view = installed
    render(surface(0))
    const cpu = await screen.findByRole('meter', { name: 'CPU' })
    const read = vi.mocked(fetch)
    const count = read.mock.calls.length
    await click('자동 측정 일시정지')
    fireEvent(document, new Event('visibilitychange'))
    expect(read.mock.calls).toHaveLength(count)
    view = { ...installed, worker: { ...installed.worker, usage: { ...installed.worker.usage, cpu_percent: 32 } } }
    await click('상태 확인')
    await waitFor(() => expect((cpu as HTMLMeterElement).value).toBe(32))
    expect(String(read.mock.calls.at(-1)?.[0])).toContain('refresh=1')
    fireEvent(document, new Event('visibilitychange'))
    expect(read.mock.calls).toHaveLength(count + 1)
    view = installed
    await click('자동 측정 재개')
    await waitFor(() => expect((cpu as HTMLMeterElement).value).toBe(0))
    expect(writes).toEqual([])
  })

  it.each([[422, 'validation_failed'], [503, 'store_unavailable']] as const)(
    'handles a definitive %i refusal without waiting for an operation or repeating the request', async (status, code) => {
      vi.stubGlobal('fetch', vi.fn(async (_url: unknown, init: RequestInit) => {
        if (init?.method !== 'POST') return envelope(preflight)
        writes.push(JSON.parse(String(init.body)))
        return new Response(JSON.stringify({ schema_version: 1, error: { code, message: 'refused' } }), {
          status, headers: { 'Content-Type': 'application/json' },
        })
      }))
      render(surface(0))
      await click('새 Keeper 기본으로 설정')
      await click('설치하고 기본값 저장')
      await screen.findByRole('alert')
      await click('상태 확인')
      await waitFor(() => expect(screen.queryByRole('alert')).toBeNull())
      await click('새 Keeper 기본으로 설정')
      await button('설치하고 기본값 저장')
      expect(writes).toHaveLength(1)
      expect(settled).not.toHaveBeenCalled()
    },
  )

  it('does not replay a setup when the POST acknowledgement disappears', async () => {
    let attempts = 0
    vi.stubGlobal('fetch', vi.fn(async (_url: unknown, init: RequestInit) => {
      if (init?.method === 'POST') {
        attempts++
        view = { ...preflight, revision: 'after', operation: accepted }
        throw new TypeError('disconnected after dispatch')
      }
      return envelope(view)
    }))
    const ui = render(surface(0))
    await click('새 Keeper 기본으로 설정')
    await click('설치하고 기본값 저장')
    await screen.findByRole('progressbar')
    view = { ...preflight, revision: 'retry', worker: { state: 'incomplete', local_shim: true },
      operation: { ...accepted, phase: 'failed', finished_at: 1788504111 } }
    ui.rerender(surface(1))
    await screen.findByRole('alert')
    await click('이어서 설정')
    await button('설치하고 기본값 저장')
    expect(attempts).toBe(1)
  })

  it('keeps the Firecracker recovery guide link outside the failed update_shim alert region', async () => {
    view = {
      ...installed,
      operation: {
        ...accepted,
        action: 'update_shim',
        phase: 'failed',
        finished_at: 1788504120,
        progress: { step: 'updating' },
      },
    }
    render(surface(0))
    const alert = await screen.findByRole('alert')
    expect(alert.textContent).toContain('게스트 실행 파일 업데이트')
    expect(alert.querySelectorAll('a')).toHaveLength(0)
    const guideLink = screen.getByRole('link', { name: /워커 서비스 점검과 복구 안내/ })
    expect(alert.contains(guideLink)).toBe(false)
    expect(guideLink.getAttribute('href')).toContain('docs/guides/FIRECRACKER.md')
  })
})
