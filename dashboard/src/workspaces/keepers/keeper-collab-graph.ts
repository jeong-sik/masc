import { RefreshCw } from 'lucide-react'
import { useEffect, useId, useMemo, useRef, useState, type KeyboardEvent } from 'react'
import {
  fetchKeeperFleetEdges,
  FLEET_SCOPE_NOTICE,
  type CollaborationKind,
  type FleetEdge,
  type KeeperFleetEdges,
} from '../../api/keeper-fleet-edges'
import { activeWorkspaceId, authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import { permissionRevision } from '../../core/transport'
import { formatTimeHms } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown, keyboardNavigationIndex } from '../../lib/keyboard'
import { canAccessKeeperChat } from './keeper-access'
import { collabLayout } from './keeper-collab-layout'
import type { SlotStreamMode } from './keeper-workbench-stream-budget'
import type { KeeperRosterItem } from './types'
import './keeper-collab-graph.css'

export interface KeeperCollabGraphPaneProps {
  readonly keeperName: string
  readonly rosterItems: readonly KeeperRosterItem[]
  readonly streamMode: SlotStreamMode
  readonly onOpenKeeper: (name: string) => void
}

const kinds: Readonly<Record<CollaborationKind, string>> = {
  delegation: '위임', patchbay: '패치베이', verification: '검증',
}
const topics = ['keeper_turn', 'keeper_turns', 'patchbay', 'verification', 'verification_requests']
const refreshDelayMs = 350
const ttlMs = 15_000

function graphCacheKey(): string | null {
  const session = authSession.value
  if (session.kind !== 'signed_in' || !canAccessMemberWorkspace(session)) return null
  return 'fleet-edges:' + JSON.stringify([
    activeWorkspaceId.value, session.workspaceId, session.reportedWorkspaceId, session.accountId,
    session.role, session.contentAccess, sessionEpoch.value, permissionRevision.value,
  ])
}

const activeSlots = new Set<{ readonly key: string; readonly mode: 'live' | 'shared_snapshot' }>()

function hasLiveSlot(key: string): boolean {
  if (key !== graphCacheKey()) return false
  for (const slot of activeSlots) {
    if (slot.key === key && slot.mode === 'live') return true
  }
  return false
}

function read(key: string, reason: FetchReason) {
  if (key !== graphCacheKey()) return
  void resourceCache.fetch(key, fetchKeeperFleetEdges, {
    topics, reason, ttlMs,
    // Another live slot can still need the refresh after the queuing slot left.
    shouldStartQueued: () => hasLiveSlot(key),
  })
}

function expiryDelay({ revalidateAtMs, window_s, edges }: KeeperFleetEdges): number {
  const now = Date.now()
  if (revalidateAtMs !== undefined) return Math.max(0, revalidateAtMs - now)

  // Older servers only expose the latest member. Respect the cache TTL
  // when that timestamp cannot account for all dependencies.
  const last = (Math.min(...edges.map(edge => edge.last_at)) + window_s) * 1000
  if (last < now) return ttlMs
  const incomplete = edges.some(edge => edge.weight > 1 || edge.kind === 'patchbay')
  return Math.min(incomplete ? ttlMs : window_s * 1000 + 1, last - now + 1)
}

// One cache entry across all visible slots. Passive slots borrow its value and
// never subscribe to the Observer. A new live grant catches up even inside TTL.
function useFleetSnapshot(key: string, mode: SlotStreamMode) {
  const snapshot = resourceCache.observe<KeeperFleetEdges>(key).value
  const previous = useRef<SlotStreamMode | null>(null)
  useEffect(() => {
    const prior = previous.current
    previous.current = mode
    if (mode === 'paused_hidden' || mode === 'disconnected') return
    const slot = { key, mode }
    activeSlots.add(slot)
    const resumed = mode === 'live' && prior !== null && prior !== 'live'
    if (resumed) resourceCache.invalidateKey(key)
    // A shared slot may precede a resuming live slot in the same commit.
    // Let all invalidations finish before either starts reading.
    if (mode === 'live' || prior !== 'live') {
      queueMicrotask(() => {
        if (activeSlots.has(slot)) read(key, resumed ? 'sse' : 'mount')
      })
    }
    if (mode === 'shared_snapshot') return () => { activeSlots.delete(slot) }

    let timer: ReturnType<typeof setTimeout> | undefined
    const schedule = () => {
      if (timer !== undefined) return
      // A continuous burst must still publish progress.
      timer = setTimeout(() => {
        timer = undefined
        if (activeSlots.has(slot)) read(key, 'sse')
      }, refreshDelayMs)
    }
    const resync = () => {
      resourceCache.invalidateKey(key)
      schedule()
    }
    const unsubscribe = subscribeObserverFrames(frame => {
      // Observer invalidates matching cache topics before notifying listeners.
      if (extractObserverTopics(frame).some(topic => topics.includes(topic))) schedule()
    })
    const reconnect = subscribeObserverReconnect(resync)
    const gap = subscribeObserverResync(resync)
    return () => {
      activeSlots.delete(slot)
      clearTimeout(timer)
      unsubscribe()
      reconnect()
      gap()
    }
  }, [key, mode])

  // A grouped contribution or the sender turn proving a delivery may
  // expire without an Observer frame, well before the newest visible event.
  useEffect(() => {
    if (mode !== 'live' || snapshot.kind !== 'value' || snapshot.stale || !snapshot.data.edges.length) return
    const delay = expiryDelay(snapshot.data)
    // Only the first live pane still showing this exact value re-reads.
    const timer = setTimeout(() => {
      if (resourceCache.peek(key) !== snapshot || graphCacheKey() !== key) return
      resourceCache.invalidateKey(key)
      read(key, 'route')
    }, delay)
    return () => clearTimeout(timer)
  }, [key, mode, snapshot])
  return snapshot
}

