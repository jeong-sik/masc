/**
 * Runtime L1 Tab 3: Lanes & Exact Output
 *
 * - Clean flat top segmented mode: `Failover | Exact Output | Fusion` (zero 4-row filter stack).
 * - Failover: Virtualized DataTable of active vs outside-lane probes (/api/v1/runtime/resolved,
 *   Query.runtimeProbe via Relay GraphQL) — zero horizontal overflow at 1440px, <1,000 DOM even with
 *   200+ probes! Plus inline default route & keeper assignment (POST /api/v1/runtime/config/{routing,assignment}).
 * - Exact Output: Virtualized GET /api/v1/dashboard/exact-lane-runs (filterable by
 *   exact_output | task_verification | goal_verification, cursor pagination) + click opens
 *   read-only onInspect Quick-Peek Drawer showing slot observations, schema status, and raw payload
 *   (/api/v1/dashboard/exact-lane-runs/:run_id).
 * - Fusion: /api/v1/dashboard/fusion-runs + Fusion launch modal (POST /api/v1/keepers/:k/fusion,
 *   strictly closed topology union Simple | Refine | Conditional | Judge_of_judges | Staged_judge_of_judges).
 */

import { html } from '../../lib/html'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { graphql } from 'relay-runtime'
import type {
  LanesTabRuntimeProbeQuery,
  LanesTabRuntimeProbeQuery$data,
} from '../../__generated__/LanesTabRuntimeProbeQuery.graphql'
import type { LanesTabRuntimeConfigRawQuery } from '../../__generated__/LanesTabRuntimeConfigRawQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import {
  apiGet,
  apiMutate,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  extractObserverTopics,
  formatObserved,
  isEpochCurrent,
  markViewSynced,
  observerConnected,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  type ApiError,
} from '../../core'
import { ApiRequestError } from '../../api/core'
import {
  patchRuntimeAssignment,
  patchRuntimeRouting,
  patchRuntimeApiConcurrency,
  RuntimeTomlRevisionConflict,
  RuntimeTomlSaveRejected,
  saveRuntimeTomlConfig,
  type CommittedRuntimeTomlConfig,
  type RuntimeTomlRequestOptions,
} from '../../api/dashboard-runtime'
import { parseFusionRunsResponse, type DashboardFusionRunsResponse, type FusionRunRecord } from '../../api/dashboard-fusion'
import type { LaneRunKind, LaneRunsResponse, LaneRunSummary } from '../../api/dashboard-exact-lane-runs'
import { exactRunTokenLines } from './exact-run-usage'
import { DataTable, StructuredPayloadView, VirtualList, type DataTableColumn } from '../../components/primitives'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatDuration } from '../../lib/format-time'
import { announceRuntimeTomlWriteUncertain, runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import type { KeeperRuntimeAssignmentRevision } from '../../types'
import { currentRoute } from '../../routes/router'
import { pushShellToast } from '../../shell/shell-state'
import {
  buildLaneUnifiedDiff,
  deleteLaneFromToml,
  parseLanesFromToml,
  parseRuntimeMediaOverridesFromToml,
  reorderCandidate,
  upsertLaneInToml,
  upsertRuntimeMediaOverridesInToml,
  type EditableLaneKind,
  type ParsedTomlLane,
} from './lane-toml-editor'
import {
  FUSION_TOPOLOGIES,
  formatMs,
  formatUnixTime,
  loadLaneRun,
  loadLaneRunsPage,
  loadRuntimeResolved,
  resolveLaneMediaCapabilities,
  resolveRuntimeMediaCapabilities,
  restingProviderIds,
  toObservedNumber,
  type FusionTopology,
  type RuntimeMediaCapabilities,
  type RuntimeProbePayload,
  type RuntimeProbeProviderRow,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
  type WorkspaceViewProps,
} from './types'
import { laneRunCompletionGap, persistenceStateLabel } from './lane-run-view'
import { causeBadgeStyle } from './quota-rest-groups'
import { holdsCallsBack, standingBadge } from './standing-view'
import { runtimeAnswers, runtimeTargetOffer, targetChoiceLabel } from './runtime-target-offer'
import { probeRefreshLabel, probeStatusView, probeTonePillStyle } from './probe-status-view'
import { isImeComposing } from '../../lib/keyboard'

const lanesTabRuntimeProbeQuery = graphql`
  query LanesTabRuntimeProbeQuery($force: Boolean) {
    runtimeProbe(force: $force) {
      generatedAt
      cacheTtlSec
      cacheAgeSec
      cacheHit
      refreshState
      probe {
        status
        probeOk
        summary {
          runtimes
          probed
          reachable
          failed
          skipped
          defaultRuntimeId
        }
        providers {
          runtimeId
          transport
          status
          reachable
          httpStatus
          latencyMs
          error
          checkedAt
        }
        errors
        observations
        limitations
      }
    }
  }
`

const lanesTabRuntimeConfigRawQuery = graphql`
  query LanesTabRuntimeConfigRawQuery {
    runtimeConfigRaw {
      path
      sourceRevision
      sourceText
    }
  }
`

function probeDecodeError(detail: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'invalid_runtime_probe',
    message: `Query.runtimeProbe: ${detail}`,
    retryable: false,
  }
}

