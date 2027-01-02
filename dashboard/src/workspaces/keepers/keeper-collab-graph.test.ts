// @vitest-environment jsdom

import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { FLEET_SCOPE_NOTICE, type KeeperFleetEdges } from '../../api/keeper-fleet-edges'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { markStreamGap, startObserverStream, stopObserverStream } from '../../core/observer'
import { bumpPermissionRevision } from '../../core/transport'
import { getActiveViewStreamKey } from '../../core/view-stream-slot'
import { html } from '../../lib/html'
import { makePlayerSession, makeSignedInSession, withWorkspaceRead } from '../../test-support/auth-session'
import { KeeperCollabGraphPane, type KeeperCollabGraphPaneProps } from './keeper-collab-graph'
import { collabLayout } from './keeper-collab-layout'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

const rosterItems = ['alpha', 'beta', 'gamma'].map(name => makeRosterKeeper({ name }))

function snapshot(weight = 3): KeeperFleetEdges {
  const last_at = Date.now() / 1000
  return {
    window_s: 3600, max_edges: 200, scope_notice: FLEET_SCOPE_NOTICE,
    truncated: false, degraded_sources: [], nodes: ['alpha', 'beta', 'gamma'],
    edges: [
      { source: 'alpha', target: 'beta', kind: 'delegation', weight, last_at },
      { source: 'beta', target: 'alpha', kind: 'patchbay', weight: 2, last_at },
      { source: 'alpha', target: 'gamma', kind: 'verification', weight: 1, last_at },
    ],
  }
}

function pane(overrides: Partial<KeeperCollabGraphPaneProps> = {}) {
  const props: KeeperCollabGraphPaneProps = {
    keeperName: 'alpha', streamMode: 'live', rosterItems, onOpenKeeper: vi.fn(), ...overrides,
  }
  return html`<${KeeperCollabGraphPane} ...${props} />`
}