function edgeDescription(edge: FleetEdge): string {
  return `${edge.source} → ${edge.target} · ${kinds[edge.kind]} ${edge.weight}회 · ${formatTimeHms(edge.last_at)}`
}

interface DrawingProps {
  readonly edges: readonly FleetEdge[]
  readonly keeper: string
  readonly open: (name: string) => void
}

function Drawing({ edges, keeper, open }: DrawingProps) {
  const id = useId()
  const layout = useMemo(() => collabLayout(edges), [edges])
  const { nodes, links, width, height, nodeWidth, nodeHeight, lineHeight } = layout
  const [hover, setHover] = useState<string | null>(null)
  const [focus, setFocus] = useState<string | null>(null)
  const [stop, setStop] = useState<string | null>(null)
  const tabStop = nodes.find(node => node.name === stop)?.name ?? nodes[0]?.name
  const detail = nodes.find(node => node.name === (hover ?? focus))?.name
  const connected = edges.filter(edge => edge.source === detail || edge.target === detail)
  const navigate = (event: KeyboardEvent<SVGGElement>, index: number, name: string) => {
    if (!isUnmodifiedKeyDown(event)) return
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault()
      if (!event.repeat) open(name)
      return
    }
    const next = keyboardNavigationIndex(event, 'horizontal', index, nodes.length, true)
      ?? keyboardNavigationIndex(event, 'vertical', index, nodes.length, true)
    if (next === null) return
    event.preventDefault()
    setHover(null)
    event.currentTarget.ownerSVGElement?.querySelectorAll<SVGGElement>('[data-node]')[next]?.focus()
  }

  return html`
    <div className="kp-collab-drawing">
      <div className="kp-collab-scroll">
        <svg viewBox=${`0 0 ${width} ${height}`} role="group" aria-label="Keeper 협업 관계" aria-describedby=${id}>
          <defs>
            ${Object.keys(kinds).map(kind => html`
              <marker key=${kind} id=${`${id}-${kind}`} data-kind=${kind}
                markerWidth="8" markerHeight="8" refX="7" refY="4" orient="auto" markerUnits="userSpaceOnUse">
                <path d="M0 0 L8 4 L0 8 Z" />
              </marker>
            `)}
          </defs>
          ${links.map(({ path, edge, y }) => html`
            <g key=${`${edge.source}:${edge.target}:${edge.kind}`}
              className="kp-collab-link" role="img" aria-label=${edgeDescription(edge)}
              data-kind=${edge.kind}
              data-muted=${detail !== undefined && edge.source !== detail && edge.target !== detail}>
              <title>${edgeDescription(edge)}</title>
              <path d=${path} markerEnd=${`url(#${id}-${edge.kind})`} />
              <rect x=${width / 2 - 20} y=${y - 10} width="40" height="20" rx="6" />
              <text x=${width / 2} y=${y} dy="0.35em">${edge.weight}</text>
            </g>
          `)}
          ${nodes.map(({ name, labels, x, y }, index) => html`
            <g key=${name} className="kp-collab-node" role="button"
              data-node=${name} data-current=${keeper === name} data-active=${detail === name}
              tabIndex=${tabStop === name ? 0 : -1}
              aria-label=${`${name} 채팅 열기`}
              onMouseEnter=${() => setHover(name)} onMouseLeave=${() => setHover(null)}
              onFocus=${() => { setStop(name); setFocus(name); setHover(null) }}
              onBlur=${() => setFocus(null)}
              onKeyDown=${(event: KeyboardEvent<SVGGElement>) => navigate(event, index, name)}
              onClick=${() => open(name)}>
              <title>${name}</title>
              <rect x=${x - nodeWidth / 2} y=${y - nodeHeight / 2} width=${nodeWidth} height=${nodeHeight} rx="8" />
              <text>${labels.map((label, i) => html`
                <tspan key=${i} x=${x} y=${y + (i - (labels.length - 1) / 2) * lineHeight} dy="0.35em">${label}</tspan>
              `)}</text>
            </g>
          `)}
        </svg>
      </div>
      <div className="kp-collab-detail" id=${id} aria-live="polite">
        ${detail ? html`
          <strong>${detail}</strong>
          ${connected.map(edge => html`
            <span key=${`${edge.source}:${edge.target}:${edge.kind}`}>${edgeDescription(edge)}</span>
          `)}
        ` : '방향키로 이동하고 Enter로 채팅을 엽니다.'}
      </div>
    </div>
  `
}

