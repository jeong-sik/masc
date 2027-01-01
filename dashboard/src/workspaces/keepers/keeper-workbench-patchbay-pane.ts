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
import { queuedCountText, unreadQueuesText } from '../../lib/patchbay-delivery'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { monitorPatchbay } from './keeper-workbench-patchbay'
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
  const summary = useMemo(
    () => snapshot && monitorPatchbay(snapshot, filter === 'keeper' ? keeperName : null),
    [snapshot, filter, keeperName],
  )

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

      ${snapshotObs.kind === 'value' && snapshotObs.stale && html`
        <div className="kp-wall-tile-feedback" data-tone="warn" role="status" data-testid="patchbay-monitor-retained-note">
          ${retainedError === undefined ? '이전 조회 결과입니다.' : `${RETAINED_VALUE_NOTE} (${retainedError.message})`}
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
            활성 패치 ${summary.enabledPatches}/${summary.patches.length}
          </span>
          <span className="kp-pill">케이블 ${summary.totalCables}</span>
          ${summary.waitingRows > 0 && html`
            <span className="kp-pill" data-tone="info">
              ${summary.countedQueues < summary.totalCables ? '확인한 ' : ''}${queuedCountText(summary.waitingRows)}
            </span>
          `}
          ${summary.countedQueues < summary.totalCables && html`
            <span className="kp-pill" data-tone="warn">대기 미확인 ${summary.totalCables - summary.countedQueues}개 연결</span>
          `}
          ${summary.faultCables > 0 && html`
            <span className="kp-pill" data-tone="bad" data-testid="patchbay-monitor-fault-count">
              ${summary.readRecords < summary.totalCables ? '확인한 ' : ''}전달 오류 ${summary.faultCables}
            </span>
          `}
          ${summary.readRecords < summary.totalCables && html`
            <span className="kp-pill" data-tone="warn">전달 미확인 ${summary.totalCables - summary.readRecords}개 연결</span>
          `}
          ${summary.selfLoops > 0 && html`
            <span className="kp-pill" data-tone="warn">고리 포함 패치 ${summary.selfLoops}</span>
          `}
          ${summary.configIssues > 0 && html`
            <span className="kp-pill" data-tone="warn">전체 구성 경고 ${summary.configIssues}</span>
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

        ${snapshot.passageUnreadableLines !== null && snapshot.passageUnreadableLines > 0 && html`
          <div className="kp-wall-tile-feedback" data-tone="warn" role="status">
            전달 기록 ${snapshot.passageUnreadableLines}줄을 읽지 못해 집계에서 빠졌습니다.
          </div>
        `}

        ${summary.unresolvedRoutes > 0 && html`
          <div className="kp-wall-tile-feedback" data-tone="warn" role="status">
            ${keeperName} 관련 여부를 확인하지 못한 케이블 ${summary.unresolvedRoutes}개를 제외했습니다.
          </div>
        `}

        ${summary.patches.length === 0
          ? html`
              <div className="kp-wall-tile-idle" data-testid="patchbay-monitor-empty">
                <p className="kp-wall-tile-idle-lead">
                  ${filter === 'keeper'
                    ? `${keeperName}와 연결된 것으로 확인된 패치가 없습니다.`
                    : '조회된 패치가 없습니다.'}
                </p>
              </div>
            `
          : html`
              <ul className="kp-wb-pb-list" data-testid="patchbay-monitor-patch-list">
                ${summary.patches.map(({ patch, cables }) => html`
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
                        ? html`<p className="kp-wall-tile-idle-sub">표시 범위에 확인된 케이블이 없습니다.</p>`
                        : html`
                            <ul className="kp-wb-pb-cables">
                              ${cables.map(({ cable, faults }) => html`
                                  <li
                                    key=${cable.id}
                                    className="kp-wb-pb-cable"
                                    data-fault=${faults === null ? 'unknown' : faults.length > 0 ? 'true' : 'false'}
                                  >
                                    <span className="kp-wb-pb-cable-route mono">
                                      ${cable.fromJack} → ${cable.toJack}
                                    </span>
                                    <span className="kp-wb-pb-cable-meta">
                                      ${cable.waiting == null
                                        ? html`<span className="kp-pill" data-tone="warn">대기 미확인</span>`
                                        : cable.waiting.rowCount > 0 && html`
                                            <span className="kp-pill" data-tone="info">${queuedCountText(cable.waiting.rowCount)}</span>
                                          `}
                                      ${cable.turns == null
                                        ? html`<span className="kp-pill" data-tone="warn">실행 미확인</span>`
                                        : cable.turns.length > 0 && html`
                                            <span className="kp-pill" data-tone="brass">
                                              실행 중인 Keeper ${cable.turns.map(t => t.keeperName).join(', ')}
                                            </span>
                                          `}
                                      ${faults === null
                                        ? html`<span className="kp-pill" data-tone="warn">전달 미확인</span>`
                                        : faults.map(reason => html`
                                            <span key=${reason} className="kp-pill" data-tone="bad">${reason}</span>
                                          `)}
                                    </span>
                                  </li>
                                `)}
                            </ul>
                          `}
                    </li>
                  `)}
              </ul>
            `}
      `}
    </div>
  `
}
