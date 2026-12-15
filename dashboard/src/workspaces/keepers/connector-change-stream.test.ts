import { act, cleanup, fireEvent, render, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
import { ack, available, change, end, event, instance, picker, ready, selected, socket, sse, target, update } from '../../test-support/connector-change-wire'
import { makeSignedInSession } from '../../test-support/auth-session'
import { changeAccounts, observeChanges } from './connector-change-stream'
import { changeRecovery, changeWindow, useConnectorChanges } from './connector-change-feed'
import { ConnectorTimeline } from './connector-timeline'
import { activityScope, connectionAccountScope } from './connector-timeline-scope'
import { timelineOptions, type TimelineSource } from './connector-timeline-model'
import { useTimelinePreferences } from './connector-timeline-preferences'

const studio: TimelineSource = {
  name: 'studio', ownership: { kind: 'operator' },
  connections: [{ providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }],
}
beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'fixture' })
  localStorage.clear()
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
  localStorage.clear()
})

describe('private connector change protocol', () => {
  it('admits only the exact picker response and rejects duplicate account coordinates', async () => {
    vi.stubGlobal('fetch', async () => Response.json(picker))
    expect(await changeAccounts('studio', 'github', new AbortController().signal, 'retired')).toBeNull()
    for (const value of [{ ...picker, keeper: 'other' }, { ...picker, instance: 'two words' },
      { ...picker, accounts: [available, available] }, { ...picker, accounts: [{ ...available, account: '' }] },
      { ...picker, accounts: [{ ...available, unavailable: 'delegated' }] }]) {
      vi.stubGlobal('fetch', async () => Response.json(value))
      expect(await changeAccounts('studio', 'github', new AbortController().signal)).toBeNull()
    }
  })

  it('validates the successful handshake and scopes each accepted change', async () => {
    const stream = socket()
    const fetcher = vi.fn(async (_url: string, _options: RequestInit) => stream.response)
    vi.stubGlobal('fetch', fetcher)
    const agreement = vi.fn(), receipt = vi.fn()
    const listening = observeChanges(selected, new AbortController().signal, agreement, receipt)
    for (const char of ack()) stream.send(char)
    stream.send(event('change', { kind: 'resource', seq: 1, at: 15, slot: 1 }) + update(2) + end + update(3))
    expect(await listening).toBe('completed')
    expect(agreement.mock.calls).toEqual([[{ tools: true, resources: false, prompts: false, slots: [1] }]])
    expect(receipt.mock.calls.map(([row]) => row.seq)).toEqual([1, 2])
    expect(stream.cancel).toHaveBeenCalledOnce()
    const [url, init] = fetcher.mock.calls[0]!
    expect(url).toBe('/api/v1/connector-changes')
    expect(init).toMatchObject({ credentials: 'same-origin', cache: 'no-store', redirect: 'error', method: 'POST' })
    const headers = new Headers(init.headers)
    expect(headers.get(OBSERVER_INSTANCE_HEADER)).toBe(instance)
    expect(headers.get('x-masc-csrf-token')).toBe('fixture')
    expect(JSON.parse(String(init.body))).toEqual({
      ...target, account: 'work', revision: available.revision, discovered_at: available.discovered_at,
      resources: selected.resources,
    })
  })

  it('discards out-of-scope acknowledgements, gaps and unsolicited resources and never reconnects', async () => {
    for (const body of [update(1), end, ack({ ...ready(), account: 'other' }), ack({ ...ready(), revision: 'retired' }),
      ack({ ...ready(), slots: [2] }), ack({ ...ready(), slots: [1, 1] }), ack() + ack(), ack() + update(2),
      ack() + event('change', { ...change(1), kind: 'prompts' }),
      ack() + event('change', { ...change(1), kind: 'resource', slot: 0 }),
      ack() + event('change', { ...change(1), uri: 'urn:outside' })]) {
      const receipt = vi.fn()
      const fetcher = vi.fn(async () => sse(body))
      vi.stubGlobal('fetch', fetcher)
      expect(await observeChanges(selected, new AbortController().signal, vi.fn(), receipt)).toBe('invalid_stream')
      expect(receipt).not.toHaveBeenCalled()
      expect(fetcher).toHaveBeenCalledOnce()
    }
  })

  it('reports an abrupt end and rejects another workspace before accepting a ready frame', async () => {
    for (const [response, outcome] of [[sse(ack()), 'disconnected'], [sse(ack(), 'other'), 'access_changed'],
      [sse(event('end', { reason: 'unsupported' })), 'unsupported'], [new Response(null, { status: 409 }), 'selection_changed']] as const) {
      vi.stubGlobal('fetch', async () => response)
      const granted = vi.fn()
      expect(await observeChanges(selected, new AbortController().signal, granted, vi.fn())).toBe(outcome)
      expect(granted).toHaveBeenCalledTimes(outcome === 'disconnected' ? 1 : 0)
    }
  })

  it('aborts a quiet stream on sign-out', async () => {
    const stream = socket()
    vi.stubGlobal('fetch', async () => stream.response)
    const granted = vi.fn()
    const reading = observeChanges(selected, new AbortController().signal, granted, vi.fn())
    stream.send(ack())
    await waitFor(() => expect(granted).toHaveBeenCalledOnce())
    bumpSessionEpoch()
    expect(await reading).toBe('stopped')
    expect(stream.cancel).toHaveBeenCalledOnce()
  })
})

