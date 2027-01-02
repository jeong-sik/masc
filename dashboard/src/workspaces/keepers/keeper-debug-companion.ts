import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import './keeper-prompt-tab.css'
/**
 * On-demand Debug Companion pane (`⌘.`)
 * with 4 tabs:
 * 1. `Trace`: Turn/Tool Gantt Waterfall (`/turn-records?limit=60`), the newest 50 `keeperToolCalls`, `/raw-traces` + `/raw-trace`
 * 2. `Context`: 60-turn Context Fill and Cache Hit charts, recorded compaction epochs,
 *    request cache breakdown, prompt captures, provider input and checkpoints.
 * 3. `Memory`: Quick `Query.keeperMemoryFacts` + `Query.keeperMemoryJournal`
 * 4. `Config Diff`: Quick Keeper CAS schema dry-run diff
 */

import type { WorkspaceInspectPayload } from '../types'
import { html } from '../../lib/html'
import { Suspense, useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import type uPlot from 'uplot'
import {
  activeWorkspaceId,
  authSession,
  canManageWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { keeperPath, MEMORY_JOB_PATH } from '../../routes/paths'
import type { KeeperCausalWaterfallProps } from './keeper-causal-waterfall'
import { say } from '../models/words'
import { KeeperConfigComparison } from './keeper-config-comparison'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { actionNotice, clearFailureNotice, failedAction, type KeeperActionNotice } from './keeper-lifecycle-feedback'
import { KeeperCheckpointActions } from './checkpoint-actions'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAdminOperatorKeeper,
  isPersonKeeper,
  keeperOwnershipKey,
} from './keeper-access'
import { KeeperRuntimeTrace } from './keeper-runtime-trace'
import { KeeperAutonomyRecoveryStrip } from './keeper-runtime-lens-panel'
import { KeeperToolCallInspector, toolDurationLabel } from './keeper-tool-call-inspector'
import type { TurnRecordEntry, TurnRecordsResponse } from '../../api/dashboard-turn-records'
import type { Result } from '../../lib/result'
import { formatSharePercent } from '../../lib/format-metrics'
import { TurnCachePanel } from './turn-cache-panel'
import { preparationUsage, TURN_RECORD_ORIGIN } from './prompt-cache-reading'
import { checkedPromptRecord, checkedReading, historyCacheReader, rememberCacheCheck, type CacheChecks } from './prompt-cache-checks'
import { turnContextWindow } from '../../lib/turn-context-window'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { clearKeeperHistoryAction, resetKeeperAction } from './keeper-lifecycle-api'
import {
  fetchKeeperCheckpointsApi,
  fetchKeeperProviderInputApi,
  fetchKeeperRawTracePageApi,
  fetchKeeperRawTracesApi,
  fetchKeeperTurnRecordApi,
  fetchKeeperTurnRecordsApi,
} from './keeper-turn-evidence-api'
import { readKeeperToolCalls } from './keeper-tool-calls-read'
import { fetchKeeperPromptCaptureApi, fetchKeeperPromptCapturesApi } from './keeper-prompt-api'
import { readKeeperMemoryFacts } from './keeper-memory-facts-read'
import { readKeeperMemoryInternals } from './keeper-memory-internals-read'
import { readKeeperMemoryJournal } from './keeper-memory-journal-read'
import type {
  KeeperMemoryFactsGraphData,
  KeeperMemoryInternalsLive,
  KeeperMemoryJournalGraphData,
} from './keeper-memory-graph-data'
import type {
  CheckpointInventoryData,
  DebugCompanionTab,
  KeeperOwnership,
  KeeperToolCallsData,
  RawTraceTurnItem,
} from './types'
import { matchesCapture, providerPreparation, type PromptCapture, type PromptCaptureIndexEntry } from './prompt-capture-wire'
import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { turnChartWindow } from './turn-chart-window'
import {
  buildTurnCacheHitSeries,
  formatTurnCacheHitChipLabel,
  formatTurnCacheHitTooltip,
  turnCacheHitPillTone,
} from './turn-cache-hit'

/**
 * Why a value is not there: its read is under way, or it has failed. The reads of a tab start and end together, so
 * the tab holds one of these for all of them: once the answers are in, a value that is still not there has failed.
 */
type Unread = 'loading' | 'failed'

const UNREAD_TEXT: Readonly<Record<Unread, string>> = { loading: '불러오는 중…', failed: '불러오지 못했습니다.' }

function countText(count: number | Unread): string {
  switch (count) {
    case 'loading':
      return '…'
    case 'failed':
      return '—'
    default:
      return String(count)
  }
}

function comparableFill(a: TurnRecordEntry, b: TurnRecordEntry): boolean {
  return a.keeper === b.keeper
    && a.trace_id === b.trace_id
    && a.absolute_turn + 1 === b.absolute_turn
    && a.runtime_profile === b.runtime_profile
    && a.request_runtime_profile === b.request_runtime_profile
    && a.selected_model === b.selected_model
    && a.input_provenance === b.input_provenance
    && a.provider_context_window === b.provider_context_window
    && a.context_window === b.context_window
}

/**
 * A drop in fill is observable. Only the Memory OS record establishes compaction.
 * A turn is a point only when the inspectors read its input as a fill
 * ({@link turnContextWindow}); a turn total, an input above its window or a
 * row the reading does not count is a gap, not a point at the ceiling.
 */
export function buildContextFillSeries(records: readonly TurnRecordEntry[]): {
  readonly data: uPlot.AlignedData
  readonly fillDropTurns: readonly number[]
} {
  const xs: number[] = []
  const ys: (number | null)[] = []
  const fillDropTurns: number[] = []
  let previous: TurnRecordEntry | null = null

  for (const { x, record: r } of turnChartWindow(records)) {
    const { percent: fill, window } = turnContextWindow(r)
    // Compare in tokens. Rounding either percentage can move the 25-point boundary.
    if (previous && fill !== null && comparableFill(previous, r) && window !== null
        && previous.input_tokens != null && r.input_tokens != null
        && previous.input_tokens - r.input_tokens >= Math.ceil(window / 4)) {
      fillDropTurns.push(r.absolute_turn)
    }
    previous = fill === null ? null : r
    xs.push(x)
    ys.push(fill === null ? null : Math.round(fill))
  }

  // Gaps alone draw an empty frame; with no fill the chart shows its empty label.
  if (ys.every((y) => y === null)) return { data: [[], []], fillDropTurns }
  return { data: [xs, ys], fillDropTurns }
}

const CONTEXT_SERIES: readonly UPlotSeriesSpec[] = [
  { label: 'Context %', colorToken: '--brass-1', width: 2, fillAlpha: 0.16, unit: '%' },
]

const CACHE_HIT_SERIES: readonly UPlotSeriesSpec[] = [
  { label: 'Cache Hit %', colorToken: '--ok-fg', width: 2, fillAlpha: 0.14, unit: '%' },
]

const keeperCausalWaterfall = createPreloadableLazy<KeeperCausalWaterfallProps>(
  async () => (await import('./keeper-causal-waterfall')).KeeperCausalWaterfall,
)

export interface DebugCompanionFocusTurn {
  readonly turnRef: string | null
  readonly tab?: DebugCompanionTab
  readonly seq: number
}

export interface KeeperDebugCompanionProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly visibleKeepers?: ReadonlySet<string>
  readonly onClose: () => void
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onMutated?: () => void
  readonly onOpenKeeperTurn?: (keeper: string, turnRef: string) => void
  readonly focusTurn?: DebugCompanionFocusTurn | null
}

