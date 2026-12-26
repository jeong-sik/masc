import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import './keeper-prompt-tab.css'
import { buildMemoryRecoveryPayload } from '../../lib/memory-recovery'
/**
 * On-demand Debug Companion pane (`⌘.`)
 * with 4 tabs:
 * 1. `Trace`: Turn/Tool Gantt Waterfall (`/turn-records?limit=60`), paginated `/tool-calls?limit=50`, `/raw-traces` + `/raw-trace`
 * 2. `Context`: 60-turn Context Fill and Cache Hit charts, recorded compaction epochs,
 *    request cache breakdown, prompt captures, provider input and checkpoints.
 * 3. `Memory`: Quick `Query.keeperMemoryFacts` + `Query.keeperMemoryJournal` + `memory/act` recovery (`resume|adopt|restart_reading|skip_item|skip_line`)
 * 4. `Config Diff`: Quick Keeper CAS schema dry-run diff
 */

import type { WorkspaceInspectPayload } from '../types'
import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import type uPlot from 'uplot'
import {
  activeWorkspaceId,
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAdminOperatorKeeper,
  isPersonKeeper,
  keeperOwnershipKey,
} from './keeper-access'
import { KeeperRuntimeTrace } from './keeper-runtime-trace'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { TurnRecordEntry, TurnRecordsResponse } from '../../api/dashboard-turn-records'
import type { Result } from '../../lib/result'
import { USAGE_SCOPE_LABELS } from '../../components/common/turn-usage-scope'
import { turnContextWindow } from '../../lib/turn-context-window'
import {
  fetchConfigSchemaApi,
  patchOpForField,
  postConfigPatchApi,
  type ConfigFieldKind,
  type ConfigPatchResult,
  type ConfigSchemaData,
} from '../../api/config-schema'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { clearKeeperHistoryAction, resetKeeperAction } from './keeper-lifecycle-api'
import { postKeeperMemoryAct } from './keeper-memory-actions-api'
import {
  fetchKeeperCheckpointsApi,
  fetchKeeperProviderInputApi,
  fetchKeeperRawTracePageApi,
  fetchKeeperRawTracesApi,
  fetchKeeperToolCallsApi,
  fetchKeeperTurnRecordApi,
  fetchKeeperTurnRecordsApi,
} from './keeper-turn-evidence-api'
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
import type { PromptCapture, PromptCaptureIndexEntry } from './prompt-capture-wire'
import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { turnChartWindow } from './turn-chart-window'
import {
  buildTurnCacheHitSeries,
  computeTurnCacheHit,
  formatTurnCacheHitChipLabel,
  formatTurnCacheHitTooltip,
  measuredCacheCounts,
  turnCacheHitPillTone,
} from './turn-cache-hit'

export type PromptCacheSegments = {
  readonly cacheHitPct: number | null
} & ({
  readonly total: number
  readonly cacheRead: number
  readonly cacheCreate: number
  readonly uncachedInput: number
  readonly output: number
} | {
  readonly total: null
  readonly cacheRead: number | null
  readonly cacheCreate: number | null
  readonly uncachedInput: number | null
  readonly output: number | null
})

export function computePromptCacheSegments(record: TurnRecordEntry | null): PromptCacheSegments {
  if (!record) {
    return { cacheRead: null, cacheCreate: null, uncachedInput: null, output: null, total: null, cacheHitPct: null }
  }
  const cacheRead = record.cache_read_input_tokens ?? null
  const cacheCreate = record.cache_creation_input_tokens ?? null
  const counts = measuredCacheCounts(record)
  const output = record.output_tokens ?? null
  // Input usage can be divided into cache read, cache creation and uncached
  // tokens only when every operand was reported and the record is request scoped.
  if (counts?.scope !== 'per_request' || counts.cacheCreate === null) {
    return { cacheRead, cacheCreate, uncachedInput: null, output, total: null, cacheHitPct: null }
  }
  const uncachedInput = counts.inputTokens - counts.cacheRead - counts.cacheCreate
  const parts = { cacheRead: counts.cacheRead, cacheCreate: counts.cacheCreate, uncachedInput, cacheHitPct: counts.hitPct }
  if (output === null) return { ...parts, output, total: null }
  return { ...parts, output, total: counts.inputTokens + output }
}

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

