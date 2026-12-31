import './keeper-runtime-lens-panel.css'
import { useEffect } from 'react'
import { html } from '../../lib/html'
import { sessionEpoch } from '../../core/auth'
import { readRecordedToolOutcome, recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import type { SentCode } from '../../lib/wire-decode'
import {
  boardAttentionEntryFor,
  loadKeeperBoardAttention,
  observeKeeperBoardAttention,
  type BoardAttentionHeldReason,
  type BoardAttentionLedger,
  type KeeperBoardAttentionReadError,
} from '../../api/keeper-board-attention'
import {
  KEEPER_RETRYING_LABEL,
  keeperOperatorAction,
  NO_MODEL_SETTINGS,
} from '../../api/keeper-diagnostics'
import {
  RUNTIME_LENS_LANES,
  type EventBusSummary,
  type LinkedArtifact,
  type LinkedArtifactKind,
  type LinkedArtifacts,
  type RuntimeLens,
  type RuntimeLensClockEdge,
  type RuntimeLensGapCode,
  type RuntimeLensGapSeverity,
  type RuntimeLensLane,
  type SourceOutcomeCoverageState,
  type SourceOutcomeReceiptKind,
  type SourceOutcomes,
  type SourceOutcomeUnavailableReason,
  type SwimlaneCompleteness,
  type TraceHealth,
  type TraceStaleReason,
} from '../../api/keeper-runtime-trace'
import type { WorkspaceInspectPayload } from '../types'
import { readKeeperRosterSources } from './keeper-roster-read'
import type { DebugCompanionTab, KeeperRosterItem } from './types'

const LANE_LABELS: Readonly<Record<RuntimeLensLane, string>> = {
  keeper: 'Keeper',
  masc_policy_runtime: 'MASC Runtime',
  agent_core_agent: 'AGENT_CORE',
  tool_runtime: 'Tool Runtime',
  memory_context: 'Memory/Context/Checkpoint',
}

const COMPLETENESS_META: Readonly<Record<SwimlaneCompleteness, { readonly label: string; readonly tone: string }>> = {
  complete: { label: '완결', tone: 'ok' },
  finished: { label: '종료됨', tone: 'warn' },
  mandatory_present: { label: '필수 기록됨', tone: 'info' },
  incomplete: { label: '미완결', tone: 'bad' },
  not_observed: { label: '미관측', tone: '' },
  not_applicable: { label: '해당 없음', tone: '' },
}

const HEALTH_META: Readonly<Record<TraceHealth, { readonly label: string; readonly tone: string }>> = {
  ok: { label: '정상', tone: 'ok' },
  partial: { label: '부분 관측', tone: 'warn' },
  incomplete: { label: '미완료', tone: 'bad' },
  empty: { label: '비어 있음', tone: '' },
}

const STALE_REASON_LABELS: Readonly<Record<TraceStaleReason, string>> = {
  manifest_read_failed: '매니페스트 읽기 실패',
  manifest_scan_incomplete: '매니페스트 스캔 미완료',
  no_manifest_rows: '매니페스트 행 없음',
  missing_turn_finished: '턴 종료 이벤트 누락',
  no_matching_receipt_rows: '일치하는 영수증 없음',
}

const GAP_SEVERITY_META: Readonly<Record<RuntimeLensGapSeverity, { readonly label: string; readonly tone: string }>> = {
  error: { label: '오류', tone: 'bad' },
  warn: { label: '주의', tone: 'warn' },
  info: { label: '참고', tone: 'info' },
}

const GAP_CODE_LABELS: Readonly<Record<RuntimeLensGapCode, string>> = {
  missing_turn_finished: '턴 종료 이벤트 누락',
  keeper_runtime_override_drift: '런타임 오버라이드 불일치',
  context_delta_missing: '컨텍스트 변화 기록 누락',
  lane_mandatory_event_missing: '레인 필수 이벤트 누락',
  receipt_missing: '실행 영수증 링크 누락',
  turn_terminal_incomplete: '종료 시 필수 단계 미완결',
  agent_core_link_missing: '이벤트 버스 상관 링크 누락',
  phase_gate_missing: '단계 게이트 판정 누락',
  runtime_decision_missing: '런타임 라우팅 결정 누락',
  context_digest_missing: '컨텍스트 다이제스트 누락',
  clock_edges_window_truncated: '시계 엣지 창 잘림',
  clock_context_injection_missing: '컨텍스트 주입 엣지 누락',
  clock_event_bus_uncorrelated: '이벤트 버스 상관 ID 누락',
  clock_checkpoint_without_context: '컨텍스트 없는 체크포인트 저장',
  clock_checkpoint_group_open: '체크포인트 그룹 미닫힘',
  clock_memory_injection_unflushed: '기억 주입 미반영',
  clock_parent_edge_missing: '부모 시계 엣지 누락',
  tool_batch_evidence_partial: '도구 배치 증거 부분 누락',
  tool_batch_open: '도구 배치 미종결',
  direct_tool_call_unsettled: '직접 도구 호출 미정산',
  tool_call_log_unavailable: '도구 호출 로그 조회 불가',
}

const ARTIFACT_KIND_LABELS: Readonly<Record<LinkedArtifactKind, string>> = {
  execution_receipt: '실행 영수증',
  agent_core_checkpoint: '체크포인트',
  tool_call_log: '도구 호출 로그',
}

const SOURCE_UNAVAILABLE_LABELS: Readonly<Record<SourceOutcomeUnavailableReason, string>> = {
  exact_turn_required: '정확한 턴 번호 필요',
  ambiguous_turn_start: '턴 시작 기록 중복',
  incomplete_manifest: '매니페스트 기록 불완전',
  missing_turn_start: '턴 시작 기록 없음',
  intake_not_recorded: '입력 소스 미기록',
  invalid_intake_sources: '입력 소스 형식 오류',
}

const SOURCE_COVERAGE_META: Readonly<Record<SourceOutcomeCoverageState, { readonly label: string; readonly tone: string }>> = {
  not_needed: { label: '조회 불필요', tone: '' },
  read: { label: '전체 확인', tone: 'ok' },
  partial: { label: '부분 확인', tone: 'warn' },
  unavailable: { label: '원장 조회 불가', tone: 'bad' },
}

const RECEIPT_KIND_LABELS: Readonly<Record<SourceOutcomeReceiptKind, { readonly label: string; readonly tone: string }>> = {
  ack_turn_completed: { label: '턴 완료 확인', tone: 'ok' },
  ack_hitl_terminal: { label: '사람 개입 종료', tone: 'info' },
  cancelled: { label: '취소됨', tone: 'warn' },
  transferred: { label: '이관됨', tone: 'info' },
}

const BOARD_HELD_REASON_LABELS: Readonly<Record<BoardAttentionHeldReason, string>> = {
  candidate_membership_conflict: '후보 소속 충돌',
  durable_partition_invariant: '파티션 불변식 불일치',
  exact_flow_replayed: '정확 흐름 재실행 감지',
  exact_flow_bookkeeping_failed: '정확 흐름 장부 기록 실패',
  exact_completion_failed: '정확 완료 기록 실패',
  unexpected_worker_failure: '예기치 않은 워커 실패',
  exact_execution_quarantined: '정확 실행 격리됨',
}

const BOARD_LEDGER_LABELS: Readonly<Record<BoardAttentionLedger, string>> = {
  candidate: '후보 원장',
  partition: '파티션 원장',
}

function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '0 B'
  if (bytes < 1024) return `${Math.round(bytes)} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`
}