export function KeeperDebugCompanion(props: KeeperDebugCompanionProps) {
  const session = authSession.value
  if (isPersonKeeper(props.ownership) && !canAccessKeeperPrivateContent(props.ownership, session)) {
    return html`
      <aside className="kp-companion" aria-label="Debug Companion (⌘.)" data-testid="keeper-debug-owner-only">
        <div className="kp-companion-head">
          <strong>Debug · ${props.keeperName}</strong>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>
        <div className="kp-companion-body">
          <div className="kp-empty" role="status">
            개인 Keeper의 턴 기록·트레이스·프롬프트·메모리는 소유자 전용입니다.
          </div>
        </div>
      </aside>
    `
  }
  if (!props.ownership || props.ownership.kind === 'unknown') {
    return html`
      <aside className="kp-companion" aria-label="Debug Companion (⌘.)" data-testid="keeper-debug-ownership-unknown">
        <div className="kp-companion-head">
          <strong>Debug · ${props.keeperName}</strong>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>
        <div className="kp-companion-body">
          <div className="kp-empty" role="status">
            Keeper 소유권을 확인할 수 없어 턴 기록·트레이스·프롬프트·메모리 조회가 차단되었습니다.
          </div>
        </div>
      </aside>
    `
  }
  return html`<${KeeperDebugCompanionView} key=${sessionEpoch.value} ...${props} />`
}

