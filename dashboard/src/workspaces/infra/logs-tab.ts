/**
 * Infra L1 Tab 3: Activity & Logs
 *
 * - Virtualized chronological LOG + EVT timeline (LOGS | EVENTS | ALL + level filters +
 *   K/V detail inspector). Log lines and events sit in two buffers of 1,000
 *   each (logs-timeline.ts), and the timeline opens on log lines.
 * - Times are on the viewer's clock.
 * - Streamed via acquireViewStream('infra-logs', ...) on /api/v1/dashboard/logs/stream
 *   (automatically pauses on document.hidden via ViewStreamSlot!).
 * - Interleaves Observer SSE EVT frames via subscribeObserverFrames.
 * - Strictly <1,000 DOM even with 1,000+ log entries thanks to VirtualList.
 */

import { html } from 'htm/preact'
import { useCallback, useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { fetchWithTimeout } from '../../api/core'
import {
  acquireViewStream,
  apiGet,
  authSession,
  canAccessAdmin,
  isEpochCurrent,
  observerSseInstanceId,
  resolveWorkspaceUrl,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  viewStreamPaused,
} from '../../core'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { isRecord } from '../../lib/type-guards'
import { decodeLaneAddonsPayload } from '../runtime/addon-configuration'
import { LANE_ADDONS_CACHE_KEY, LANE_ADDONS_CACHE_OPTIONS, LANE_ADDONS_PATH } from '../runtime/types'
import type { LaneAddonsPayload } from '../runtime/types'
import { installationIdsOf, installationLogsPath } from './logs-installation'
import { formatTimeHms, formatTimestampKo } from '../../lib/format-time'
import { OBSERVER_INSTANCE_HEADER, readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isSseResponse, readSse } from '../../lib/sse-reader'
import { PopoverMenu, StructuredPayloadView, VirtualList } from '../../components/primitives'
import {
  addToTimeline,
  allViewCut,
  EMPTY_TIMELINE,
  heldCount,
  heldEntries,
  TIMELINE_KIND_LIMIT,
  TIMELINE_VIEWS,
  viewCount,
  viewEntries,
  type TimelineBuffers,
  type TimelineView,
} from './logs-timeline'
import {
  formatUnixTs,
  type TimelineEntry,
  type TimelineLevel,
  type WorkspaceViewProps,
} from './types'

type LevelFilter = 'ALL' | TimelineLevel
type SnapshotState =
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly observedAt: number }
  | { readonly kind: 'failed'; readonly message: string }

interface PendingTimeline {
  readonly buffers: TimelineBuffers
  readonly resetLogs: boolean
}

/** What an empty list says, for the view it is empty in. */
const EMPTY_VIEW_TEXT: Readonly<Record<TimelineView, string>> = {
  LOGS: '표시할 로그가 없습니다.',
  EVENTS: '표시할 이벤트가 없습니다.',
  ALL: '표시할 로그 또는 이벤트가 없습니다.',
}

function normalizeLevel(raw: unknown): TimelineLevel {
  const s = typeof raw === 'string' ? raw.toUpperCase() : 'INFO'
  if (s === 'DEBUG' || s === 'WARN' || s === 'ERROR') return s
  return 'INFO'
}

function parseLogEntriesFromPayload(raw: unknown): { reset: boolean; entries: TimelineEntry[] } {
  if (!isRecord(raw) || !Array.isArray(raw.entries)) return { reset: false, entries: [] }
  const reset = raw.reset === true
  const out: TimelineEntry[] = []

  for (const item of raw.entries) {
    if (!item || typeof item !== 'object') continue
    const e = item as Record<string, unknown>
    const seq = typeof e.seq === 'number' ? e.seq : null
    const ts = typeof e.ts === 'string' ? e.ts : new Date().toISOString()
    const parsedMs = Date.parse(ts)
    const tsUnix = Number.isFinite(parsedMs) ? parsedMs / 1000 : Date.now() / 1000
    const details = e.details && typeof e.details === 'object' && !Array.isArray(e.details)
      ? (e.details as Record<string, unknown>)
      : {}
    out.push({
      id: seq === null ? `log:unknown:${ts}:${out.length}` : `log:${seq}`,
      kind: 'LOG',
      seq,
      tsUnix,
      level: normalizeLevel(e.level),
      source: typeof e.source === 'string' ? e.source : 'structured',
      module: typeof e.module === 'string' ? e.module : '',
      keeper: typeof e.keeper_name === 'string' && e.keeper_name ? e.keeper_name : null,
      message: typeof e.message === 'string' ? e.message : '',
      details,
    })
  }
  return { reset, entries: out }
}