function formatDurationMs(ms: number): string {
  if (!Number.isFinite(ms) || ms < 0) return '0ms'
  if (ms < 1000) return `${Math.round(ms)}ms`
  if (ms < 60_000) return `${(ms / 1000).toFixed(2)}s`
  const minutes = Math.floor(ms / 60_000)
  const seconds = ((ms % 60_000) / 1000).toFixed(1)
  return `${minutes}m ${seconds}s`
}

function artifactBasename(path: string): string {
  const parts = path.split('/').filter((segment) => segment.length > 0)
  return parts.at(-1) ?? path
}

function parseTimestampMs(raw: string | null): number | null {
  if (raw === null || raw.trim() === '') return null
  const ms = Date.parse(raw)
  return Number.isFinite(ms) ? ms : null
}

function edgeTone({ event, status }: RuntimeLensClockEdge): 'ok' | 'warn' | 'bad' | 'info' {
  if (event === 'tool_call_recorded') return recordedToolOutcomeTone(readRecordedToolOutcome(status))
  switch (status) {
    case 'failed':
    case 'error':
    case 'blocked':
      return 'bad'
    case 'partial':
    case 'open':
      return 'warn'
    case 'ok':
    case 'completed':
    case 'finished':
    case 'settled':
    case 'resolved':
      return 'ok'
    default:
      return 'info'
  }
}

interface TimelineSegment {
  readonly edge: RuntimeLensClockEdge
  readonly leftPct: number
  readonly widthPct: number
  readonly tone: 'ok' | 'warn' | 'bad' | 'info'
}

interface LaneTimeline {
  readonly segments: readonly TimelineSegment[]
  readonly span: { readonly leftPct: number; readonly widthPct: number } | null
}

interface TimelineWindow {
  readonly spanMs: number | null
  readonly byLane: Readonly<Record<RuntimeLensLane, LaneTimeline>>
}

