/**
 * Read-only Live Patchbay Monitor Pane for the Keepers 4-Preset Workbench.
 *
 * - Strictly read-only: exposes cables, passages, waiting queues, undelivered
 *   faults, and configuration health with ZERO mutation controls.
 * - Coalesces all concurrent workbench `patchbay_monitor` slots onto ONE shared
 *   `resourceCache` key (`WORKBENCH_PATCHBAY_CACHE_KEY`), issuing at most 1
 *   GraphQL read regardless of how many slots display Patchbay.
 * - Respects `SlotStreamMode`: only `'live'` slots subscribe to Observer
 *   `patchbay` invalidations (350ms debounce + monotonic seq + epoch fence);
 *   `'shared_snapshot'` / `'paused_hidden'` / `'disconnected'` slots observe
 *   the shared cache passively with manual refresh (0 background fetches).
 * - RBAC fail-closed: non-member sessions emit zero fetches.
 */

import { ExternalLink, RefreshCw } from 'lucide-react'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { RETAINED_VALUE_NOTE, resourceCache, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import {
  isUndeliveredFault,
  queuedCountText,
  undeliveredText,
  unreadQueuesText,
} from '../../lib/patchbay-delivery'
import type { PatchbayCable, PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { patchbayPath } from '../../routes/paths'
import type { SlotStreamMode } from './keeper-workbench-stream-budget'

export const WORKBENCH_PATCHBAY_CACHE_KEY = 'workbench:patchbay:snapshot'
const PATCHBAY_REFRESH_DEBOUNCE_MS = 350
const PATCHBAY_TTL_MS = 15_000

type MonitorFilter = 'all' | 'keeper'

export interface KeeperWorkbenchPatchbayPaneProps {
  readonly keeperName: string
  readonly streamMode: SlotStreamMode
  readonly onNavigate?: (path: string) => void
  /** Optional read transport seam for tests. */
  readonly transport?: Pick<PatchbayTransport, 'loadSnapshot'>
}

function loadSharedPatchbaySnapshot(
  transport: Pick<PatchbayTransport, 'loadSnapshot'>,
  reason: 'mount' | 'manual' | 'sse',
): Promise<Observed<PatchbaySnapshot>> {
  return resourceCache.fetch<PatchbaySnapshot>(
    WORKBENCH_PATCHBAY_CACHE_KEY,
    (signal) => transport.loadSnapshot(signal),
    {
      ttlMs: PATCHBAY_TTL_MS,
      topics: ['patchbay'],
      reason,
      retainOnRetryableError: true,
    },
  )
}

function jackMentionsKeeper(jack: string, keeperName: string): boolean {
  const lower = jack.toLowerCase()
  const needle = keeperName.toLowerCase()
  return (
    lower === `keeper:${needle}`
    || lower.startsWith(`keeper:${needle}.`)
    || lower.includes(`:${needle}.`)
    || lower.endsWith(`:${needle}`)
  )
}

function cableMentionsKeeper(cable: PatchbayCable, keeperName: string): boolean {
  if (jackMentionsKeeper(cable.fromJack, keeperName) || jackMentionsKeeper(cable.toJack, keeperName)) {
    return true
  }
  if (cable.members?.includes(keeperName)) return true
  if (cable.turns?.some((turn) => turn.keeperName === keeperName)) return true
  return false
}

function patchMentionsKeeper(patch: PatchbayPatch, keeperName: string): boolean {
  if (patch.selfRunningLoop?.some((step) => step.keeperName === keeperName)) return true
  if (patch.walks.some((walk) => walk.keeper === keeperName)) return true
  if (patch.outsideText?.some((rule) => rule.keeper === keeperName)) return true
  return patch.cables.some((cable) => cableMentionsKeeper(cable, keeperName))
}

function cableFaultReasons(cable: PatchbayCable): readonly string[] {
  const items = cable.undelivered ?? []
  const labels: string[] = []
  for (const entry of items) {
    if (!isUndeliveredFault(entry.reason)) continue
    labels.push(undeliveredText(entry.reason))
  }
  return labels
}

function summarizePatchbay(snapshot: PatchbaySnapshot) {
  let enabledPatches = 0
  let totalCables = 0
  let waitingRows = 0
  let faultCables = 0
  let selfLoops = 0

  for (const patch of snapshot.patches) {
    if (patch.enabled) enabledPatches += 1
    if (patch.selfRunningLoop && patch.selfRunningLoop.length > 0) selfLoops += 1
    for (const cable of patch.cables) {
      totalCables += 1
      waitingRows += cable.waiting?.rowCount ?? 0
      if (cableFaultReasons(cable).length > 0) faultCables += 1
    }
  }

  const configIssues =
    snapshot.refusedPatches.length
    + snapshot.refusedGroups.length
    + snapshot.unresolvedKeepers.length
    + snapshot.shutGuestPaths.length

  return {
    totalPatches: snapshot.patches.length,
    enabledPatches,
    totalCables,
    waitingRows,
    faultCables,
    selfLoops,
    configIssues,
  }
}

export function KeeperWorkbenchPatchbayPane(props: KeeperWorkbenchPatchbayPaneProps) {
  const { keeperName, streamMode, onNavigate, transport = defaultPatchbayTransport } = props
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canRead = canAccessMemberWorkspace(session)

  const [filter, setFilter] = useState<MonitorFilter>('all')
  const [refreshing, setRefreshing] = useState(false)
  const mountedRef = useRef(true)
  const prevStreamModeRef = useRef<SlotStreamMode>(streamMode)
  const refreshSeqRef = useRef(0)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const snapshotObs = resourceCache.observeKeepingLastValue<PatchbaySnapshot>(
    WORKBENCH_PATCHBAY_CACHE_KEY,
  ).value

  const runRead = useCallback(
    async (reason: 'mount' | 'manual' | 'sse') => {
      if (!canAccessMemberWorkspace(authSession.peek())) return
      const startEpoch = currentSessionEpoch()
      const seq = ++refreshSeqRef.current
      if (reason === 'manual') {
        resourceCache.invalidateKey(WORKBENCH_PATCHBAY_CACHE_KEY)
      }
      setRefreshing(true)
      try {
        await loadSharedPatchbaySnapshot(transport, reason)
      } finally {
        if (mountedRef.current && seq === refreshSeqRef.current && isEpochCurrent(startEpoch)) {
          setRefreshing(false)
        }
      }
    },
    [transport],
  )

  // Initial mount read (shared across all patchbay_monitor slots via resourceCache).
  useEffect(() => {
    mountedRef.current = true
    if (canRead) {
      void runRead('mount')
    }
    return () => {
      mountedRef.current = false
      refreshSeqRef.current += 1
      if (timerRef.current !== null) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
    }
  }, [canRead, epoch, runRead])

  // Live Observer subscription ONLY when this slot holds a `'live'` stream grant.
  // Also triggers a coalesced catch-up read when transitioning from a paused/shared mode back to `'live'`.
  useEffect(() => {
    const resumedToLive = prevStreamModeRef.current !== 'live' && streamMode === 'live'
    prevStreamModeRef.current = streamMode
    if (!canRead || streamMode !== 'live') return undefined

    let cancelled = false
    if (resumedToLive) {
      // Invalidate synchronously across all resuming slots in this commit before
      // scheduling the microtask read so concurrent slots coalesce into ONE GraphQL read.
      resourceCache.invalidateKey(WORKBENCH_PATCHBAY_CACHE_KEY)
      queueMicrotask(() => {
        if (!cancelled && mountedRef.current) void runRead('sse')
      })
    }

    const scheduleSseRefresh = () => {
      if (cancelled || !mountedRef.current) return
      // Invalidate synchronously on event receipt (before the 350ms debounce) so
      // two concurrent 'live' patchbay_monitor slots share the same invalidationGen
      // and coalesce cleanly inside resourceCache instead of queuing a duplicate read.
      resourceCache.invalidateKey(WORKBENCH_PATCHBAY_CACHE_KEY)
      if (timerRef.current !== null) clearTimeout(timerRef.current)
      timerRef.current = setTimeout(() => {
        timerRef.current = null
        if (!cancelled && mountedRef.current) void runRead('sse')
      }, PATCHBAY_REFRESH_DEBOUNCE_MS)
    }

    const unsubFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).includes('patchbay')) {
        scheduleSseRefresh()
      }
    })
    const unsubReconnect = subscribeObserverReconnect(scheduleSseRefresh)
    const unsubResync = subscribeObserverResync(() => scheduleSseRefresh())

    return () => {
      cancelled = true
      if (timerRef.current !== null) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [canRead, streamMode, runRead])

  const snapshot = snapshotObs.kind === 'value' ? snapshotObs.data : null
  const summary = useMemo(() => (snapshot ? summarizePatchbay(snapshot) : null), [snapshot])
  const visiblePatches = useMemo(() => {
    if (!snapshot) return []
    if (filter === 'all') return snapshot.patches
    return snapshot.patches.filter((patch) => patchMentionsKeeper(patch, keeperName))
  }, [snapshot, filter, keeperName])

  if (!canRead) {
    return html`
      <div className="kp-wb-pb-pane" data-testid="workbench-patchbay-locked" role="status">
        <div className="kp-wall-tile-locked">
          작업 공간 구성원만 패치베이 상태를 조회할 수 있습니다.
        </div>
      </div>
    `
  }

  const retainedError = snapshotObs.kind === 'value' ? snapshotObs.refreshError : undefined
  const openPatchbay = () => {
    onNavigate?.(patchbayPath())
  }

  return html`
    <div
      className="kp-wb-pb-pane"
      data-testid="workbench-patchbay-monitor"
      data-stream-mode=${streamMode}
      data-filter=${filter}
    >
      <div className="kp-wb-pb-bar">
        <div className="kp-wb-pb-filter" role="group" aria-label="패치베이 표시 범위">
          <button
            type="button"
            className="kp-wb-pb-filter-btn"
            aria-pressed=${filter === 'all'}
            data-testid="patchbay-monitor-filter-all"
            onClick=${() => setFilter('all')}
          >
            전체
          </button>
          <button
            type="button"
            className="kp-wb-pb-filter-btn"
            aria-pressed=${filter === 'keeper'}
            data-testid="patchbay-monitor-filter-keeper"
            onClick=${() => setFilter('keeper')}
          >
            ${keeperName} 관련
          </button>
        </div>

        <div className="kp-wb-pb-actions">
          <button
            type="button"
            className="btn-ghost"
            data-testid="patchbay-monitor-refresh"
            disabled=${refreshing}
            aria-busy=${refreshing}
            onClick=${() => void runRead('manual')}
          >
            <${RefreshCw} size=${12} aria-hidden="true" />
            <span>새로고침</span>
          </button>
          ${onNavigate && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="patchbay-monitor-open-rack"
              onClick=${openPatchbay}
            >
              <${ExternalLink} size=${12} aria-hidden="true" />
              <span>패치베이 열기</span>
            </button>
          `}
        </div>
      </div>

      ${retainedError !== undefined && html`
        <div className="kp-wall-tile-feedback" data-tone="warn" role="status" data-testid="patchbay-monitor-retained-note">
          ${RETAINED_VALUE_NOTE} (${retainedError.message})
        </div>
      `}

      ${snapshotObs.kind === 'loading' && html`
        <div className="kp-wall-tile-idle" role="status" data-testid="patchbay-monitor-loading">
          <p className="kp-wall-tile-idle-lead">패치베이 상태를 읽는 중…</p>
        </div>
      `}

      ${snapshotObs.kind === 'failed' && html`
        <div className="kp-wall-tile-feedback" data-tone="bad" role="alert" data-testid="patchbay-monitor-error">
          패치베이 상태를 읽지 못했습니다: ${snapshotObs.error.message}
        </div>
      `}

      ${snapshot !== null && summary !== null && html`
        <div className="kp-wb-pb-kpis" data-testid="patchbay-monitor-kpis">
          <span className="kp-pill" data-tone=${summary.enabledPatches > 0 ? 'ok' : undefined}>
            활성 패치 ${summary.enabledPatches}/${summary.totalPatches}
          </span>
          <span className="kp-pill">케이블 ${summary.totalCables}</span>
          ${summary.waitingRows > 0 && html`
            <span className="kp-pill" data-tone="info">${queuedCountText(summary.waitingRows)}</span>
          `}
          ${summary.faultCables > 0 && html`
            <span className="kp-pill" data-tone="bad" data-testid="patchbay-monitor-fault-count">
              전달 오류 ${summary.faultCables}
            </span>
          `}
          ${summary.selfLoops > 0 && html`
            <span className="kp-pill" data-tone="warn">자가 고리 ${summary.selfLoops}</span>
          `}
          ${summary.configIssues > 0 && html`
            <span className="kp-pill" data-tone="warn">구성 경고 ${summary.configIssues}</span>
          `}
        </div>

        ${snapshot.passageReadError !== null && html`
          <div className="kp-wall-tile-feedback" data-tone="warn" role="status" data-testid="patchbay-monitor-passage-error">
            전달 기록 읽기 실패: ${snapshot.passageReadError}
          </div>
        `}

        ${snapshot.passageUnreadQueues.length > 0 && html`
          <div className="kp-wall-tile-feedback" data-tone="warn" role="status" data-testid="patchbay-monitor-unread-queues">
            ${unreadQueuesText(snapshot.passageUnreadQueues)}
          </div>
        `}

        ${visiblePatches.length === 0
          ? html`
              <div className="kp-wall-tile-idle" data-testid="patchbay-monitor-empty">
                <p className="kp-wall-tile-idle-lead">
                  ${filter === 'keeper'
                    ? `${keeperName}와 연결된 패치가 없습니다.`
                    : '등록된 패치가 없습니다.'}
                </p>
              </div>
            `
          : html`
              <ul className="kp-wb-pb-list" data-testid="patchbay-monitor-patch-list">
                ${visiblePatches.map((patch) => {
                  const cables = filter === 'keeper'
                    ? patch.cables.filter((c) => cableMentionsKeeper(c, keeperName))
                    : patch.cables
                  return html`
                    <li key=${patch.id} className="kp-wb-pb-patch" data-testid=${`patchbay-monitor-patch-${patch.id}`}>
                      <div className="kp-wb-pb-patch-head">
                        <span className="kp-wb-pb-patch-name" title=${patch.name}>${patch.name}</span>
                        <span className="kp-pill" data-tone=${patch.enabled ? 'ok' : undefined}>
                          ${patch.enabled ? '켜짐' : '꺼짐'}
                        </span>
                        ${patch.selfRunningLoop && patch.selfRunningLoop.length > 0 && html`
                          <span className="kp-pill" data-tone="warn">고리 주의</span>
                        `}
                      </div>
                      ${cables.length === 0
                        ? html`<p className="kp-wall-tile-idle-sub">연결된 케이블 없음</p>`
                        : html`
                            <ul className="kp-wb-pb-cables">
                              ${cables.map((cable) => {
                                const faults = cableFaultReasons(cable)
                                const waitingCount = cable.waiting?.rowCount ?? 0
                                const activeTurns = cable.turns ?? []
                                return html`
                                  <li
                                    key=${cable.id}
                                    className="kp-wb-pb-cable"
                                    data-fault=${faults.length > 0 ? 'true' : 'false'}
                                  >
                                    <span className="kp-wb-pb-cable-route mono">
                                      ${cable.fromJack} → ${cable.toJack}
                                    </span>
                                    <span className="kp-wb-pb-cable-meta">
                                      ${waitingCount > 0 && html`
                                        <span className="kp-pill" data-tone="info">${queuedCountText(waitingCount)}</span>
                                      `}
                                      ${activeTurns.length > 0 && html`
                                        <span className="kp-pill" data-tone="brass">
                                          실행 중: ${activeTurns.map((t) => t.keeperName).join(', ')}
                                        </span>
                                      `}
                                      ${faults.map((reason, idx) => html`
                                        <span key=${idx} className="kp-pill" data-tone="bad">${reason}</span>
                                      `)}
                                    </span>
                                  </li>
                                `
                              })}
                            </ul>
                          `}
                    </li>
                  `
                })}
              </ul>
            `}
      `}
    </div>
  `
}