function GraphSnapshot(props: KeeperCollabGraphPaneProps & { readonly cacheKey: string }) {
  const { cacheKey, streamMode, rosterItems, keeperName, onOpenKeeper } = props
  const session = authSession.value
  const snapshot = useFleetSnapshot(cacheKey, streamMode)
  const data = snapshot.kind === 'value' ? snapshot.data : null
  // The roster can lose a Keeper before the next graph read. Rebuild both
  // nodes and detail from the intersection, never from stale selected names.
  const edges = useMemo(() => {
    const eligible = new Set(rosterItems
      .filter(item => canAccessKeeperChat(item.ownership, session)).map(item => item.name))
    return data?.edges.filter(edge => eligible.has(edge.source) && eligible.has(edge.target)) ?? []
  }, [data, rosterItems, session])
  const paused = streamMode === 'paused_hidden' || streamMode === 'disconnected'
  const untimed = data && data.edges.length > 0 && data.revalidateAtMs === undefined
  const partial = data && (data.truncated || data.degraded_sources.length > 0)
  return html`
    <section className="kp-collab" data-testid="keeper-collab-graph" aria-label="협업 그래프">
      <header className="kp-collab-head">
        <span>${FLEET_SCOPE_NOTICE}</span>
        <button type="button" aria-label="협업 새로고침" title="협업 새로고침"
          onClick=${() => read(cacheKey, 'manual')}>
          <${RefreshCw} size=${14} aria-hidden="true" />
        </button>
      </header>
      ${data && html`
        <div className="kp-collab-legend">
          <strong>${data.window_s === 3600 ? '최근 1시간' : `최근 ${Math.ceil(data.window_s / 60)}분`}</strong>
          ${Object.entries(kinds).map(([kind, label]) => html`<span key=${kind} data-kind=${kind}>${label}</span>`)}
          ${snapshot.kind === 'value' && (snapshot.stale || streamMode !== 'live' || untimed) && html`
            <time>${formatTimeHms(snapshot.updatedAt / 1000)} 기준</time>
          `}
        </div>
        ${partial && html`
          <div role="status" className="kp-collab-partial">
            ${data.truncated && html`<span>조회 한도에 따라 일부만 표시합니다.</span>`}
            ${data.degraded_sources.map(source => html`
              <span key=${source}>${source === 'turn_records' ? '턴 기록' : '패치베이 전달 기록'} 일부를 읽지 못했습니다.</span>
            `)}
          </div>
        `}
        ${edges.length > 0
          ? html`<${Drawing} edges=${edges} keeper=${keeperName} open=${onOpenKeeper} />`
          : !partial && html`<p role="status">이 시간에 표시할 협업이 없습니다.</p>`}
      `}
      ${snapshot.kind === 'loading' && html`<p role="status">${paused ? '협업 갱신이 일시정지되었습니다.' : '협업 기록을 읽는 중…'}</p>`}
      ${snapshot.kind === 'failed' && html`
        <p role="alert">${snapshot.error.kind === 'forbidden' || snapshot.error.kind === 'unauthorized'
          ? '협업 기록에 접근할 수 없습니다.' : '협업 기록을 읽지 못했습니다. 다시 시도하세요.'}</p>
      `}
      ${(snapshot.kind === 'absent' || snapshot.kind === 'unreported') && html`<p role="alert">협업 기록을 확인할 수 없습니다.</p>`}
    </section>
  `
}

export function KeeperCollabGraphPane(props: KeeperCollabGraphPaneProps) {
  const key = graphCacheKey()
  if (key === null) {
    return html`
      <section className="kp-collab" data-testid="keeper-collab-graph-locked" aria-label="협업 그래프">
        <p role="status">작업 공간 구성원만 협업을 볼 수 있습니다.</p>
      </section>
    `
  }
  return html`<${GraphSnapshot} key=${key} cacheKey=${key} ...${props} />`
}