function buildTimelineWindow(clockEdges: readonly RuntimeLensClockEdge[]): TimelineWindow {
  const parsed: Array<{
    readonly edge: RuntimeLensClockEdge
    readonly startMs: number | null
    readonly endMs: number | null
  }> = []
  let minMs = Number.POSITIVE_INFINITY
  let maxMs = Number.NEGATIVE_INFINITY

  for (const edge of clockEdges) {
    const obsMs = parseTimestampMs(edge.observedAt)
    const startMs = parseTimestampMs(edge.startedAt) ?? obsMs
    const rawEndMs = parseTimestampMs(edge.finishedAt) ?? obsMs ?? startMs
    const endMs = startMs !== null && rawEndMs !== null ? Math.max(startMs, rawEndMs) : rawEndMs
    if (startMs !== null) {
      if (startMs < minMs) minMs = startMs
      if (startMs > maxMs) maxMs = startMs
    }
    if (endMs !== null) {
      if (endMs < minMs) minMs = endMs
      if (endMs > maxMs) maxMs = endMs
    }
    parsed.push({ edge, startMs, endMs })
  }

  const hasSpan = Number.isFinite(minMs) && Number.isFinite(maxMs) && maxMs > minMs
  const spanMs = hasSpan ? maxMs - minMs : null

  const buckets: Record<RuntimeLensLane, TimelineSegment[]> = {
    keeper: [],
    masc_policy_runtime: [],
    agent_core_agent: [],
    tool_runtime: [],
    memory_context: [],
  }

  for (const item of parsed) {
    const tone = edgeTone(item.edge)
    if (spanMs !== null && item.startMs !== null) {
      const endMs = item.endMs ?? item.startMs
      const rawLeft = ((item.startMs - minMs) / spanMs) * 100
      const rawWidth = ((endMs - item.startMs) / spanMs) * 100
      const leftPct = Math.max(0, Math.min(96, rawLeft))
      const widthPct = Math.max(3, Math.min(100 - leftPct, rawWidth))
      buckets[item.edge.lane].push({ edge: item.edge, leftPct, widthPct, tone })
    } else {
      const laneItems = buckets[item.edge.lane]
      const leftPct = Math.min(92, laneItems.length * 8)
      laneItems.push({ edge: item.edge, leftPct, widthPct: 6, tone })
    }
  }

  const laneTimeline = (lane: RuntimeLensLane): LaneTimeline => {
    const segments = buckets[lane]
    if (spanMs === null || segments.length < 2) {
      return { segments, span: null }
    }
    const firstLeft = Math.min(...segments.map((s) => s.leftPct))
    const lastRight = Math.max(...segments.map((s) => s.leftPct + s.widthPct))
    const width = Math.max(0, Math.min(100 - firstLeft, lastRight - firstLeft))
    return {
      segments,
      span: width > 0 ? { leftPct: firstLeft, widthPct: width } : null,
    }
  }

  return {
    spanMs,
    byLane: {
      keeper: laneTimeline('keeper'),
      masc_policy_runtime: laneTimeline('masc_policy_runtime'),
      agent_core_agent: laneTimeline('agent_core_agent'),
      tool_runtime: laneTimeline('tool_runtime'),
      memory_context: laneTimeline('memory_context'),
    },
  }
}

function edgeTooltip(edge: RuntimeLensClockEdge): string {
  const parts = [`${edge.event} (${edge.status})`, edge.observedAt]
  if (edge.toolBatchId) {
    const pos = edge.batchIndex !== null && edge.batchSize !== null
      ? ` #${edge.batchIndex + 1}/${edge.batchSize}`
      : ''
    parts.push(`batch ${edge.toolBatchId}${pos}`)
  } else if (edge.directCall) {
    parts.push('direct call')
  }
  if (edge.checkpointId) parts.push(`checkpoint ${edge.checkpointId}`)
  if (edge.eventBusCorrelationId) parts.push(`corr ${edge.eventBusCorrelationId}`)
  return parts.join(' · ')
}

function formatSentCode<K extends string>(
  code: SentCode<K>,
  labels: Readonly<Record<K, string>>,
): string {
  return code.kind === 'known' ? labels[code.code] : code.raw
}

function formatActivationMode(mode: string | null): string | null {
  if (!mode) return null
  switch (mode) {
    case 'autonomous':
      return '자율 실행'
    case 'reactive':
      return '반응형'
    case 'manual':
      return '수동'
    default:
      return mode
  }
}

function formatReceiptDisposition(kind: string): { readonly label: string; readonly tone: string } {
  switch (kind) {
    case 'retry_later':
      return { label: '나중에 재시도', tone: 'warn' }
    case 'fail_open_next_runtime':
      return { label: '다음 런타임 전환', tone: 'info' }
    default:
      return { label: kind, tone: '' }
  }
}

function formatBoardError(error: KeeperBoardAttentionReadError): string {
  const ledger = BOARD_LEDGER_LABELS[error.ledger]
  if (error.kind === 'ledger_unavailable') return `${ledger} 조회 불가`
  return `${ledger} 해독 불가 ${error.rows}행`
}

function formatShortIso(raw: string | null): string | null {
  if (!raw) return null
  const ms = Date.parse(raw)
  if (!Number.isFinite(ms)) return raw
  return new Date(ms).toLocaleTimeString('ko-KR', {
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
  })
}

/** How much of the selected turn's record the gap list was derived from. */
type GapBasis = 'whole_turn' | 'part' | 'none'

function gapBasis(rowsRead: number, rowsExact: boolean): GapBasis {
  if (rowsRead === 0) return 'none'
  return rowsExact ? 'whole_turn' : 'part'
}