function KeeperDebugCompanionView(props: KeeperDebugCompanionProps) {
  const { keeperName, ownership } = props
  const ownershipKey = keeperOwnershipKey(ownership)
  const epoch = sessionEpoch.value
  const [tab, setTab] = useState<DebugCompanionTab>(() => props.focusTurn?.tab ?? 'trace')

  const debugTabs = useManualTabs(tab)

  // Trace state
  const [turns, setTurns] = useState<TurnRecordsResponse | null>(null)
  const [turnsLoadedForKeeper, setTurnsLoadedForKeeper] = useState<string | null>(null)
  const [causalTurnsLoading, setCausalTurnsLoading] = useState(false)
  const [causalTurnsError, setCausalTurnsError] = useState<ApiError | null>(null)
  const [toolCalls, setToolCalls] = useState<KeeperToolCallsData | null>(null)
  const [rawTraces, setRawTraces] = useState<readonly RawTraceTurnItem[] | null>(null)
  const [rawTracePage, setRawTracePage] = useState<Record<string, unknown> | null>(null)
  const [traceError, setTraceError] = useState<string | null>(null)
  const [traceUnread, setTraceUnread] = useState<Unread>('loading')

  // Context state — `selectedTurnRef` holds explicit user selection only (`null` follows latest).
  const [promptIndex, setPromptIndex] = useState<readonly PromptCaptureIndexEntry[] | null>(null)
  const [cacheChecks, setCacheChecks] = useState<CacheChecks>(() => new Map())
  const [selectedTurnRef, setSelectedTurnRef] = useState<string | null>(() => props.focusTurn?.turnRef?.trim() || null)
  const [exactTurn, setExactTurn] = useState<{
    readonly keeperName: string
    readonly turnRef: string
    readonly epoch: number
    readonly result: Result<TurnRecordEntry, ApiError>
  } | null>(null)
  const [lastPrompt, setLastPrompt] = useState<{ readonly turnRef: string; readonly result: Result<PromptCapture, ApiError> } | null>(null)
  const [providerInput, setProviderInput] = useState<{ readonly turnRef: string; readonly value: ProviderInputSnapshot } | null>(null)
  const [checkpoints, setCheckpoints] = useState<CheckpointInventoryData | null>(null)
  const [compaction, setCompaction] = useState<KeeperMemoryInternalsLive['compaction'] | null>(null)
  const [contextStatus, setContextStatus] = useState<KeeperActionNotice | null>(null)
  const contextAction = useRef(0)
  const [contextError, setContextError] = useState<string | null>(null)
  const [contextUnread, setContextUnread] = useState<Unread>('loading')

  // Memory quick state
  const [memFacts, setMemFacts] = useState<KeeperMemoryFactsGraphData | null>(null)
  const [memJournal, setMemJournal] = useState<KeeperMemoryJournalGraphData | null>(null)
  const [memError, setMemError] = useState<string | null>(null)

  const bodyRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (bodyRef.current) bodyRef.current.scrollTop = 0
  }, [tab, keeperName])

  const traceSeqRef = useRef(0)
  const causalTurnsSeqRef = useRef(0)
  const loadedTurnsKeeperRef = useRef<string | null>(null)
  const rawTraceSeqRef = useRef(0)
  const rawTraceAbortRef = useRef<AbortController | null>(null)
  const contextSeqRef = useRef(0)
  const exactTurnSeqRef = useRef(0)
  const turnArtifactSeqRef = useRef(0)
  const memorySeqRef = useRef(0)
  const mountedRef = useRef(true)
  const tabRef = useRef<DebugCompanionTab>(tab)
  const activeKeeperRef = useRef(keeperName)
  const selectedTurnRefRef = useRef(selectedTurnRef)
  tabRef.current = tab
  activeKeeperRef.current = keeperName
  selectedTurnRefRef.current = selectedTurnRef

  const cancelRawTrace = useCallback(() => {
    rawTraceSeqRef.current += 1
    rawTraceAbortRef.current?.abort()
    rawTraceAbortRef.current = null
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      cancelRawTrace()
    }
  }, [cancelRawTrace])

  const prevKeeperRef = useRef(keeperName)
  useEffect(() => {
    if (prevKeeperRef.current === keeperName) return
    prevKeeperRef.current = keeperName
    contextAction.current += 1
    traceSeqRef.current += 1
    causalTurnsSeqRef.current += 1
    loadedTurnsKeeperRef.current = null
    cancelRawTrace()
    contextSeqRef.current += 1
    turnArtifactSeqRef.current += 1
    memorySeqRef.current += 1
    selectedTurnRefRef.current = null
    setTurns(null)
    setTurnsLoadedForKeeper(null)
    setCausalTurnsLoading(false)
    setCausalTurnsError(null)
    setToolCalls(null)
    setRawTraces(null)
    setRawTracePage(null)
    setTraceError(null)
    setPromptIndex(null)
    setCacheChecks(new Map())
    setSelectedTurnRef(null)
    setExactTurn(null)
    setLastPrompt(null)
    setProviderInput(null)
    setCheckpoints(null)
    setCompaction(null)
    setContextStatus(null)
    setContextError(null)
    setMemFacts(null)
    setMemJournal(null)
    setMemError(null)
  }, [keeperName, cancelRawTrace])

  const session = authSession.value
  const canReadTurns = canAccessKeeperChat(ownership, session)
  const canAdminDebug = canAccessKeeperPrivateContent(ownership, session)
  const adminLocked = !canAdminOperatorKeeper(ownership, session)
  const canTokenReadDebug = canReadTurns

  const loadTrace = useCallback(async () => {
    const cur = authSession.peek()
    const allowTurnRead = canAccessKeeperChat(ownership, cur)
    const allowAdmin = canAccessKeeperPrivateContent(ownership, cur)
    if (!allowTurnRead && !allowAdmin) return
    const seq = ++traceSeqRef.current
    const startEpoch = currentSessionEpoch()
    setTraceError(null)
    setTraceUnread('loading')
    const trPromise = allowTurnRead ? fetchKeeperTurnRecordsApi(keeperName, 60) : Promise.resolve(null)
    const tcPromise = allowAdmin ? readKeeperToolCalls(keeperName, 50) : Promise.resolve(null)
    const rtPromise = allowAdmin ? fetchKeeperRawTracesApi(keeperName, 12) : Promise.resolve(null)
    const [tr, tc, rt] = await Promise.all([trPromise, tcPromise, rtPromise])
    if (!mountedRef.current || seq !== traceSeqRef.current || activeKeeperRef.current !== keeperName || !isEpochCurrent(startEpoch)) return
    setTraceUnread('failed')
    const errs: string[] = []
    if (allowTurnRead && tr && canAccessKeeperChat(ownership, authSession.peek())) {
      if (tr.ok) {
        loadedTurnsKeeperRef.current = keeperName
        setTurnsLoadedForKeeper(keeperName)
        setCausalTurnsLoading(false)
        setCausalTurnsError(null)
        setTurns(tr.value)
      } else {
        loadedTurnsKeeperRef.current = null
        setTurnsLoadedForKeeper(null)
        setCausalTurnsLoading(false)
        setCausalTurnsError(tr.error)
        setTurns(null)
        errs.push(`턴 기록: ${tr.error.message}`)
      }
    }
    if (allowAdmin && canAccessKeeperPrivateContent(ownership, authSession.peek())) {
      if (tc) {
        setToolCalls(tc.ok ? tc.value : null)
        if (!tc.ok) errs.push(`도구 호출: ${tc.error.message}`)
      }
      if (rt) {
        setRawTraces(rt.ok ? rt.value : null)
        if (!rt.ok) errs.push(`원시 추적: ${rt.error.message}`)
      }
    }
    if (errs.length > 0) setTraceError(errs.join(' · '))
  }, [keeperName, ownershipKey])

  const loadTurnArtifacts = useCallback(async (
    targetTurnRef: string, entry: PromptCaptureIndexEntry | undefined, artifactSeq: number, startEpoch: number,
  ) => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    // A retry can reuse the turn reference and even its timestamp.
    setLastPrompt(null)
    setProviderInput(null)
    const [capRes, piRes] = await Promise.all([
      entry ? fetchKeeperPromptCaptureApi(keeperName, targetTurnRef) : Promise.resolve(null),
      fetchKeeperProviderInputApi(keeperName, targetTurnRef),
    ])
    if (
      !mountedRef.current
      || artifactSeq !== turnArtifactSeqRef.current
      || activeKeeperRef.current !== keeperName
      || !isEpochCurrent(startEpoch)
      || !canAccessKeeperPrivateContent(ownership, authSession.peek())
    ) return
    const errs: string[] = []
    if (entry && capRes?.ok) setCacheChecks(old => rememberCacheCheck(old, entry, capRes.value))
    setLastPrompt(capRes && { turnRef: targetTurnRef, result: capRes })
    if (capRes?.ok === false && capRes.error.kind !== 'not_found') errs.push(`프롬프트 캡처: ${capRes.error.message}`)
    if (piRes.ok) {
      setProviderInput({ turnRef: targetTurnRef, value: piRes.value })
    } else if (piRes.error.kind === 'not_found') {
      setProviderInput(null)
    } else {
      setProviderInput(null)
      errs.push(`제공자 입력: ${piRes.error.message}`)
    }
    if (errs.length > 0) setContextError((prev) => (prev ? `${prev} · ${errs.join(' · ')}` : errs.join(' · ')))
  }, [keeperName, ownershipKey])

  const loadExactTurn = useCallback(async (turnRef: string) => {
    if (!canAccessKeeperChat(ownership, authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    // Automatic capture selection must keep following the newest capture.
    // A manual choice during the lookup supersedes it.
    const selection = selectedTurnRefRef.current
    const seq = ++exactTurnSeqRef.current
    setExactTurn(null)
    const result = await fetchKeeperTurnRecordApi(keeperName, turnRef)
    if (!mountedRef.current || seq !== exactTurnSeqRef.current || activeKeeperRef.current !== keeperName
      || selectedTurnRefRef.current !== selection || !isEpochCurrent(startEpoch)
      || !canAccessKeeperChat(ownership, authSession.peek())) return
    setExactTurn({ keeperName, turnRef, epoch: startEpoch, result })
  }, [keeperName, ownershipKey])

  const loadContext = useCallback(async () => {
    const cur = authSession.peek()
    const allowTurnRead = canAccessKeeperChat(ownership, cur)
    const allowAdmin = canAccessKeeperPrivateContent(ownership, cur)
    if (!allowTurnRead && !allowAdmin) return
    const seq = ++contextSeqRef.current
    const startEpoch = currentSessionEpoch()
    setContextError(null)
    setContextUnread('loading')
    const trPromise = allowTurnRead ? fetchKeeperTurnRecordsApi(keeperName, 60) : Promise.resolve(null)
    const idxPromise = allowAdmin ? fetchKeeperPromptCapturesApi(keeperName, 60) : Promise.resolve(null)
    const cpPromise = allowAdmin ? fetchKeeperCheckpointsApi(keeperName) : Promise.resolve(null)
    const osPromise = allowTurnRead ? readKeeperMemoryInternals(keeperName, {}) : Promise.resolve(null)
    const [tr, idx, cp, os] = await Promise.all([trPromise, idxPromise, cpPromise, osPromise])
    if (!mountedRef.current || seq !== contextSeqRef.current || activeKeeperRef.current !== keeperName || !isEpochCurrent(startEpoch)) return
    setContextUnread('failed')
    const errs: string[] = []
    let latestRecordRef: string | null = null
    if (allowTurnRead && tr && canAccessKeeperChat(ownership, authSession.peek())) {
      if (tr.ok) {
        loadedTurnsKeeperRef.current = keeperName
        setTurnsLoadedForKeeper(keeperName)
        setCausalTurnsLoading(false)
        setCausalTurnsError(null)
        setTurns(tr.value)
        latestRecordRef = tr.value.entries[0]?.record.turn_ref ?? null
      } else {
        loadedTurnsKeeperRef.current = null
        setTurnsLoadedForKeeper(null)
        setCausalTurnsLoading(false)
        setCausalTurnsError(tr.error)
        setTurns(null)
        errs.push(`턴 기록: ${tr.error.message}`)
      }
    }
    let capturedEntries: readonly PromptCaptureIndexEntry[] = []
    if (allowAdmin && idx && canAccessKeeperPrivateContent(ownership, authSession.peek())) {
      if (idx.ok) {
        capturedEntries = idx.value.entries
        setPromptIndex(capturedEntries)
      } else {
        setPromptIndex(null)
        errs.push(`프롬프트 히스토리: ${idx.error.message}`)
      }
    }
    if (allowAdmin && cp && canAccessKeeperPrivateContent(ownership, authSession.peek())) {
      setCheckpoints(cp.ok ? cp.value : null)
      if (!cp.ok) errs.push(`체크포인트: ${cp.error.message}`)
    }
    if (allowTurnRead && os && canAccessKeeperChat(ownership, authSession.peek())) {
      setCompaction(os.ok ? os.value.compaction : null)
      if (!os.ok) errs.push(`Memory OS: ${os.error.message}`)
    }
    if (errs.length > 0) setContextError(errs.join(' · '))

    // Captures and records have independent retention windows. The cache card
    // and the two input panes must resolve the same turn, including on first open.
    const targetTurnRef = selectedTurnRefRef.current ?? capturedEntries[0]?.turn_ref ?? latestRecordRef
    if (targetTurnRef !== null && allowTurnRead
      && !(tr?.ok && tr.value.entries.some(({ record }) => record.turn_ref === targetTurnRef))) {
      void loadExactTurn(targetTurnRef)
    }
    if (allowAdmin && canAccessKeeperPrivateContent(ownership, authSession.peek())) {
      const artifactSeq = ++turnArtifactSeqRef.current
      if (targetTurnRef !== null) {
        const entry = capturedEntries.find(e => e.turn_ref === targetTurnRef)
        await loadTurnArtifacts(targetTurnRef, entry, artifactSeq, startEpoch)
      } else {
        setLastPrompt(null)
        setProviderInput(null)
      }
    } else {
      turnArtifactSeqRef.current += 1
      setLastPrompt(null)
      setProviderInput(null)
    }
  }, [keeperName, ownershipKey, loadExactTurn, loadTurnArtifacts])

  const handleSelectTurn = useCallback((turnRef: string) => {
    selectedTurnRefRef.current = turnRef
    setSelectedTurnRef(turnRef)
    setContextError(null)
    setLastPrompt(null)
    setProviderInput(null)
    const artifactSeq = ++turnArtifactSeqRef.current
    const startEpoch = currentSessionEpoch()
    const entry = promptIndex?.find(e => e.turn_ref === turnRef)
    void loadTurnArtifacts(turnRef, entry, artifactSeq, startEpoch)
    if (tab === 'context' && !turns?.entries.some(({ record }) => record.turn_ref === turnRef)) {
      void loadExactTurn(turnRef)
    }
  }, [loadExactTurn, loadTurnArtifacts, promptIndex, tab, turns])

  const handleSelectCausalTurn = useCallback((turnRef: string) => {
    const trimmed = turnRef.trim()
    if (!trimmed) return
    selectedTurnRefRef.current = trimmed
    setSelectedTurnRef(trimmed)
  }, [])

  const loadCausalTurnList = useCallback(async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperChat(ownership, cur)) return
    const seq = ++causalTurnsSeqRef.current
    const startEpoch = currentSessionEpoch()
    setCausalTurnsError(null)
    setCausalTurnsLoading(true)
    const tr = await fetchKeeperTurnRecordsApi(keeperName, 60)
    if (
      !mountedRef.current
      || seq !== causalTurnsSeqRef.current
      || activeKeeperRef.current !== keeperName
      || !isEpochCurrent(startEpoch)
      || !canAccessKeeperChat(ownership, authSession.peek())
    ) return
    setCausalTurnsLoading(false)
    if (tr.ok) {
      loadedTurnsKeeperRef.current = keeperName
      setTurnsLoadedForKeeper(keeperName)
      setCausalTurnsError(null)
      setTurns(tr.value)
    } else {
      loadedTurnsKeeperRef.current = null
      setTurnsLoadedForKeeper(null)
      setCausalTurnsError(tr.error)
    }
  }, [keeperName, ownershipKey])

  const appliedFocusSeqRef = useRef(props.focusTurn?.seq ?? 0)
  useEffect(() => {
    const req = props.focusTurn
    if (!req || req.seq === appliedFocusSeqRef.current) return
    appliedFocusSeqRef.current = req.seq
    const targetTab = req.tab ?? 'context'
    const nextRef = req.turnRef?.trim() || null
    if (nextRef !== null) {
      selectedTurnRefRef.current = nextRef
      setSelectedTurnRef(nextRef)
    }
    if (tab === targetTab) {
      if (targetTab === 'context' && nextRef !== null) {
        const hasTurnRecord = turns?.entries.some((e) => e.record.turn_ref === nextRef) ?? false
        const needsContextReload = !hasTurnRecord || (canAdminDebug && !promptIndex?.length)
        if (needsContextReload) {
          if (canTokenReadDebug || canAdminDebug) void loadContext()
        } else if (canAdminDebug) {
          handleSelectTurn(nextRef)
        }
      }
    } else {
      tabRef.current = targetTab
      if (targetTab !== 'trace') cancelRawTrace()
      setTab(targetTab)
    }
  }, [props.focusTurn, tab, turns, promptIndex?.length, canTokenReadDebug, canAdminDebug, loadContext, handleSelectTurn, cancelRawTrace])

  const loadMemory = useCallback(async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    const seq = ++memorySeqRef.current
    const startEpoch = currentSessionEpoch()
    setMemError(null)
    const [mf, mj] = await Promise.all([
      readKeeperMemoryFacts(keeperName, {}),
      readKeeperMemoryJournal(keeperName, 20, {}),
    ])
    if (!mountedRef.current || seq !== memorySeqRef.current || activeKeeperRef.current !== keeperName || !isEpochCurrent(startEpoch) || !canAccessKeeperPrivateContent(ownership, authSession.peek())) return
    const errs: string[] = []
    if (mf.ok) setMemFacts(mf.value)
    else errs.push(`Memory Facts: ${mf.error.message}`)
    if (mj.ok) setMemJournal(mj.value)
    else errs.push(`Memory Journal: ${mj.error.message}`)
    if (errs.length > 0) setMemError(errs.join(' · '))
  }, [keeperName, ownershipKey])

  useEffect(() => {
    if (!canTokenReadDebug && !canAdminDebug) {
      selectedTurnRefRef.current = null
      setSelectedTurnRef(null)
    }
    if (!canTokenReadDebug) {
      traceSeqRef.current += 1
      causalTurnsSeqRef.current += 1
      loadedTurnsKeeperRef.current = null
      contextSeqRef.current += 1
      setTurns(null)
      setTurnsLoadedForKeeper(null)
      setCausalTurnsLoading(false)
      setCausalTurnsError(null)
      setExactTurn(null)
      setCompaction(null)
    }
    if (!canAdminDebug) {
      traceSeqRef.current += 1
      cancelRawTrace()
      contextSeqRef.current += 1
      turnArtifactSeqRef.current += 1
      memorySeqRef.current += 1
      setToolCalls(null)
      setRawTraces(null)
      setRawTracePage(null)
      setPromptIndex(null)
      setCacheChecks(new Map())
      setLastPrompt(null)
      setProviderInput(null)
      setCheckpoints(null)
      setMemFacts(null)
      setMemJournal(null)
      setMemError(null)
    }
    if (tab !== 'trace') {
      traceSeqRef.current += 1
      cancelRawTrace()
    }
    if (tab !== 'context') contextSeqRef.current += 1
    if (tab !== 'causal') {
      causalTurnsSeqRef.current += 1
      setCausalTurnsLoading(false)
    }
    if (!canTokenReadDebug && !canAdminDebug) return
    if (tab === 'trace' && (canTokenReadDebug || canAdminDebug)) void loadTrace()
    else if (tab === 'context' && (canTokenReadDebug || canAdminDebug)) void loadContext()
    else if (tab === 'causal' && canTokenReadDebug && loadedTurnsKeeperRef.current !== keeperName) void loadCausalTurnList()
    else if (tab === 'memory' && canAdminDebug) void loadMemory()
  }, [tab, keeperName, canTokenReadDebug, canAdminDebug, loadTrace, loadContext, loadCausalTurnList, loadMemory, cancelRawTrace])

  const turnRecords = useMemo(
    () => (turns ? turns.entries.map((e) => e.record) : []),
    [turns],
  )

  const maxLatencyMs = useMemo(
    () => Math.max(100, ...turnRecords.map((r) => r.request_latency_ms ?? 0)),
    [turnRecords],
  )

  const ctxChart = useMemo(() => buildContextFillSeries(turnRecords), [turnRecords])
  const readCacheHit = useMemo(
    () => historyCacheReader(turnRecords, promptIndex, cacheChecks),
    [turnRecords, promptIndex, cacheChecks],
  )
  const cacheHitChart = useMemo(() => buildTurnCacheHitSeries(turnRecords, readCacheHit), [turnRecords, readCacheHit])
  const effectiveTurnRef = selectedTurnRef ?? promptIndex?.[0]?.turn_ref ?? turnRecords[0]?.turn_ref ?? null
  const exactResult = exactTurn?.keeperName === keeperName && exactTurn.epoch === epoch
    && exactTurn.turnRef === effectiveTurnRef ? exactTurn.result : null
  const exactError = exactResult?.ok === false ? exactResult.error : null
  const exactStatus = exactError === null
    ? '선택한 턴 기록을 불러오는 중…'
    : exactError.kind === 'not_found' ? '선택한 턴 기록이 없습니다.' : '선택한 턴 기록을 불러오지 못했습니다.'
  const retainedTurn = exactResult?.ok ? exactResult.value : null
  const selectableTurns = useMemo(() => {
    const map = new Map<string, { readonly turnRef: string; readonly absoluteTurn: number; readonly ts: number; readonly hasCapture: boolean }>()
    for (const e of promptIndex ?? []) {
      map.set(e.turn_ref, { turnRef: e.turn_ref, absoluteTurn: e.absolute_turn, ts: e.captured_at, hasCapture: true })
    }
    for (const r of retainedTurn ? [...turnRecords, retainedTurn] : turnRecords) {
      if (!map.has(r.turn_ref)) {
        map.set(r.turn_ref, { turnRef: r.turn_ref, absoluteTurn: r.absolute_turn, ts: r.ts, hasCapture: false })
      }
    }
    return [...map.values()].sort((a, b) => (b.ts !== a.ts ? b.ts - a.ts : b.absoluteTurn - a.absoluteTurn))
  }, [promptIndex, turnRecords, retainedTurn])
  const showSelectedTurnPlaceholder = selectedTurnRef !== null
    && !selectableTurns.some(({ turnRef }) => turnRef === selectedTurnRef)
  const promptResult = lastPrompt?.turnRef === effectiveTurnRef ? lastPrompt.result : null
  const selectedIndex = canAdminDebug ? promptIndex?.find(e => e.turn_ref === effectiveTurnRef) : undefined
  const recent = turns?.entries.filter(({ record }) => record.turn_ref === effectiveTurnRef) ?? []
  const selection = checkedPromptRecord(
    selectedIndex,
    recent.length || !retainedTurn ? recent : [{ record: retainedTurn, diff_vs_prev: null }],
    cacheChecks,
  )
  const selectedTurnRecord = selection.row?.record ?? null
  const detail = selectedIndex && promptResult?.ok ? promptResult.value : null
  const changed = selectedIndex && detail && !matchesCapture(selectedIndex, detail)
  const visiblePrompt = changed ? null : detail
  // Keep a mismatched body distinct from a body that hasn't arrived.
  // Using just the index here would restore the stale turn's numbers.
  const selectedCache = checkedReading(selectedIndex, detail, effectiveTurnRef, cacheChecks)
  const unmatched = selectedCache?.state === 'capture_unmatched'
  const selectedUsage = preparationUsage(selectedTurnRecord, selection.link, selectedCache)
  // Until the index is read nobody knows which turns have a capture, and an older index does not know a newer turn.
  const indexUnread = promptIndex === null || contextUnread === 'loading' ? contextUnread : null
  // The capture of the chosen turn is read after the index.
  const captureUnread = promptResult === null ? 'loading'
    : promptResult.ok || promptResult.error.kind === 'not_found' ? null : 'failed'
  const promptUnread: Unread | null = indexUnread
    ?? (promptIndex?.some((e) => e.turn_ref === effectiveTurnRef) ? captureUnread : null)
  const provider = canAdminDebug && providerInput !== null && providerInput.turnRef === effectiveTurnRef
    ? providerInput.value : null
  const providerLink = provider && providerPreparation(selectedIndex, provider)
  const visibleProviderInput = !unmatched && (providerLink === 'exact' || providerLink === 'turn')
    ? provider : null

  const handleOpenRawTrace = async (file: string) => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur) || tabRef.current !== 'trace') return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    cancelRawTrace()
    const seq = rawTraceSeqRef.current
    const controller = new AbortController()
    rawTraceAbortRef.current = controller
    setTraceError(null)
    const res = await fetchKeeperRawTracePageApi(targetKeeper, file, 30, controller.signal)
    if (
      !mountedRef.current
      || controller.signal.aborted
      || seq !== rawTraceSeqRef.current
      || tabRef.current !== 'trace'
      || activeKeeperRef.current !== targetKeeper
      || !isEpochCurrent(startEpoch)
      || !canAccessKeeperPrivateContent(ownership, authSession.peek())
    ) return
    if (rawTraceAbortRef.current === controller) {
      rawTraceAbortRef.current = null
    }
    if (!res.ok) {
      if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
        setTraceError(`Raw Trace 읽기 실패 (${file}): ${res.error.message}`)
      }
      return
    }
    setRawTracePage(res.value)
    props.onInspect({
      title: `Raw Trace · ${file}`,
      subtitle: targetKeeper,
      kind: 'raw_trace',
      data: res.value,
    })
  }

  const changeContext = async (action: 'clear' | 'reset') => {
    if (!canAccessKeeperPrivateContent(ownership, authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const seq = ++contextAction.current
    const current = () => mountedRef.current && seq === contextAction.current
      && activeKeeperRef.current === keeperName && isEpochCurrent(startEpoch)
    const clear = action === 'clear'
    const label = clear ? 'Clear Context' : 'Reset Keeper'
    setContextStatus({ tone: 'info', text: clear ? '대화 컨텍스트 초기화 중…' : 'Keeper 리셋 중…' })
    const result = await (clear
        ? clearKeeperHistoryAction(keeperName, 'operator_debug_companion_clear')
        : resetKeeperAction(keeperName)).catch(() => undefined)
    if (!current()) return
    if (result?.ok && (result.value.kind === 'applied' || result.value.kind === 'unreadable_checkpoint_removed')) {
      setContextStatus(result.value.kind === 'applied'
        ? { tone: 'success', text: clear ? '컨텍스트가 초기화되었습니다.' : 'Keeper 리셋이 완료되었습니다.' }
        : actionNotice(label, result.value))
      selectedTurnRefRef.current = null
      setSelectedTurnRef(null)
    } else {
      const error = result?.ok === false ? result.error : undefined
      const notice = clear ? clearFailureNotice(label, keeperName, error) : failedAction(label, error)
      setContextStatus(notice)
      if (notice.tone === 'bad') return
    }
    void loadContext()
    props.onMutated?.()
  }

  const memUnread: Unread = memError ? 'failed' : 'loading'
  const currentCheckpoint = checkpoints?.current
    ? `${checkpoints.current.message_count} msgs (${checkpoints.current.snapshot_id.slice(0, 12)})`
    : checkpoints
      ? `${checkpoints.current_status}${checkpoints.current_error ? ` (${checkpoints.current_error})` : ''}`
      : countText(contextUnread)
  const handleSelectCompanionTab = useCallback((nextTab: DebugCompanionTab) => {
    tabRef.current = nextTab
    if (nextTab !== 'trace') cancelRawTrace()
    setTab(nextTab)
  }, [cancelRawTrace])

  const tracePane = canTokenReadDebug && selectedTurnRecord?.keeper === keeperName
    && selectedTurnRecord.turn_ref === effectiveTurnRef
    ? html`<${KeeperRuntimeTrace}
        key=${JSON.stringify([ownershipKey, tab])}
        keeper=${keeperName} trace=${selectedTurnRecord.trace_id} turn=${selectedTurnRecord.absolute_turn} epoch=${epoch}
        onInspect=${props.onInspect}
        onSelectTab=${handleSelectCompanionTab}
      />` : null

  return html`
    <aside className="kp-companion" aria-label="디버그 패널 (⌘.)" data-companion-tab=${tab}>
      <div className="kp-companion-head">
        <span className="kp-roster-name">디버그 패널 (⌘.)</span>
        <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
      </div>

      <div className="kp-companion-tabs" ...${debugTabs.list} aria-label="디버그 탭">
        ${([
          ['trace', '실행 추적'],
          ['context', '컨텍스트'],
          ['causal', '인과 흐름'],
          ['memory', '기억'],
          ['config-diff', '설정 비교'],
        ] as const).map(([id, label]) => html`
          <button
            key=${id}
            type="button"
            ...${debugTabs.tab(id)}
            className="kp-companion-tab"
            onPointerEnter=${id === 'causal' ? () => { void keeperCausalWaterfall.preload().catch(() => {}) } : undefined}
            onClick=${() => {
              tabRef.current = id
              if (id !== 'trace') cancelRawTrace()
              setTab(id)
            }}
          >
            ${label}
          </button>
        `)}
      </div>

      <div ref=${bodyRef} className="kp-companion-body" ...${debugTabs.panel}>
        ${tab === 'trace' && html`
          ${traceError && html`<div className="ap-error" role="alert">${traceError}</div>`}

          <${KeeperAutonomyRecoveryStrip} keeperName=${keeperName} canReadTurns=${canReadTurns} />

          <div className="kp-card">
            <div className="kp-card-head">
              <h3>턴 지연 타임라인${canTokenReadDebug ? ` (${countText(turns?.entries.length ?? traceUnread)})` : ''}</h3>
              ${canTokenReadDebug || canAdminDebug
                ? html`<${RefreshButton} onRefresh=${loadTrace} />`
                : html`<button type="button" className="btn-ghost" disabled>새로고침</button>`}
            </div>
            ${!canTokenReadDebug
              ? html`<div className="kp-empty" data-testid="companion-turn-records-locked" role="status">턴 기록 조회는 작업 공간 구성원 로그인 세션 전용입니다.</div>`
              : turnRecords.length === 0
                ? html`<div className="kp-empty">${turns ? '턴 기록 없음' : UNREAD_TEXT[traceUnread]}</div>`
                : turnRecords.slice(0, 14).map((r) => {
                  const totalPct = Math.max(2, Math.min(100, Math.round(((r.request_latency_ms ?? 0) / maxLatencyMs) * 100)))
                  const ttfrcPct = Math.max(1, Math.min(totalPct, Math.round(((r.ttfrc_ms ?? 0) / maxLatencyMs) * 100)))
                  const isTurnSelected = effectiveTurnRef === r.turn_ref
                  const rowCacheHit = readCacheHit(r)
                  return html`
                    <button
                      key=${r.turn_ref || r.absolute_turn}
                      type="button"
                      aria-pressed=${isTurnSelected ? 'true' : 'false'}
                      className=${`kp-kv-box kpt-companion-turn-btn ${isTurnSelected ? 'is-selected' : ''}`}
                      onClick=${() => {
                        handleSelectTurn(r.turn_ref)
                        setTab('context')
                      }}
                    >
                      <div className="kp-card-head">
                        <span className="kp-roster-name">#${r.absolute_turn} · ${r.turn_kind}</span>
                        <div className="kp-pill-row">
                          ${rowCacheHit && html`
                            <span
                              className="kp-pill"
                              data-testid="companion-turn-cache-hit"
                              data-tone=${turnCacheHitPillTone(rowCacheHit.hitPct)}
                              title=${formatTurnCacheHitTooltip(rowCacheHit)}
                            >
                              ${formatTurnCacheHitChipLabel(rowCacheHit)}
                            </span>
                          `}
                          <span className="kp-roster-sub tnum">
                            ${r.request_latency_ms != null ? `${Math.round(r.request_latency_ms)}ms` : '없음'}
                          </span>
                        </div>
                      </div>
                      <svg className="kp-svg-bar" viewBox="0 0 100 10" preserveAspectRatio="none" aria-label="턴 지연 바">
                        <rect x="0" y="0" width="100" height="10" className="kp-seg-bg" />
                        <rect x="0" y="1" width=${totalPct} height="8" className="kp-gantt-total" />
                        <rect x="0" y="1" width=${ttfrcPct} height="8" className="kp-gantt-ttfrc" />
                      </svg>
                    </button>
                  `
                })}
          </div>

          ${tracePane}

          <div className="kp-card">
            <div className="kp-card-head">
              <h3>최근 도구 호출${canAdminDebug ? ` (${countText(toolCalls?.count ?? traceUnread)})` : ''}</h3>
            </div>
            ${!canAdminDebug
              ? html`<div className="kp-empty" data-testid="companion-tool-calls-admin-locked" role="status">도구 호출 상세 내역은 관리자 전용입니다.</div>`
              : !toolCalls || toolCalls.entries.length === 0
                ? html`<div className="kp-empty">${toolCalls ? '도구 호출 없음' : UNREAD_TEXT[traceUnread]}</div>`
                : toolCalls.entries.slice(0, 15).map((tc, idx) => html`
                    <button
                      key=${tc.execution_id ?? idx}
                      type="button"
                      className="kp-kv-box"
                      onClick=${() => props.onInspect({
                        title: `Tool Call · ${tc.tool}`,
                        subtitle: `${keeperName} · ${toolDurationLabel(tc.duration_ms)}`,
                        kind: 'tool_call',
                        data: tc,
                        render: () => html`
                          <${KeeperToolCallInspector}
                            key=${`${keeperName}:${tc.execution_id ?? `${tc.ts}-${tc.tool}`}`}
                            keeperName=${keeperName}
                            ownership=${ownership}
                            entry=${tc}
                          />
                        `,
                      })}
                    >
                      <div className="kp-card-head">
                        <span className="kp-roster-name">${tc.tool}</span>
                        <span className="kp-pill" data-tone=${recordedToolOutcomeTone(tc.outcome)}>
                          ${toolDurationLabel(tc.duration_ms)}
                        </span>
                      </div>
                      <span className="kp-roster-sub">${tc.outcome}</span>
                    </button>
                  `)}
          </div>

          <div className="kp-card">
            <div className="kp-card-head">
              <h3>원시 트레이스${canAdminDebug ? ` (${countText(rawTraces?.length ?? traceUnread)})` : ''}</h3>
            </div>
            ${!canAdminDebug
              ? html`<div className="kp-empty" data-testid="companion-raw-traces-admin-locked" role="status">Raw Trace 조회는 관리자 전용입니다.</div>`
              : !rawTraces || rawTraces.length === 0
                ? html`<div className="kp-empty">${rawTraces ? 'Raw trace 파일 없음' : UNREAD_TEXT[traceUnread]}</div>`
                : rawTraces.slice(0, 8).map((rt) => html`
                    <button
                      key=${rt.file}
                      type="button"
                      className="btn-ghost"
                      onClick=${() => void handleOpenRawTrace(rt.file)}
                    >
                      ${rt.file} (${rt.records ?? '?'} rec · ${Math.round(rt.bytes / 1024)}KB)
                    </button>
                  `)}
            ${canAdminDebug && rawTracePage && html`
              <div className="kp-roster-sub">최근 로드: ${String(rawTracePage.file ?? '')}</div>
            `}
          </div>
        `}

        ${tab === 'context' && html`
          ${tracePane}
          ${contextError && html`<div className="ap-error" role="alert">${contextError}</div>`}
          ${!canTokenReadDebug
            ? html`
                <div className="kp-card">
                  <div className="kp-card-head">
                    <h3>최근 60턴 컨텍스트 · 프롬프트 캐시</h3>
                  </div>
                  <div className="kp-empty" data-testid="companion-context-locked" role="status">
                    컨텍스트 채움 추이와 프롬프트 캐시 조회는 작업 공간 구성원 로그인 세션 전용입니다.
                  </div>
                </div>
              `
            : html`
                <${UPlotChart}
                  id=${`kp-ctx-${keeperName}`}
                  title="최근 60턴 컨텍스트 점유율 (%)"
                  subtitle=${html`
                    <span className="kp-pill" data-tone="brass">
                      ${!compaction || compaction.read_error !== null
                        ? '압축 기록 미확인'
                        : compaction.present ? `저장된 압축 기록 ${compaction.epoch_count}건` : '저장된 압축 기록 없음'}
                    </span>
                  `}
                  data=${ctxChart.data}
                  series=${CONTEXT_SERIES}
                  height=${140}
                  syncCrosshair=${false}
                  emptyLabel=${turns ? '턴 컨텍스트 데이터 없음' : UNREAD_TEXT[contextUnread]}
                />

                ${ctxChart.fillDropTurns.length > 0 && html`
                  <div className="kp-pill-row">
                    <span className="kp-pill" data-tone="info">
                      점유율 25%p 이상 하락 · ${ctxChart.fillDropTurns.map((t) => `#${t}`).join(', ')}
                    </span>
                  </div>
                `}

                <${UPlotChart}
                  id=${`kp-cache-hit-${keeperName}`}
                  title="최근 60턴 캐시 적중률 (%)"
                  subtitle=${html`
                    ${cacheHitChart.averages.length
                      ? cacheHitChart.averages.map(({ scope, avgHitPct, sampleCount }) => html`
                          <span key=${scope} className="kp-pill" data-tone=${avgHitPct === null ? 'muted' : turnCacheHitPillTone(avgHitPct)}>
                            ${scope === 'turn_total' ? '턴 합계' : '마지막 요청'} · 가중 평균
                            ${avgHitPct === null ? '미확인' : formatSharePercent(avgHitPct)} (${sampleCount}턴)
                          </span>
                        `)
                      : html`<span className="kp-pill" data-tone="muted">${turns ? '캐시 데이터 없음' : UNREAD_TEXT[contextUnread]}</span>`}
                  `}
                  data=${cacheHitChart.data}
                  series=${CACHE_HIT_SERIES}
                  height=${125}
                  syncCrosshair=${false}
                  emptyLabel=${turns ? '턴별 캐시 히트 데이터 없음' : UNREAD_TEXT[contextUnread]}
                />

                ${unmatched
                  ? html`<div className="kp-empty" role="status">선택한 준비본과 사용량 기록을 연결할 수 없습니다.</div>`
                  : selectedTurnRecord
                  ? html`
                      <div className="kp-card">
                        <div className="kp-card-head">
                          <h3>입력 토큰 · #${selectedTurnRecord.absolute_turn}</h3>
                          <span className="kp-roster-sub">출력 ${selectedTurnRecord.output_tokens?.toLocaleString('en-US') ?? '미상'} tok</span>
                        </div>
                        ${selection.link === 'turn' && html`<div className="kp-roster-sub">${TURN_RECORD_ORIGIN}</div>`}
                        <${TurnCachePanel} turnRef=${selectedTurnRecord.turn_ref} cache=${selectedUsage} />
                      </div>
                    `
                  : effectiveTurnRef !== null && (selectedUsage.main || selectedUsage.range === 'conflict'
                    || selection.link === 'unlinked' || selection.link === 'ambiguous')
                  ? html`<${TurnCachePanel} turnRef=${effectiveTurnRef} cache=${selectedUsage} />`
                  : selection.link === 'earlier'
                  ? html`<div className="kp-empty" role="status">다시 준비한 프롬프트의 턴 기록을 기다리고 있습니다.</div>`
                  : effectiveTurnRef !== null && html`<div className="kp-empty" role="status">${exactStatus}</div>`}
              `}

          <div className="kp-card">
            <div className="kp-card-head">
              <h3>프롬프트 기록 · 제공자 입력</h3>
            </div>
            ${!canAdminDebug
              ? html`<div className="kp-empty" data-testid="companion-last-prompt-admin-locked" role="status">최근 프롬프트 및 제공자 입력 조회는 관리자 전용입니다.</div>`
              : html`
                  ${(showSelectedTurnPlaceholder || selectableTurns.length > 0) && html`
                    <select
                      className="kp-input"
                      data-testid="companion-turn-select"
                      aria-label="검사할 턴 선택"
                      value=${effectiveTurnRef ?? ''}
                      onChange=${(e: SyntheticEvent) => handleSelectTurn((e.currentTarget as HTMLSelectElement).value)}
                    >
                      ${showSelectedTurnPlaceholder && html`<option value=${selectedTurnRef}>${selectedTurnRef}</option>`}
                      ${selectableTurns.map((item) => html`
                        <option key=${item.turnRef} value=${item.turnRef}>
                          Turn #${item.absoluteTurn} (${item.turnRef})${item.hasCapture || indexUnread ? '' : ' · 캡처 없음'}
                        </option>
                      `)}
                    </select>
                  `}
                  ${changed
                    ? html`<div className="kp-empty" role="alert">목록과 프롬프트 본문이 서로 다른 준비본입니다. 새로고침하세요.</div>`
                    : visiblePrompt
                    ? html`
                        <div className="kp-roster-sub" data-testid="companion-prompt-summary">
                          Turn #${visiblePrompt.absolute_turn} · ${visiblePrompt.assembled_bytes.toLocaleString('en-US')} bytes · ${visiblePrompt.blocks.length} blocks
                        </div>
                        <button
                          type="button"
                          className="btn-ghost"
                          onClick=${() => props.onInspect({
                            title: `Prompt Capture #${visiblePrompt.absolute_turn}`,
                            subtitle: keeperName,
                            kind: 'last_prompt',
                            data: visiblePrompt,
                          })}
                        >
                          Prompt #${visiblePrompt.absolute_turn} 전체 검사
                        </button>
                      `
                    : html`<div className="kp-empty">${promptUnread ? UNREAD_TEXT[promptUnread] : '선택한 턴의 프롬프트 캡처 없음'}</div>`}
                  ${(providerLink === 'different' || providerLink === 'unverified') && html`
                    <div className="kp-empty" role="status">선택한 준비본과 제공자 입력의 연결을 확인할 수 없습니다.</div>
                  `}
                  ${visibleProviderInput && html`
                    <div className="kp-roster-sub" data-testid="companion-provider-summary">
                      ${providerLink === 'turn' && html`<span>턴 기준 · 준비본 연결 미확인</span>`}
                      Provider Input: ${visibleProviderInput.wire.provider}/${visibleProviderInput.wire.model} (${visibleProviderInput.parts.length} parts · ${visibleProviderInput.wire.bodyBytes.toLocaleString('en-US')} B)
                      <div>${visibleProviderInput.replyRequest === null ? '턴 스냅샷 · 답변 생성 호출 미확인' : '답변 생성 호출'}</div>
                    </div>
                  `}
                `}
          </div>

        `}

        <!-- A submitted write belongs to this Keeper, even when the user
             checks a different tab while the server creates the backup. -->
        <div className="kp-card kp-checkpoint-card" hidden=${tab !== 'context'}>
          <div className="kp-card-head">
            <h3>체크포인트 · 초기화</h3>
          </div>
          ${!canAdminDebug
            ? html`<div className="kp-empty" data-testid="companion-checkpoints-admin-locked" role="status">체크포인트 조회 및 초기화는 관리자 전용입니다.</div>`
            : html`
                <div className="kp-roster-sub">
                  Current: ${currentCheckpoint} · History: ${countText(checkpoints?.history.length ?? contextUnread)}
                  ${checkpoints !== null && checkpoints.unreadable_history > 0 ? ` · 이전 체크포인트 ${checkpoints.unreadable_history}개는 읽지 못했습니다` : ''}
                </div>
                ${contextStatus && html`<div className="kp-pill"
                  role=${contextStatus.tone === 'warn' || contextStatus.tone === 'bad' ? 'alert' : 'status'}
                  data-tone=${contextStatus.tone === 'success' ? 'ok' : contextStatus.tone}>${contextStatus.text}</div>`}
                <${KeeperCheckpointActions}
                  key=${JSON.stringify([epoch, activeWorkspaceId.value, keeperName, ownershipKey])}
                  keeper=${keeperName} ownership=${ownership} inventory=${tab === 'context' ? checkpoints : null}
                  workspace=${activeWorkspaceId.value} epoch=${epoch}
                  clear=${() => changeContext('clear')} reset=${() => changeContext('reset')}
                  refresh=${(applied: boolean) => {
                    void loadContext()
                    if (applied) props.onMutated?.()
                  }}
                />
              `}
        </div>

        ${tab === 'causal' && html`
          <${ErrorBoundary}
            label="인과 흐름"
            resetKey=${JSON.stringify([epoch, keeperName, effectiveTurnRef])}
            fallback=${() => html`
              <div className="ap-error" role="alert">인과 흐름 화면을 불러오지 못했습니다.</div>
            `}
          >
            <${Suspense} fallback=${html`<div className="kp-empty" role="status">인과 흐름 불러오는 중…</div>`}>
              <${keeperCausalWaterfall.Component}
                key=${JSON.stringify([epoch, keeperName])}
                keeperName=${keeperName}
                turnRef=${effectiveTurnRef}
                selectableTurns=${selectableTurns}
                visibleKeepers=${props.visibleKeepers}
                canRead=${canReadTurns}
                turnListLoading=${causalTurnsLoading || (canReadTurns && effectiveTurnRef === null && turnsLoadedForKeeper !== keeperName && causalTurnsError === null)}
                turnListError=${causalTurnsError}
                onRetryTurnList=${() => { void loadCausalTurnList() }}
                onSelectTurn=${handleSelectCausalTurn}
                onOpenKeeperTurn=${props.onOpenKeeperTurn}
              />
            <//>
          <//>
        `}

        ${tab === 'memory' && (!canAdminDebug
          ? html`
              <div className="kp-card">
                <div className="kp-card-head">
                  <h3>기억 요약 · 복구</h3>
                </div>
                <div className="kp-empty" data-testid="companion-memory-admin-locked" role="status">
                  기억 사실·저널 조회 및 기억 복구는 관리자 전용입니다.
                </div>
              </div>
            `
          : html`
          ${memError && html`<div className="ap-error" role="alert">${memError}</div>`}
          <div className="kp-card">
            <div className="kp-card-head">
              <h3>기억 요약</h3>
              <${RefreshButton} onRefresh=${loadMemory} />
            </div>
            ${!memFacts
              ? (memError
                  ? html`<div className="kp-empty">기억 조회 실패</div>`
                  : html`<div className="kp-empty">불러오는 중…</div>`)
              : html`
                  <div className="kp-grid-2">
                    <div className="kp-kv-box">
                      <span className="kp-kv-k">일반 기억</span>
                      <span className="kp-kv-v">
                        ${memFacts.ordinary.state === 'present'
                          ? memFacts.ordinary.facts.length
                          : memFacts.ordinary.state === 'absent'
                            ? '없음'
                            : '오류'}
                      </span>
                    </div>
                    <div className="kp-kv-box">
                      <span className="kp-kv-k">근거 연결</span>
                      <span className="kp-kv-v">
                        ${memFacts.source_bound.state === 'present'
                          ? memFacts.source_bound.facts.length
                          : memFacts.source_bound.state === 'absent'
                            ? '없음'
                            : '오류'}
                      </span>
                    </div>
                  </div>
                `}
            <div className="kp-roster-sub">
              저널 항목: ${countText(memJournal?.returned ?? memUnread)} · 해독 불가: ${countText(memJournal?.undecodable_lines ?? memUnread)}
            </div>
          </div>

          <a className="btn-ghost" href=${`#${canManageWorkspaceContent(session) ? MEMORY_JOB_PATH : keeperPath(keeperName, 'memory')}`}>
            ${say('기억 정리가 막혔는지 보기 →', 'See whether the memory job is stuck →')}
          </a>
        `)}

        ${adminLocked
          ? tab === 'config-diff' && html`
              <div className="kp-empty" data-testid="companion-config-diff-admin-locked" role="status">설정 비교 및 시뮬레이션은 관리자 전용입니다.</div>
            `
          : html`<${KeeperConfigComparison}
              key=${JSON.stringify([ownershipKey, keeperName])}
              keeperName=${keeperName}
              active=${tab === 'config-diff'}
            />`}
      </div>
    </aside>
  `
}