describe('Keeper collaboration graph', () => {
  setUpKeeperScreens()
  afterEach(() => {
    stopObserverStream()
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })

  it('keeps nodes and badge rows stable across direction cycles, weights and response order', () => {
    const data = snapshot()
    const edges = [...data.edges,
      { ...data.edges[0]!, source: 'gamma', target: 'beta' },
      { ...data.edges[0]!, kind: 'verification' as const },
    ]
    const first = collabLayout(edges)
    const second = collabLayout([...edges].reverse().map(edge => ({ ...edge, weight: edge.weight + 1 })))
    expect(second.nodes).toEqual(first.nodes)
    expect(second.links.map(link => link.path)).toEqual(first.links.map(link => link.path))
    expect(new Set(first.links.map(link => link.y)).size).toBe(edges.length)
    for (const node of first.nodes) {
      expect(node.y).toBeGreaterThanOrEqual(16)
      expect(node.y + 16).toBeLessThanOrEqual(first.height)
      for (const peer of first.nodes) {
        if (peer !== node && peer.x === node.x) expect(Math.abs(peer.y - node.y)).toBeGreaterThan(32)
      }
    }
  })

  it('renders separate directed links, shows details, and opens a Keeper only on activation', async () => {
    const open = vi.fn()
    const fetch = vi.fn<typeof globalThis.fetch>(async () => Response.json(snapshot()))
    vi.stubGlobal('fetch', fetch)
    const view = render(pane({ onOpenKeeper: open }))
    const svg = await view.findByRole('group', { name: 'Keeper 협업 관계' })
    expect(svg.namespaceURI).toBe('http://www.w3.org/2000/svg')
    expect(view.getByText(FLEET_SCOPE_NOTICE)).toBeTruthy()
    const links = Array.from(svg.querySelectorAll('[role="img"]'))
    expect(new Set(links.map(link => link.querySelector('path')?.getAttribute('d'))).size).toBe(3)
    for (const edge of snapshot().edges) {
      const link = svg.querySelector(`[role="img"][data-kind="${edge.kind}"]`)
      expect(link?.getAttribute('aria-label')).toContain(`${edge.source} → ${edge.target}`)
      expect(link?.querySelector('path')?.getAttribute('marker-end')).toContain(`-${edge.kind}`)
      expect(link?.querySelector('text')?.textContent).toBe(String(edge.weight))
    }
    const nodes = Array.from(svg.querySelectorAll<SVGGElement>('[role="button"]'))
    expect(nodes.filter(node => node.tabIndex === 0)).toEqual([nodes[0]])
    fireEvent.mouseEnter(nodes[0]!)
    expect(view.container.querySelector('.kp-collab-detail strong')?.textContent).toBe(nodes[0]!.dataset.node)
    fireEvent.mouseLeave(nodes[0]!)
    act(() => nodes[0]!.focus())
    fireEvent.keyDown(nodes[0]!, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(nodes[1])
    expect(nodes[1]!.tabIndex).toBe(0)
    expect(view.container.querySelector('.kp-collab-detail strong')?.textContent).toBe(nodes[1]!.dataset.node)
    fireEvent.keyDown(nodes[1]!, { key: 'Enter', isComposing: true })
    expect(open).not.toHaveBeenCalled()
    fireEvent.keyDown(nodes[1]!, { key: 'Enter' })
    expect(open).toHaveBeenCalledWith(nodes[1]!.dataset.node)
    fireEvent.keyDown(nodes[1]!, { key: 'ArrowUp' })
    expect(document.activeElement).toBe(nodes[0])
    fireEvent.click(nodes[2]!)
    expect(open).toHaveBeenLastCalledWith(nodes[2]!.dataset.node)
    expect(fetch).toHaveBeenCalledOnce()
    expect(getActiveViewStreamKey()).toBeNull()
  })

  it('shows the full identity of similarly named Keepers before a touch opens their chat', async () => {
    const nodes = ['code-reviewer-brother', 'code-reviewer-mother', 'code-reviewer-father']
    const edges = nodes.map((source, i) => ({
      ...snapshot().edges[0]!, source, target: nodes[(i + 1) % nodes.length]!,
    }))
    const open = vi.fn()
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ ...snapshot(), nodes, edges })))
    const view = render(pane({ rosterItems: nodes.map(name => makeRosterKeeper({ name })), onOpenKeeper: open }))
    const drawing = await view.findByRole('group', { name: 'Keeper 협업 관계' })
    const buttons = Array.from(drawing.querySelectorAll<SVGGElement>('[data-node]'))
    for (const name of nodes) {
      const button = buttons.find(el => el.querySelector('text')?.textContent === name)
      expect(button).toBeDefined()
      fireEvent.click(button!)
      expect(open).toHaveBeenLastCalledWith(name)
    }
  })

  it('removes both directions, incident-only nodes and focused details as soon as roster access changes', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(snapshot())))
    const view = render(pane())
    const peer = await view.findByRole('button', { name: 'beta 채팅 열기' })
    fireEvent.mouseEnter(peer)
    const privatePeer = makeRosterKeeper({
      name: 'beta', ownership: { kind: 'person', ownerAccountId: 'another-person' },
    })
    view.rerender(pane({ rosterItems: [rosterItems[0]!, privatePeer, rosterItems[2]!] }))
    expect(view.container.innerHTML).not.toContain('beta')
    expect(view.container.innerHTML).not.toContain('REDACTED_PEER')
    expect(view.getAllByRole('img')).toHaveLength(1)
    expect(view.getByText(FLEET_SCOPE_NOTICE)).toBeTruthy()
    view.rerender(pane({ rosterItems: [rosterItems[0]!, privatePeer] }))
    expect(view.queryByRole('group')).toBeNull()
    expect(view.container.innerHTML).not.toContain('alpha')
    expect(view.getByRole('status')).toBeTruthy()
  })

  it('separates empty, degraded, truncated and failed reads, clearing the previous graph on refusal', async () => {
    const empty = { ...snapshot(), nodes: [], edges: [] }
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(Response.json(empty))
      .mockResolvedValueOnce(Response.json({ ...empty, degraded_sources: ['turn_records'] }))
      .mockResolvedValueOnce(Response.json({ ...snapshot(), truncated: true }))
      .mockResolvedValueOnce(Response.json({ error: 'private-identifier' }, { status: 403 }))
    vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), fetch))
    const view = render(pane({ streamMode: 'shared_snapshot' }))
    const refresh = view.getByRole('button', { name: '협업 새로고침' })
    await view.findByText(/표시할 협업이 없습니다/)
    fireEvent.click(refresh)
    await view.findByText(/턴 기록 일부/)
    expect(view.queryByText(/표시할 협업이 없습니다/)).toBeNull()
    fireEvent.click(refresh)
    await view.findByText(/조회 한도/)
    expect(view.getByRole('group')).toBeTruthy()
    fireEvent.click(refresh)
    await view.findByRole('alert')
    expect(view.queryByRole('group')).toBeNull()
    expect(view.container.innerHTML).not.toContain('private-identifier')
  })

  it('shares one GET, stops on pause and catches up on promotion without opening an SSE connection', async () => {
    let count = 0
    const fetch = vi.fn<typeof globalThis.fetch>(async () => Response.json(snapshot(++count)))
    vi.stubGlobal('fetch', fetch)
    const pair = (mode: KeeperCollabGraphPaneProps['streamMode']) =>
      html`<div>${pane({ streamMode: mode })}${pane({ streamMode: mode, keeperName: 'beta' })}</div>`
    const view = render(pair('paused_hidden'))
    expect(count).toBe(0)
    view.rerender(pair('shared_snapshot'))
    await waitFor(() => expect(view.getAllByRole('group')).toHaveLength(2))
    act(() => markStreamGap('missed'))
    expect(count).toBe(1)
    view.rerender(pair('live'))
    await waitFor(() => expect(view.getAllByRole('img', { name: /위임 2회/ })).toHaveLength(2))
    expect(count).toBe(2)
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new TextEncoder().encode(
          'id: 10\nevent: keeper_turn_changed\ndata: {}\n\nid: 11\nevent: patchbay\ndata: {}\n\n',
        ))
      },
    })
    void startObserverStream({
      fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
      autoReconnect: false,
    })
    await waitFor(() => expect(view.getAllByRole('img', { name: /위임 3회/ })).toHaveLength(2), { timeout: 2000 })
    expect(count).toBe(3)
    vi.useFakeTimers()
    act(() => markStreamGap('gap-before-pause'))
    view.rerender(pair('disconnected'))
    await act(async () => { await vi.advanceTimersByTimeAsync(1000) })
    expect(count).toBe(3)
    vi.useRealTimers()
    view.rerender(pair('live'))
    await waitFor(() => expect(count).toBe(4))
    expect(fetch.mock.calls.every(([input]) => String(input).includes('/api/v1/keepers/fleet-edges'))).toBe(true)
    expect(getActiveViewStreamKey()).toBeNull()
  })

  it('issues one GET on resume when an expired shared snapshot precedes a live slot', async () => {
    vi.useFakeTimers()
    let weight = 0
    const fetch = vi.fn<typeof globalThis.fetch>(async () => Response.json(snapshot(++weight)))
    vi.stubGlobal('fetch', fetch)
    const slots = (paused: boolean) => html`<div>
      ${pane({ streamMode: paused ? 'paused_hidden' : 'shared_snapshot' })}
      ${pane({ streamMode: paused ? 'paused_hidden' : 'live', keeperName: 'beta' })}
    </div>`
    const view = render(slots(false))
    await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    expect(view.getAllByRole('img', { name: /위임 1회/ })).toHaveLength(2)
    view.rerender(slots(true))
    await act(async () => { await vi.advanceTimersByTimeAsync(16_000) })
    fetch.mockClear()
    view.rerender(slots(false))
    await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    expect(fetch).toHaveBeenCalledOnce()
    expect(view.getAllByRole('img', { name: /위임 2회/ })).toHaveLength(2)
  })

  it.each(['paused_hidden', 'disconnected', 'shared_snapshot', 'live'] as const)(
    'checks remaining live demand when a queued refresh starts with the first slot %s',
    async mode => {
      vi.useFakeTimers()
      let finish!: (response: Response) => void
      const pending = new Promise<Response>(resolve => { finish = resolve })
      const fetch = vi.fn<typeof globalThis.fetch>()
        .mockReturnValueOnce(pending)
        .mockResolvedValueOnce(Response.json(snapshot(2)))
      vi.stubGlobal('fetch', fetch)
      const pair = (first: KeeperCollabGraphPaneProps['streamMode'], second: KeeperCollabGraphPaneProps['streamMode']) =>
        html`<div>${pane({ streamMode: first })}${pane({ streamMode: second, keeperName: 'beta' })}</div>`
      const view = render(pair('live', 'live'))
      await act(async () => { await vi.advanceTimersByTimeAsync(0) })
      expect(fetch).toHaveBeenCalledOnce()
      act(() => markStreamGap('during slow read'))
      // Both debounce timers fire while the first GET is still outstanding.
      await act(async () => { await vi.advanceTimersByTimeAsync(400) })
      expect(fetch).toHaveBeenCalledOnce()
      view.rerender(pair(mode, 'paused_hidden'))
      await act(async () => {
        finish(Response.json(snapshot(1)))
        await vi.advanceTimersByTimeAsync(0)
      })
      if (mode !== 'live') {
        expect(fetch).toHaveBeenCalledOnce()
        expect(view.getAllByRole('img', { name: /위임 1회/ })).toHaveLength(2)
        view.rerender(pair('live', 'live'))
        await act(async () => { await vi.advanceTimersByTimeAsync(0) })
      }
      expect(fetch).toHaveBeenCalledTimes(2)
      expect(view.getAllByRole('img', { name: /위임 2회/ })).toHaveLength(2)
    },
  )

  it('rechecks grouped weights at their first expiry and shares the refresh between live slots', async () => {
    vi.useFakeTimers()
    const timed = (weight: number, ms: number) => Response.json(snapshot(weight), {
      headers: { 'x-masc-revalidate-after-ms': String(ms) },
    })
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(timed(3, 2000))
      .mockResolvedValueOnce(timed(2, 90_000))
      .mockResolvedValueOnce(timed(1, 300_000))
    vi.stubGlobal('fetch', fetch)
    const view = render(html`<div>${pane()}${pane()}</div>`)
    const advance = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    await advance(0)
    await advance(1999)
    expect(view.getAllByRole('img', { name: /위임 3회/ })).toHaveLength(2)
    expect(fetch).toHaveBeenCalledOnce()
    await advance(1)
    expect(view.getAllByRole('img', { name: /위임 2회/ })).toHaveLength(2)
    await advance(89_999)
    expect(fetch).toHaveBeenCalledTimes(2)
    await advance(1)
    expect(fetch).toHaveBeenCalledTimes(3)
    expect(view.getAllByRole('img', { name: /위임 1회/ })).toHaveLength(2)
  })

  it('expires a live edge inside the cache TTL without a new Observer frame', async () => {
    vi.useFakeTimers()
    const data = snapshot(1)
    const last = { ...data.edges[0]!, last_at: Date.now() / 1000 - data.window_s + 2 }
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(Response.json({ ...data, nodes: ['alpha', 'beta'], edges: [last] }))
      .mockResolvedValueOnce(Response.json({ ...data, nodes: [], edges: [] }))
    vi.stubGlobal('fetch', fetch)
    const view = render(html`<div>${pane()}${pane()}</div>`)
    await act(async () => { await vi.advanceTimersByTimeAsync(1000) })
    expect(view.getAllByRole('img')).toHaveLength(2)
    expect(fetch).toHaveBeenCalledOnce()
    await act(async () => { await vi.advanceTimersByTimeAsync(1100) })
    expect(view.queryByRole('group')).toBeNull()
    expect(view.getAllByText(/표시할 협업이 없습니다/)).toHaveLength(2)
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('fences in-flight reads on permission and account changes and performs no player reads', async () => {
    let finish!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(Response.json(snapshot()))
      .mockReturnValueOnce(pending)
      .mockResolvedValueOnce(Response.json({ ...snapshot(), nodes: [], edges: [] }))
    vi.stubGlobal('fetch', fetch)
    const view = render(pane())
    await view.findByRole('group')
    act(() => { bumpPermissionRevision() })
    expect(view.queryByRole('group')).toBeNull()
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
    act(() => {
      bumpSessionEpoch()
      authSession.value = makeSignedInSession({ accountId: 'new-account', role: 'worker' })
    })
    await view.findByText(/표시할 협업이 없습니다/)
    await act(async () => { finish(Response.json(snapshot())) })
    expect(view.queryByRole('group')).toBeNull()
    act(() => { authSession.value = makePlayerSession() })
    expect(view.queryByTestId('keeper-collab-graph')).toBeNull()
    const locked = view.getByTestId('keeper-collab-graph-locked')
    expect(locked.tagName).toBe('SECTION')
    expect(locked.classList.contains('kp-collab')).toBe(true)
    expect(locked.querySelector('p[role="status"]')).not.toBeNull()
    expect(fetch).toHaveBeenCalledTimes(3)
  })
})