const GAP_BASIS_NOTES: Readonly<Record<GapBasis, string | null>> = {
  whole_turn: null,
  part: '실행 기록의 일부만 읽었습니다. 다른 구간에 있는 단계도 누락으로 보일 수 있습니다.',
  none: '이 구간에서 읽은 실행 기록이 없습니다. 아래는 설정과 도구 기록에서 찾은 항목입니다.',
}

function emptyGapsText(basis: GapBasis, health: SentCode<TraceHealth>): { readonly clean: boolean; readonly text: string } {
  if (basis === 'part') return { clean: false, text: '이 구간만 확인함 · 읽은 기록에서는 누락을 찾지 못했습니다' }
  if (basis === 'whole_turn' && health.kind === 'known' && health.code === 'ok') {
    return { clean: true, text: '누락된 실행 단계 없음' }
  }
  return { clean: false, text: '실행 단계 누락 여부를 확인하지 못함' }
}

export interface KeeperRuntimeLensPanelProps {
  readonly keeper: string
  readonly turn: number
  /** Rows of the selected turn on this page. */
  readonly rowsRead: number
  readonly rowsExact: boolean
  readonly health: SentCode<TraceHealth>
  readonly staleReason: SentCode<TraceStaleReason> | null
  readonly runtimeLens: RuntimeLens
  readonly linkedArtifacts: LinkedArtifacts | null
  readonly sourceOutcomes: SourceOutcomes | null
  readonly eventBus: EventBusSummary | null
  readonly onInspect?: (payload: WorkspaceInspectPayload) => void
  readonly onSelectTab?: (tab: DebugCompanionTab) => void
}