function levelColor(level: TimelineLevel): string {
  switch (level) {
    case 'ERROR': return 'var(--err-fg)'
    case 'WARN': return 'var(--warn-fg)'
    case 'INFO': return 'var(--info-fg)'
    case 'DEBUG': return 'var(--fg-3)'
  }
}

export function LogsTab(props: WorkspaceViewProps) {
  const epoch = sessionEpoch.value
  return html`<${LogsTimeline} ...${props} key=${epoch} epoch=${epoch} />`
}

type InstallationRowsState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading'; readonly installation: string }
  | { readonly kind: 'ready'; readonly installation: string; readonly entries: readonly TimelineEntry[] }
  | { readonly kind: 'failed'; readonly installation: string; readonly message: string }

/** One Lane Add-on installation's rows from the daily log files: the live
 *  timeline holds only the newest entries, and a worker writes rarely. */
function InstallationRows({ epoch }: { epoch: number }) {
  const [draft, setDraft] = useState('')
  const [state, setState] = useState<InstallationRowsState>({ kind: 'idle' })
  const abortRef = useRef<AbortController | null>(null)
  useEffect(() => () => abortRef.current?.abort(), [])
  const addonsObs = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const installationIds = addonsObs.kind === 'value' ? installationIdsOf(addonsObs.data.configuration) : []
  // The id list is read when the box is first used, so opening the Logs tab
  // sends no request beyond its own; the Add-ons tab fills the same entry.
  const loadInstallationIds = () => {
    void resourceCache.fetch<LaneAddonsPayload>(
      LANE_ADDONS_CACHE_KEY,
      (signal) => apiGet<LaneAddonsPayload>(LANE_ADDONS_PATH, { signal, decode: decodeLaneAddonsPayload }),
      { ...LANE_ADDONS_CACHE_OPTIONS, reason: 'mount' },
    )
  }

  const read = (raw: string) => {
    abortRef.current?.abort()
    const installation = raw.trim()
    if (installation === '') {
      setState({ kind: 'idle' })
      return
    }
    const controller = new AbortController()
    abortRef.current = controller
    setState({ kind: 'loading', installation })
    void apiGet(installationLogsPath(installation), {
      signal: controller.signal,
      decode: (payload) => {
        if (!isRecord(payload) || !Array.isArray(payload.entries)) {
          throw new Error('서버가 로그 목록을 반환하지 않았습니다.')
        }
        return parseLogEntriesFromPayload(payload).entries
      },
    }).then((res) => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      setState(res.ok
        ? { kind: 'ready', installation, entries: res.value }
        : { kind: 'failed', installation, message: res.error.message })
    })
  }

  return html`
    <section class="v2-logs-installation" aria-label="installation 로그" style=${{ display: 'grid', gap: 'var(--sp-2)', marginBottom: 'var(--sp-3)' }}>
      <form
        style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center' }}
        onSubmit=${(e: Event) => { e.preventDefault(); read(draft) }}
      >
        <input
          type="search"
          aria-label="installation 로그 찾기"
          placeholder="installation id (예: browser-ego) — 오늘·어제 로그 파일에서 찾기"
          list="logs-installation-ids"
          onFocus=${loadInstallationIds}
          value=${draft}
          onInput=${(e: Event) => setDraft((e.target as HTMLInputElement).value)}
          style=${{ flex: '1 1 220px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', fontSize: 'var(--fs-12)', padding: 'var(--sp-1) var(--sp-2)' }}
        />
        <datalist id="logs-installation-ids">
          ${installationIds.map((id) => html`<option key=${id} value=${id} />`)}
        </datalist>
        <button type="submit" class="btn-ghost">읽기</button>
        ${state.kind !== 'idle' && html`
          <button type="button" class="btn-ghost" onClick=${() => { setDraft(''); read('') }}>닫기</button>
        `}
      </form>
      ${state.kind === 'loading' && html`<span role="status"><${InlineSpinner} /> ${state.installation} 로그 읽는 중…</span>`}
      ${state.kind === 'failed' && html`<div class="ap-error" role="alert">installation 로그 조회 실패: ${state.message}</div>`}
      ${state.kind === 'ready' && html`
        <div class="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
          ${state.installation} · ${state.entries.length}줄 · 오늘·어제 system_log 파일
        </div>
        ${state.entries.length === 0
          ? html`<div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}>이 installation 의 줄이 없습니다. 칸은 installation id 전체가 같은 줄만 찾아요. 목록에서 골라 주세요.</div>`
          : html`
            <ol class="v2-logs-installation-rows" style=${{ margin: 0, paddingLeft: 0, listStyle: 'none', display: 'grid', gap: 'var(--sp-1)' }}>
              ${state.entries.map((entry) => html`
                <li key=${entry.id} class="mono" style=${{ fontSize: 'var(--fs-12)', display: 'flex', gap: 'var(--sp-2)', alignItems: 'baseline' }}>
                  <span class="tnum" style=${{ flex: 'none', whiteSpace: 'nowrap' }}>${formatUnixTs(entry.tsUnix)}</span>
                  <span style=${{ flex: 'none', whiteSpace: 'nowrap' }}>${entry.level}</span>
                  <span style=${{ flex: 'none', whiteSpace: 'nowrap' }}>${entry.module}</span>
                  <span style=${{ flex: '1 1 auto', minWidth: 0, overflowWrap: 'anywhere' }}>${entry.message}</span>
                </li>
              `)}
            </ol>
          `}
      `}
    </section>
  `
}