function mapProbeRefreshState(
  raw: LanesTabRuntimeProbeQuery$data['runtimeProbe']['refreshState'],
): RuntimeProbePayload['refresh_state'] | null {
  switch (raw) {
    case 'FRESH':
      return 'fresh'
    case 'RECENT':
      return 'recent'
    case 'SERVED_STALE':
      return 'served_stale'
    case 'WARMING_UP':
      return 'warming_up'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapProbeStatus(
  raw: LanesTabRuntimeProbeQuery$data['runtimeProbe']['probe']['status'],
): string | null {
  switch (raw) {
    case 'OK':
      return 'ok'
    case 'IDLE':
      return 'idle'
    case 'DEGRADED':
      return 'degraded'
    case 'UNAVAILABLE':
      return 'unavailable'
    case 'UNREACHABLE':
      return 'unreachable'
    case 'WARMING_UP':
      return 'warming_up'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapProbeTransport(
  raw: LanesTabRuntimeProbeQuery$data['runtimeProbe']['probe']['providers'][number]['transport'],
): 'http' | 'cli' | null {
  switch (raw) {
    case 'HTTP':
      return 'http'
    case 'CLI':
      return 'cli'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapProviderProbeStatus(
  raw: LanesTabRuntimeProbeQuery$data['runtimeProbe']['probe']['providers'][number]['status'],
): string | null {
  switch (raw) {
    case 'REACHABLE':
      return 'reachable'
    case 'AUTH_FAILED':
      return 'auth_failed'
    case 'ENDPOINT_NOT_FOUND':
      return 'endpoint_not_found'
    case 'SERVER_ERROR':
      return 'server_error'
    case 'HTTP_ERROR':
      return 'http_error'
    case 'SKIPPED_CLI':
      return 'skipped_cli'
    case 'SKIPPED_NATIVE_AUTH':
      return 'skipped_native_auth'
    case 'REFUSED':
      return 'refused'
    case 'INVALID_EXECUTION_TRANSPORT':
      return 'invalid_execution_transport'
    case 'INVALID_ENDPOINT':
      return 'invalid_endpoint'
    case 'MISSING_AUTH':
      return 'missing_auth'
    case 'NETWORK_ERROR':
      return 'network_error'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapRuntimeProbeData(
  data: LanesTabRuntimeProbeQuery$data['runtimeProbe'] | null | undefined,
): Result<RuntimeProbePayload, ApiError> {
  if (!data || !data.probe) {
    return err(probeDecodeError('runtimeProbe 응답이 비었습니다.'))
  }
  const refresh_state = mapProbeRefreshState(data.refreshState)
  if (refresh_state === null) {
    return err(probeDecodeError(`"refresh_state" 는 fresh, recent, served_stale, warming_up 중 하나입니다 (${String(data.refreshState)} 수신).`))
  }
  const status = mapProbeStatus(data.probe.status)
  if (status === null) {
    return err(probeDecodeError(`알 수 없는 probe.status 값: ${String(data.probe.status)}`))
  }
  if (!Array.isArray(data.probe.providers)) {
    return err(probeDecodeError('"providers" 는 배열이어야 합니다.'))
  }
  if (!data.probe.summary) {
    return err(probeDecodeError('"summary" 객체가 누락되었습니다.'))
  }
  const providers: RuntimeProbeProviderRow[] = []
  for (const p of data.probe.providers) {
    const transport = mapProbeTransport(p.transport)
    if (transport === null) {
      return err(probeDecodeError(`알 수 없는 provider transport 값: ${String(p.transport)}`))
    }
    const providerStatus = mapProviderProbeStatus(p.status)
    if (providerStatus === null) {
      return err(probeDecodeError(`알 수 없는 provider status 값: ${String(p.status)}`))
    }
    providers.push({
      runtime_id: p.runtimeId,
      provider_id: '',
      provider_display_name: '',
      model_id: '',
      protocol: '',
      runtime_kind: transport === 'cli' ? 'cli' : 'http',
      transport,
      status: providerStatus,
      reachable: p.reachable ?? null,
      http_status: p.httpStatus ?? null,
      latency_ms: p.latencyMs ?? null,
      error: p.error ?? null,
      checked_at: p.checkedAt,
    })
  }
  return ok({
    generated_at: data.generatedAt,
    cache_ttl_sec: data.cacheTtlSec,
    cache_age_sec: data.cacheAgeSec ?? null,
    cache_hit: data.cacheHit,
    refresh_state,
    probe: {
      status,
      probe_ok: data.probe.probeOk,
      checked_at: providers[0]?.checked_at ?? data.generatedAt,
      summary: {
        runtimes: data.probe.summary.runtimes,
        probed: data.probe.summary.probed,
        reachable: data.probe.summary.reachable,
        failed: data.probe.summary.failed,
        skipped: data.probe.summary.skipped,
        default_runtime_id: data.probe.summary.defaultRuntimeId ?? null,
      },
      providers,
      errors: [...data.probe.errors],
      observations: [...data.probe.observations],
      limitations: [...data.probe.limitations],
    },
  })
}

type LanesMode = 'failover' | 'exact' | 'fusion'

const FUSION_RUNS_KEY = 'runtime:fusion-runs'
const FUSION_RUNS_TOPIC = 'fusion_run_status'
const fusionStatusText = { running: '진행 중', completed: '완료', failed: '실패' } as const
const fusionStageText: ReadonlyMap<string, string> = new Map([
  ['panel', '패널 응답 수집'],
  ['judge', '판정 중'],
  ['computed', '판정 결과 수신'],
  ['recording_evidence', '증거 기록 중'],
])

function loadFusion(reason: 'mount' | 'manual' | 'sse') {
  if (!canAccessMemberWorkspace(authSession.peek())) return
  return resourceCache.fetch(
    FUSION_RUNS_KEY,
    (signal) => apiGet('/api/v1/dashboard/fusion-runs', { signal, decode: parseFusionRunsResponse }),
    { ttlMs: 15_000, topics: [FUSION_RUNS_TOPIC], reason },
  )
}

function FusionRunSnapshot({ row, epoch }: { row: FusionRunRecord; epoch: number }) {
  const current = sessionEpoch.value === epoch && canAccessMemberWorkspace(authSession.value)
  const [read, setRead] = useState<Result<unknown, ApiError> | null>(null)
  useEffect(() => {
    if (!current) return
    const controller = new AbortController()
    void apiGet(`/api/v1/dashboard/fusion-runs/${encodeURIComponent(row.runId)}`, {
      signal: controller.signal,
    }).then((result) => {
      if (!controller.signal.aborted && isEpochCurrent(epoch)) setRead(result)
    })
    return () => controller.abort()
  }, [row.runId, epoch, current])

  if (!current) return null
  if (read === null) {
    return html`<p role="status" className="inline-flex items-center gap-2"><${InlineSpinner} size="xs" />실행 상세 불러오는 중…</p>`
  }
  return html`
    ${read.ok
      ? html`<p className="ap-muted">상세를 열 때 읽은 스냅샷입니다.</p>`
      : html`<div className="ap-error" role="alert">실행 상세 조회 실패. 아래는 목록에서 마지막으로 읽은 값입니다. ${read.error.message}</div>`}
    <${StructuredPayloadView}
      value=${read.ok ? read.value : row}
      defaultCollapsed=${false}
      testId="lane-run-inspect-payload"
    />
  `
}

interface LaneConfigSource {
  readonly sourceText: string
  readonly sourceRevision: string
  readonly sourcePath: string
  readonly epoch: number
  readonly generation: number
  readonly signal: AbortSignal
}

function isCurrentLaneSource(source: LaneConfigSource): boolean {
  return !source.signal.aborted
    && isEpochCurrent(source.epoch)
    && source.generation === runtimeTomlSourceGeneration.peek()
}

type ConfigWriteKind = 'lane-apply' | 'routing' | 'assignment' | 'api-concurrency'
type ConfigWriteReceipt = Awaited<ReturnType<typeof patchRuntimeAssignment>>

function configCommitWarnings(receipt: CommittedRuntimeTomlConfig, kind: ConfigWriteKind): string[] {
  const { commit, application } = receipt
  const warnings = commit.warnings.map(warning => warning.detail)
  if (commit.durability === 'unconfirmed') warnings.push(`디스크 기록을 확인하지 못했어요: ${commit.durability_detail}`)
  if (application.routing.requires_restart) warnings.push('라우팅 변경은 서버를 다시 시작해야 적용돼요.')
  if (kind === 'lane-apply') {
    const registry = application.exact_output_registry
    if (registry.status === 'unpublished') warnings.push('Exact Output 레인은 서버를 다시 시작해야 적용돼요.')
    if (registry.status === 'kept') warnings.push(`Exact Output 레인은 이전 설정으로 실행돼요: ${registry.reason}`)
  }
  return warnings
}

type ProbeFilter = 'all' | 'active_lane' | 'outside_lane'

interface ProbePartitionRow extends RuntimeProbeProviderRow {
  readonly scopeBand: 'active_lane' | 'outside_lane'
}

export function partitionProbeRows(
  resolved: RuntimeResolvedPayload | null,
  probe: RuntimeProbePayload | null,
): { readonly active: readonly ProbePartitionRow[]; readonly outside: readonly ProbePartitionRow[]; readonly all: readonly ProbePartitionRow[] } {
  const activeRuntimeIds = new Set<string>()
  if (resolved) {
    if (resolved.default_runtime) activeRuntimeIds.add(resolved.default_runtime.id)
    for (const lane of resolved.lanes ?? []) {
      for (const id of lane.runtime_ids ?? []) activeRuntimeIds.add(id)
    }
  }
  const active: ProbePartitionRow[] = []
  const outside: ProbePartitionRow[] = []
  for (const row of probe?.probe?.providers ?? []) {
    const band = activeRuntimeIds.has(row.runtime_id) ? 'active_lane' : 'outside_lane'
    const tagged: ProbePartitionRow = { ...row, scopeBand: band }
    if (band === 'active_lane') active.push(tagged)
    else outside.push(tagged)
  }
  return { active, outside, all: [...active, ...outside] }
}

/**
 * What the default route and a Keeper assignment may name: a declared lane or
 * a runtime. The server looks a lane up first, so a lane id of the same
 * spelling wins over a runtime id (`Runtime.resolve_assignment_in`), and the
 * default route takes a lane too. The document also lists, as lanes not
 * declared, the bare runtime ids that assignments resolve through: one of
 * those is offered as the runtime it is.
 */
export interface RoutingTargetCandidate {
  readonly id: string
  readonly kind: 'runtime' | 'lane'
}

const ROUTING_SUGGESTIONS_ID = 'lane-routing-target-candidates'
const MEDIA_VISION_SUGGESTIONS_ID = 'lane-media-vision-candidates'
const MEDIA_IMAGE_SUGGESTIONS_ID = 'lane-media-image-candidates'
const NO_HELD_TARGET = { current: '', saved: '' } as const

interface TargetSuggestion {
  readonly value: string
  readonly label: string
}

function laneSuggestionLabel(id: string): string {
  return `${id} (레인)`
}

function suggestionList(id: string, suggestions: readonly TargetSuggestion[]) {
  return html`
    <datalist id=${id}>
      ${suggestions.map((s) => html`<option key=${s.value} value=${s.value} label=${s.label} />`)}
    </datalist>
  `
}

export function routingTargetCandidates(
  runtimeIds: readonly string[],
  lanes: readonly { readonly id: string; readonly declared: boolean }[] | undefined,
): readonly RoutingTargetCandidate[] {
  const seen = new Set<string>()
  const candidates: RoutingTargetCandidate[] = []
  const add = (id: string, kind: 'runtime' | 'lane'): void => {
    if (id === '' || seen.has(id)) return
    seen.add(id)
    candidates.push({ id, kind })
  }
  for (const lane of lanes ?? []) if (lane.declared) add(lane.id, 'lane')
  for (const id of runtimeIds) add(id, 'runtime')
  return candidates
}

function resolveInitialMode(entityTab?: string): LanesMode {
  const t = (entityTab ?? '').trim().toLowerCase()
  if (t === 'exact' || t === 'fusion') return t
  const routeMode = currentRoute.peek().query.mode?.toLowerCase()
  if (routeMode === 'exact' || routeMode === 'fusion') return routeMode
  if (typeof window !== 'undefined') {
    const mode = new URLSearchParams(window.location.search).get('mode')?.toLowerCase()
    if (mode === 'exact' || mode === 'fusion') return mode
  }
  return 'failover'
}

function statusPillStyle(status: string) {
  const s = status.toLowerCase()
  if (s === 'reachable' || s === 'succeeded' || s === 'completed' || s === 'approved' || s === 'committed') {
    return { background: 'var(--ok-soft)', border: '1px solid var(--ok-border)', color: 'var(--ok-fg)' }
  }
  if (s === 'running' || s === 'warming_up') {
    return { background: 'var(--info-soft)', border: '1px solid var(--info-border)', color: 'var(--info-fg)' }
  }
  if (s === 'cancelled' || s === 'superseded' || s === 'deferred') {
    return { background: 'var(--warn-soft)', border: '1px solid var(--warn-border)', color: 'var(--warn-fg)' }
  }
  return { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' }
}

export function LanesTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const adminLocked = !canAccessAdmin(session)
  const canAdminLocalConfig = !adminLocked
  const canLaunchFusion = canReadMember
  const [mode, setMode] = useState<LanesMode>(() => resolveInitialMode(props.entityTab))
  const viewTabs = useManualTabs(mode)
  // null until the person picks a band; see `probeFilter` below.
  const [pickedProbeFilter, setProbeFilter] = useState<ProbeFilter | null>(null)
  const [laneConfigOpen, setLaneConfigOpen] = useState(false)
  const [banner, setBanner] = useState<{ kind: 'err' | 'lane-source-error' | 'write-warning'; text: string } | null>(null)
  const [busy, setBusy] = useState<string | null>(null)

  // Failover inline routing/assignment & optional [runtime.media] override form state
  const [defaultRouteInput, setDefaultRouteInput] = useState('')
  const [assignKeeper, setAssignKeeper] = useState('')
  const [assignRuntime, setAssignRuntime] = useState('')
  const [mediaVisionReaderInput, setMediaVisionReaderInput] = useState('')
  const [mediaImageGenInput, setMediaImageGenInput] = useState('')
  const mediaInputsDirty = useRef(false)
  const [sourceRevision, setSourceRevision] = useState<string | null>(null)
  const [rawConfig, setRawConfig] = useState<LaneConfigSource | null>(null)
  const sourceRead = useRef<AbortController | null>(null)
  const previewRequest = useRef<AbortController | null>(null)
  const inspectRequest = useRef<AbortController | null>(null)
  const configWriteRef = useRef<{ readonly epoch: number } | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])
  const epoch = sessionEpoch.value
  const sourceGeneration = runtimeTomlSourceGeneration.value
  const observedSourceGeneration = useRef(sourceGeneration)
  const routeModeQuery = currentRoute.value.query.mode?.toLowerCase()

  useEffect(() => {
    if (routeModeQuery === 'failover' || routeModeQuery === 'exact' || routeModeQuery === 'fusion') {
      setMode(routeModeQuery)
    }
  }, [routeModeQuery])

  // Visual Runtime Lane CRUD state (/api/v1/runtime/config/raw + /raw/preview)
  const [laneEditor, setLaneEditor] = useState<{
    readonly mode: 'create' | 'edit'
    readonly kind: EditableLaneKind
    readonly id: string
    readonly candidates: readonly string[]
    readonly newCandidate: string
    readonly maxOutputTokens: string
    readonly maxOutputTokensEdited: boolean
  } | null>(null)
  const [laneDeleteConfirm, setLaneDeleteConfirm] = useState<{
    readonly kind: EditableLaneKind
    readonly id: string
  } | null>(null)
  const [lanePreview, setLanePreview] = useState<{
    readonly source: LaneConfigSource
    readonly nextToml: string
    readonly diff: string
    readonly canSave: boolean
    readonly runtimeValidation: string | null
    readonly exactOutputWarnings: readonly string[]
    readonly validationIssues: readonly string[]
    readonly label: string
  } | null>(null)
  const [laneCasConflict, setLaneCasConflict] = useState<string | null>(null)
  const [concurrencyDraft, setConcurrencyDraft] = useState<{
    runtimeId: string
    value: string
    initialValue: string
    source: LaneConfigSource
  } | null>(null)

  // Exact Output pagination & filter state
  const [runKindFilter, setRunKindFilter] = useState<'all' | LaneRunKind>('all')
  const [cursorStack, setCursorStack] = useState<readonly { startedAt: number; runId: string }[]>([])
  const currentCursor = cursorStack[cursorStack.length - 1] ?? null

  // Fusion launch modal state
  const [fusionModalOpen, setFusionModalOpen] = useState(false)
  const [fusionKeeper, setFusionKeeper] = useState('')
  const [fusionPrompt, setFusionPrompt] = useState('')
  const [fusionPreset, setFusionPreset] = useState('')
  const [fusionTopology, setFusionTopology] = useState<FusionTopology>('simple')
  const [fusionWebTools, setFusionWebTools] = useState(false)

  const resolvedObs = resourceCache.observe<RuntimeResolvedPayload>('runtime:resolved').value
  const probeObs = resourceCache.observe<RuntimeProbePayload>('runtime:probe').value

  const exactKey = `runtime:exact-runs:${runKindFilter}:${currentCursor ? `${currentCursor.startedAt}:${currentCursor.runId}` : 'head'}`
  const exactObs = resourceCache.observe<LaneRunsResponse>(exactKey).value
  const fusionObs = resourceCache.observe<DashboardFusionRunsResponse>(FUSION_RUNS_KEY).value

  const discardLanePreview = () => {
    previewRequest.current?.abort()
    setLanePreview(null)
    setBusy((action) => action === 'lane-preview' ? null : action)
  }

  const hasLocalConfigAdmin = (): boolean => canAccessAdmin(authSession.peek())

  const laneEditActiveRef = useRef(false)
  laneEditActiveRef.current = lanePreview !== null || laneEditor !== null || laneDeleteConfirm !== null
    || (concurrencyDraft !== null && concurrencyDraft.value !== concurrencyDraft.initialValue)
    || busy === 'api-concurrency' || busy === 'lane-apply'

  const loadResolved = (reason: 'mount' | 'sse' | 'manual') =>
    resourceCache.fetch<RuntimeResolvedPayload>(
      'runtime:resolved',
      loadRuntimeResolved,
      { ttlMs: 15_000, topics: ['runtime', 'runtime_resolved', 'config'], reason },
    )

  const loadFailover = (forceProbe = false, reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    const curSession = authSession.peek()
    if (reason !== 'sse') {
      sourceRead.current?.abort()
      discardLanePreview()
      setRawConfig(null)
      setSourceRevision(null)
    }
    if (!canAccessMemberWorkspace(curSession)) {
      setBanner((previous) => previous?.kind === 'lane-source-error' ? null : previous)
      return
    }
    const startEpoch = currentSessionEpoch()
    const jobs: Promise<unknown>[] = [
      loadResolved(reason),
      resourceCache.fetch<RuntimeProbePayload>(
        'runtime:probe',
        async (signal) => {
          const res = await fetchRelayQuery<LanesTabRuntimeProbeQuery>(
            lanesTabRuntimeProbeQuery,
            forceProbe ? { force: true } : {},
            { signal },
          )
          if (!res.ok) return res
          return mapRuntimeProbeData(res.value.runtimeProbe)
        },
        { ttlMs: 20_000, topics: ['runtime_probe'], reason: forceProbe ? 'manual' : reason },
      ),
    ]
    void Promise.all(jobs).then(() => {
      if (isEpochCurrent(startEpoch)) markViewSynced()
    })
    if (!canAccessAdmin(curSession)) {
      setBanner((previous) => previous?.kind === 'lane-source-error' ? null : previous)
      return
    }
    // Preserve an active operator edit/preview/CAS apply across background SSE
    // invalidations so the edit base and source signal stay intact.
    if (reason === 'sse' && laneEditActiveRef.current) {
      return
    }
    sourceRead.current?.abort()
    const read = new AbortController()
    sourceRead.current = read
    const readEpoch = currentSessionEpoch()
    const readGeneration = runtimeTomlSourceGeneration.peek()
    void fetchRelayQuery<LanesTabRuntimeConfigRawQuery>(
      lanesTabRuntimeConfigRawQuery,
      {},
      { signal: read.signal },
    ).then((res) => {
      if (read.signal.aborted || !isEpochCurrent(readEpoch)
        || readGeneration !== runtimeTomlSourceGeneration.peek()) return
      if (!res.ok) {
        setBanner({ kind: 'lane-source-error', text: `runtime.toml 원본 조회 실패: ${res.error.message}` })
        return
      }
      const raw = res.value.runtimeConfigRaw
      if (raw && typeof raw.sourceRevision === 'string' && raw.sourceRevision.length > 0) {
        setSourceRevision(raw.sourceRevision)
        if (typeof raw.sourceText === 'string' && typeof raw.path === 'string' && raw.path.length > 0) {
          setRawConfig({
            sourceText: raw.sourceText,
            sourceRevision: raw.sourceRevision,
            sourcePath: raw.path,
            epoch: readEpoch,
            generation: readGeneration,
            signal: read.signal,
          })
          setBanner((previous) => previous?.kind === 'lane-source-error' ? null : previous)
          return
        }
      }
      setBanner({ kind: 'lane-source-error', text: 'runtime.toml 원본의 경로, 리비전 또는 내용을 받지 못했습니다.' })
    })
  }

  const loadExact = (reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    if (!canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const query = {
      limit: 50,
      runKind: runKindFilter === 'all' ? undefined : runKindFilter,
      before: currentCursor ?? undefined,
    }
    void resourceCache.fetch<LaneRunsResponse>(
      exactKey,
      (signal) => loadLaneRunsPage(query, signal),
      { ttlMs: 15_000, topics: ['exact_lane_runs'], reason },
    ).then(() => {
      if (isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  useEffect(() => {
    setBusy(null)
    discardLanePreview()
    setRawConfig(null)
    setSourceRevision(null)
    setLaneEditor(null)
    setLaneDeleteConfirm(null)
    setLaneCasConflict(null)
    return () => {
      sourceRead.current?.abort()
      previewRequest.current?.abort()
      inspectRequest.current?.abort()
    }
  }, [epoch])

  useEffect(() => {
    if (canAdminLocalConfig) return
    sourceRead.current?.abort()
    previewRequest.current?.abort()
    discardLanePreview()
    setRawConfig(null)
    setSourceRevision(null)
    setLaneEditor(null)
    setLaneDeleteConfirm(null)
    setLaneCasConflict(null)
  }, [canAdminLocalConfig])

  useEffect(() => {
    if (adminLocked) inspectRequest.current?.abort()
  }, [adminLocked])

  useEffect(() => {
    if (!canLaunchFusion) setFusionModalOpen(false)
  }, [canLaunchFusion])

  useEffect(() => {
    if (mode === 'failover') loadFailover(false, 'mount')
    else if (mode === 'exact') loadExact('mount')
  }, [mode, runKindFilter, currentCursor, epoch, session.kind, canReadMember, adminLocked])

  useEffect(() => {
    if (observedSourceGeneration.current === sourceGeneration) return
    observedSourceGeneration.current = sourceGeneration
    if (mode !== 'failover' || !canAdminLocalConfig) return
    const wasEditing = laneEditActiveRef.current
    loadFailover(false, 'manual')
    if (wasEditing) {
      setLaneCasConflict('다른 저장 요청이 원본에 영향을 줄 수 있어요. 새 원본에서 미리보기를 다시 확인하세요.')
    }
  }, [sourceGeneration, mode, canAdminLocalConfig])

  useEffect(() => {
    if (mode === 'fusion') return
    let disposed = false
    let timer: ReturnType<typeof setTimeout> | null = null
    const watchedTopics = mode === 'failover'
      ? new Set(['runtime', 'runtime_resolved', 'runtime_probe', 'config', 'dataset_invalidation'])
      : new Set(['exact_lane_runs', 'goal_projection_changed', 'verification_requests', 'dataset_invalidation'])
    const refreshMode = () => {
      if (disposed || !isEpochCurrent(epoch)) return
      if (mode === 'failover') loadFailover(false, 'sse')
      else loadExact('sse')
    }
    const schedule = () => {
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        refreshMode()
      }, 400)
    }
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watchedTopics.has(topic))) {
        schedule()
      }
    })
    const unsubscribeReconnect = subscribeObserverReconnect(refreshMode)
    const unsubscribeResync = subscribeObserverResync(refreshMode)
    return () => {
      disposed = true
      if (timer !== null) clearTimeout(timer)
      unsubscribeFrames()
      unsubscribeReconnect()
      unsubscribeResync()
    }
  }, [mode, runKindFilter, currentCursor, epoch, session.kind, canReadMember, adminLocked])

  useEffect(() => {
    if (mode !== 'fusion' || !canReadMember) return
    let disposed = false
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).includes(FUSION_RUNS_TOPIC)) void loadFusion('sse')
    })
    const recover = () => {
      resourceCache.invalidateKey(FUSION_RUNS_KEY)
      queueMicrotask(() => {
        // Observer also invalidates the shared cache on reconnection.
        if (!disposed && isEpochCurrent(epoch)) void loadFusion('sse')
      })
    }
    const unsubscribeReconnect = subscribeObserverReconnect(recover)
    const unsubscribeResync = subscribeObserverResync(recover)
    void loadFusion('mount')
    return () => {
      disposed = true
      unsubscribeFrames()
      unsubscribeReconnect()
      unsubscribeResync()
    }
  }, [mode, epoch, canReadMember])

  const resolvedData = resolvedObs.kind === 'value' ? resolvedObs.data : null
  const probeData = probeObs.kind === 'value' ? probeObs.data : null
  // The probe list opens on the runtimes the lanes use: those are the ones a
  // Keeper calls, and the others are one click away. Which runtimes the lanes
  // use comes from the runtime document; until it is read every row would
  // fall outside, so the list opens on all of them.
  const probeFilter: ProbeFilter = pickedProbeFilter ?? (resolvedData === null ? 'all' : 'active_lane')

  useEffect(() => {
    if (resolvedData) {
      if (!defaultRouteInput && resolvedData.default_route) {
        setDefaultRouteInput(resolvedData.default_route)
      }
      if (!assignKeeper && resolvedData.assignments?.[0]) {
        setAssignKeeper(resolvedData.assignments[0].keeper)
      }
      if (!fusionKeeper && resolvedData.assignments?.[0]) {
        setFusionKeeper(resolvedData.assignments[0].keeper)
      }
    }
  }, [resolvedData])

  const runtimeById = useMemo(() => {
    const map = new Map<string, RuntimeResolution>()
    for (const rt of resolvedData?.runtimes ?? []) {
      map.set(rt.id, rt)
    }
    return map
  }, [resolvedData])

  const attentionProviders = useMemo(
    () => restingProviderIds(resolvedData?.runtimes ?? []),
    [resolvedData],
  )

  const probePartition = useMemo(
    () => partitionProbeRows(resolvedData, probeData),
    [resolvedData, probeData],
  )

  const filteredProbes = useMemo(() => {
    if (probeFilter === 'active_lane') return probePartition.active
    if (probeFilter === 'outside_lane') return probePartition.outside
    return probePartition.all
  }, [probePartition, probeFilter])

  const activeFailed = useMemo(
    () => probePartition.active.filter((p) => p.reachable === false).length,
    [probePartition.active],
  )
  const outsideFailed = useMemo(
    () => probePartition.outside.filter((p) => p.reachable === false).length,
    [probePartition.outside],
  )

  const exactColumns = useMemo<readonly DataTableColumn<LaneRunSummary>[]>(() => [
    {
      id: 'run_id',
      header: 'Run ID',
      cell: (r) => html`<span className="mono" style=${{ fontSize: 'var(--fs-11)' }}>${r.runId.slice(0, 14)}</span>`,
    },
    {
      id: 'kind',
      header: '종류',
      sortable: true,
      sortValue: (r) => r.runKind,
      cell: (r) => html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--info-fg)' }}>${r.runKind}</span>`,
    },
    {
      id: 'lane',
      header: '레인',
      sortable: true,
      sortValue: (r) => r.lane,
      cell: (r) => html`<span className="mono" style=${{ fontSize: 'var(--fs-12)' }}>${r.lane}</span>`,
    },
    {
      id: 'actor',
      header: 'Actor',
      cell: (r) => html`<${KeeperBadge} id=${r.actor} size="sm" />`,
    },
    {
      id: 'status',
      header: '상태',
      sortable: true,
      sortValue: (r) => r.status,
      cell: (r) => {
        const gap = laneRunCompletionGap(r)
        return html`
          <span className="mono" style=${{ ...statusPillStyle(r.status), padding: 'var(--sp-0) var(--sp-2)', borderRadius: 'var(--radius-pill)', fontSize: 'var(--fs-11)' }}>
            ${r.status}
          </span>
          ${gap && html`<span className="mono" style=${{ marginLeft: 'var(--sp-1)', fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>실제 결과 ${gap.intendedStatus}</span>`}
        `
      },
    },
    {
      id: 'elapsed',
      header: '소요(s)',
      numeric: true,
      observed: (r) => toObservedNumber(r.elapsedSeconds, true),
      formatValue: (v) => `${Number(v).toFixed(2)}s`,
    },
    {
      id: 'started',
      header: '시작 시각',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.startedAt,
      cell: (r) => html`<span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${formatUnixTime(r.startedAt)}</span>`,
    },
  ], [])

  const fusionStale = fusionObs.kind === 'value' && fusionObs.stale
  const fusionLive = observerConnected.value && !fusionStale
  const fusionColumns = useMemo<readonly DataTableColumn<FusionRunRecord>[]>(() => [
    {
      id: 'run_id',
      header: 'Run ID',
      cell: (r) => html`<span className="mono" style=${{ fontSize: 'var(--fs-11)' }}>${r.runId.slice(0, 14)}</span>`,
    },
    {
      id: 'keeper',
      header: 'Keeper',
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} size="sm" />`,
    },
    {
      id: 'preset',
      header: '프리셋',
      sortable: true,
      accessor: (r) => r.preset,
    },
    {
      id: 'topology',
      header: '토폴로지',
      sortable: true,
      sortValue: (r) => r.topology,
      cell: (r) => html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--brass-1)' }}>${r.topology}</span>`,
    },
    {
      id: 'status',
      header: '상태',
      sortable: true,
      sortValue: (r) => r.status,
      cell: (r) => {
        const stage = r.stage && (fusionStageText.get(r.stage) ?? r.stage)
        const accepted = r.status === 'running' && r.stage === 'accepted'
        return html`
          <span className="inline-flex items-center gap-1" style=${{ ...statusPillStyle(r.status), padding: 'var(--sp-0) var(--sp-2)', borderRadius: 'var(--radius-pill)', fontSize: 'var(--fs-12)', fontWeight: 600 }}>
            ${r.status === 'running' && !accepted && fusionLive && html`<${InlineSpinner} size="xs" />`}
            ${accepted ? '접수됨' : fusionStatusText[r.status]}
          </span>
          ${r.status === 'running' && !accepted && stage && html`<span className="ml-2">${stage}</span>`}
          ${r.status === 'failed' && r.error && html`<div style=${{ color: 'var(--err-fg)' }}>${r.error}</div>`}
        `
      },
    },
    {
      id: 'started',
      header: '시작 시각',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.startedAt,
      cell: (r) => html`<span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${formatUnixTime(r.startedAt)}</span>`,
    },
    {
      id: 'duration',
      header: '소요 시간',
      numeric: true,
      cell: (r) => r.status !== 'running' && r.finishedAt !== undefined
        ? formatDuration(r.finishedAt - r.startedAt)
        : '—',
    },
  ], [fusionLive])

  useEffect(() => {
    if (mediaInputsDirty.current) return
    if (rawConfig) {
      const parsed = parseRuntimeMediaOverridesFromToml(rawConfig.sourceText)
      setMediaVisionReaderInput(parsed.visionReader ?? '')
      setMediaImageGenInput(parsed.imageGenerator ?? '')
    } else if (resolvedData?.media) {
      setMediaVisionReaderInput(resolvedData.media.vision_reader ?? '')
      setMediaImageGenInput(resolvedData.media.image_generator ?? '')
    }
  }, [rawConfig, resolvedData])

  const declaredTomlLanes = useMemo<readonly ParsedTomlLane[]>(() => {
    if (rawConfig) return parseLanesFromToml(rawConfig.sourceText)
    if (!resolvedData) return []
    return (resolvedData.lanes ?? []).map((lane) => ({
      kind: 'failover' as const,
      id: lane.id,
      candidates: lane.runtime_ids ?? [],
    }))
  }, [rawConfig, resolvedData])

  const availableRuntimeIds = useMemo<readonly string[]>(() => {
    // Probe rows provide a fallback while the resolved configuration is
    // unavailable. A cached probe can still contain a deleted runtime.
    const ids = resolvedData
      ? (resolvedData.runtimes ?? []).map((runtime) => runtime.id)
      : (probeData?.probe?.providers ?? []).map((provider) => provider.runtime_id)
    return [...new Set(ids.filter(Boolean))]
  }, [resolvedData, probeData])

  // The slot table answers "is a runtime held by its account's request
  // limit". A runtime with no limit and no traffic has nothing to say there.
  const limitedAdmission = useMemo(
    () =>
      (resolvedData?.provider_admission ?? []).filter(({ admission }) =>
        admission.enforced_for_runtime
        || (admission.snapshot !== null
          && (admission.snapshot.active > 0 || admission.snapshot.queue_length > 0))),
    [resolvedData],
  )

  const routingTargets = useMemo(
    () => routingTargetCandidates(availableRuntimeIds, resolvedData?.lanes),
    [availableRuntimeIds, resolvedData?.lanes],
  )

  // The default route, the assignment and the media overrides suggest what is
  // known to answer (runtime-target-offer.ts); each input still takes any id
  // typed by hand. Without the runtime document nothing is known, so every
  // target is suggested.
  const routingSuggestions = useMemo<readonly TargetSuggestion[]>(() => {
    if (resolvedData === null) {
      return routingTargets.map((target) => ({ value: target.id, label: target.kind === 'lane' ? laneSuggestionLabel(target.id) : target.id }))
    }
    const offer = runtimeTargetOffer(routingTargets.map((target) => target.id), resolvedData, NO_HELD_TARGET, '')
    return [
      ...offer.lanes.map((lane) => ({ value: lane.id, label: laneSuggestionLabel(lane.id) })),
      ...offer.runtimes.map((rt) => ({ value: rt.id, label: targetChoiceLabel({ kind: 'runtime', runtime: rt }) })),
    ]
  }, [resolvedData, routingTargets])

  const mediaSuggestions = useMemo(() => {
    type DocumentRuntime = RuntimeResolvedPayload['runtimes'][number]
    const suggest = (
      wanted: (caps: RuntimeMediaCapabilities) => boolean,
      usable: (rt: DocumentRuntime) => boolean,
    ): readonly TargetSuggestion[] =>
      resolvedData === null
        ? availableRuntimeIds.map((id) => ({ value: id, label: id }))
        : resolvedData.runtimes
            .filter((rt) => usable(rt) && wanted(resolveRuntimeMediaCapabilities(rt)))
            .map((rt) => ({ value: rt.id, label: `${rt.model} (${rt.provider})` }))
    return {
      // The vision tool records each answer, so a vision runtime is suggested
      // once it is known to answer.
      vision: suggest((caps) => caps.visionInput, runtimeAnswers),
      // Image generation records no answer (keeper_generate_image.ml has no
      // Runtime_candidate_standing.observe), so an image runtime never reads
      // verified. It is suggested unless its standing holds calls back.
      image: suggest((caps) => caps.imageOutput, (rt) => !holdsCallsBack(rt.standing)),
    }
  }, [resolvedData, availableRuntimeIds])

  const previewProposedLaneToml = async (nextToml: string, label: string) => {
    if (!hasLocalConfigAdmin()) return
    const snapshot = rawConfig
    if (!snapshot || !isCurrentLaneSource(snapshot)) {
      setBanner({ kind: 'err', text: 'runtime.toml 원본을 불러오지 못해 미리보기를 실행할 수 없습니다.' })
      return
    }
    discardLanePreview()
    const request = new AbortController()
    previewRequest.current = request
    setBusy('lane-preview')
    setBanner(null)
    setLaneCasConflict(null)
    const res = await apiMutate<{
      readonly ok?: boolean
      readonly can_save?: boolean
      readonly runtime_validation?: string | null
      readonly exact_output_warnings?: readonly string[]
      readonly validation?: {
        readonly issues?: readonly {
          readonly severity?: string
          readonly key?: string
          readonly detail?: string
          readonly message?: string
        }[]
      }
    }>('POST', '/api/v1/runtime/config/raw/preview', { source_text: nextToml }, { signal: request.signal })
    if (request.signal.aborted || !isCurrentLaneSource(snapshot)) return
    setBusy(null)
    if (!res.ok) {
      setBanner({ kind: 'err', text: `레인 검증 미리보기 실패: ${res.error.message}` })
      return
    }
    const rawIssues = Array.isArray(res.value.validation?.issues) ? res.value.validation.issues : []
    const validationIssues = rawIssues
      .map((issue) => {
        const sev = typeof issue.severity === 'string' && issue.severity.trim() ? `[${issue.severity.trim()}] ` : ''
        const key = typeof issue.key === 'string' && issue.key.trim() ? `${issue.key.trim()}: ` : ''
        const detail = typeof issue.detail === 'string' && issue.detail.trim()
          ? issue.detail.trim()
          : typeof issue.message === 'string' && issue.message.trim()
            ? issue.message.trim()
            : ''
        return `${sev}${key}${detail}`.trim()
      })
      .filter(Boolean)
    const diff = buildLaneUnifiedDiff(snapshot.sourceText, nextToml, snapshot.sourcePath)
    setLanePreview({
      source: snapshot,
      nextToml,
      diff,
      canSave: res.value.can_save === true,
      runtimeValidation: typeof res.value.runtime_validation === 'string' && res.value.runtime_validation.trim()
        ? res.value.runtime_validation.trim()
        : null,
      exactOutputWarnings: Array.isArray(res.value.exact_output_warnings)
        ? res.value.exact_output_warnings.filter((warning) => typeof warning === 'string' && warning.trim().length > 0)
        : [],
      validationIssues,
      label,
    })
  }

  const handlePreviewLaneEditor = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!laneEditor || !rawConfig) return
    const updateMaxTokens = laneEditor.kind === 'exact_output'
      && (laneEditor.mode === 'create' || laneEditor.maxOutputTokensEdited)
    const maxTokensText = laneEditor.maxOutputTokens.trim()
    const parsedMaxTokens = updateMaxTokens && maxTokensText ? Number.parseInt(maxTokensText, 10) : null
    if (
      updateMaxTokens
      && maxTokensText
      && (!Number.isSafeInteger(parsedMaxTokens) || (parsedMaxTokens ?? 0) <= 0)
    ) {
      setBanner({ kind: 'err', text: 'max_output_tokens는 양의 정수를 입력하세요.' })
      return
    }
    const upserted = upsertLaneInToml(rawConfig.sourceText, {
      kind: laneEditor.kind,
      id: laneEditor.id,
      candidates: laneEditor.candidates,
      maxOutputTokens: updateMaxTokens ? parsedMaxTokens : undefined,
    })
    if (!upserted.ok) {
      setBanner({ kind: 'err', text: upserted.error })
      return
    }
    await previewProposedLaneToml(
      upserted.value,
      `${laneEditor.mode === 'create' ? '생성' : '수정'}: ${laneEditor.id.trim()} (${laneEditor.kind})`,
    )
  }

  const handlePreviewLaneDelete = async (kind: EditableLaneKind, id: string) => {
    if (!rawConfig) return
    const deleted = deleteLaneFromToml(rawConfig.sourceText, kind, id)
    if (!deleted.ok) {
      setBanner({ kind: 'err', text: deleted.error })
      return
    }
    await previewProposedLaneToml(deleted.value, `삭제: ${id} (${kind})`)
  }

  const handlePreviewMediaOverrides = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!rawConfig) return
    const updated = upsertRuntimeMediaOverridesInToml(rawConfig.sourceText, {
      visionReader: mediaVisionReaderInput.trim() || null,
      imageGenerator: mediaImageGenInput.trim() || null,
    })
    if (!updated.ok) {
      setBanner({ kind: 'err', text: updated.error })
      return
    }
    await previewProposedLaneToml(updated.value, '[runtime.media] 오버라이드')
  }

  const runConfigWrite = async (
    kind: ConfigWriteKind,
    write: (options: RuntimeTomlRequestOptions) => Promise<ConfigWriteReceipt>,
    successText: string,
    afterCommit?: () => void,
  ) => {
    if (!hasLocalConfigAdmin()) return
    const epoch = currentSessionEpoch()
    if (configWriteRef.current?.epoch === epoch) return
    const attempt = { epoch }
    configWriteRef.current = attempt
    const boundToScreen = () => mountedRef.current && isEpochCurrent(epoch) && hasLocalConfigAdmin()
    let dispatched = false
    setBusy(kind)
    setBanner(null)
    setLaneCasConflict(null)
    try {
      const receipt = await write({
        onCommitted: () => {
          // The sender reloads on its own response; other editors handle the generation.
          if (boundToScreen()) observedSourceGeneration.current = runtimeTomlSourceGeneration.peek()
        },
        beforeDispatch: () => {
          if (!boundToScreen()) throw new Error('설정을 열었던 세션이 바뀌었어요.')
          dispatched = true
        },
      })
      if (!boundToScreen()) return
      if ('applied' in receipt) {
        pushShellToast('이미 요청한 값으로 배정되어 있어요.', 'info')
        loadFailover(false, 'manual')
        return
      }
      const warnings = configCommitWarnings(receipt, kind)
      if (warnings.length > 0) {
        setBanner({ kind: 'write-warning', text: `runtime.toml 저장 응답: ${warnings.join(' ')}` })
      } else {
        pushShellToast(successText, 'success')
      }
      afterCommit?.()
      loadFailover(false, 'manual')
    } catch (error) {
      const refusal = error instanceof RuntimeTomlSaveRejected || error instanceof RuntimeTomlRevisionConflict
        || (error instanceof ApiRequestError && error.status === 409)
      if (dispatched && !refusal && isEpochCurrent(epoch)) {
        announceRuntimeTomlWriteUncertain()
        observedSourceGeneration.current = runtimeTomlSourceGeneration.peek()
      }
      if (!boundToScreen()) return
      const detail = error instanceof Error ? error.message : '응답을 확인하지 못했어요.'
      if (error instanceof RuntimeTomlRevisionConflict) {
        setLaneCasConflict(detail)
      } else if (!dispatched || refusal) {
        setBanner({ kind: 'err', text: `runtime.toml 변경이 거절됐어요. ${detail}` })
        if (kind === 'api-concurrency' && error instanceof ApiRequestError && error.status === 409) {
          setConcurrencyDraft(null)
          loadFailover(false, 'manual')
        }
      } else {
        setBanner({ kind: 'err', text: `runtime.toml의 저장 여부를 확인하지 못했어요. 현재 설정을 다시 읽어요. ${detail}` })
        loadFailover(false, 'manual')
      }
    } finally {
      if (configWriteRef.current === attempt) configWriteRef.current = null
      if (boundToScreen()) setBusy((action) => action === kind ? null : action)
    }
  }

  const handleApplyLanePreview = async () => {
    const preview = lanePreview
    if (!preview?.canSave || !isCurrentLaneSource(preview.source)) return
    await runConfigWrite('lane-apply', (options) => saveRuntimeTomlConfig(
      preview.nextToml, preview.source.sourceRevision, {
        ...options,
        expectedSourcePath: preview.source.sourcePath,
        beforeDispatch: () => {
          if (!isCurrentLaneSource(preview.source)) throw new Error('미리보기의 원본이 바뀌었어요.')
          options.beforeDispatch?.()
        },
      },
    ), `레인 변경(${preview.label})이 runtime.toml에 저장됐어요.`, () => {
      discardLanePreview()
      setLaneEditor(null)
      setLaneDeleteConfirm(null)
      mediaInputsDirty.current = false
    })
  }

  const handleSaveDefaultRoute = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    const targetRoute = defaultRouteInput.trim()
    if (!targetRoute) return
    await runConfigWrite('routing', (options) => patchRuntimeRouting('default', targetRoute, options),
      `기본 라우트 ${targetRoute}를 runtime.toml에 저장했어요.`)
  }

  const handleSaveApiConcurrency = async (event: SyntheticEvent) => {
    event.preventDefault()
    const draft = concurrencyDraft
    if (!draft || !isCurrentLaneSource(draft.source)) return
    const limit = Number(draft.value)
    if (!Number.isSafeInteger(limit) || limit <= 0) return
    await runConfigWrite('api-concurrency', (options) => patchRuntimeApiConcurrency(
      draft.runtimeId, limit, draft.source.sourceRevision, {
        ...options,
        beforeDispatch: () => {
          if (!isCurrentLaneSource(draft.source)) throw new Error('런타임 설정이 바뀌었어요. 모델을 다시 선택하세요.')
          options.beforeDispatch?.()
        },
      },
    ), `제공자 계정의 동시 실행 한도를 ${limit}으로 저장했어요.`, () => {
      setConcurrencyDraft(null)
    })
  }

  const handleSaveAssignment = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    const targetKeeper = assignKeeper.trim()
    if (!targetKeeper) return
    const targetRuntime = assignRuntime.trim()
    const prev = resolvedData?.assignments?.find((a) => a.keeper === targetKeeper)
    const prevRuntimeId = prev && prev.assignment_source === 'explicit' ? prev.resolved.id : null
    const expected: KeeperRuntimeAssignmentRevision = sourceRevision
      ? {
          state: 'runtime_config_present',
          source_revision: sourceRevision,
          assignment: prevRuntimeId
            ? { state: 'assigned', runtime_id: prevRuntimeId }
            : { state: 'missing' },
        }
      : { state: 'runtime_config_missing' }
    await runConfigWrite('assignment', (options) =>
      patchRuntimeAssignment(targetKeeper, targetRuntime || null, expected, options),
    `${targetKeeper}의 런타임 배정을 runtime.toml에 저장했어요.`)
  }

  const handleInspectExactRun = async (row: LaneRunSummary) => {
    if (adminLocked) return
    inspectRequest.current?.abort()
    const ctrl = new AbortController()
    inspectRequest.current = ctrl
    props.onInspect({
      title: `Exact Run · ${row.lane}`,
      subtitle: `${row.runId} (${row.status})`,
      kind: 'exact_lane_run',
      data: row,
      render: () => html`<div className="dtable-absent">상세 페이로드 불러오는 중…</div>`,
    })
    const res = await loadLaneRun(row.runId, ctrl.signal)
    if (ctrl.signal.aborted || !canAccessAdmin(authSession.peek())) return
    // A failed detail read keeps the listing row: its status and completion
    // gap are decoded already; only the payloads are missing.
    const record = res.ok ? res.value : null
    const detail: LaneRunSummary = record ?? row
    const errMsg = res.ok ? null : res.error.message
    const gap = laneRunCompletionGap(detail)
    const exact = detail.runKind === 'exact_output' ? detail : null

    props.onInspect({
      title: `Exact Run · ${detail.lane}`,
      subtitle: `${detail.runId} · ${detail.runKind} · ${detail.status}`,
      kind: 'exact_lane_run',
      data: detail,
      render: () => html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
          ${errMsg && html`<div className="ap-error">상세 API 조회 오류: ${errMsg}</div>`}
          <div className="wka-card" style=${{ display: 'grid', gridTemplateColumns: 'repeat(2, minmax(0, 1fr))', gap: 'var(--sp-2)', fontSize: 'var(--fs-12)' }}>
            <div><span style=${{ color: 'var(--fg-3)' }}>Status:</span> <span className="mono">${detail.status}</span></div>
            <div><span style=${{ color: 'var(--fg-3)' }}>Slot:</span> <span className="mono">${detail.selectedSlot ?? '없음'}</span></div>
            ${exact && html`<div><span style=${{ color: 'var(--fg-3)' }}>Origin:</span> <span className="mono">${exact.completionOrigin ?? '없음'}</span></div>`}
            <div><span style=${{ color: 'var(--fg-3)' }}>Subject:</span> <span className="mono">${detail.subjectId ?? '없음'}</span></div>
          </div>

          ${gap && html`
            <div className="wka-card" role="alert" style=${{ borderColor: 'var(--err-border)' }}>
              <h4 style=${{ margin: '0 0 var(--sp-1)', fontSize: 'var(--fs-12)', color: 'var(--err-fg)' }}>${persistenceStateLabel(gap.persistenceState)}</h4>
              <div style=${{ fontSize: 'var(--fs-12)' }}>
                <span style=${{ color: 'var(--fg-3)' }}>실제 결과:</span> <span className="mono">${gap.intendedStatus}</span>
                ${gap.intendedCode !== null && html` · <span className="mono">${gap.intendedCode}</span>: ${gap.intendedDetail ?? ''}`}
              </div>
              <div style=${{ marginTop: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                <span style=${{ color: 'var(--fg-3)' }}>저장 실패 이유:</span> <span className="mono">${gap.persistenceError}</span>
              </div>
            </div>
          `}

          <div className="wka-card">
            <h4 style=${{ margin: '0 0 var(--sp-1)', fontSize: 'var(--fs-12)' }}>스키마 / 페이로드 가용성</h4>
            <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              Input: ${record?.payloadAvailability.input.state ?? 'unobserved'} ·
              Output: ${record === null ? 'unobserved' : (record.payloadAvailability.output?.state ?? 'running (null)')}
            </div>
            ${exact?.code && html`
              <div style=${{ marginTop: 'var(--sp-1)', color: 'var(--err-fg)', fontSize: 'var(--fs-12)' }}>
                ${exact.code}: ${exact.detail ?? ''}
              </div>
            `}
          </div>

          ${exact && html`
            <div className="wka-card">
              <h4 style=${{ margin: '0 0 var(--sp-1)', fontSize: 'var(--fs-12)' }}>슬롯 관측 (Slot Observations)</h4>
              ${exactRunTokenLines(exact.slotObservations, exact.usage, exact.selectedSlot).map(line =>
                html`<div key=${line} className="tnum" style=${{ fontSize: 'var(--fs-12)' }}>${line}</div>`)}
              <${StructuredPayloadView}
                value=${exact.slotObservations ?? { state: 'unobserved' }}
                defaultCollapsed=${false}
                testId="lane-slot-observations"
              />
            </div>
          `}

          <div className="wka-card">
            <h4 style=${{ margin: '0 0 var(--sp-1)', fontSize: 'var(--fs-12)' }}>Raw Output Payload</h4>
            <${StructuredPayloadView}
              value=${record?.output}
              defaultCollapsed=${false}
              emptyText="없음"
              testId="lane-raw-output"
            />
          </div>
        </div>
      `,
    })
  }

  const handleInspectFusionRun = (row: FusionRunRecord) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    inspectRequest.current?.abort()
    props.onInspect({
      title: `Fusion · ${row.preset}`,
      subtitle: `${row.runId} · ${row.topology}`,
      kind: 'fusion_run',
      render: () => html`<${FusionRunSnapshot} key=${row.runId} row=${row} epoch=${epoch} />`,
    })
  }

  const handleLaunchFusion = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAccessMemberWorkspace(authSession.peek())) return
    if (!fusionKeeper.trim() || !fusionPrompt.trim()) return
    const startEpoch = currentSessionEpoch()
    const targetKeeper = fusionKeeper.trim()
    const targetTopology = fusionTopology
    setBusy('fusion')
    setBanner(null)
    const body = {
      prompt: fusionPrompt.trim(),
      topology: targetTopology,
      web_tools: fusionWebTools,
      ...(fusionPreset.trim() ? { preset: fusionPreset.trim() } : {}),
    }
    const res = await apiMutate<unknown>(
      'POST',
      `/api/v1/keepers/${encodeURIComponent(targetKeeper)}/fusion`,
      body,
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (!res.ok) {
      setBanner({ kind: 'err', text: `Fusion 실행 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    pushShellToast(`${targetKeeper} Fusion (${targetTopology}) 실행을 요청했습니다.`, 'success')
    setFusionModalOpen(false)
    setFusionPrompt('')
    loadFusion('manual')
  }

  const exactData = !adminLocked && exactObs.kind === 'value' ? exactObs.data : null
  const fusionData = fusionObs.kind === 'value' ? fusionObs.data : null
  const effectiveLaneConfigOpen = laneConfigOpen
    || laneEditor !== null
    || laneDeleteConfirm !== null
    || lanePreview !== null
    || laneCasConflict !== null

  const renderCapabilityChips = (caps: RuntimeMediaCapabilities, keyPrefix: string) => {
    if (!caps.visionInput && !caps.imageOutput) return null
    return html`
      ${caps.visionInput && html`
        <span
          className="mono rt-cap-chip"
          data-testid=${`${keyPrefix}-cap-vision`}
          title="이 런타임/레인은 이미지 입력(Vision)을 기본 지원합니다"
        >
          Vision
        </span>
      `}
      ${caps.imageOutput && html`
        <span
          className="mono rt-cap-chip rt-cap-chip--gen"
          data-testid=${`${keyPrefix}-cap-image-gen`}
          title="이 런타임/레인은 이미지 생성(Image Gen)을 기본 지원합니다"
        >
          Image Gen
        </span>
      `}
    `
  }

  const renderRuntimeBadge = (runtimeId: string, testId?: string) => {
    const rt = runtimeById.get(runtimeId)
    const badge = rt ? standingBadge(rt.standing) : null
    if (!badge) return null
    return html`
      <span
        data-testid=${testId}
        data-standing-state=${badge.state}
        className="mono"
        style=${{
          ...causeBadgeStyle(badge.tone),
          padding: 'var(--sp-0) var(--sp-1)',
          borderRadius: 'var(--radius-pill)',
          fontSize: 'var(--fs-10)',
          fontWeight: 600,
          whiteSpace: 'nowrap',
        }}
      >
        ${badge.label}
      </span>
    `
  }

  const renderRoutingTargetBadge = (id: string, testId: string) =>
    routingTargets.some((target) => target.id === id && target.kind === 'lane')
      ? null
      : renderRuntimeBadge(id, testId)

  return html`
    <div className="ov" data-testid="runtime-lanes-tab">
      <header className="ov-head">
        <div>
          <h1>모델 라우팅</h1>
        </div>
        <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <div className="ap-viewseg" ...${viewTabs.list} aria-label="레인 모드 선택">
            <button
              type="button"
              ...${viewTabs.tab('failover')}
              className=${`ap-viewbtn ${mode === 'failover' ? 'on' : ''}`}
              onClick=${() => setMode('failover')}
            >
              Failover
            </button>
            <button
              type="button"
              ...${viewTabs.tab('exact')}
              className=${`ap-viewbtn ${mode === 'exact' ? 'on' : ''}`}
              onClick=${() => setMode('exact')}
            >
              Exact Output
            </button>
            <button
              type="button"
              ...${viewTabs.tab('fusion')}
              className=${`ap-viewbtn ${mode === 'fusion' ? 'on' : ''}`}
              onClick=${() => setMode('fusion')}
            >
              Fusion
            </button>
          </div>
          ${mode === 'failover' && canReadMember && html`
            <button type="button" className="btn-ghost" onClick=${() => loadFailover(true, 'manual')}>
              강제 프로브
            </button>
          `}
          ${mode === 'fusion' && canLaunchFusion && html`
            <button type="button" className="btn-primary" onClick=${() => setFusionModalOpen((v) => !v)}>
              + Fusion 실행
            </button>
          `}
        </div>
      </header>

      ${banner && html`
        <div role=${banner.kind === 'write-warning' ? 'status' : 'alert'} className=${banner.kind === 'write-warning' ? 'ap-muted' : 'ap-error'}>
          ${banner.text}
        </div>
      `}

      <div className="ap-tab-body" ...${viewTabs.panel}>
      ${mode === 'failover' && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-4)', minWidth: 0 }}>
          ${(resolvedObs.kind === 'failed' || (canReadMember && probeObs.kind === 'failed')) && html`
            <div className="ap-error" role="alert">
              ${resolvedObs.kind === 'failed' ? `런타임 레인 조회 실패: ${resolvedObs.error.message}` : ''}
              ${resolvedObs.kind === 'failed' && canReadMember && probeObs.kind === 'failed' ? ' · ' : ''}
              ${canReadMember && probeObs.kind === 'failed' ? `런타임 프로브 조회 실패: ${probeObs.error.message}` : ''}
            </div>
          `}
          ${limitedAdmission.length > 0 && html`
            <section className="wka-card" aria-label="제공자 동시 요청 슬롯">
              <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                <h2 style=${{ margin: 0 }}>제공자 동시 요청 슬롯</h2>
                <button type="button" className="btn-ghost" onClick=${() => void loadResolved('manual')}>슬롯 새로 고침</button>
              </div>
              <p className="ap-muted">
                한도가 걸렸거나 요청이 오가는 런타임만 보여요. 제공자 종류, 엔드포인트, 자격 증명이 같은 런타임은 슬롯을 같이 써요.
                ${resolvedObs.kind === 'value' && resolvedObs.stale ? ' 이전 조회 결과예요.' : ''}
              </p>
              <div style=${{ maxHeight: '16rem', overflow: 'auto' }}>
                <table>
                  <thead><tr><th>런타임</th><th>설정 한도</th><th>사용</th><th>빈 슬롯</th><th>대기</th></tr></thead>
                  <tbody>
                    ${limitedAdmission.map(({ runtime_id, admission }) => html`
                      <tr key=${runtime_id}>
                        <td className="mono">${runtime_id}</td>
                        <td>${admission.enforced_for_runtime ? admission.declared_max ?? '미관측' : '미적용'}</td>
                        ${admission.snapshot
                          ? html`<td>${admission.snapshot.active} / ${admission.snapshot.max_slots}</td><td>${admission.snapshot.available}</td><td>${admission.snapshot.queue_length}</td>`
                          : html`<td colSpan="3">미관측</td>`}
                      </tr>
                    `)}
                  </tbody>
                </table>
              </div>
            </section>
          `}
          <section className="ov-kpis" aria-label="레인 프로브 요약">
            <div className="ov-kpi">
              <div className="ov-kpi-k">기본 라우트</div>
              <div className="ov-kpi-v" style=${{ fontSize: 'var(--fs-14)' }}>
                ${resolvedObs.kind === 'value'
                  ? (resolvedData?.default_route ?? '없음')
                  : formatObserved(resolvedObs)}
              </div>
            </div>
            <div className="ov-kpi">
              <div className="ov-kpi-k">활성 레인 프로브 (실패)</div>
              <div className=${`ov-kpi-v ${probeObs.kind === 'failed' || resolvedObs.kind === 'failed' ? 'bad' : probeObs.kind === 'value' ? (activeFailed > 0 ? 'bad' : 'ok') : ''}`}>
                ${probeObs.kind === 'value'
                  ? `${probePartition.active.length} (${activeFailed})`
                  : canReadMember
                    ? formatObserved(probeObs)
                    : '—'}
              </div>
            </div>
            <div className="ov-kpi">
              <div className="ov-kpi-k">외부 레인 프로브 (격리)</div>
              <div className=${`ov-kpi-v ${probeObs.kind === 'failed' ? 'bad' : probeObs.kind === 'value' && outsideFailed > 0 ? 'warn' : ''}`}>
                ${probeObs.kind === 'value'
                  ? `${probePartition.outside.length} (${outsideFailed})`
                  : canReadMember
                    ? formatObserved(probeObs)
                    : '—'}
              </div>
            </div>
            <div className="ov-kpi">
              <div className="ov-kpi-k">선언된 페일오버 레인</div>
              <div className=${`ov-kpi-v ${resolvedObs.kind === 'failed' ? 'bad' : ''}`}>
                ${resolvedObs.kind === 'value'
                  ? (resolvedData?.lanes?.length ?? 0)
                  : formatObserved(resolvedObs)}
              </div>
            </div>
          </section>

          <!-- Default-Collapsed Routing & Lane CRUD Configuration (keeps Virtualized Probes above the fold) -->
          <section className="ap-disclosure" data-testid="lane-config-disclosure" aria-label="라우팅 및 레인 설정">
            <button
              type="button"
              className="ap-disclosure-trigger"
              data-testid="lane-config-toggle"
              aria-expanded=${effectiveLaneConfigOpen}
              onClick=${() => setLaneConfigOpen(!effectiveLaneConfigOpen)}
            >
              <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                <span>라우팅 · 레인 설정 (기본: ${resolvedData?.default_route ?? '없음'} · 레인 ${declaredTomlLanes.length}개)</span>
                ${canAdminLocalConfig && laneCasConflict && html`
                  <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}>CAS 충돌</span>
                `}
              </span>
              <span aria-hidden="true">${effectiveLaneConfigOpen ? '▾' : '▸'}</span>
            </button>

            ${effectiveLaneConfigOpen && !canAdminLocalConfig && html`
              <div className="ap-disclosure-body" data-testid="lane-config-body">
                <div className="dtable-absent" data-testid="lane-config-admin-locked" role="status">
                  라우팅 및 레인 설정 편집은 관리자 전용입니다.
                </div>
              </div>
            `}

            ${effectiveLaneConfigOpen && canAdminLocalConfig && html`
              <div className="ap-disclosure-body" data-testid="lane-config-body">
                <datalist id="lane-runtime-candidates">
                  ${availableRuntimeIds.map((rid) => {
                    const rt = runtimeById.get(rid)
                    const badge = rt ? standingBadge(rt.standing) : null
                    return html`<option key=${rid} value=${rid} label=${badge ? `${rid} (${badge.label})` : undefined} />`
                  })}
                </datalist>
                ${suggestionList(ROUTING_SUGGESTIONS_ID, routingSuggestions)}
                ${suggestionList(MEDIA_VISION_SUGGESTIONS_ID, mediaSuggestions.vision)}
                ${suggestionList(MEDIA_IMAGE_SUGGESTIONS_ID, mediaSuggestions.image)}

                <!-- Inline Default Route & Keeper Assignment Controls -->
                <section style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 'var(--sp-3)', minWidth: 0 }}>
                  <form className="wka-card" onSubmit=${handleSaveDefaultRoute} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                    <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <h3 style=${{ margin: 0, fontSize: 'var(--fs-13)' }}>기본 라우트</h3>
                      ${renderRoutingTargetBadge(defaultRouteInput.trim(), 'default-route-liveness-badge')}
                    </div>
                    <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
                      <input
                        type="text"
                        list=${ROUTING_SUGGESTIONS_ID}
                        aria-label="기본 라우트 ID"
                        value=${defaultRouteInput}
                        onInput=${(e: SyntheticEvent) => setDefaultRouteInput((e.target as HTMLInputElement).value)}
                        placeholder="레인 또는 런타임 이름"
                        style=${{ flex: 1, minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                      <button type="submit" className="btn-primary" disabled=${busy === 'routing'}>적용</button>
                    </div>
                  </form>

                  ${resolvedData?.runtimes.some(rt => rt.api_max_concurrent != null) && html`
                    <form className="wka-card" onSubmit=${handleSaveApiConcurrency}
                      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                      <label>
                        API 런타임 동시 실행 한도
                        <select aria-label="동시 실행 한도를 변경할 API 런타임"
                          value=${concurrencyDraft?.runtimeId ?? ''}
                          disabled=${!rawConfig || busy !== null}
                          onInput=${(event: SyntheticEvent) => {
                            const runtimeId = (event.target as HTMLSelectElement).value
                            const limit = runtimeById.get(runtimeId)?.api_max_concurrent
                            setConcurrencyDraft(rawConfig && limit != null
                              ? { runtimeId, value: String(limit), initialValue: String(limit), source: rawConfig } : null)
                          }}>
                          <option value="">런타임 선택</option>
                          ${resolvedData.runtimes.filter(rt => rt.api_max_concurrent != null).map(rt => html`
                            <option key=${rt.id} value=${rt.id}>${rt.id} · ${rt.api_max_concurrent}</option>
                          `)}
                        </select>
                      </label>
                      <span>같은 제공자 계정의 API 런타임이 이 한도를 공유해요.</span>
                      ${concurrencyDraft && !isCurrentLaneSource(concurrencyDraft.source) && html`
                        <span role="status">설정이 바뀌었어요. 취소한 다음 런타임을 다시 선택하세요.</span>
                      `}
                      <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
                        <input type="number" min="1" step="1" required aria-label="동시 실행 한도"
                          disabled=${!concurrencyDraft || busy !== null}
                          value=${concurrencyDraft?.value ?? ''}
                          onInput=${(event: SyntheticEvent) => {
                            const value = (event.target as HTMLInputElement).value
                            setConcurrencyDraft(draft => draft ? { ...draft, value } : null)
                          }} />
                        <button type="submit" className="btn-primary"
                          disabled=${busy !== null || !concurrencyDraft || !isCurrentLaneSource(concurrencyDraft.source)}>적용</button>
                        <button type="button" className="btn-ghost" disabled=${!concurrencyDraft || busy !== null}
                          onClick=${() => setConcurrencyDraft(null)}>취소</button>
                      </div>
                    </form>
                  `}
                  <form className="wka-card" onSubmit=${handleSaveAssignment} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                    <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <h3 style=${{ margin: 0, fontSize: 'var(--fs-13)' }}>Keeper 런타임 할당</h3>
                      ${renderRoutingTargetBadge(assignRuntime.trim(), 'assign-runtime-liveness-badge')}
                    </div>
                    <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <input
                        type="text"
                        aria-label="Keeper 이름"
                        value=${assignKeeper}
                        onInput=${(e: SyntheticEvent) => setAssignKeeper((e.target as HTMLInputElement).value)}
                        placeholder="keeper"
                        style=${{ flex: '1 1 120px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                      <input
                        type="text"
                        list=${ROUTING_SUGGESTIONS_ID}
                        aria-label="할당할 Runtime 또는 Lane ID"
                        value=${assignRuntime}
                        onInput=${(e: SyntheticEvent) => setAssignRuntime((e.target as HTMLInputElement).value)}
                        placeholder="레인 또는 런타임 이름 (비우면 기본 라우트)"
                        style=${{ flex: '1 1 140px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                      <button type="submit" className="btn-primary" disabled=${busy === 'assignment'}>할당</button>
                    </div>
                  </form>

                  <form
                    className="wka-card"
                    data-testid="runtime-media-overrides-form"
                    onSubmit=${handlePreviewMediaOverrides}
                    style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}
                  >
                    <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <h3 style=${{ margin: 0, fontSize: 'var(--fs-13)' }}>이미지 런타임 지정 (선택)</h3>
                    </div>
                    <p style=${{ margin: 0, fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                      비워 두면 각 Keeper 활성 런타임의 기본 Vision · Image Gen 역량을 자동 사용합니다.
                    </p>
                    <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <input
                        type="text"
                        list=${MEDIA_VISION_SUGGESTIONS_ID}
                        aria-label="Vision Reader 오버라이드"
                        value=${mediaVisionReaderInput}
                        onInput=${(e: SyntheticEvent) => {
                          mediaInputsDirty.current = true
                          setMediaVisionReaderInput((e.target as HTMLInputElement).value)
                        }}
                        placeholder="이미지 읽기 런타임 (비우면 자동)"
                        className="mono"
                        style=${{ flex: '1 1 160px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
                      />
                      <input
                        type="text"
                        list=${MEDIA_IMAGE_SUGGESTIONS_ID}
                        aria-label="Image Generator 오버라이드"
                        value=${mediaImageGenInput}
                        onInput=${(e: SyntheticEvent) => {
                          mediaInputsDirty.current = true
                          setMediaImageGenInput((e.target as HTMLInputElement).value)
                        }}
                        placeholder="이미지 만들기 런타임 (비우면 자동)"
                        className="mono"
                        style=${{ flex: '1 1 160px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
                      />
                      <button type="submit" className="btn-ghost" disabled=${!rawConfig || busy === 'lane-preview'}>
                        미디어 미리보기
                      </button>
                    </div>
                  </form>
                </section>

                <!-- Visual Runtime Lane CRUD (/api/v1/runtime/config/raw + /raw/preview, zero $EDITOR) -->
                <section className="wka-card" data-testid="visual-lane-crud" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
                  <div className="wka-h" style=${{ marginBottom: 0 }}>
                    <div>
                      <h3 style=${{ margin: 0, fontSize: 'var(--fs-13)' }}>선언된 레인 CRUD (Failover · Exact Output · CAS Diff)</h3>
                      <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                        ${rawConfig
                          ? `runtime.toml rev ${rawConfig.sourceRevision.slice(0, 12)} · ${declaredTomlLanes.length}개 레인`
                          : `${declaredTomlLanes.length}개 레인 (raw 스냅샷 대기 중)`}
                      </span>
                    </div>
                    <button
                      type="button"
                      className="btn-primary"
                      disabled=${!rawConfig}
                      onClick=${() => {
                        setLaneDeleteConfirm(null)
                        discardLanePreview()
                        setLaneEditor({
                          mode: 'create',
                          kind: 'failover',
                          id: '',
                          candidates: availableRuntimeIds[0] ? [availableRuntimeIds[0]] : [],
                          newCandidate: '',
                          maxOutputTokens: '8192',
                          maxOutputTokensEdited: false,
                        })
                      }}
                    >
                      + 새 레인
                    </button>
                  </div>

                  ${laneCasConflict && html`
                    <div className="ap-error" role="alert" data-testid="lane-cas-conflict" style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <span>⚠ 409 CAS 충돌: ${laneCasConflict}</span>
                      <button
                        type="button"
                        className="btn-primary"
                        onClick=${() => {
                          setLaneCasConflict(null)
                          discardLanePreview()
                          loadFailover(false, 'manual')
                        }}
                      >
                        최신 runtime.toml 다시 불러오기
                      </button>
                    </div>
                  `}

                  ${declaredTomlLanes.length === 0
                    ? html`<div className="dtable-absent">선언된 레인이 없습니다. "+ 새 레인"을 눌러 첫 레인을 만드세요.</div>`
                    : html`
                        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                          ${declaredTomlLanes.map((lane) => html`
                            <div
                              key=${`${lane.kind}:${lane.id}`}
                              data-lane-row=${`${lane.kind}:${lane.id}`}
                              style=${{
                                display: 'flex',
                                justifyContent: 'space-between',
                                alignItems: 'center',
                                gap: 'var(--sp-2)',
                                padding: 'var(--sp-2) var(--sp-3)',
                                borderRadius: 'var(--radius-sm)',
                                border: '1px solid var(--line-1)',
                                background: 'var(--bg-2)',
                                flexWrap: 'wrap',
                              }}
                            >
                              <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', minWidth: 0 }}>
                                <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                                  <span className="mono" style=${{ fontWeight: 600, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>${lane.id}</span>
                                  <span className="mono" style=${{ fontSize: 'var(--fs-10)', padding: 'var(--sp-0) var(--sp-1)', borderRadius: 'var(--radius-pill)', background: lane.kind === 'failover' ? 'var(--brass-soft)' : 'var(--info-soft)', color: lane.kind === 'failover' ? 'var(--brass-1)' : 'var(--info-fg)' }}>
                                    ${lane.kind}
                                  </span>
                                  ${renderCapabilityChips(resolveLaneMediaCapabilities(lane.candidates, runtimeById), `lane-${lane.id}`)}
                                  ${lane.maxOutputTokens !== undefined && html`
                                    <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>max_tokens=${lane.maxOutputTokens}</span>
                                  `}
                                </div>
                                <div className="mono" style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', flexWrap: 'wrap', fontSize: 'var(--fs-11)', color: 'var(--fg-2)', overflowWrap: 'anywhere' }}>
                                  ${lane.candidates.length === 0
                                    ? '(후보 없음)'
                                    : lane.candidates.map((cand, idx) => html`
                                        <span key=${`${cand}-${idx}`} style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
                                          ${idx > 0 && html`<span aria-hidden="true" style=${{ color: 'var(--fg-4)' }}>→</span>`}
                                          <span>${cand}</span>
                                          ${renderCapabilityChips(resolveRuntimeMediaCapabilities(runtimeById.get(cand)), `cand-${cand}`)}
                                          ${renderRuntimeBadge(cand)}
                                        </span>
                                      `)}
                                </div>
                              </div>
                              <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexShrink: 0 }}>
                                <button
                                  type="button"
                                  className="btn-ghost"
                                  disabled=${!rawConfig}
                                  onClick=${() => {
                                    setLaneDeleteConfirm(null)
                                    discardLanePreview()
                                    setLaneEditor({
                                      mode: 'edit',
                                      kind: lane.kind,
                                      id: lane.id,
                                      candidates: [...lane.candidates],
                                      newCandidate: '',
                                      maxOutputTokens: lane.maxOutputTokens ? String(lane.maxOutputTokens) : '',
                                      maxOutputTokensEdited: false,
                                    })
                                  }}
                                >
                                  편집
                                </button>
                                <button
                                  type="button"
                                  className="btn-ghost"
                                  disabled=${!rawConfig}
                                  style=${{ color: 'var(--err-fg)' }}
                                  onClick=${() => {
                                    setLaneEditor(null)
                                    discardLanePreview()
                                    setLaneDeleteConfirm({ kind: lane.kind, id: lane.id })
                                  }}
                                >
                                  삭제
                                </button>
                              </div>
                            </div>
                          `)}
                        </div>
                      `}

                  ${laneEditor && html`
                    <form
                      data-testid="lane-editor-form"
                      onSubmit=${handlePreviewLaneEditor}
                      style=${{
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 'var(--sp-2)',
                        padding: 'var(--sp-3)',
                        borderRadius: 'var(--radius-sm)',
                        border: '1px solid var(--brass-border)',
                        background: 'var(--bg-1)',
                      }}
                    >
                      <div className="wka-h" style=${{ marginBottom: 0 }}>
                        <strong style=${{ fontSize: 'var(--fs-13)' }}>
                          ${laneEditor.mode === 'create' ? '새 레인 생성' : `레인 편집 · ${laneEditor.id}`}
                        </strong>
                        <button type="button" className="btn-ghost" onClick=${() => { setLaneEditor(null); discardLanePreview() }}>닫기</button>
                      </div>

                      <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))', gap: 'var(--sp-2)' }}>
                        <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                          <span>레인 종류</span>
                          <select
                            className="ap-select"
                            aria-label="레인 종류"
                            disabled=${laneEditor.mode === 'edit'}
                            value=${laneEditor.kind}
                            onChange=${(e: SyntheticEvent) => {
                              const kind = (e.target as HTMLSelectElement).value as EditableLaneKind
                              setLaneEditor((cur) => (cur ? { ...cur, kind } : null))
                              discardLanePreview()
                            }}
                          >
                            <option value="failover">Failover Lane ([runtime.lanes.*])</option>
                            <option value="exact_output">Exact Output Lane ([runtime.exact_output_lanes.*])</option>
                          </select>
                        </label>

                        <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                          <span>레인 ID</span>
                          <input
                            type="text"
                            aria-label="레인 ID"
                            required
                            disabled=${laneEditor.mode === 'edit'}
                            placeholder="예: coding-fast"
                            value=${laneEditor.id}
                            onInput=${(e: SyntheticEvent) => {
                              const id = (e.target as HTMLInputElement).value
                              setLaneEditor((cur) => (cur ? { ...cur, id } : null))
                              discardLanePreview()
                            }}
                            className="mono"
                            style=${{ minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                          />
                        </label>

                        ${laneEditor.kind === 'exact_output' && html`
                          <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                            <span>max_output_tokens (선택)</span>
                            <input
                              type="number"
                              aria-label="max_output_tokens"
                              value=${laneEditor.maxOutputTokens}
                              onInput=${(e: SyntheticEvent) => {
                                const maxOutputTokens = (e.target as HTMLInputElement).value
                                setLaneEditor((cur) => (cur ? { ...cur, maxOutputTokens, maxOutputTokensEdited: true } : null))
                                discardLanePreview()
                              }}
                              className="mono tnum"
                              style=${{ minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                            />
                          </label>
                        `}
                      </div>

                      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                        <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
                          후보 Runtime 순서 (${laneEditor.candidates.length}개 · 위에서 아래로 우선순위)
                        </span>
                        ${laneEditor.candidates.map((cand, idx) => html`
                          <div key=${`${cand}-${idx}`} data-lane-candidate=${cand} style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', padding: 'var(--sp-1) var(--sp-2)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--line-1)', background: 'var(--bg-2)' }}>
                            <span className="mono" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-12)' }}>
                              <span>${idx + 1}. ${cand}</span>
                              ${renderRuntimeBadge(cand)}
                            </span>
                            <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                              <button
                                type="button"
                                className="btn-ghost"
                                aria-label=${`${cand} 위로 이동`}
                                disabled=${idx === 0}
                                onClick=${() => {
                                  setLaneEditor((cur) => (cur ? { ...cur, candidates: reorderCandidate(cur.candidates, idx, 'up') } : null))
                                  discardLanePreview()
                                }}
                              >
                                ↑
                              </button>
                              <button
                                type="button"
                                className="btn-ghost"
                                aria-label=${`${cand} 아래로 이동`}
                                disabled=${idx === laneEditor.candidates.length - 1}
                                onClick=${() => {
                                  setLaneEditor((cur) => (cur ? { ...cur, candidates: reorderCandidate(cur.candidates, idx, 'down') } : null))
                                  discardLanePreview()
                                }}
                              >
                                ↓
                              </button>
                              <button
                                type="button"
                                className="btn-ghost"
                                aria-label=${`${cand} 후보 제거`}
                                style=${{ color: 'var(--err-fg)' }}
                                onClick=${() => {
                                  setLaneEditor((cur) => (cur ? { ...cur, candidates: cur.candidates.filter((_, i) => i !== idx) } : null))
                                  discardLanePreview()
                                }}
                              >
                                ×
                              </button>
                            </div>
                          </div>
                        `)}

                        <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap', alignItems: 'center' }}>
                          <input
                            type="text"
                            list="lane-runtime-candidates"
                            aria-label="추가할 후보 Runtime ID"
                            placeholder="provider.model-id"
                            value=${laneEditor.newCandidate}
                            onInput=${(e: SyntheticEvent) => {
                              const newCandidate = (e.target as HTMLInputElement).value
                              setLaneEditor((cur) => (cur ? { ...cur, newCandidate } : null))
                            }}
                            onKeyDown=${(e: ReactKeyboardEvent) => {
                              if (isImeComposing(e)) return
                              if (e.key === 'Enter') {
                                e.preventDefault()
                                const next = laneEditor.newCandidate.trim()
                                if (!next) return
                                setLaneEditor((cur) => {
                                  if (!cur) return null
                                  if (cur.candidates.includes(next)) return { ...cur, newCandidate: '' }
                                  return { ...cur, candidates: [...cur.candidates, next], newCandidate: '' }
                                })
                                discardLanePreview()
                              }
                            }}
                            className="mono"
                            style=${{ flex: '1 1 200px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                          />
                          ${renderRuntimeBadge(laneEditor.newCandidate.trim())}
                          <button
                            type="button"
                            className="btn-ghost"
                            onClick=${() => {
                              const next = laneEditor.newCandidate.trim()
                              if (!next) return
                              setLaneEditor((cur) => {
                                if (!cur) return null
                                if (cur.candidates.includes(next)) return { ...cur, newCandidate: '' }
                                return { ...cur, candidates: [...cur.candidates, next], newCandidate: '' }
                              })
                              discardLanePreview()
                            }}
                          >
                            + 후보 추가
                          </button>
                        </div>
                      </div>

                      <div style=${{ display: 'flex', gap: 'var(--sp-2)', justifyContent: 'flex-end' }}>
                        <button type="submit" className="btn-primary" disabled=${busy === 'lane-preview'}>
                          ${busy === 'lane-preview' ? '검증 중…' : 'Diff 미리보기 (Preview)'}
                        </button>
                      </div>
                    </form>
                  `}

                  ${laneDeleteConfirm && html`
                    <div
                      data-testid="lane-delete-confirm"
                      role="alert"
                      style=${{
                        display: 'flex',
                        alignItems: 'center',
                        justifyContent: 'space-between',
                        gap: 'var(--sp-2)',
                        flexWrap: 'wrap',
                        padding: 'var(--sp-2) var(--sp-3)',
                        borderRadius: 'var(--radius-sm)',
                        border: '1px solid var(--err-border)',
                        background: 'var(--err-soft)',
                      }}
                    >
                      <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--err-fg)' }}>
                        <strong>${laneDeleteConfirm.id}</strong> (${laneDeleteConfirm.kind}) 레인을 <code>runtime.toml</code>에서 삭제할까요?
                      </span>
                      <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
                        <button type="button" className="btn-ghost" onClick=${() => setLaneDeleteConfirm(null)}>취소</button>
                        <button
                          type="button"
                          className="btn-primary"
                          disabled=${busy === 'lane-preview'}
                          onClick=${() => void handlePreviewLaneDelete(laneDeleteConfirm.kind, laneDeleteConfirm.id)}
                        >
                          삭제 Diff 미리보기
                        </button>
                      </div>
                    </div>
                  `}

                  ${lanePreview && html`
                    <div
                      data-testid="lane-diff-preview"
                      style=${{
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 'var(--sp-2)',
                        padding: 'var(--sp-3)',
                        borderRadius: 'var(--radius-sm)',
                        border: '1px solid var(--info-border)',
                        background: 'var(--bg-1)',
                      }}
                    >
                      <div className="wka-h" style=${{ marginBottom: 0 }}>
                        <strong style=${{ fontSize: 'var(--fs-12)' }}>Unified Diff 미리보기 · ${lanePreview.label}</strong>
                        <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
                          <button type="button" className="btn-ghost" onClick=${() => discardLanePreview()}>취소</button>
                          <button
                            type="button"
                            className="btn-primary"
                            disabled=${!lanePreview.canSave || busy === 'lane-apply'}
                            onClick=${() => void handleApplyLanePreview()}
                          >
                            ${busy === 'lane-apply' ? '저장 중…' : '변경 적용 (CAS Save)'}
                          </button>
                        </div>
                      </div>
                      ${lanePreview.runtimeValidation && html`
                        <div className="ap-error" role="alert">런타임 검증 오류: ${lanePreview.runtimeValidation}</div>
                      `}
                      ${lanePreview.exactOutputWarnings.length > 0 && html`
                        <div role="status">
                          <strong>Exact 레인 적용 경고</strong>
                          <ul>
                            ${lanePreview.exactOutputWarnings.map((warning, idx) => html`<li key=${idx}>${warning}</li>`)}
                          </ul>
                        </div>
                      `}
                      ${lanePreview.validationIssues.length > 0 && html`
                        <div className="ap-error" role="alert" data-testid="lane-validation-issues">
                          ${lanePreview.validationIssues.map((issue, idx) => html`
                            <div key=${idx}>스키마 검증 오류: ${issue}</div>
                          `)}
                        </div>
                      `}
                      ${!lanePreview.canSave && !lanePreview.runtimeValidation && lanePreview.validationIssues.length === 0 && html`
                        <div className="ap-error" role="alert">서버 미리보기 검증(can_save=false)을 통과하지 못해 저장할 수 없습니다.</div>
                      `}
                      <pre
                        className="mono"
                        style=${{
                          margin: 0,
                          padding: 'var(--sp-2)',
                          background: 'var(--bg-0)',
                          border: '1px solid var(--line-1)',
                          borderRadius: 'var(--radius-sm)',
                          fontSize: 'var(--fs-11)',
                          overflowX: 'auto',
                          lineHeight: 1.45,
                        }}
                      >
                        ${lanePreview.diff}
                      </pre>
                    </div>
                  `}
                </section>
              </div>
            `}
          </section>

          <!-- Virtualized Probes DataTable (<1,000 DOM even with 200+ probes!) -->
          <section style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
            <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
              <div className="ap-viewseg" role="group" aria-label="프로브 범위 필터">
                <button type="button" className=${`ap-viewbtn ${probeFilter === 'all' ? 'on' : ''}`} onClick=${() => setProbeFilter('all')}>
                  전체 (${probePartition.all.length})
                </button>
                <button type="button" className=${`ap-viewbtn ${probeFilter === 'active_lane' ? 'on' : ''}`} onClick=${() => setProbeFilter('active_lane')}>
                  레인 안 (${probePartition.active.length})
                </button>
                <button type="button" className=${`ap-viewbtn ${probeFilter === 'outside_lane' ? 'on' : ''}`} onClick=${() => setProbeFilter('outside_lane')}>
                  레인 밖 (${probePartition.outside.length})
                </button>
              </div>
              <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                ${probeObs.kind === 'value'
                  ? probeRefreshLabel(probeObs.data.refresh_state)
                  : probeObs.kind === 'loading' && canReadMember ? '확인하는 중이에요' : null}
              </span>
            </div>

            <!-- The track below keeps a 640px minimum, so narrow screens scroll it
                 sideways. A focusable named region lets keyboard users scroll
                 to the right-hand columns; its rows hold no focusable controls. -->
            <div
              className="wka-card v2-failover-probes-scroll"
              data-testid="failover-probes-list"
              tabIndex=${0}
              role="region"
              aria-label="런타임 프로브 표"
              style=${{ padding: 0, overflowX: 'auto', minWidth: 0 }}
            >
              <div className="v2-failover-probes-track">
              <div
                className="mono"
                aria-hidden="true"
                style=${{
                  display: 'grid',
                  gridTemplateColumns: '78px minmax(0, 1.2fr) minmax(0, 1.2fr) minmax(170px, 1fr) 64px 76px',
                  gap: 'var(--sp-2)',
                  padding: 'var(--sp-2) var(--sp-3)',
                  background: 'var(--bg-2)',
                  borderBottom: '1px solid var(--line-1)',
                  fontSize: 'var(--fs-11)',
                  color: 'var(--fg-3)',
                  fontWeight: 600,
                }}
              >
                <span>대역</span>
                <span>RUNTIME ID</span>
                <span>제공자 / 모델</span>
                <span>프로브 · 상태</span>
                <span style=${{ textAlign: 'right' }}>HTTP</span>
                <span style=${{ textAlign: 'right' }}>지연</span>
              </div>
              <${VirtualList}
                items=${filteredProbes}
                estimateSize=${44}
                height=${400}
                ariaLabel="런타임 프로브 목록"
                getItemKey=${(r: ProbePartitionRow) => `${r.scopeBand}:${r.runtime_id}`}
                empty=${html`
                  ${!canReadMember
                    ? html`<div className="dtable-absent" data-testid="failover-probes-mode-notice" style=${{ padding: 'var(--sp-4)' }}>워크스페이스 구성원(Admin/Worker)만 런타임 프로브를 조회할 수 있습니다.</div>`
                    : probeObs.kind === 'failed'
                    ? html`<div className="ap-error" role="alert" style=${{ margin: 'var(--sp-3)' }}>런타임 프로브 조회 실패: ${probeObs.error.message}</div>`
                    : html`
                        <div className="dtable-absent" style=${{ padding: 'var(--sp-4)' }}>
                          ${probeObs.kind === 'loading' ? '프로브 불러오는 중…' : '표시할 런타임 프로브가 없습니다.'}
                        </div>
                      `}
                `}
                renderItem=${(r: ProbePartitionRow) => {
                  const rt = runtimeById.get(r.runtime_id)
                  const liveness = rt ? standingBadge(rt.standing) : null
                  const providerId = r.provider_id || rt?.provider_id || ''
                  const providerDisplayName = r.provider_display_name || rt?.provider || ''
                  const modelId = r.model_id || rt?.model || ''
                  const providerAttention = providerId !== '' && attentionProviders.has(providerId)
                  const accentColor = liveness?.tone === 'bad'
                    ? 'var(--err)'
                    : (liveness !== null || providerAttention)
                      ? 'var(--warn)'
                      : null
                  return html`
                    <div
                      data-probe-runtime=${r.runtime_id}
                      data-provider-attention=${providerAttention ? 'true' : undefined}
                      style=${{
                        display: 'grid',
                        gridTemplateColumns: '78px minmax(0, 1.2fr) minmax(0, 1.2fr) minmax(170px, 1fr) 64px 76px',
                        gap: 'var(--sp-2)',
                        alignItems: 'center',
                        height: '44px',
                        padding: '0 var(--sp-3)',
                        borderBottom: '1px solid var(--line-1)',
                        borderLeft: accentColor ? `3px solid ${accentColor}` : undefined,
                        fontSize: 'var(--fs-12)',
                        minWidth: 0,
                      }}
                    >
                      <span
                        className="mono"
                        style=${{
                          fontSize: 'var(--fs-10)',
                          padding: 'var(--sp-0) var(--sp-1)',
                          borderRadius: 'var(--radius-pill)',
                          background: r.scopeBand === 'active_lane' ? 'var(--brass-soft)' : 'var(--idle-soft)',
                          color: r.scopeBand === 'active_lane' ? 'var(--brass-1)' : 'var(--fg-3)',
                          textAlign: 'center',
                        }}
                      >
                        ${r.scopeBand === 'active_lane' ? '레인 안' : '레인 밖'}
                      </span>
                      <span className="mono" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)', overflow: 'hidden', minWidth: 0 }}>
                        <span style=${{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>${r.runtime_id}</span>
                        ${renderCapabilityChips(resolveRuntimeMediaCapabilities(rt), `probe-${r.runtime_id}`)}
                      </span>
                      <span style=${{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', color: providerAttention ? 'var(--warn-fg)' : 'var(--fg-2)' }}>
                        ${providerDisplayName && modelId
                          ? html`${providerDisplayName} · <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${modelId}</span>`
                          : providerDisplayName
                            ? providerDisplayName
                            : modelId
                              ? html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${modelId}</span>`
                              : '—'}
                      </span>
                      <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)', minWidth: 0, overflow: 'hidden' }}>
                        <span title=${r.status} style=${{ ...probeTonePillStyle(probeStatusView(r.status).tone), padding: 'var(--sp-0) var(--sp-2)', borderRadius: 'var(--radius-pill)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }}>
                          ${probeStatusView(r.status).label}
                        </span>
                        ${liveness && html`
                          <span
                            data-testid=${`probe-liveness-${r.runtime_id}`}
                            data-standing-state=${liveness.state}
                            className="mono"
                            style=${{
                              ...causeBadgeStyle(liveness.tone),
                              padding: 'var(--sp-0) var(--sp-1)',
                              borderRadius: 'var(--radius-pill)',
                              fontSize: 'var(--fs-10)',
                              fontWeight: 600,
                              whiteSpace: 'nowrap',
                            }}
                          >
                            ${liveness.label}
                          </span>
                        `}
                      </span>
                      <span className="mono tnum" style=${{ textAlign: 'right', color: r.http_status === null ? 'var(--fg-3)' : 'var(--fg-1)' }}>
                        ${r.http_status === null ? '미보고' : r.http_status}
                      </span>
                      <span className="mono tnum" style=${{ textAlign: 'right', color: r.latency_ms === null ? 'var(--fg-3)' : 'var(--fg-1)' }}>
                        ${r.latency_ms === null ? '미보고' : formatMs(r.latency_ms)}
                      </span>
                    </div>
                  `
                }}
              />
              </div>
            </div>
          </section>
        </div>
      `}

      ${mode === 'exact' && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
          ${adminLocked
            ? html`
                <div className="wka-card" data-testid="exact-runs-admin-locked" role="status" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
                  Exact Output 실행 이력(<span className="mono">/api/v1/dashboard/exact-lane-runs</span>)은 관리자 전용입니다.
                </div>
              `
            : html`
                <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                  <div className="ap-viewseg" role="group" aria-label="Exact 실행 종류 필터">
                    ${(['all', 'exact_output', 'task_verification', 'goal_verification'] as const).map((k) => html`
                      <button
                        key=${k}
                        type="button"
                        className=${`ap-viewbtn ${runKindFilter === k ? 'on' : ''}`}
                        onClick=${() => {
                          setRunKindFilter(k)
                          setCursorStack([])
                        }}
                      >
                        ${k === 'all' ? '전체' : k}
                      </button>
                    `)}
                  </div>
                  <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)' }}>
                    <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                      총 ${formatObserved(exactObs, (d) => `${d.total}건`)} · 행 클릭으로 [⤢] 상세 열기
                    </span>
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${cursorStack.length === 0}
                      onClick=${() => setCursorStack((s) => s.slice(0, -1))}
                    >
                      ← 이전
                    </button>
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${!exactData?.hasMore || !exactData.runs.length}
                      onClick=${() => {
                        const last = exactData?.runs[exactData.runs.length - 1]
                        if (last) setCursorStack((s) => [...s, { startedAt: last.startedAt, runId: last.runId }])
                      }}
                    >
                      다음 →
                    </button>
                  </div>
                </div>

                ${exactObs.kind === 'failed' && html`
                  <div className="ap-error" role="alert">Exact Output 실행 이력 조회 실패. ${exactObs.error.message}</div>
                  <button type="button" className="btn-ghost self-start" onClick=${() => loadExact('manual')}>다시 조회</button>
                `}
                ${exactObs.kind === 'loading' && html`
                  <p role="status" className="inline-flex items-center gap-2"><${InlineSpinner} size="xs" />Exact Output 실행 이력 불러오는 중…</p>
                `}
                ${(exactObs.kind === 'absent' || exactObs.kind === 'unreported') && html`
                  <p role="status">서버에서 Exact Output 실행 이력을 확인할 수 없습니다.</p>
                `}
                ${exactData && html`<${DataTable}
                  data=${exactData.runs}
                  columns=${exactColumns}
                  getRowId=${(r: LaneRunSummary) => r.runId}
                  onRowClick=${(r: LaneRunSummary) => void handleInspectExactRun(r)}
                  virtualizeThreshold=${25}
                  maxHeight=${460}
                  caption="Exact Output 실행 이력"
                  emptyLabel="Exact Output 실행 기록이 없습니다."
                />`}
              `}
        </div>
      `}

      ${mode === 'fusion' && !canReadMember && html`
        <div className="wka-card" data-testid="fusion-mode-notice" role="status" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          워크스페이스 구성원(Admin/Worker)만 Fusion 실행 이력 및 실행 요청을 사용할 수 있습니다.
        </div>
      `}

      ${mode === 'fusion' && canReadMember && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
          ${canLaunchFusion && fusionModalOpen && html`
            <form
              className="wka-card"
              data-testid="fusion-launch-form"
              onSubmit=${handleLaunchFusion}
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', borderColor: 'var(--brass-border)' }}
            >
              <div className="wka-h">
                <h3>Fusion 패널 Fan-Out 실행 (POST /api/v1/keepers/:k/fusion)</h3>
                <button type="button" className="btn-ghost" onClick=${() => setFusionModalOpen(false)}>닫기</button>
              </div>
              <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))', gap: 'var(--sp-2)' }}>
                <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                  <span>Keeper</span>
                  <input
                    type="text"
                    required
                    value=${fusionKeeper}
                    onInput=${(e: SyntheticEvent) => setFusionKeeper((e.target as HTMLInputElement).value)}
                    style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                  />
                </label>
                <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                  <span>토폴로지 (닫힌 합타입)</span>
                  <select
                    className="ap-select"
                    value=${fusionTopology}
                    onChange=${(e: SyntheticEvent) => setFusionTopology((e.target as HTMLSelectElement).value as FusionTopology)}
                  >
                    ${FUSION_TOPOLOGIES.map((t) => html`<option key=${t.value} value=${t.value}>${t.label}</option>`)}
                  </select>
                </label>
                <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                  <span>프리셋 (선택)</span>
                  <input
                    type="text"
                    placeholder="기본 프리셋"
                    value=${fusionPreset}
                    onInput=${(e: SyntheticEvent) => setFusionPreset((e.target as HTMLInputElement).value)}
                    style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                  />
                </label>
              </div>
              <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                <span>패널 질문 (Free Text)</span>
                <textarea
                  rows=${3}
                  required
                  value=${fusionPrompt}
                  onInput=${(e: SyntheticEvent) => setFusionPrompt((e.target as HTMLTextAreaElement).value)}
                  style=${{ padding: 'var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)', resize: 'vertical' }}
                />
              </label>
              <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
                <label style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                  <input
                    type="checkbox"
                    checked=${fusionWebTools}
                    onChange=${(e: SyntheticEvent) => setFusionWebTools((e.target as HTMLInputElement).checked)}
                  />
                  <span>web_tools 허용</span>
                </label>
                <button type="submit" className="btn-primary" disabled=${busy === 'fusion'}>
                  ${busy === 'fusion' ? '실행 중…' : 'Fusion 실행'}
                </button>
              </div>
            </form>
          `}

          <div className="v2-sync-toolbar">
            <button
              type="button"
              className="btn-ghost"
              disabled=${fusionObs.kind === 'loading'}
              onClick=${() => void loadFusion('manual')}
            >
              Fusion 이력 새로고침
            </button>
            <div className="v2-sync-slot">
              ${fusionObs.kind === 'loading' && html`
                <span className="v2-sync-pill v2-sync-pill--info" role="status" title="Fusion 실행 이력 불러오는 중…">
                  <${InlineSpinner} size="xs" />
                  <span className="v2-sync-pill-text">Fusion 실행 이력 불러오는 중…</span>
                </span>
              `}
              ${fusionStale && html`
                <span
                  className="v2-sync-pill v2-sync-pill--warn"
                  role="status"
                  title="Fusion 실행 이력을 새로고침하고 있습니다. 목록은 마지막 관측입니다."
                >
                  <span className="v2-sync-pill-text">새로고침 중 · 마지막 관측</span>
                </span>
              `}
              ${fusionData && !fusionLive && !fusionStale && html`
                <span
                  className="v2-sync-pill"
                  role="status"
                  title="실시간 연결을 기다리는 중입니다. 목록은 마지막 관측입니다."
                >
                  <span className="v2-sync-pill-text">실시간 연결 대기 · 마지막 관측</span>
                </span>
              `}
            </div>
          </div>
          ${fusionObs.kind === 'failed' && html`
            <div className="ap-error" role="alert">Fusion 실행 이력 조회 실패. ${fusionObs.error.message}</div>
          `}
          ${(fusionObs.kind === 'absent' || fusionObs.kind === 'unreported') && html`
            <p role="status">서버에서 Fusion 실행 이력을 확인할 수 없습니다.</p>
          `}
          ${fusionData && html`<${DataTable}
            data=${fusionData.runs}
            columns=${fusionColumns}
            getRowId=${(r: FusionRunRecord) => r.runId}
            onRowClick=${handleInspectFusionRun}
            virtualizeThreshold=${25}
            maxHeight=${440}
            caption="Fusion 실행 목록"
            emptyLabel=${fusionStale ? '마지막으로 확인한 실행은 없습니다.' : 'Fusion 실행 이력이 없습니다.'}
          />`}
        </div>
      `}
      </div>
    </div>
  `
}