export function KeeperRuntimeLensPanel(props: KeeperRuntimeLensPanelProps) {
  const {
    keeper,
    turn,
    rowsRead,
    rowsExact,
    health,
    staleReason,
    runtimeLens,
    linkedArtifacts,
    sourceOutcomes,
    eventBus,
    onInspect,
    onSelectTab,
  } = props

  const healthMeta = health.kind === 'known'
    ? HEALTH_META[health.code]
    : { label: health.raw, tone: 'warn' }
  const basis = gapBasis(rowsRead, rowsExact)
  const gapNote = GAP_BASIS_NOTES[basis]
  const emptyGaps = emptyGapsText(basis, health)
  const timeline = buildTimelineWindow(runtimeLens.clockEdges)
  const { providerLane, configDrift } = runtimeLens.axes
  const hasConfigDriftNotice = configDrift.runtimeOverride || configDrift.hasLiveOverride || configDrift.status !== 'ok'

  const artifactGroups: ReadonlyArray<{
    readonly kind: LinkedArtifactKind
    readonly items: readonly LinkedArtifact[]
  }> = linkedArtifacts
    ? [
        { kind: 'execution_receipt', items: linkedArtifacts.receipts },
        { kind: 'agent_core_checkpoint', items: linkedArtifacts.checkpoints },
        { kind: 'tool_call_log', items: linkedArtifacts.toolCallLogs },
      ]
    : []
  const totalArtifacts = artifactGroups.reduce((sum, group) => sum + group.items.length, 0)

  const handleInspectArtifact = (artifact: LinkedArtifact) => {
    if (!artifact.present) return
    if (artifact.kind === 'agent_core_checkpoint' && onSelectTab) {
      onSelectTab('context')
      return
    }
    if (!onInspect) return
    onInspect({
      title: `${ARTIFACT_KIND_LABELS[artifact.kind]} · ${artifactBasename(artifact.path)}`,
      subtitle: `${keeper} · 턴 #${turn}`,
      kind: artifact.kind,
      itemId: artifact.path,
      data: artifact,
    })
  }

  return html`
    <div className="krl-panel" data-testid="runtime-lens-panel">
      <div className="krl-pill-wrap" aria-label="턴 실행 요약">
        <span className="kp-pill" data-tone=${healthMeta.tone || undefined} data-testid="runtime-lens-health">
          상태: ${healthMeta.label}
        </span>
        ${staleReason && html`
          <span className="kp-pill" data-tone="warn" title=${staleReason.kind === 'known' ? staleReason.code : staleReason.raw}>
            ${formatSentCode(staleReason, STALE_REASON_LABELS)}
          </span>
        `}
        ${providerLane.resolved && html`
          <span className="kp-pill" data-tone="info">
            레인: ${providerLane.resolvedLane ?? providerLane.status ?? '해소됨'}
          </span>
        `}
        ${hasConfigDriftNotice && html`
          <span className="kp-pill" data-tone="warn" data-testid="runtime-lens-config-drift">
            ${configDrift.runtimeOverride
              ? `런타임 오버라이드 (${configDrift.liveRuntimeId ?? 'live'})`
              : configDrift.hasLiveOverride
                ? `실시간 설정 오버라이드 ${configDrift.overrideFields.length}건`
                : `설정 상태: ${configDrift.status}`}
          </span>
        `}
        ${runtimeLens.toolCoverage && html`
          <span
            className="kp-pill"
            data-tone=${runtimeLens.toolCoverage.truncated || runtimeLens.toolCoverage.unattributed > 0 || runtimeLens.toolCoverage.duplicateExecution ? 'warn' : 'info'}
          >
            도구 범위: 직접 ${runtimeLens.toolCoverage.directCalls}건${runtimeLens.toolCoverage.truncated ? ' · 잘림' : ''}${runtimeLens.toolCoverage.unattributed > 0 ? ` · 미귀속 ${runtimeLens.toolCoverage.unattributed}` : ''}${runtimeLens.toolCoverage.duplicateExecution ? ' · 중복 실행' : ''}
          </span>
        `}
      </div>

      <section className="krl-section" aria-label="실행 레인 타임라인" data-testid="runtime-lens-swimlanes">
        <div className="krl-section-head">
          <h4 className="krl-section-title">실행 레인 (5개)</h4>
          ${timeline.spanMs !== null && html`
            <span className="krl-span-badge" data-testid="runtime-lens-clock-span">
              표시 구간 ${formatDurationMs(timeline.spanMs)}
            </span>
          `}
        </div>
        <ol className="krl-swimlanes">
          ${RUNTIME_LENS_LANES.map((laneKey) => {
            const lane = runtimeLens.swimlanes[laneKey]
            const completeness = COMPLETENESS_META[lane.completeness]
            const { segments, span } = timeline.byLane[laneKey]
            return html`
              <li key=${laneKey} className="krl-lane" data-testid=${`runtime-lens-lane-${laneKey}`}>
                <div className="krl-lane-head">
                  <span className="krl-lane-name">${lane.label || LANE_LABELS[laneKey]}</span>
                  <div className="krl-lane-meta">
                    <span className="kp-pill" data-tone=${completeness.tone || undefined}>
                      ${completeness.label}
                    </span>
                    <span className="krl-mono">${lane.terminalStatus}</span>
                    <span>${lane.eventCount}건</span>
                  </div>
                </div>
                <div
                  className="krl-track"
                  aria-label=${`${lane.label || LANE_LABELS[laneKey]} 타임라인 (${segments.length}개 엣지)`}
                >
                  ${span && html`
                    <span
                      className="krl-track-span"
                      style=${{ left: `${span.leftPct.toFixed(2)}%`, width: `${span.widthPct.toFixed(2)}%` }}
                    />
                  `}
                  ${segments.length > 0
                    ? segments.map((seg, index) => html`
                        <span
                          key=${`${seg.edge.edgeId}:${index}`}
                          className="krl-track-bar"
                          data-tone=${seg.tone}
                          title=${edgeTooltip(seg.edge)}
                          style=${{ left: `${seg.leftPct.toFixed(2)}%`, width: `${seg.widthPct.toFixed(2)}%` }}
                        />
                      `)
                    : html`<span className="krl-track-empty">시계 엣지 없음</span>`}
                </div>
                ${lane.events.length > 0 && html`
                  <div className="krl-event-chips">
                    ${lane.events.map((ev) => html`
                      <span key=${ev.event} className="krl-chip">${ev.event} ×${ev.count}</span>
                    `)}
                  </div>
                `}
              </li>
            `
          })}
        </ol>
      </section>

      <section className="krl-section" aria-label="실행 단계 누락 진단" data-testid="runtime-lens-gaps">
        <div className="krl-section-head">
          <h4 className="krl-section-title">실행 누락 진단</h4>
          ${(runtimeLens.gaps.length > 0 || emptyGaps.clean) && html`
            <span className="krl-span-badge">${runtimeLens.gaps.length}건</span>
          `}
        </div>
        ${runtimeLens.gaps.length === 0
          ? emptyGaps.clean
            ? html`<div className="krl-gaps-clean" data-testid="runtime-lens-gaps-clean" role="status">${emptyGaps.text}</div>`
            : html`<div className="krl-muted" data-testid="runtime-lens-gaps-unconfirmed" role="status">${emptyGaps.text}</div>`
          : html`
              ${gapNote && html`<p className="krl-gap-detail" data-testid="runtime-lens-gaps-basis">${gapNote}</p>`}
              <ul className="krl-gap-list">
                ${runtimeLens.gaps.map((gap, index) => {
                  const sev = GAP_SEVERITY_META[gap.severity]
                  const rawCode = gap.code.kind === 'known' ? gap.code.code : gap.code.raw
                  const label = gap.code.kind === 'known' ? GAP_CODE_LABELS[gap.code.code] : '알 수 없는 실행 누락'
                  return html`
                    <li
                      key=${`${rawCode}:${gap.lane}:${index}`}
                      className="krl-gap-card"
                      data-severity=${gap.severity}
                      data-testid="runtime-lens-gap-card"
                    >
                      <div className="krl-gap-head">
                        <span className="kp-pill" data-tone=${sev.tone}>${sev.label}</span>
                        <span className="kp-pill">${LANE_LABELS[gap.lane]}</span>
                        <span className="krl-gap-label">${label}</span>
                        <code className="krl-gap-code">${rawCode}</code>
                      </div>
                      ${gap.detail && html`<p className="krl-gap-detail">${gap.detail}</p>`}
                    </li>
                  `
                })}
              </ul>
            `}
      </section>

      ${linkedArtifacts !== null && html`
        <section className="krl-section" aria-label="연결된 아티팩트" data-testid="runtime-lens-artifacts">
          <div className="krl-section-head">
            <h4 className="krl-section-title">연결된 아티팩트</h4>
            <span className="krl-span-badge">${totalArtifacts}건</span>
          </div>
          ${totalArtifacts === 0
            ? html`<div className="krl-muted">연결된 아티팩트 없음</div>`
            : html`
                <div className="krl-artifact-groups">
                  ${artifactGroups.map((group) => group.items.length === 0 ? null : html`
                    <div key=${group.kind} className="krl-artifact-group">
                      <span className="krl-artifact-group-label">${ARTIFACT_KIND_LABELS[group.kind]}</span>
                      ${group.items.map((artifact) => {
                        const base = artifactBasename(artifact.path)
                        const actionLabel = artifact.kind === 'agent_core_checkpoint' && onSelectTab
                          ? '컨텍스트 탭'
                          : onInspect
                            ? '상세 보기'
                            : null
                        return html`
                          <div key=${`${artifact.kind}:${artifact.path}`} className="krl-artifact-row" data-testid="runtime-lens-artifact-row">
                            <div className="krl-artifact-info">
                              <span className="krl-artifact-name" title=${artifact.path}>${base}</span>
                              ${artifact.fileStat && html`
                                <span className="krl-artifact-size">${formatBytes(artifact.fileStat.sizeBytes)}</span>
                              `}
                            </div>
                            ${!artifact.present
                              ? html`
                                  <button type="button" className="kp-pill" data-tone="warn" disabled>
                                    파일 없음
                                  </button>
                                `
                              : actionLabel
                                ? html`
                                    <button
                                      type="button"
                                      className="btn-ghost"
                                      onClick=${() => handleInspectArtifact(artifact)}
                                    >
                                      ${actionLabel}
                                    </button>
                                  `
                                : html`<span className="kp-pill" data-tone="ok">확인됨</span>`}
                          </div>
                        `
                      })}
                    </div>
                  `)}
                </div>
              `}
        </section>
      `}

      ${(sourceOutcomes !== null || eventBus !== null) && html`
        <section className="krl-section" aria-label="입력 소스 결과 및 이벤트 버스">
          ${sourceOutcomes !== null && html`
            <div className="krl-strip" data-testid="runtime-lens-source-outcomes">
              <div className="krl-section-head">
                <h4 className="krl-section-title">입력 소스 정산</h4>
                ${sourceOutcomes.state === 'observed'
                  ? html`
                      <span
                        className="kp-pill"
                        data-tone=${SOURCE_COVERAGE_META[sourceOutcomes.coverage.state].tone || undefined}
                      >
                        ${SOURCE_COVERAGE_META[sourceOutcomes.coverage.state].label}
                      </span>
                    `
                  : html`<span className="kp-pill" data-tone="warn">미관측</span>`}
              </div>
              ${sourceOutcomes.state === 'unavailable'
                ? html`
                    <div className="krl-pill-wrap">
                      <span className="krl-muted">${formatSentCode(sourceOutcomes.reason, SOURCE_UNAVAILABLE_LABELS)}</span>
                      <code className="krl-gap-code">
                        ${sourceOutcomes.reason.kind === 'known' ? sourceOutcomes.reason.code : sourceOutcomes.reason.raw}
                      </code>
                    </div>
                  `
                : html`
                    <div className="krl-pill-wrap">
                      <span className="krl-span-badge">${sourceOutcomes.coverage.rowsInspected}행 검사</span>
                      ${sourceOutcomes.coverage.invalidJsonRows > 0 && html`
                        <span className="kp-pill" data-tone="warn">JSON 오류 ${sourceOutcomes.coverage.invalidJsonRows}행</span>
                      `}
                      ${sourceOutcomes.coverage.invalidLedgerRows > 0 && html`
                        <span className="kp-pill" data-tone="warn">원장 오류 ${sourceOutcomes.coverage.invalidLedgerRows}행</span>
                      `}
                      ${sourceOutcomes.coverage.storageError && html`
                        <span className="kp-pill" data-tone="bad">저장소 읽기 오류</span>
                      `}
                    </div>
                    ${sourceOutcomes.sources.length === 0
                      ? html`<div className="krl-muted">연결된 입력 소스 없음</div>`
                      : html`
                          <ul className="krl-source-list">
                            ${sourceOutcomes.sources.map((src) => html`
                              <li key=${`${src.stimulusId}:${src.admittedRevision}`} className="krl-source-row">
                                <div className="krl-lane-head">
                                  <span className="krl-source-id">${src.stimulusId}</span>
                                  <span className="krl-mono" title=${src.sourceSnapshotRef}>
                                    rev ${src.admittedRevision} · ${src.sourceSnapshotRef.slice(0, 12)}
                                  </span>
                                </div>
                                ${src.receipts.length === 0
                                  ? html`<span className="krl-muted">정산 영수증 없음</span>`
                                  : html`
                                      <div className="krl-pill-wrap">
                                        ${src.receipts.map((rcpt) => {
                                          const meta = rcpt.kind.kind === 'known'
                                            ? RECEIPT_KIND_LABELS[rcpt.kind.code]
                                            : { label: rcpt.kind.raw, tone: 'warn' }
                                          return html`
                                            <span
                                              key=${rcpt.transitionId}
                                              className="kp-pill"
                                              data-tone=${meta.tone}
                                              title=${`${rcpt.transitionId} · ${rcpt.eventId}`}
                                            >
                                              ${meta.label}
                                            </span>
                                          `
                                        })}
                                      </div>
                                    `}
                              </li>
                            `)}
                          </ul>
                        `}
                  `}
            </div>
          `}

          ${eventBus !== null && html`
            <div className="krl-strip" data-testid="runtime-lens-event-bus">
              <div className="krl-section-head">
                <h4 className="krl-section-title">이벤트 버스 상관</h4>
                <span className="krl-span-badge">${eventBus.correlatedCount}건</span>
              </div>
              ${eventBus.correlationIds.length === 0 && eventBus.runIds.length === 0
                ? html`<div className="krl-muted">상관 ID 없음</div>`
                : html`
                    <div className="krl-event-chips">
                      ${eventBus.correlationIds.map((id) => html`
                        <span key=${`corr:${id}`} className="krl-chip">corr:${id}</span>
                      `)}
                      ${eventBus.runIds.map((id) => html`
                        <span key=${`run:${id}`} className="krl-chip">run:${id}</span>
                      `)}
                    </div>
                  `}
            </div>
          `}
        </section>
      `}
    </div>
  `
}