function LogsTimeline({ epoch, ...props }: WorkspaceViewProps & { epoch: number }) {
  const [timeline, setTimeline] = useState<TimelineBuffers>(EMPTY_TIMELINE)
  const [kindFilter, setKindFilter] = useState<TimelineView>('LOGS')
  const [levelFilter, setLevelFilter] = useState<LevelFilter>('ALL')
  const [query, setQuery] = useState('')
  const [selectedEntry, setSelectedEntry] = useState<TimelineEntry | null>(null)
  const [wrapLines, setWrapLines] = useState(false)
  const [expandedRowIds, setExpandedRowIds] = useState<ReadonlySet<string>>(() => new Set())
  const [streamStatus, setStreamStatus] = useState<'connecting' | 'live' | 'error'>('connecting')
  const [streamAttempt, setStreamAttempt] = useState(0)
  const [snapshot, setSnapshot] = useState<SnapshotState>({ kind: 'loading' })
  const [pausedByUser, setPausedByUser] = useState(false)
  const [bufferedCount, setBufferedCount] = useState(0)
  const pausedByUserRef = useRef(false)
  pausedByUserRef.current = pausedByUser
  const pendingLiveRef = useRef<PendingTimeline>({ buffers: EMPTY_TIMELINE, resetLogs: false })
  const queuedLiveRef = useRef<{ entries: TimelineEntry[]; resetLogs: boolean; scheduled: boolean }>({
    entries: [],
    resetLogs: false,
    scheduled: false,
  })
  const snapshotAbortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      snapshotAbortRef.current?.abort()
      queuedLiveRef.current.entries = []
      queuedLiveRef.current.resetLogs = false
      queuedLiveRef.current.scheduled = false
    }
  }, [])
  const streamObserved = useRef(false)
  // True while this connection's stream delivers. A refresh then merges: the
  // stream already brought every line, and replacing the buffer would drop
  // the lines it sent while the refresh was out. With no live stream the
  // refresh replaces the lines, which may be stale.
  const streamLiveRef = useRef(false)
  // An event without an id from the server takes this tab's next number, so
  // two that land in the same millisecond never share an id.
  const localEventSeqRef = useRef(0)
  const session = authSession.value
  const canReadLogs = canAccessAdmin(session)
  const liveSupported = canAccessAdmin(session)
  const sseInstanceId = liveSupported ? observerSseInstanceId.value : null
  const pausedByVisibility = sseInstanceId !== null && viewStreamPaused.value

  const flushQueuedLiveEntries = useCallback(() => {
    const queue = queuedLiveRef.current
    queue.scheduled = false
    if (!mountedRef.current) {
      queue.entries = []
      queue.resetLogs = false
      return
    }
    if (!queue.resetLogs && queue.entries.length === 0) return
    const batchEntries = queue.entries
    const batchReset = queue.resetLogs
    queue.entries = []
    queue.resetLogs = false
    if (pausedByUserRef.current) {
      const pending = pendingLiveRef.current
      const merged = addToTimeline(pending.buffers, batchEntries, batchReset)
      pendingLiveRef.current = { buffers: merged, resetLogs: pending.resetLogs || batchReset }
      setBufferedCount(heldCount(merged))
      return
    }
    setTimeline((prev) => addToTimeline(prev, batchEntries, batchReset))
  }, [])

  const enqueueLiveEntries = useCallback((incoming: readonly TimelineEntry[], resetLogs: boolean) => {
    const queue = queuedLiveRef.current
    if (resetLogs) {
      queue.resetLogs = true
      queue.entries = queue.entries.filter((e) => e.kind !== 'LOG')
    }
    for (let i = 0; i < incoming.length; i++) {
      queue.entries.push(incoming[i]!)
    }
    if (!queue.scheduled) {
      queue.scheduled = true
      queueMicrotask(flushQueuedLiveEntries)
    }
  }, [flushQueuedLiveEntries])

  const toggleUserPause = useCallback(() => {
    flushQueuedLiveEntries()
    if (pausedByUserRef.current) {
      const flushed = pendingLiveRef.current
      pendingLiveRef.current = { buffers: EMPTY_TIMELINE, resetLogs: false }
      setBufferedCount(0)
      pausedByUserRef.current = false
      setPausedByUser(false)
      if (flushed.resetLogs || heldCount(flushed.buffers) > 0) {
        setTimeline((prev) => addToTimeline(prev, heldEntries(flushed.buffers), flushed.resetLogs))
      }
    } else {
      pausedByUserRef.current = true
      setPausedByUser(true)
    }
  }, [flushQueuedLiveEntries])

  const loadSnapshot = useCallback((resetOnLoad = false) => {
    if (!canReadLogs) return
    snapshotAbortRef.current?.abort()
    const controller = new AbortController()
    snapshotAbortRef.current = controller
    const { signal } = controller
    setSnapshot({ kind: 'loading' })
    void apiGet('/api/v1/dashboard/logs?limit=200', {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.entries)) {
          throw new Error('서버가 로그 목록을 반환하지 않았습니다.')
        }
        return parseLogEntriesFromPayload(raw).entries
      },
    }).then((res) => {
      if (!mountedRef.current || signal.aborted || !isEpochCurrent(epoch)) return
      if (!resetOnLoad && streamObserved.current) return
      if (res.ok) {
        setSnapshot({ kind: 'ready', observedAt: Date.now() })
        enqueueLiveEntries(res.value, resetOnLoad && !streamLiveRef.current)
      } else {
        setSnapshot({ kind: 'failed', message: res.error.message })
      }
    })
  }, [epoch, canReadLogs, enqueueLiveEntries])

  useEffect(() => {
    if (!canReadLogs) {
      snapshotAbortRef.current?.abort()
      return
    }
    loadSnapshot(false)

    // Interleave Observer SSE EVT entries chronologically
    const unsubObserver = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const nowSec = Date.now() / 1000
      const dataObj = frame.data && typeof frame.data === 'object' && !Array.isArray(frame.data)
        ? (frame.data as Record<string, unknown>)
        : { raw: frame.raw }
      const evtEntry: TimelineEntry = {
        id: `evt:${frame.id ?? nowSec}:${frame.event}:${(localEventSeqRef.current += 1)}`,
        kind: 'EVT',
        seq: null,
        tsUnix: nowSec,
        level: 'INFO',
        source: 'observer_sse',
        module: frame.event,
        keeper: typeof dataObj.keeper === 'string' ? dataObj.keeper : null,
        message: typeof dataObj.summary === 'string'
          ? dataObj.summary
          : typeof dataObj.type === 'string'
            ? dataObj.type
            : frame.event,
        details: dataObj,
      }
      enqueueLiveEntries([evtEntry], false)
    })

    return () => {
      snapshotAbortRef.current?.abort()
      unsubObserver()
    }
  }, [epoch, canReadLogs, loadSnapshot, enqueueLiveEntries])

  // Single view-scoped SSE via ViewStreamSlot (auto-pauses on document.hidden!)
  // Waits for observer x-masc-sse-instance-id so zero premature HTTP 400s fire.
  useEffect(() => {
    if (!sseInstanceId) return
    const handle = acquireViewStream('infra-logs', (signal) => {
      if (!canAccessAdmin(authSession.peek())) return
      streamLiveRef.current = false
      setStreamStatus('connecting')
      const streamUrl = resolveWorkspaceUrl('/api/v1/dashboard/logs/stream?limit=200')
      const headers: Record<string, string> = {
        Accept: 'text/event-stream',
        [OBSERVER_INSTANCE_HEADER]: sseInstanceId,
      }
      void (async () => {
        try {
          const res = await fetchWithTimeout(streamUrl, {
            method: 'GET',
            credentials: 'same-origin',
            headers,
            signal,
          }, DEFAULT_GET_TIMEOUT_MS)
          const body = res.body
          if (signal.aborted || !isEpochCurrent(epoch)) {
            void body?.cancel().catch(() => {})
            return
          }
          const idleTimeoutMs = readObserverIdleTimeout(res.headers)
          if (!isSseResponse(res) || !body
            || res.headers.get(OBSERVER_INSTANCE_HEADER) !== sseInstanceId
            || idleTimeoutMs === undefined) {
            void body?.cancel().catch(() => {})
            setStreamStatus('error')
            return
          }
          let receivedInitial = false
          await readSse(body, (_event, data) => {
            if (signal.aborted || !isEpochCurrent(epoch)) return
            const sample = parseLogEntriesFromPayload(JSON.parse(data))
            if (!receivedInitial) {
              if (!sample.reset) throw new Error('The log stream did not send its initial snapshot')
              receivedInitial = true
              streamObserved.current = true
              streamLiveRef.current = true
              setStreamStatus('live')
            }
            if (sample.entries.length > 0 || sample.reset) {
              setSnapshot({ kind: 'ready', observedAt: Date.now() })
              enqueueLiveEntries(sample.entries, sample.reset)
            }
          }, { signal, idleTimeoutMs })
        } catch {
          // The previous sample stays available when the stream fails.
        } finally {
          // An aborted connection gave way to the next one, which says for itself.
          if (!signal.aborted) streamLiveRef.current = false
          if (!signal.aborted && isEpochCurrent(epoch)) setStreamStatus('error')
        }
      })()
    })

    return () => {
      handle.release()
    }
  }, [sseInstanceId, epoch, streamAttempt, enqueueLiveEntries])

  const live = sseInstanceId !== null && streamStatus === 'live'
  const connecting = sseInstanceId !== null && streamStatus === 'connecting'
  const disconnected = sseInstanceId !== null && streamStatus === 'error'
  const paused = pausedByUser || pausedByVisibility
  const snapshotError = snapshot.kind === 'failed' ? snapshot.message : null
  const sourceLabel = !canReadLogs ? '○ ADMIN ONLY'
    : pausedByUser ? `⏸ PAUSED${bufferedCount > 0 ? ` (+${bufferedCount})` : ''}`
    : pausedByVisibility ? '⏸ PAUSED (hidden)'
    : live ? '● LIVE SSE'
    : connecting ? 'CONNECTING'
    : snapshot.kind === 'ready' ? '○ SNAPSHOT'
    : snapshot.kind === 'failed' ? '○ UNAVAILABLE'
    : 'LOADING'

  const shown = useMemo(() => viewEntries(timeline, kindFilter), [timeline, kindFilter])
  const allCut = useMemo(() => (kindFilter === 'ALL' ? allViewCut(timeline) : null), [timeline, kindFilter])
  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase()
    return shown.filter((item) => {
      if (levelFilter !== 'ALL' && item.level !== levelFilter) return false
      if (q) {
        const haystack = `${item.module} ${item.keeper ?? ''} ${item.message}`.toLowerCase()
        if (!haystack.includes(q)) return false
      }
      return true
    })
  }, [shown, levelFilter, query])

  const openInspector = (entry: TimelineEntry) => {
    if (!isEpochCurrent(epoch)) return
    setSelectedEntry(entry)
    props.onInspect({
      title: `${entry.kind} · ${entry.module || entry.source}`,
      subtitle: `${formatUnixTs(entry.tsUnix)} · ${entry.level}${entry.seq !== null ? ` · #${entry.seq}` : ''}`,
      kind: 'infra_log_entry',
      data: entry,
      render: () => html`
        <div data-testid="logs-kv-inspector" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
          <div class="wka-card" style=${{ fontSize: 'var(--fs-12)' }}>
            <div style=${{ fontWeight: 600, marginBottom: 'var(--sp-1)' }}>${entry.message}</div>
            <div class="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
              source=${entry.source} · module=${entry.module || '없음'} · keeper=${entry.keeper ?? '없음'}
            </div>
          </div>
          <div class="wka-card">
            <h4 style=${{ margin: '0 0 var(--sp-1)', fontSize: 'var(--fs-12)' }}>Structured K/V Details</h4>
            <${StructuredPayloadView}
              value=${entry.details}
              defaultCollapsed=${false}
              testId="logs-kv-details-payload"
            />
          </div>
        </div>
      `,
    })
  }

  return html`
    <div class="v2-logs-surface" data-testid="infra-logs-tab">
      <header class="ov-head">
        <div>
          <span class="ov-eyebrow">6 INFRA · ACTIVITY & LOGS</span>
          <h1>통합 활동 · 로그 타임라인 (LOG + EVT)</h1>
        </div>
        <div class="v2-logs-head-actions">
          <span
            class="mono"
            data-testid="logs-stream-status"
            role="status"
            style=${{
              padding: 'var(--sp-0) var(--sp-2)',
              borderRadius: 'var(--radius-pill)',
              fontSize: 'var(--fs-11)',
              border: `1px solid ${(pausedByUser || pausedByVisibility) ? 'var(--warn-border)' : live ? 'var(--ok-border)' : 'var(--line-2)'}`,
              background: (pausedByUser || pausedByVisibility) ? 'var(--warn-soft)' : live ? 'var(--ok-soft)' : 'var(--bg-2)',
              color: (pausedByUser || pausedByVisibility) ? 'var(--warn-fg)' : live ? 'var(--ok-fg)' : 'var(--fg-2)',
            }}
          >
            ${canReadLogs && !paused && (connecting || (!live && snapshot.kind === 'loading')) && html`<${InlineSpinner} /> `}
            ${sourceLabel}
            ${canReadLogs && !paused && !live && snapshot.kind === 'ready' && html`
              · <time dateTime=${new Date(snapshot.observedAt).toISOString()} title="마지막 로그 확인">
                ${formatTimestampKo(snapshot.observedAt / 1000)}
              </time>
            `}
          </span>
          ${disconnected && !pausedByVisibility && html`
            <button
              type="button"
              class="btn-ghost"
              data-testid="logs-reconnect-btn"
              aria-label="실시간 로그 스트림 연결이 끊겼습니다. 다시 연결"
              title="실시간 로그 스트림 연결이 끊겼습니다. 클릭하여 다시 연결합니다."
              onClick=${() => {
                setStreamStatus('connecting')
                setStreamAttempt(attempt => attempt + 1)
              }}
            >
              다시 연결
            </button>
          `}
          <span class="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
            ${filtered.length} / ${shown.length}
          </span>
          ${allCut !== null && html`
            <span
              class="mono tnum"
              data-testid="logs-all-floor"
              style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}
              title=${`한쪽 버퍼가 ${TIMELINE_KIND_LIMIT.toLocaleString('ko-KR')}개로 가득 차서, ALL 은 두 종류가 모두 남아 있는 ${formatUnixTs(allCut.floor)} 부터 보여요. 그 전 ${allCut.hidden}개는 LOGS·EVENTS 에서 보세요.`}
            >
              ${formatTimeHms(allCut.floor)} 부터
            </span>
          `}
        </div>
      </header>

      ${snapshotError && html`<div class="ap-error" role="alert">로그 조회 실패: ${snapshotError}</div>`}

      ${canReadLogs && html`<${InstallationRows} epoch=${epoch} />`}

      <section class="v2-logs-panel" style=${{ overflow: 'visible' }}>
        <div
          class="v2-logs-toolbar"
          style=${{ borderTopLeftRadius: 'var(--radius-md)', borderTopRightRadius: 'var(--radius-md)' }}
        >
          <${PopoverMenu}
            triggerLabel=${html`<span>종류: <strong class="mono">${kindFilter}</strong> ▾</span>`}
            triggerTestId="logs-kind-filter"
            popoverTestId="logs-kind-menu"
            ariaLabel=${`타임라인 종류 (${kindFilter})`}
            items=${TIMELINE_VIEWS.map((k) => ({
              id: k,
              label: k,
              description: `${viewCount(timeline, k)}개`,
              active: kindFilter === k,
              testId: `logs-kind-option-${k}`,
              onSelect: () => setKindFilter(k),
            }))}
          />

          <${PopoverMenu}
            triggerLabel=${html`<span>레벨: <strong class="mono">${levelFilter}</strong> ▾</span>`}
            triggerTestId="logs-level-filter"
            popoverTestId="logs-level-menu"
            ariaLabel=${`로그 레벨 필터 (${levelFilter})`}
            items=${(['ALL', 'DEBUG', 'INFO', 'WARN', 'ERROR'] as const).map((lv) => ({
              id: lv,
              label: lv,
              active: levelFilter === lv,
              testId: `logs-level-option-${lv}`,
              onSelect: () => setLevelFilter(lv),
            }))}
          />

          <input
            type="search"
            aria-label="로그 검색"
            placeholder="모듈 / Keeper / 메시지 검색…"
            value=${query}
            onInput=${(e: Event) => setQuery((e.target as HTMLInputElement).value)}
            style=${{ flex: '1 1 180px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', fontSize: 'var(--fs-12)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
          />

          <button
            type="button"
            class="btn-ghost"
            data-testid="logs-wrap-toggle"
            aria-pressed=${wrapLines ? 'true' : 'false'}
            onClick=${() => setWrapLines((v) => !v)}
          >
            줄바꿈
          </button>

          <button
            type="button"
            class="btn-ghost tnum"
            data-testid="logs-pause-toggle"
            aria-pressed=${pausedByUser ? 'true' : 'false'}
            style=${{ minWidth: '124px', justifyContent: 'center' }}
            onClick=${toggleUserPause}
          >
            ${pausedByUser ? `▶ 재개${bufferedCount > 0 ? ` (+${bufferedCount})` : ''}` : '⏸ 일시정지'}
          </button>

          <button
            type="button"
            class="btn-ghost"
            data-testid="logs-refresh-btn"
            disabled=${!canReadLogs}
            onClick=${() => loadSnapshot(true)}
          >
            새로고침
          </button>

          <button
            type="button"
            class="btn-ghost"
            onClick=${() => {
              pendingLiveRef.current = { buffers: EMPTY_TIMELINE, resetLogs: false }
              setBufferedCount(0)
              setTimeline(EMPTY_TIMELINE)
              setSelectedEntry(null)
            }}
          >
            버퍼 비우기
          </button>
        </div>

        <div style=${{ overflowX: 'auto', minWidth: 0, borderBottomLeftRadius: 'var(--radius-md)', borderBottomRightRadius: 'var(--radius-md)' }}>
          <div class="v2-logs-table-header mono" aria-hidden="true" style=${{ minWidth: '520px' }}>
            <span>TIME</span>
            <span>KIND</span>
            <span>LEVEL</span>
            <span>MODULE</span>
            <span>MESSAGE</span>
          </div>

          <${VirtualList}
            items=${filtered}
            estimateSize=${34}
            height=${460}
            ariaLabel="통합 로그 및 이벤트 타임라인"
            getItemKey=${(item: TimelineEntry) => item.id}
            empty=${snapshotError ? null : html`
              <div style=${{ padding: 'var(--sp-4)' }} class="dtable-absent" data-testid=${!canReadLogs ? 'logs-admin-locked' : undefined}>
                ${!canReadLogs
                  ? '관리자(Admin) 권한이 필요한 활동·로그 뷰입니다.'
                  : snapshot.kind === 'loading'
                    ? '로그 불러오는 중…'
                    : EMPTY_VIEW_TEXT[kindFilter]}
              </div>`}
            renderItem=${(item: TimelineEntry) => {
              const isSel = selectedEntry?.id === item.id
              const isExpanded = wrapLines || expandedRowIds.has(item.id)
              const moduleLabel = item.module || item.keeper || 'system'
              const isLongMsg = item.message.length > 80 || item.message.includes('\n')
              return html`
                <div
                  class=${`v2-logs-row v2-logs-line mono ${isExpanded ? 'v2-logs-row--wrap' : ''}`.trim()}
                  role="button"
                  tabIndex=${0}
                  onClick=${() => {
                    if (isLongMsg) {
                      setExpandedRowIds((prev) => {
                        const next = new Set(prev)
                        if (next.has(item.id)) next.delete(item.id)
                        else next.add(item.id)
                        return next
                      })
                    }
                    openInspector(item)
                  }}
                  onKeyDown=${(e: KeyboardEvent) => {
                    if (e.isComposing || e.keyCode === 229) return
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault()
                      openInspector(item)
                    }
                  }}
                  style=${{
                    cursor: 'pointer',
                    background: isSel ? 'var(--bg-4)' : undefined,
                    height: isExpanded ? 'auto' : '34px',
                    minWidth: '520px',
                    overflow: isExpanded ? 'visible' : 'hidden',
                  }}
                >
                  <span class="tnum" title=${formatUnixTs(item.tsUnix)} style=${{ color: 'var(--fg-3)' }}>${formatTimeHms(item.tsUnix)}</span>
                  <span style=${{ color: item.kind === 'EVT' ? 'var(--brass-1)' : 'var(--fg-2)' }}>${item.kind}</span>
                  <span style=${{ color: levelColor(item.level), fontWeight: 600 }}>${item.level}</span>
                  <span
                    title=${moduleLabel}
                    style=${{ color: 'var(--fg-2)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}
                  >
                    ${moduleLabel}
                  </span>
                  <span
                    title=${item.message}
                    class=${isExpanded ? 'v2-logs-msg-wrap' : ''}
                    style=${{ color: 'var(--fg-1)', overflow: isExpanded ? 'visible' : 'hidden', textOverflow: isExpanded ? 'clip' : 'ellipsis', whiteSpace: isExpanded ? 'pre-wrap' : 'nowrap' }}
                  >
                    ${item.message}
                  </span>
                </div>
              `
            }}
          />
        </div>
      </section>
    </div>
  `
}