describe('timeline subscriptions', () => {
  it('keeps concurrent account feeds distinct, caps retained rows and retires only a missing source', async () => {
    const art = { ...studio, name: 'art' }
    const sockets = [socket(), socket(), socket()]
    let started = 0
    vi.stubGlobal('fetch', async () => sockets[started++]!.response)
    const hook = renderHook((sources: TimelineSource[]) => useConnectorChanges(sources, false), {
      initialProps: [studio, art],
    })
    const other = { ...selected, keeper: 'art' }
    const same = { ...selected, account: 'default' }
    act(() => {
      for (const selection of [selected, selected, other, same]) hook.result.current.start(selection)
    })
    expect(started).toBe(3)
    await act(async () => {
      sockets[0]!.send(ack() + Array.from({ length: changeWindow + 2 }, (_, i) => update(i + 1)).join(''))
      sockets[1]!.send(ack(ready(other)) + update(1))
      sockets[2]!.send(ack(ready(same)) + update(1))
    })
    await waitFor(() => expect(hook.result.current.rows).toHaveLength(changeWindow + 2))
    const changes = hook.result.current
    const scoped = changes.feeds.find(feed => feed.keeper === 'studio' && feed.account === 'work')!
    const key = scoped.rows[0]!.scopes[0]!.key
    const filtered = timelineOptions(changes.rows, { flow: 'change', scopes: [key] })
    expect(filtered.results).toEqual(scoped.rows)
    expect(filtered.directions).toMatchObject({ in: 0, tool: 0, change: changeWindow })
    expect(scoped.rows[0]!.seq).toBe(changeWindow + 2)
    expect(scoped.rows.at(-1)!.seq).toBe(3)
    expect(new Set(changes.rows.map(r => r.id)).size).toBe(changes.rows.length)
    expect(JSON.stringify(changes.rows)).not.toContain('urn:team:private')
    act(() => changes.stop(scoped.key))
    expect(sockets[0]!.cancel).toHaveBeenCalledOnce()
    hook.rerender([art, { ...studio, connections: [{ ...studio.connections[0]!, state: { kind: 'off' } }] }])
    expect(hook.result.current.feeds.map(f => f.keeper)).toEqual(['art'])
    expect(sockets[2]!.cancel).toHaveBeenCalledOnce()
    expect(sockets[1]!.cancel).not.toHaveBeenCalled()
    hook.unmount()
    expect(sockets[1]!.cancel).toHaveBeenCalledOnce()
  })

  it('does not adopt a retired response when the same selection is started again', async () => {
    let release!: (response: Response) => void
    const first = new Promise<Response>(resolve => { release = resolve })
    const second = socket()
    vi.stubGlobal('fetch', vi.fn().mockReturnValueOnce(first).mockResolvedValueOnce(second.response))
    const sources = [studio]
    const hook = renderHook(() => useConnectorChanges(sources, false))
    act(() => hook.result.current.start(selected))
    const key = hook.result.current.feeds[0]!.key
    act(() => { hook.result.current.stop(key); hook.result.current.start(selected) })
    await act(async () => {
      second.send(ack() + update(1))
      release(sse(ack() + update(1) + update(2) + end))
    })
    await waitFor(() => expect(hook.result.current.rows).toHaveLength(1))
    expect(hook.result.current.feeds[0]!.ending).toBeUndefined()
    expect(second.cancel).not.toHaveBeenCalled()
    hook.unmount()
    expect(second.cancel).toHaveBeenCalledOnce()
  })

  it('offers the selected account even while other accounts are listening or have received changes', async () => {
    const stream = socket()
    vi.stubGlobal('fetch', async () => stream.response)
    const hook = renderHook(() => useConnectorChanges([studio], false))
    const project = activityScope('project', 'studio/demo', 'github').key
    const work = connectionAccountScope('studio', 'github', 'work').key
    for (const invalid of [{ scopes: [project] }, { keepers: ['elsewhere'] },
      { services: ['other'] }, { scopes: [work], keepers: ['elsewhere'] }]) {
      expect(changeRecovery(hook.result.current, { flow: 'change', ...invalid })).toBeNull()
    }
    expect(changeRecovery(hook.result.current, { flow: 'change', scopes: [project, work] }))
      .toEqual({ live: 0, opening: false })
    const choice = (account: string) => changeRecovery(hook.result.current, {
      flow: 'change', scopes: [connectionAccountScope('studio', 'github', account).key],
    })
    act(() => hook.result.current.start(selected))
    expect(choice('personal')).toEqual({ live: 0, opening: false })
    await act(async () => { stream.send(ack()) })
    await waitFor(() => expect(choice('work')?.live).toBe(1))
    expect(choice('personal')).toEqual({ live: 0, opening: false })
    await act(async () => { stream.send(update(1)) })
    await waitFor(() => expect(choice('work')).toBeNull())
    expect(choice('personal')).toEqual({ live: 0, opening: false })
  })

  it('never includes a personal Keeper or a disabled connection in the picker', () => {
    const sources: TimelineSource[] = [
      { ...studio, name: 'mine', ownership: { kind: 'person', ownerAccountId: 'mine' } },
      { ...studio, name: 'disabled', connections: [{ ...studio.connections[0]!, state: { kind: 'off' } }] },
    ]
    const { result } = renderHook(() => useConnectorChanges(sources, false))
    expect(result.current.choices.size).toBe(0)
    expect(renderHook(() => useConnectorChanges([studio], true)).result.current.choices.size).toBe(0)
  })

  it.each(['retained', 'removed', 'only'] as const)('rechecks the selected account without changing it (%s)', async mode => {
    const remains = mode === 'retained'
    const other = { ...available, account: 'another' }
    const fetcher = vi.fn().mockResolvedValueOnce(Response.json({ ...picker, accounts: mode === 'only' ? [available] : [available, other] }))
      .mockResolvedValueOnce(Response.json({ ...picker, accounts: remains ? [other, available] : [other] }))
    vi.stubGlobal('fetch', fetcher)
    const sources = [studio]
    function Harness() {
      const changes = useConnectorChanges(sources, false)
      return html`<${ConnectorTimeline} sources=${sources} rows=${changes.rows} sourcesReady
        renderResult=${() => null} changes=${changes} />`
    }
    const view = render(html`<${Harness} />`)
    fireEvent.click(view.getByRole('button', { name: '변경 구독' }))
    const label = { name: '연결 계정' }
    const initial = await view.findByRole('combobox', label) as HTMLSelectElement
    if (mode !== 'only') fireEvent.change(initial, { target: { value: 'work' } })
    expect(initial.value).toBe('work')
    fireEvent.click(view.getByRole('button', { name: '다시 확인' }))
    const checked = await view.findByRole('combobox', label) as HTMLSelectElement
    expect(checked.value).toBe(remains ? 'work' : '')
    if (!remains) expect(view.queryByRole('button', { name: '구독 시작' })).toBeNull()
    expect(fetcher).toHaveBeenCalledTimes(2)
  })

  it.each(['selected', 'removed', 'only'] as const)('keeps the intended account through background refresh (%s)', async mode => {
    const other = { ...available, account: 'another' }
    if (mode !== 'only') localStorage.setItem('picker', JSON.stringify({
      compact: false, webhooks: 'all', filters: { scopes: [connectionAccountScope('studio', 'github', 'another').key] },
    }))
    const initial = mode === 'only' ? [available] : [other, available]
    const fresh = { ...available, revision: 'new-login' }
    const fetcher = vi.fn().mockResolvedValueOnce(Response.json({ ...picker, accounts: initial }))
      .mockResolvedValueOnce(Response.json({ ...picker, accounts: mode === 'selected' ? [fresh, other] : [other] }))
      .mockResolvedValueOnce(sse(end))
    vi.stubGlobal('fetch', fetcher)
    const sources = [studio]
    function Harness({ stale }: { stale: boolean }) {
      const changes = useConnectorChanges(sources, false, { stale, observerInstance: instance })
      const preferences = useTimelinePreferences('picker')
      return html`<${ConnectorTimeline} sources=${sources} rows=${changes.rows} sourcesReady preferences=${preferences}
        renderResult=${() => null} changes=${changes} />`
    }
    const screen = (stale: boolean) => html`<${Harness} stale=${stale} />`
    const view = render(screen(false))
    fireEvent.click(view.getByRole('button', { name: '변경 구독' }))
    const account = () => view.findByRole('combobox', { name: '연결 계정' }) as Promise<HTMLSelectElement>
    const first = await account()
    if (mode !== 'only') {
      expect(first.value).toBe('another')
      fireEvent.change(first, { target: { value: 'work' } })
    }
    fireEvent.click(view.getByText(/개별 리소스도/))
    fireEvent.change(view.getByRole('textbox', { name: '리소스 URI' }), { target: { value: 'urn:draft' } })
    const dialog = view.getByRole('dialog')
    view.rerender(screen(true))
    expect(view.queryByRole('button', { name: '구독 시작' })).toBeNull()
    expect(fetcher).toHaveBeenCalledOnce()
    view.rerender(screen(false))
    expect((await account()).value).toBe(mode === 'selected' ? 'work' : '')
    expect(view.getByRole('dialog')).toBe(dialog)
    expect(fetcher).toHaveBeenCalledTimes(2)
    if (mode !== 'selected') {
      expect(view.queryByRole('button', { name: '구독 시작' })).toBeNull()
      return
    }
    fireEvent.click(view.getByRole('button', { name: '구독 시작' }))
    await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(3))
    expect(JSON.parse(fetcher.mock.calls[2]![1].body)).toMatchObject({ account: 'work', revision: 'new-login', resources: [] })
  })

  it('starts only on click, shows a partial grant, preserves filters and forgets resource drafts', async () => {
    const stream = socket(), secondary = socket()
    const fetcher = vi.fn(async (url: string, init: RequestInit) => {
      if (!url.startsWith('/api/v1/connector-changes')) return new Response(null, { status: 404 })
      if (init.method === 'POST') return JSON.parse(String(init.body)).account === 'work'
        ? stream.response : secondary.response
      return Response.json({ ...picker, accounts: [available, { ...available, account: 'personal' }] })
    })
    vi.stubGlobal('fetch', fetcher)
    const sources = [studio]
    function Harness() {
      const changes = useConnectorChanges(sources, false)
      const preferences = useTimelinePreferences('demo')
      return html`<${ConnectorTimeline} preferences=${preferences} sources=${sources} rows=${changes.rows} sourcesReady
        renderResult=${() => null} changes=${changes} />`
    }
    const view = render(html`<${Harness} />`)
    expect(fetcher).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '변경 구독' }))
    const accounts = await view.findByRole('combobox', { name: '연결 계정' })
    expect(fetcher).toHaveBeenCalledOnce()
    expect(view.queryByRole('button', { name: '구독 시작' })).toBeNull()
    fireEvent.change(accounts, { target: { value: 'work' } })
    fireEvent.click(view.getByText(/개별 리소스도/))
    const field = view.getByRole('textbox', { name: '리소스 URI' })
    fireEvent.change(field, { target: { value: 'urn:one\nurn:one' } })
    expect(view.getByRole('button', { name: '구독 시작' }).hasAttribute('disabled')).toBe(true)
    fireEvent.change(field, { target: { value: selected.resources.join('\n') } })
    fireEvent.click(view.getByRole('button', { name: '구독 시작' }))
    await act(async () => { stream.send(ack() + event('change', { ...change(1), kind: 'resource', slot: 1 })) })
    await view.findByText(/선택한 리소스 2개 중 1개만/)
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(stream.cancel).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '변경 알림' }))
    expect(await view.findByRole('article', { name: /studio · GitHub · 개별 리소스 #2/ })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'GitHub · studio / work 범위만 보기' }))
    await waitFor(() => expect(localStorage.getItem('demo')).toContain('work'))
    const stored = localStorage.getItem('demo')!
    expect(stored).not.toContain('urn:team:private')
    expect(stored).not.toContain(available.revision)
    view.unmount()
    expect(stream.cancel).toHaveBeenCalledOnce()
    const restored = render(html`<${Harness} />`)
    expect(restored.getByRole('button', { name: '변경 알림' }).getAttribute('aria-pressed')).toBe('true')
    const calls = fetcher.mock.calls.filter(([url]) => url.startsWith('/api/v1/connector-changes'))
    expect(calls.map(([url, init]) => [url, init.method])).toEqual([
      ['/api/v1/connector-changes?keeper=studio&provider=github', 'GET'],
      ['/api/v1/connector-changes', 'POST'],
    ])
    fireEvent.click(restored.getByRole('button', { name: '구독 설정 열기' }))
    const recalled = await restored.findByRole('combobox', { name: '연결 계정' }) as HTMLSelectElement
    expect(recalled.value).toBe('work')
    expect(fetcher.mock.calls.filter(([, init]) => init.method === 'POST')).toHaveLength(1)
    fireEvent.change(recalled, { target: { value: 'personal' } })
    fireEvent.click(restored.getByRole('button', { name: '구독 시작' }))
    fireEvent.click(restored.getByRole('button', { name: '닫기' }))
    const reopen = () => restored.getByRole('button', { name: '구독 설정 열기' })
    expect(reopen()).toBeTruthy()
    await act(async () => secondary.send(ack({ ...ready(), account: 'personal', slots: [] })))
    expect(reopen()).toBeTruthy()
    await act(async () => secondary.send(update(1)))
    fireEvent.click(reopen())
    const preferred = await restored.findByRole('combobox', { name: '연결 계정' }) as HTMLSelectElement
    expect(preferred.value).toBe('work')
    expect(fetcher.mock.calls.filter(([, init]) => init.method === 'POST')
      .map(([, init]) => JSON.parse(String(init.body)).account)).toEqual(['work', 'personal'])
  })
})