export interface KeeperAutonomyRecoveryStripProps {
  readonly keeperName: string
  readonly canReadTurns: boolean
}

function renderRosterAutonomySummary(
  row: KeeperRosterItem,
  waiting: KeeperRosterItem['waiting_summary'],
) {
  const modeLabel = formatActivationMode(row.activation_mode)
  const rest = row.runtime_path_rest ?? null
  const receiptDisp = row.receipt_disposition ?? null
  const failures = row.runtime_lane_failures ?? []
  const latestFailure = failures.at(-1) ?? null
  const opAction = keeperOperatorAction(row)

  return html`
    <div className="krl-strip-meta" data-testid="autonomy-roster-pills">
      ${modeLabel && html`<span className="kp-pill" data-tone="info">${modeLabel}</span>`}
      <span className="kp-pill" data-tone=${row.paused ? 'warn' : 'ok'}>
        ${row.paused ? '일시정지' : row.phase}
      </span>
      ${row.attention.state === 'clear'
        ? html`<span className="kp-pill" data-tone="ok">상태 정상</span>`
        : row.attention.state === 'retrying'
          ? html`<span className="kp-pill" data-tone="warn">${KEEPER_RETRYING_LABEL}</span>`
          : html`<span className="kp-pill" data-tone="bad">차단됨</span>`}
      ${row.runtime_id && html`<span className="krl-chip">${row.runtime_id}</span>`}
      ${rest && html`
        <span
          className="kp-pill"
          data-tone=${rest.status === 'serving' ? 'ok' : rest.status === 'resting' ? 'warn' : rest.status === 'not_loaded' ? 'bad' : undefined}
        >
          ${rest.status === 'serving'
            ? '경로 응답 중'
            : rest.status === 'resting'
              ? `경로 휴식${rest.release_at ? ` · 해제 ${formatShortIso(rest.release_at)}` : ''}`
              : rest.status === 'not_loaded'
                ? '모델 설정 없음'
                : '런타임 미지정'}
        </span>
      `}
      ${receiptDisp && html`
        <span
          className="kp-pill"
          data-tone=${formatReceiptDisposition(receiptDisp.kind).tone || undefined}
          title=${receiptDisp.reason}
        >
          ${formatReceiptDisposition(receiptDisp.kind).label}
        </span>
      `}
      ${failures.length > 0 && html`
        <span className="kp-pill" data-tone="warn">레인 실패 ${failures.length}건</span>
      `}
      ${opAction && html`
        <span className="kp-pill" data-tone="warn" title=${opAction.reason ?? undefined}>
          조치: ${opAction.label}
        </span>
      `}
      ${waiting && ('unavailable' in waiting
        ? html`<span className="kp-pill" data-tone="warn">대기 상태 미확인</span>`
        : html`
            <span className="kp-pill" data-tone=${waiting.count > 0 ? 'info' : undefined}>
              대기 ${waiting.count}건 (${waiting.state})
            </span>
          `)}
    </div>

    ${row.attention.state === 'blocked' && html`
      <p className="krl-strip-note" role="status">${row.attention.summary}</p>
    `}
    ${rest?.status === 'not_loaded' && html`
      <p className="krl-strip-note">${NO_MODEL_SETTINGS}</p>
    `}
    ${row.next_action && html`
      <p className="krl-strip-note">다음 단계: ${row.next_action}</p>
    `}
    ${waiting && !('unavailable' in waiting) && waiting.primary_reason && html`
      <p className="krl-strip-note">
        대기 사유: ${waiting.primary_reason}${waiting.due_at ? ` (예정 ${formatShortIso(waiting.due_at)})` : ''}
      </p>
    `}
    ${latestFailure && html`
      <div className="krl-strip-sub" data-testid="autonomy-latest-failover">
        <div className="krl-strip-sub-head">
          <span>최근 페일오버 시도${latestFailure.attempt !== null ? ` #${latestFailure.attempt}` : ''}</span>
          ${latestFailure.runtime_id && html`<span className="krl-mono">${latestFailure.runtime_id}</span>`}
        </div>
        <span>${latestFailure.summary}</span>
      </div>
    `}
  `
}