export interface DebugCompanionFocusTurn {
  readonly turnRef: string
  readonly tab?: DebugCompanionTab
  readonly seq: number
}

export interface KeeperDebugCompanionProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly onClose: () => void
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onMutated?: () => void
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

// A `text` value keeps its line breaks only in a `<textarea>`; an `<input>`
// drops them. The field kind alone decides.
function cfgValueIsMultiline(kind: ConfigFieldKind): boolean {
  switch (kind.type) {
    case 'text':
      return true
    case 'boolean':
    case 'integer':
    case 'float':
    case 'string':
    case 'enum':
    case 'runtime_target':
    case 'string_list':
    case 'structured':
    case 'secret':
      return false
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

function KeeperDebugCompanionView(props: KeeperDebugCompanionProps) {
  const { keeperName, ownership } = props
  const ownershipKey = keeperOwnershipKey(ownership)
  const epoch = sessionEpoch.value
  const [tab, setTab] = useState<DebugCompanionTab>(() => props.focusTurn?.tab ?? 'trace')

  const debugTabs = useManualTabs(tab)

  // Trace state
  const [turns, setTurns] = useState<TurnRecordsResponse | null>(null)
  const [toolCalls, setToolCalls] = useState<KeeperToolCallsData | null>(null)
  const [rawTraces, setRawTraces] = useState<readonly RawTraceTurnItem[] | null>(null)
  const [rawTracePage, setRawTracePage] = useState<Record<string, unknown> | null>(null)
  const [traceError, setTraceError] = useState<string | null>(null)
  const [traceUnread, setTraceUnread] = useState<Unread>('loading')

  // Context state — `selectedTurnRef` holds explicit user selection only (`null` follows latest).
  const [promptIndex, setPromptIndex] = useState<readonly PromptCaptureIndexEntry[] | null>(null)
  const [selectedTurnRef, setSelectedTurnRef] = useState<string | null>(() => props.focusTurn?.turnRef ?? null)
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
  const [contextStatus, setContextStatus] = useState<string | null>(null)
  const [contextError, setContextError] = useState<string | null>(null)
  const [contextUnread, setContextUnread] = useState<Unread>('loading')
  const [pendingDanger, setPendingDanger] = useState<'clear' | 'reset' | null>(null)

  // Memory quick state
  const [memFacts, setMemFacts] = useState<KeeperMemoryFactsGraphData | null>(null)
  const [memJournal, setMemJournal] = useState<KeeperMemoryJournalGraphData | null>(null)
  const [memError, setMemError] = useState<string | null>(null)
  const [memActKind, setMemActKind] = useState<'resume' | 'adopt' | 'restart_reading' | 'skip_line' | 'skip_item'>('resume')
  const [memActObserved, setMemActObserved] = useState('')
  const [memActOffset, setMemActOffset] = useState('0')
  const [memActStatus, setMemActStatus] = useState<string | null>(null)

  // Config Diff state
  const [cfgSchema, setCfgSchema] = useState<ConfigSchemaData | null>(null)
  const [cfgFieldKey, setCfgFieldKey] = useState('')
  const [cfgFieldValue, setCfgFieldValue] = useState('')
  const [cfgDiff, setCfgDiff] = useState<ConfigPatchResult | null>(null)
  const [cfgError, setCfgError] = useState<string | null>(null)
  const bodyRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (bodyRef.current) bodyRef.current.scrollTop = 0
  }, [tab, keeperName])

  const traceSeqRef = useRef(0)
  const contextSeqRef = useRef(0)
  const exactTurnSeqRef = useRef(0)
  const turnArtifactSeqRef = useRef(0)
  const memorySeqRef = useRef(0)
  const cfgSeqRef = useRef(0)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeperName)
  const cfgFieldKeyRef = useRef(cfgFieldKey)
  const selectedTurnRefRef = useRef(selectedTurnRef)
  activeKeeperRef.current = keeperName
  cfgFieldKeyRef.current = cfgFieldKey
  selectedTurnRefRef.current = selectedTurnRef

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const prevKeeperRef = useRef(keeperName)
  useEffect(() => {
    if (prevKeeperRef.current === keeperName) return
    prevKeeperRef.current = keeperName
    traceSeqRef.current += 1
    contextSeqRef.current += 1
    turnArtifactSeqRef.current += 1
    memorySeqRef.current += 1
    cfgSeqRef.current += 1
    cfgFieldKeyRef.current = ''
    selectedTurnRefRef.current = null
    setTurns(null)
    setToolCalls(null)
    setRawTraces(null)
    setRawTracePage(null)
    setTraceError(null)
    setPromptIndex(null)
    setSelectedTurnRef(null)
    setExactTurn(null)
    setLastPrompt(null)
    setProviderInput(null)
    setCheckpoints(null)
    setCompaction(null)
    setContextStatus(null)
    setContextError(null)
    setPendingDanger(null)
    setMemFacts(null)
    setMemJournal(null)
    setMemError(null)
    setMemActStatus(null)
    setCfgSchema(null)
    setCfgFieldKey('')
    setCfgFieldValue('')
    setCfgDiff(null)
    setCfgError(null)
  }, [keeperName])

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
    const tcPromise = allowAdmin ? fetchKeeperToolCallsApi(keeperName, 50) : Promise.resolve(null)
    const rtPromise = allowAdmin ? fetchKeeperRawTracesApi(keeperName, 12) : Promise.resolve(null)
    const [tr, tc, rt] = await Promise.all([trPromise, tcPromise, rtPromise])
    if (!mountedRef.current || seq !== traceSeqRef.current || activeKeeperRef.current !== keeperName || !isEpochCurrent(startEpoch)) return
    setTraceUnread('failed')
    const errs: string[] = []
    if (allowTurnRead && tr && canAccessKeeperChat(ownership, authSession.peek())) {
      setTurns(tr.ok ? tr.value : null)
      if (!tr.ok) errs.push(`턴 기록: ${tr.error.message}`)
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

  const loadTurnArtifacts = useCallback(async (targetTurnRef: string, hasCapture: boolean, artifactSeq: number, startEpoch: number) => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    setLastPrompt((prev) => (prev?.turnRef === targetTurnRef && prev.result.ok ? prev : null))
    setProviderInput((prev) => (prev?.turnRef === targetTurnRef ? prev : null))
    const [capRes, piRes] = await Promise.all([
      hasCapture ? fetchKeeperPromptCaptureApi(keeperName, targetTurnRef) : Promise.resolve(null),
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
        setTurns(tr.value)
        latestRecordRef = tr.value.entries[0]?.record.turn_ref ?? null
      } else {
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
      const capturedRefs = new Set(capturedEntries.map((e) => e.turn_ref))
      const artifactSeq = ++turnArtifactSeqRef.current
      if (targetTurnRef !== null) {
        await loadTurnArtifacts(targetTurnRef, capturedRefs.has(targetTurnRef), artifactSeq, startEpoch)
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
    const hasCapture = promptIndex?.some((e) => e.turn_ref === turnRef) ?? false
    void loadTurnArtifacts(turnRef, hasCapture, artifactSeq, startEpoch)
    if (tab === 'context' && !turns?.entries.some(({ record }) => record.turn_ref === turnRef)) {
      void loadExactTurn(turnRef)
    }
  }, [loadExactTurn, loadTurnArtifacts, promptIndex, tab, turns])

  const appliedFocusSeqRef = useRef(props.focusTurn?.seq ?? 0)
  useEffect(() => {
    const req = props.focusTurn
    if (!req || req.seq === appliedFocusSeqRef.current) return
    appliedFocusSeqRef.current = req.seq
    const targetTab = req.tab ?? 'context'
    selectedTurnRefRef.current = req.turnRef
    setSelectedTurnRef(req.turnRef)
    if (tab === targetTab) {
      if (targetTab === 'context') {
        const hasTurnRecord = turns?.entries.some((e) => e.record.turn_ref === req.turnRef) ?? false
        const needsContextReload = !hasTurnRecord || (canAdminDebug && !promptIndex?.length)
        if (needsContextReload) {
          if (canTokenReadDebug || canAdminDebug) void loadContext()
        } else if (canAdminDebug) {
          handleSelectTurn(req.turnRef)
        }
      }
    } else {
      setTab(targetTab)
    }
  }, [props.focusTurn, tab, turns, promptIndex?.length, canTokenReadDebug, canAdminDebug, loadContext, handleSelectTurn])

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

  const loadConfigSchema = useCallback(async () => {
    if (!canAdminOperatorKeeper(ownership, authSession.peek())) return
    const seq = ++cfgSeqRef.current
    const startEpoch = currentSessionEpoch()
    setCfgError(null)
    const res = await fetchConfigSchemaApi(`keeper:${keeperName}`)
    if (
      !mountedRef.current
      || seq !== cfgSeqRef.current
      || activeKeeperRef.current !== keeperName
      || !isEpochCurrent(startEpoch)
      || !canAdminOperatorKeeper(ownership, authSession.peek())
    ) return
    if (!res.ok) {
      setCfgError(res.error.message)
      return
    }
    setCfgSchema(res.value)
    const firstWritable = res.value.categories.flatMap((c) => c.fields).find((f) => f.writable && !f.secret)
    if (firstWritable && !cfgFieldKeyRef.current) {
      cfgFieldKeyRef.current = firstWritable.full_key
      setCfgFieldKey(firstWritable.full_key)
      setCfgFieldValue(
        Array.isArray(firstWritable.current_value)
          ? firstWritable.current_value.join(', ')
          : String(firstWritable.current_value ?? ''),
      )
    }
  }, [keeperName, ownershipKey])

  useEffect(() => {
    if (!canTokenReadDebug && !canAdminDebug) {
      selectedTurnRefRef.current = null
      setSelectedTurnRef(null)
    }
    if (!canTokenReadDebug) {
      traceSeqRef.current += 1
      contextSeqRef.current += 1
      setTurns(null)
      setExactTurn(null)
      setCompaction(null)
    }
    if (!canAdminDebug) {
      traceSeqRef.current += 1
      contextSeqRef.current += 1
      turnArtifactSeqRef.current += 1
      memorySeqRef.current += 1
      setToolCalls(null)
      setRawTraces(null)
      setRawTracePage(null)
      setPromptIndex(null)
      setLastPrompt(null)
      setProviderInput(null)
      setCheckpoints(null)
      setPendingDanger(null)
      setMemFacts(null)
      setMemJournal(null)
      setMemError(null)
      setMemActStatus(null)
    }
    if (tab !== 'trace') traceSeqRef.current += 1
    if (tab !== 'context') contextSeqRef.current += 1
    if (!canTokenReadDebug && !canAdminDebug) return
    if (tab === 'trace' && (canTokenReadDebug || canAdminDebug)) void loadTrace()
    else if (tab === 'context' && (canTokenReadDebug || canAdminDebug)) void loadContext()
    else if (tab === 'memory' && canAdminDebug) void loadMemory()
  }, [tab, canTokenReadDebug, canAdminDebug, loadTrace, loadContext, loadMemory])

  useEffect(() => {
    if (adminLocked) {
      cfgSeqRef.current += 1
      setCfgSchema(null)
      setCfgDiff(null)
      setCfgError(null)
      return
    }
    if (tab === 'config-diff') void loadConfigSchema()
  }, [tab, adminLocked, loadConfigSchema])

  const turnRecords = useMemo(
    () => (turns ? turns.entries.map((e) => e.record) : []),
    [turns],
  )

  const maxLatencyMs = useMemo(
    () => Math.max(100, ...turnRecords.map((r) => r.request_latency_ms ?? 0)),
    [turnRecords],
  )

  const ctxChart = useMemo(() => buildContextFillSeries(turnRecords), [turnRecords])
  const cacheHitChart = useMemo(() => buildTurnCacheHitSeries(turnRecords), [turnRecords])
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
  const selectedTurnRecord = turnRecords.find(r => r.turn_ref === effectiveTurnRef) ?? retainedTurn
  const showSelectedTurnPlaceholder = selectedTurnRef !== null
    && !selectableTurns.some(({ turnRef }) => turnRef === selectedTurnRef)
  const cacheSegs = useMemo(() => computePromptCacheSegments(selectedTurnRecord), [selectedTurnRecord])
  const promptResult = lastPrompt?.turnRef === effectiveTurnRef ? lastPrompt.result : null
  const visiblePrompt = promptResult?.ok ? promptResult.value : null
  // Until the index is read nobody knows which turns have a capture, and an older index does not know a newer turn.
  const indexUnread = promptIndex === null || contextUnread === 'loading' ? contextUnread : null
  // The capture of the chosen turn is read after the index.
  const captureUnread = promptResult === null ? 'loading'
    : promptResult.ok || promptResult.error.kind === 'not_found' ? null : 'failed'
  const promptUnread: Unread | null = indexUnread
    ?? (promptIndex?.some((e) => e.turn_ref === effectiveTurnRef) ? captureUnread : null)
  const visibleProviderInput =
    providerInput !== null && effectiveTurnRef !== null && providerInput.turnRef === effectiveTurnRef
      ? providerInput.value
      : null

  const handleOpenRawTrace = async (file: string) => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setTraceError(null)
    const res = await fetchKeeperRawTracePageApi(targetKeeper, file, 30)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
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

  const handleClearHistory = async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setContextStatus('대화 컨텍스트 초기화 중…')
    const res = await clearKeeperHistoryAction(targetKeeper, 'operator_debug_companion_clear')
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setContextStatus(`Clear 실패: ${res.error.message}`)
      return
    }
    setContextStatus('컨텍스트가 초기화되었습니다.')
    selectedTurnRefRef.current = null
    setSelectedTurnRef(null)
    void loadContext()
    props.onMutated?.()
  }

  const handleResetKeeper = async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setContextStatus('Keeper 리셋 중…')
    const res = await resetKeeperAction(targetKeeper)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setContextStatus(`Reset 실패: ${res.error.message}`)
      return
    }
    setContextStatus('Keeper 리셋이 완료되었습니다.')
    selectedTurnRefRef.current = null
    setSelectedTurnRef(null)
    void loadContext()
    props.onMutated?.()
  }

  const handleMemoryAct = async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setMemActStatus(null)
    const parsedPayload = buildMemoryRecoveryPayload({
      action: memActKind,
      observed: memActObserved,
      turnLog: memActObserved,
      line: memActOffset,
      offset: memActOffset,
    })
    if (!parsedPayload.ok) {
      setMemActStatus(`오류: ${parsedPayload.error}`)
      return
    }
    const payload = parsedPayload.value
    const res = await postKeeperMemoryAct(targetKeeper, payload)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setMemActStatus(`오류: ${res.error.message}`)
      return
    }
    setMemActStatus(`memory/act (${memActKind}) 적용 완료`)
    void loadMemory()
  }

  const handleDryRunConfigDiff = async () => {
    if (adminLocked || !cfgSchema || !cfgFieldKey) return
    const field = cfgSchema.categories.flatMap((c) => c.fields).find((f) => f.full_key === cfgFieldKey)
    if (!field) return
    const change = patchOpForField(field, cfgFieldValue, false, ',')
    if (!change) {
      setCfgError(`${field.full_key} (${field.kind.type})에 유효한 값을 입력하세요.`)
      return
    }
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    setCfgError(null)
    const res = await postConfigPatchApi({
      target: `keeper:${targetKeeper}`,
      expectedSha256: cfgSchema.file_sha256,
      dryRun: true,
      changes: [change],
    })
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setCfgError(res.error.message)
      return
    }
    setCfgDiff(res.value)
  }

  const memUnread: Unread = memError ? 'failed' : 'loading'
  const currentCheckpoint = checkpoints?.current
    ? `${checkpoints.current.message_count} msgs (${checkpoints.current.snapshot_id.slice(0, 12)})`
    : checkpoints
      ? `${checkpoints.current_status}${checkpoints.current_error ? ` (${checkpoints.current_error})` : ''}`
      : countText(contextUnread)

  const cacheBarKnown = cacheSegs.total !== null
  const cacheW = cacheBarKnown && cacheSegs.total > 0 ? cacheSegs.total : 1
  const segReadW = cacheBarKnown ? (cacheSegs.cacheRead / cacheW) * 100 : 0
  const segCreateW = cacheBarKnown ? (cacheSegs.cacheCreate / cacheW) * 100 : 0
  const segUncachedW = cacheBarKnown ? (cacheSegs.uncachedInput / cacheW) * 100 : 0
  const segOutputW = cacheBarKnown ? (cacheSegs.output / cacheW) * 100 : 0

  const tracePane = canTokenReadDebug && selectedTurnRecord?.keeper === keeperName
    && selectedTurnRecord.turn_ref === effectiveTurnRef
    ? html`<${KeeperRuntimeTrace}
        key=${JSON.stringify([ownershipKey, tab])}
        keeper=${keeperName} trace=${selectedTurnRecord.trace_id} turn=${selectedTurnRecord.absolute_turn} epoch=${epoch}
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
          ['memory', '기억'],
          ['config-diff', '설정 비교'],
        ] as const).map(([id, label]) => html`
          <button
            key=${id}
            type="button"
            ...${debugTabs.tab(id)}
            className="kp-companion-tab"
            onClick=${() => setTab(id)}
          >
            ${label}
          </button>
        `)}
      </div>

      <div ref=${bodyRef} className="kp-companion-body" ...${debugTabs.panel}>
        ${tab === 'trace' && html`
          ${traceError && html`<div className="ap-error" role="alert">${traceError}</div>`}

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
                  const rowCacheHit = computeTurnCacheHit(r)
                  return html`
                    <button
                      key=${r.turn_ref || r.absolute_turn}
                      type="button"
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
                        subtitle: `${keeperName} · ${Math.round(tc.duration_ms)}ms`,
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
                          ${Math.round(tc.duration_ms)}ms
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
                    <span className="kp-pill" data-tone=${cacheHitChart.avgHitPct !== null ? turnCacheHitPillTone(cacheHitChart.avgHitPct) : 'muted'}>
                      ${cacheHitChart.avgHitPct !== null
                        ? cacheHitChart.scopeKind === 'mixed'
                          ? `토큰 가중 평균 ${cacheHitChart.avgHitPct}% (${cacheHitChart.sampleCount}턴 · 혼합 범위)`
                          : cacheHitChart.scopeKind === 'turn_total'
                            ? `가중 평균 ${cacheHitChart.avgHitPct}% (${cacheHitChart.sampleCount}턴 · 턴 합산)`
                            : `가중 평균 ${cacheHitChart.avgHitPct}% (${cacheHitChart.sampleCount}턴 · 요청 기준)`
                        : turns ? '캐시 데이터 없음' : UNREAD_TEXT[contextUnread]}
                    </span>
                  `}
                  data=${cacheHitChart.data}
                  series=${CACHE_HIT_SERIES}
                  height=${125}
                  syncCrosshair=${false}
                  emptyLabel=${turns ? '턴별 캐시 히트 데이터 없음' : UNREAD_TEXT[contextUnread]}
                />

                <!-- 4-segment Prompt Cache SVG stacked bar (zero inline style) -->
                ${(() => {
                  const selectedTurnHit = computeTurnCacheHit(selectedTurnRecord)
                  const headerHitPct = cacheSegs.cacheHitPct ?? selectedTurnHit?.hitPct ?? null
                  return html`
                    <div className="kp-card">
                      <div className="kp-card-head">
                        <h3>프롬프트 캐시 (4구간)${selectedTurnRecord ? ` · #${selectedTurnRecord.absolute_turn}` : ''}</h3>
                        <span
                          className="kp-pill"
                          data-tone=${headerHitPct !== null ? turnCacheHitPillTone(headerHitPct) : 'muted'}
                          title=${selectedTurnHit ? formatTurnCacheHitTooltip(selectedTurnHit) : undefined}
                        >
                          ${headerHitPct !== null
                            ? `Hit ${headerHitPct}%${cacheSegs.cacheHitPct === null && selectedTurnHit?.scope === 'turn_total' ? ' · 턴' : ''}`
                            : 'Hit 미상'}
                        </span>
                      </div>
                      <div className="kp-roster-sub">사용량 범위: ${USAGE_SCOPE_LABELS[selectedTurnRecord?.usage_scope ?? 'unavailable']}</div>
                      ${effectiveTurnRef !== null && selectedTurnRecord === null
                        ? html`<div className="kp-empty" role="status">${exactStatus}</div>`
                        : cacheBarKnown
                        ? html`<svg className="kp-svg-bar" viewBox="0 0 100 12" preserveAspectRatio="none" aria-label="프롬프트 캐시 4구간 막대">
                        <rect x="0" y="0" width="100" height="12" className="kp-seg-bg" />
                        <rect x="0" y="0" width=${segReadW} height="12" className="kp-seg-cache-read" />
                        <rect x=${segReadW} y="0" width=${segCreateW} height="12" className="kp-seg-cache-create" />
                        <rect x=${segReadW + segCreateW} y="0" width=${segUncachedW} height="12" className="kp-seg-uncached" />
                        <rect x=${segReadW + segCreateW + segUncachedW} y="0" width=${segOutputW} height="12" className="kp-seg-output" />
                      </svg>`
                        : html`<div className="kp-empty" role="status">4구간 막대에는 한 요청에서 측정한 입력·출력과 캐시 읽기·쓰기 값이 모두 필요합니다.</div>`}
                      <div className="kp-grid-2">
                        <div className="kp-kv-box">
                          <span className="kp-kv-k">캐시 읽기</span>
                          <span className="kp-kv-v">${cacheSegs.cacheRead?.toLocaleString('en-US') ?? '미상'}</span>
                        </div>
                        <div className="kp-kv-box">
                          <span className="kp-kv-k">캐시 쓰기</span>
                          <span className="kp-kv-v">${cacheSegs.cacheCreate?.toLocaleString('en-US') ?? '미상'}</span>
                        </div>
                        <div className="kp-kv-box">
                          <span className="kp-kv-k">미캐시 입력</span>
                          <span className="kp-kv-v">${cacheSegs.uncachedInput?.toLocaleString('en-US') ?? '미상'}</span>
                        </div>
                        <div className="kp-kv-box">
                          <span className="kp-kv-k">출력</span>
                          <span className="kp-kv-v">${cacheSegs.output?.toLocaleString('en-US') ?? '미상'}</span>
                        </div>
                      </div>
                    </div>
                  `
                })()}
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
                  ${visiblePrompt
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
                  ${visibleProviderInput && html`
                    <div className="kp-roster-sub" data-testid="companion-provider-summary">
                      Provider Input: ${visibleProviderInput.wire.provider}/${visibleProviderInput.wire.model} (${visibleProviderInput.parts.length} parts · ${visibleProviderInput.wire.bodyBytes.toLocaleString('en-US')} B)
                      <div>${visibleProviderInput.replyRequest === null ? '턴 스냅샷 · 답변 생성 호출 미확인' : '답변 생성 호출'}</div>
                    </div>
                  `}
                `}
          </div>

          <div className="kp-card">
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
                  ${contextStatus && html`<div className="kp-pill" data-tone="info">${contextStatus}</div>`}
                  <div className="kp-lifecycle-bar">
                    <button
                      type="button"
                      className="btn-ghost"
                      onClick=${() => setPendingDanger((cur) => (cur === 'clear' ? null : 'clear'))}
                    >
                      Clear Context…
                    </button>
                    <button
                      type="button"
                      className="kp-btn-danger"
                      onClick=${() => setPendingDanger((cur) => (cur === 'reset' ? null : 'reset'))}
                    >
                      Reset Keeper…
                    </button>
                  </div>
                  ${pendingDanger !== null && html`
                    <${TargetLockedAction}
                      target=${{
                        workspaceId: activeWorkspaceId.value,
                        keeper: keeperName,
                        requestId: `${pendingDanger}:${keeperName}`,
                        revision: checkpoints?.current?.snapshot_id ?? checkpoints?.trace_id ?? 'none',
                      }}
                    >
                      <button
                        type="button"
                        className="kp-btn-danger"
                        onClick=${async () => {
                          const action = pendingDanger
                          setPendingDanger(null)
                          if (action === 'clear') await handleClearHistory()
                          else await handleResetKeeper()
                        }}
                      >
                        ${pendingDanger === 'clear' ? 'Clear Context 실행 확인' : 'Reset Keeper 실행 확인'}
                      </button>
                      <button type="button" className="btn-ghost" onClick=${() => setPendingDanger(null)}>
                        취소
                      </button>
                    <//>
                  `}
                `}
          </div>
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

          <div className="kp-card">
            <div className="kp-card-head">
              <h3>기억 복구</h3>
            </div>
            <select
              className="kp-input"
              aria-label="memory/act 액션"
              value=${memActKind}
              onChange=${(e: SyntheticEvent) => setMemActKind((e.currentTarget as HTMLSelectElement).value as typeof memActKind)}
            >
              <option value="resume">resume</option>
              <option value="adopt">adopt (sha256)</option>
              <option value="restart_reading">restart_reading (turn_log id)</option>
              <option value="skip_line">skip_line (offset)</option>
              <option value="skip_item">skip_item (unreadable_unit)</option>
            </select>
            ${(memActKind === 'adopt' || memActKind === 'restart_reading' || memActKind === 'skip_item') && html`
              <input
                type="text"
                className="kp-input"
                placeholder=${memActKind === 'adopt' ? 'observed sha256 hex' : 'turn_log id'}
                value=${memActObserved}
                onInput=${(e: SyntheticEvent) => setMemActObserved((e.currentTarget as HTMLInputElement).value)}
              />
            `}
            ${(memActKind === 'skip_line' || memActKind === 'skip_item') && html`
              <input
                type="number"
                className="kp-input"
                placeholder="line offset"
                value=${memActOffset}
                onInput=${(e: SyntheticEvent) => setMemActOffset((e.currentTarget as HTMLInputElement).value)}
              />
            `}
            <button type="button" className="btn-primary" onClick=${() => void handleMemoryAct()}>
              memory/act 실행
            </button>
            ${memActStatus && html`<div className="kp-pill" data-tone="info">${memActStatus}</div>`}
          </div>
        `)}

        ${tab === 'config-diff' && html`
          <div className="kp-card">
            <div className="kp-card-head">
              <h3>빠른 설정 비교</h3>
              ${!adminLocked && html`<span className="kp-pill">sha: ${cfgSchema ? cfgSchema.file_sha256.slice(0, 8) || '없음' : countText(cfgError ? 'failed' : 'loading')}</span>`}
            </div>
            ${adminLocked
              ? html`<div className="kp-empty" data-testid="companion-config-diff-admin-locked" role="status">설정 비교 및 시뮬레이션은 관리자 전용입니다.</div>`
              : html`
                  ${cfgError && html`<div className="ap-error" role="alert">${cfgError}</div>`}
                  ${cfgSchema && html`
                    <select
                      className="kp-input"
                      aria-label="설정 필드 선택"
                      value=${cfgFieldKey}
                      onChange=${(e: SyntheticEvent) => {
                        const nextKey = (e.currentTarget as HTMLSelectElement).value
                        setCfgFieldKey(nextKey)
                        setCfgDiff(null)
                        const f = cfgSchema.categories.flatMap((c) => c.fields).find((x) => x.full_key === nextKey)
                        setCfgFieldValue(
                          f
                            ? (Array.isArray(f.current_value) ? f.current_value.join(', ') : String(f.current_value ?? ''))
                            : '',
                        )
                      }}
                    >
                      ${cfgSchema.categories.flatMap((c) => c.fields).filter((f) => f.writable && !f.secret).map((f) => html`
                        <option key=${f.full_key} value=${f.full_key}>${f.full_key}</option>
                      `)}
                    </select>
                    ${(() => {
                      const selected = cfgSchema.categories.flatMap((c) => c.fields).find((f) => f.full_key === cfgFieldKey)
                      return selected && cfgValueIsMultiline(selected.kind)
                        ? html`
                            <textarea
                              className="kp-textarea"
                              rows="6"
                              aria-label="새 값"
                              value=${cfgFieldValue}
                              onInput=${(e: SyntheticEvent) => setCfgFieldValue((e.currentTarget as HTMLTextAreaElement).value)}
                            />
                          `
                        : html`
                            <input
                              type="text"
                              className="kp-input"
                              aria-label="새 값"
                              value=${cfgFieldValue}
                              onInput=${(e: SyntheticEvent) => setCfgFieldValue((e.currentTarget as HTMLInputElement).value)}
                            />
                          `
                    })()}
                    <button type="button" className="btn-primary" onClick=${() => void handleDryRunConfigDiff()}>
                      Dry-Run Diff 계산
                    </button>
                  `}
                  ${cfgDiff && html`
                    <div>
                      <span className="kp-pill" data-tone="info">reload: ${cfgDiff.reload_scope}</span>
                      <${UnifiedDiffView} diffText=${cfgDiff.unified_diff || '(변경 없음)'} inline=${true} />
                    </div>
                  `}
                `}
          </div>
        `}
      </div>
    </aside>
  `
}