export function KeeperAutonomyRecoveryStrip(props: KeeperAutonomyRecoveryStripProps) {
  const { keeperName, canReadTurns } = props
  const epoch = sessionEpoch.value
  const { roster, turns } = readKeeperRosterSources()
  const rosterRow = roster.kind === 'value'
    ? roster.data.rows.find((row) => row.name === keeperName) ?? null
    : null
  const turnRow = turns.kind === 'value'
    ? turns.data.get(keeperName) ?? null
    : null
  const waitingSummary = turnRow?.waiting ?? rosterRow?.waiting_summary ?? null

  const boardAttention = canReadTurns ? observeKeeperBoardAttention(keeperName).value : null

  useEffect(() => {
    if (!canReadTurns) return
    void loadKeeperBoardAttention(keeperName, 'mount')
  }, [keeperName, canReadTurns, epoch])

  if (!canReadTurns) return null

  const attentionEntry = boardAttention?.kind === 'value'
    ? boardAttentionEntryFor(boardAttention.data, keeperName)
    : null
  const attentionErrors = boardAttention?.kind === 'value' ? boardAttention.data.errors : []
  const waitingCount = attentionEntry?.waiting?.count ?? 0
  const failedCount = attentionEntry?.failed?.count ?? 0
  const heldRows = attentionEntry?.held ?? []
  const hasBoardIssues = waitingCount > 0 || failedCount > 0 || heldRows.length > 0 || attentionErrors.length > 0

  return html`
    <section className="kp-card krl-strip" aria-label="자율 실행 · 복구 상태" data-testid="keeper-autonomy-recovery-strip">
      <div className="kp-card-head">
        <h3>자율 실행 · 복구 상태</h3>
        <span className="krl-span-badge">읽기 전용</span>
      </div>

      ${rosterRow
        ? renderRosterAutonomySummary(rosterRow, waitingSummary)
        : html`
            <div className="krl-strip-meta" data-testid="autonomy-roster-unconfirmed">
              ${roster.kind === 'loading'
                ? html`<span className="kp-pill">실행 상태 확인 중…</span>`
                : html`<span className="kp-pill" data-tone="warn" role="status">실행 상태 미확인</span>`}
            </div>
          `}

      ${canReadTurns && html`
        <div className="krl-strip-meta" data-testid="autonomy-board-attention" aria-label="보드 주의 상태 (읽기 전용)">
          ${!boardAttention || boardAttention.kind === 'loading'
            ? html`<span className="kp-pill" data-testid="board-attention-loading">보드 주의 확인 중…</span>`
            : boardAttention.kind === 'failed'
              ? html`<span className="kp-pill" data-tone="warn" data-testid="board-attention-unconfirmed" role="status">보드 주의 미확인</span>`
              : boardAttention.kind === 'value'
                ? !hasBoardIssues
                  ? html`<span className="kp-pill" data-tone="ok" data-testid="board-attention-clear">보드 주의 정상</span>`
                  : html`
                      ${waitingCount > 0 && html`
                        <span className="kp-pill" data-tone="info" data-testid="board-attention-waiting">
                          보드 대기 ${waitingCount}건
                        </span>
                      `}
                      ${failedCount > 0 && html`
                        <span className="kp-pill" data-tone="bad" data-testid="board-attention-failed">
                          판단 실패 ${failedCount}건
                        </span>
                      `}
                      ${heldRows.map((held) => html`
                        <span
                          key=${held.reason}
                          className="kp-pill"
                          data-tone="warn"
                          data-testid="board-attention-held"
                          title=${held.reason}
                        >
                          보류(${BOARD_HELD_REASON_LABELS[held.reason]}) ${held.count}건
                        </span>
                      `)}
                      ${attentionErrors.map((errItem, idx) => html`
                        <span
                          key=${`${errItem.ledger}:${errItem.kind}:${idx}`}
                          className="kp-pill"
                          data-tone="bad"
                          data-testid="board-attention-error"
                        >
                          ${formatBoardError(errItem)}
                        </span>
                      `)}
                    `
                : html`<span className="kp-pill" data-testid="board-attention-unconfirmed">보드 주의 미확인</span>`}
        </div>
      `}
    </section>
  `
}
