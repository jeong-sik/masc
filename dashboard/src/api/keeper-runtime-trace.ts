import {
  describeWireType,
  expectNullableStringField,
  expectRecordElements,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectStringElements,
  readCode,
  type SentCode,
} from '../lib/wire-decode'
import { isRecord } from '../lib/type-guards'
import { apiGet } from '../core/transport'

export interface TraceTurn {
  readonly keeper: string
  readonly trace: string
  readonly turn: number
}

export const TRACE_HEALTH_CODES = ['ok', 'partial', 'incomplete', 'empty'] as const
export type TraceHealth = (typeof TRACE_HEALTH_CODES)[number]

export const TRACE_STALE_REASON_CODES = [
  'manifest_read_failed',
  'manifest_scan_incomplete',
  'no_manifest_rows',
  'missing_turn_finished',
  'no_matching_receipt_rows',
] as const
export type TraceStaleReason = (typeof TRACE_STALE_REASON_CODES)[number]

export const RUNTIME_LENS_LANES = [
  'keeper',
  'masc_policy_runtime',
  'agent_core_agent',
  'tool_runtime',
  'memory_context',
] as const
export type RuntimeLensLane = (typeof RUNTIME_LENS_LANES)[number]

export const SWIMLANE_COMPLETENESS_VALUES = [
  'complete',
  'finished',
  'mandatory_present',
  'incomplete',
  'not_observed',
  'not_applicable',
] as const
export type SwimlaneCompleteness = (typeof SWIMLANE_COMPLETENESS_VALUES)[number]

export const RUNTIME_LENS_GAP_CODES = [
  'missing_turn_finished',
  'keeper_runtime_override_drift',
  'context_delta_missing',
  'lane_mandatory_event_missing',
  'receipt_missing',
  'turn_terminal_incomplete',
  'agent_core_link_missing',
  'phase_gate_missing',
  'runtime_decision_missing',
  'context_digest_missing',
  'clock_edges_window_truncated',
  'clock_context_injection_missing',
  'clock_event_bus_uncorrelated',
  'clock_checkpoint_without_context',
  'clock_checkpoint_group_open',
  'clock_memory_injection_unflushed',
  'clock_parent_edge_missing',
  'tool_batch_evidence_partial',
  'tool_batch_open',
  'direct_tool_call_unsettled',
  'tool_call_log_unavailable',
] as const
export type RuntimeLensGapCode = (typeof RUNTIME_LENS_GAP_CODES)[number]

export const RUNTIME_LENS_GAP_SEVERITIES = ['info', 'warn', 'error'] as const
export type RuntimeLensGapSeverity = (typeof RUNTIME_LENS_GAP_SEVERITIES)[number]

export const LINKED_ARTIFACT_KINDS = [
  'execution_receipt',
  'agent_core_checkpoint',
  'tool_call_log',
] as const
export type LinkedArtifactKind = (typeof LINKED_ARTIFACT_KINDS)[number]

export const RUNTIME_LENS_CLOCK_GROUP_TYPES = [
  'turn',
  'checkpoint',
  'event_bus_correlation',
  'tool_batch',
  'memory_injection',
] as const
export type RuntimeLensClockGroupType = (typeof RUNTIME_LENS_CLOCK_GROUP_TYPES)[number]

export const SOURCE_OUTCOME_UNAVAILABLE_REASONS = [
  'exact_turn_required',
  'ambiguous_turn_start',
  'incomplete_manifest',
  'missing_turn_start',
  'intake_not_recorded',
  'invalid_intake_sources',
] as const
export type SourceOutcomeUnavailableReason = (typeof SOURCE_OUTCOME_UNAVAILABLE_REASONS)[number]

export const SOURCE_OUTCOME_COVERAGE_STATES = [
  'not_needed',
  'unavailable',
  'partial',
  'read',
] as const
export type SourceOutcomeCoverageState = (typeof SOURCE_OUTCOME_COVERAGE_STATES)[number]

export const SOURCE_OUTCOME_RECEIPT_KINDS = [
  'cancelled',
  'transferred',
  'ack_turn_completed',
  'ack_hitl_terminal',
] as const
export type SourceOutcomeReceiptKind = (typeof SOURCE_OUTCOME_RECEIPT_KINDS)[number]

export interface RuntimeLensGap {
  readonly code: SentCode<RuntimeLensGapCode>
  readonly severity: RuntimeLensGapSeverity
  readonly lane: RuntimeLensLane
  readonly detail: string | null
}

export interface RuntimeLensSwimlaneEvent {
  readonly event: string
  readonly count: number
}

export interface RuntimeLensDagEdge {
  readonly parentEventId: string
  readonly eventId: string
}

export interface RuntimeLensSwimlane {
  readonly lane: RuntimeLensLane
  readonly label: string
  readonly eventCount: number
  readonly terminalStatus: string
  readonly completeness: SwimlaneCompleteness
  readonly gapCodes: readonly string[]
  readonly gapBadge: string | null
  readonly events: readonly RuntimeLensSwimlaneEvent[]
  readonly dagEdges: readonly RuntimeLensDagEdge[]
}

export interface RuntimeLensClockEdge {
  readonly edgeId: string
  readonly lane: RuntimeLensLane
  readonly event: string
  readonly status: string
  readonly observedAt: string
  readonly sourceClock: string
  readonly startedAt: string | null
  readonly finishedAt: string | null
  readonly toolBatchId: string | null
  readonly executionId: string | null
  readonly batchIndex: number | null
  readonly batchSize: number | null
  readonly plannedIndex: number | null
  readonly directCall: boolean
  readonly checkpointId: string | null
  readonly eventBusCorrelationId: string | null
  readonly causalityVerified: boolean
  readonly causalityDriven: boolean
}

export interface RuntimeLensClockGroup {
  readonly groupType: SentCode<RuntimeLensClockGroupType>
  readonly groupId: string
  readonly edgeCount: number
  readonly expectedCount: number | null
  readonly edgeIds: readonly string[]
  readonly executionIds: readonly string[]
  readonly lanes: readonly string[]
  readonly events: readonly string[]
  readonly statuses: readonly string[]
  readonly firstObservedAt: string | null
  readonly lastObservedAt: string | null
  readonly closed: boolean
  readonly terminalEvents: readonly string[]
  readonly parentEventIds: readonly string[]
  readonly causedBy: readonly string[]
  readonly eventBusEventCount: number
  readonly eventBusPayloadKinds: readonly string[]
}

export interface RuntimeLensToolCoverage {
  readonly scope: string
  readonly keeperTurnId: number
  readonly truncated: boolean
  readonly unattributed: number
  readonly directCalls: number
  readonly duplicateExecution: boolean
  readonly ledgerFrom: number | null
}

export interface RuntimeLens {
  readonly turnClock: {
    readonly traceId: string
    readonly keeperTurnId: number | null
    readonly maxAgentCoreTurnCount: number | null
    readonly terminalEventPresent: boolean
    readonly terminalEvent: string | null
  }
  readonly axes: {
    readonly lifecycle: {
      readonly turnStartedCount: number
      readonly phaseGateDecidedCount: number
      readonly preDispatchBlockedCount: number
      readonly receiptAppendedCount: number
      readonly turnFinishedCount: number
      readonly terminalStatus: string
    }
    readonly providerLane: {
      readonly resolved: boolean
      readonly status: string | null
      readonly resolvedLane: string | null
    }
    readonly configDrift: {
      readonly present: boolean
      readonly status: string
      readonly error: string | null
      readonly hasLiveOverride: boolean
      readonly runtimeOverride: boolean
      readonly overrideFields: readonly string[]
      readonly defaultRuntimeId: string | null
      readonly liveRuntimeId: string | null
    }
    readonly context: {
      readonly contextInjectedCount: number
      readonly eventBusCorrelatedCount: number
      readonly checkpointLoadedCount: number
      readonly checkpointSavedCount: number
    }
  }
  readonly swimlanes: Readonly<Record<RuntimeLensLane, RuntimeLensSwimlane>>
  readonly toolCoverage: RuntimeLensToolCoverage | null
  readonly clockEdges: readonly RuntimeLensClockEdge[]
  readonly clockGroups: readonly RuntimeLensClockGroup[]
  readonly gaps: readonly RuntimeLensGap[]
}

export interface LinkedArtifactFileStat {
  readonly sizeBytes: number
  readonly mtime: number
}

export interface LinkedArtifact {
  readonly kind: LinkedArtifactKind
  readonly path: string
  readonly present: boolean
  readonly fileStat: LinkedArtifactFileStat | null
}

export interface LinkedArtifacts {
  readonly receipts: readonly LinkedArtifact[]
  readonly checkpoints: readonly LinkedArtifact[]
  readonly toolCallLogs: readonly LinkedArtifact[]
}

export interface SourceOutcomeReceipt {
  readonly transitionId: string
  readonly eventId: string
  readonly appliedAt: number
  readonly kind: SentCode<SourceOutcomeReceiptKind>
}

export interface SourceOutcomeEntry {
  readonly stimulusId: string
  readonly sourceSnapshotRef: string
  readonly admittedRevision: string
  readonly receipts: readonly SourceOutcomeReceipt[]
}

export interface SourceOutcomeCoverage {
  readonly state: SourceOutcomeCoverageState
  readonly rowsInspected: number
  readonly invalidJsonRows: number
  readonly invalidLedgerRows: number
  readonly storageError: boolean
}

export type SourceOutcomes =
  | {
      readonly state: 'unavailable'
      readonly schema: string
      readonly observedAt: number
      readonly reason: SentCode<SourceOutcomeUnavailableReason>
    }
  | {
      readonly state: 'observed'
      readonly schema: string
      readonly observedAt: number
      readonly coverage: SourceOutcomeCoverage
      readonly sources: readonly SourceOutcomeEntry[]
    }

export interface EventBusSummary {
  readonly correlatedCount: number
  readonly correlationIds: readonly string[]
  readonly runIds: readonly string[]
}

export interface TurnIdentitySummary {
  readonly requestedKeeperTurnId: number | null
  readonly manifestKeeperTurnIds: readonly number[]
  readonly receiptTurnCounts: readonly number[]
  readonly maxAgentCoreTurnCount: number | null
  readonly providerLaneResolvedCount: number
  readonly runtimeCompletedCount: number
  readonly runtimeFailedCount: number
  readonly checkpointSavedCount: number
  readonly eventBusCorrelatedCount: number
  readonly receiptAppendedCount: number
  readonly turnFinishedCount: number
}

export interface TracePage {
  readonly events: readonly { readonly ts: string; readonly event: string; readonly status: string }[]
  readonly older: string | null
  /** True only when the server read every retained row and could decode them all. */
  readonly rowsExact: boolean
  readonly health: SentCode<TraceHealth>
  readonly staleReason: SentCode<TraceStaleReason> | null
  readonly turnIdentity: TurnIdentitySummary | null
  readonly eventBus: EventBusSummary | null
  readonly runtimeLens: RuntimeLens | null
  readonly linkedArtifacts: LinkedArtifacts | null
  readonly sourceOutcomes: SourceOutcomes | null
}

function expectStrictCode<K extends string>(
  raw: unknown,
  known: readonly K[],
  context: string,
): K {
  if (typeof raw !== 'string') {
    throw new Error(`${context}: 문자열 코드가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  const matched = known.find((candidate) => candidate === raw)
  if (matched === undefined) {
    throw new Error(`${context}: 알 수 없는 값 "${raw}"입니다.`)
  }
  return matched
}

function expectSentCode<K extends string>(
  raw: unknown,
  known: readonly K[],
  context: string,
): SentCode<K> {
  if (typeof raw !== 'string' || raw.trim() === '') {
    throw new Error(`${context}: 비어 있지 않은 문자열 코드가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  const parsed = readCode(raw, known)
  if (parsed.kind === 'absent') {
    throw new Error(`${context}: 비어 있지 않은 문자열 코드가 필요합니다.`)
  }
  return parsed
}

function expectBooleanField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): boolean {
  const value = record[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 boolean 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectOptionalBooleanField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): boolean {
  const value = record[field]
  if (value === undefined) return false
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 boolean 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectIntField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number {
  const value = record[field]
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new Error(`${context}: "${field}" 필드는 정수여야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectNonNegativeIntField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number {
  const value = expectIntField(record, field, context)
  if (value < 0) {
    throw new Error(`${context}: "${field}" 필드는 0 이상이어야 합니다 (${value} 수신).`)
  }
  return value
}

function expectNullableIntField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new Error(`${context}: "${field}" 필드는 정수나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectOptionalNullableIntField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number | null {
  const value = record[field]
  if (value === undefined || value === null) return null
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new Error(`${context}: "${field}" 필드는 정수나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectOptionalNullableStringField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): string | null {
  const value = record[field]
  if (value === undefined || value === null) return null
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectNullableFiniteNumberField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new Error(`${context}: "${field}" 필드는 유한 숫자나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectRequiredStringArrayField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly string[] {
  return expectStringElements(expectRequiredArrayField(record, field, context), field, context)
}

function expectOptionalStringArrayFieldStrict(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly string[] {
  const value = record[field]
  if (value === undefined) return []
  if (!Array.isArray(value)) {
    throw new Error(`${context}: "${field}" 필드는 문자열 배열이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return expectStringElements(value, field, context)
}

function expectRequiredIntArrayField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly number[] {
  const items = expectRequiredArrayField(record, field, context)
  for (let i = 0; i < items.length; i += 1) {
    const item = items[i]
    if (typeof item !== 'number' || !Number.isSafeInteger(item)) {
      throw new Error(`${context}: "${field}[${i}]" 항목은 정수여야 합니다 (${describeWireType(item)} 수신).`)
    }
  }
  return items as readonly number[]
}

function decodeTurnIdentity(raw: unknown): TurnIdentitySummary {
  const ctx = 'runtime_trace.turn_identity'
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  return {
    requestedKeeperTurnId: expectNullableIntField(raw, 'requested_keeper_turn_id', ctx),
    manifestKeeperTurnIds: expectRequiredIntArrayField(raw, 'manifest_keeper_turn_ids', ctx),
    receiptTurnCounts: expectRequiredIntArrayField(raw, 'receipt_turn_counts', ctx),
    maxAgentCoreTurnCount: expectNullableIntField(raw, 'max_agent_core_turn_count', ctx),
    providerLaneResolvedCount: expectNonNegativeIntField(raw, 'provider_lane_resolved_count', ctx),
    runtimeCompletedCount: expectNonNegativeIntField(raw, 'runtime_completed_count', ctx),
    runtimeFailedCount: expectNonNegativeIntField(raw, 'runtime_failed_count', ctx),
    checkpointSavedCount: expectNonNegativeIntField(raw, 'checkpoint_saved_count', ctx),
    eventBusCorrelatedCount: expectNonNegativeIntField(raw, 'event_bus_correlated_count', ctx),
    receiptAppendedCount: expectNonNegativeIntField(raw, 'receipt_appended_count', ctx),
    turnFinishedCount: expectNonNegativeIntField(raw, 'turn_finished_count', ctx),
  }
}

function decodeEventBus(raw: unknown): EventBusSummary {
  const ctx = 'runtime_trace.event_bus'
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  return {
    correlatedCount: expectNonNegativeIntField(raw, 'event_bus_correlated_count', ctx),
    correlationIds: expectRequiredStringArrayField(raw, 'correlation_ids', ctx),
    runIds: expectRequiredStringArrayField(raw, 'run_ids', ctx),
  }
}

function decodeSwimlane(
  raw: unknown,
  expectedLane: RuntimeLensLane,
): RuntimeLensSwimlane {
  const ctx = `runtime_lens.swimlanes.${expectedLane}`
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  const lane = expectStrictCode(raw.lane, RUNTIME_LENS_LANES, `${ctx}.lane`)
  if (lane !== expectedLane) {
    throw new Error(`${ctx}.lane: "${expectedLane}" 레인이어야 합니다 ("${lane}" 수신).`)
  }
  const label = expectRequiredStringField(raw, 'label', ctx)
  const eventCount = expectNonNegativeIntField(raw, 'event_count', ctx)
  const terminalStatus = expectRequiredStringField(raw, 'terminal_status', ctx)
  const completeness = expectStrictCode(raw.completeness, SWIMLANE_COMPLETENESS_VALUES, `${ctx}.completeness`)
  const gapCodes = expectRequiredStringArrayField(raw, 'gap_codes', ctx)
  const gapBadge = expectNullableStringField(raw, 'gap_badge', ctx)

  const rawEvents = expectRecordElements(expectRequiredArrayField(raw, 'events', ctx), 'events', ctx)
  const events: RuntimeLensSwimlaneEvent[] = rawEvents.map((ev, index) => ({
    event: expectRequiredStringField(ev, 'event', `${ctx}.events[${index}]`),
    count: expectNonNegativeIntField(ev, 'count', `${ctx}.events[${index}]`),
  }))

  const rawDagEdges = expectRecordElements(expectRequiredArrayField(raw, 'dag_edges', ctx), 'dag_edges', ctx)
  const dagEdges: RuntimeLensDagEdge[] = rawDagEdges.map((edge, index) => ({
    parentEventId: expectRequiredStringField(edge, 'parent_event_id', `${ctx}.dag_edges[${index}]`),
    eventId: expectRequiredStringField(edge, 'event_id', `${ctx}.dag_edges[${index}]`),
  }))

  return {
    lane,
    label,
    eventCount,
    terminalStatus,
    completeness,
    gapCodes,
    gapBadge,
    events,
    dagEdges,
  }
}

function decodeToolCoverage(raw: unknown): RuntimeLensToolCoverage | null {
  const ctx = 'runtime_lens.tool_coverage'
  if (raw === null) return null
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체나 null 이어야 합니다 (${describeWireType(raw)} 수신).`)
  }
  return {
    scope: expectRequiredStringField(raw, 'scope', ctx),
    keeperTurnId: expectIntField(raw, 'keeper_turn_id', ctx),
    truncated: expectBooleanField(raw, 'truncated', ctx),
    unattributed: expectNonNegativeIntField(raw, 'unattributed', ctx),
    directCalls: expectNonNegativeIntField(raw, 'direct_calls', ctx),
    duplicateExecution: expectBooleanField(raw, 'duplicate_execution', ctx),
    ledgerFrom: expectNullableFiniteNumberField(raw, 'ledger_from', ctx),
  }
}

function decodeClockEdge(raw: Record<string, unknown>, index: number): RuntimeLensClockEdge {
  const ctx = `runtime_lens.clock_edges[${index}]`
  return {
    edgeId: expectRequiredStringField(raw, 'edge_id', ctx),
    lane: expectStrictCode(raw.lane, RUNTIME_LENS_LANES, `${ctx}.lane`),
    event: expectRequiredStringField(raw, 'event', ctx),
    status: expectRequiredStringField(raw, 'status', ctx),
    observedAt: expectRequiredStringField(raw, 'observed_at', ctx),
    sourceClock: expectRequiredStringField(raw, 'source_clock', ctx),
    startedAt: expectOptionalNullableStringField(raw, 'started_at', ctx),
    finishedAt: expectOptionalNullableStringField(raw, 'finished_at', ctx),
    toolBatchId: expectNullableStringField(raw, 'tool_batch_id', ctx),
    executionId: expectOptionalNullableStringField(raw, 'execution_id', ctx),
    batchIndex: expectOptionalNullableIntField(raw, 'batch_index', ctx),
    batchSize: expectOptionalNullableIntField(raw, 'batch_size', ctx),
    plannedIndex: expectOptionalNullableIntField(raw, 'planned_index', ctx),
    directCall: expectOptionalBooleanField(raw, 'direct_call', ctx),
    checkpointId: expectOptionalNullableStringField(raw, 'checkpoint_id', ctx),
    eventBusCorrelationId: expectOptionalNullableStringField(raw, 'event_bus_correlation_id', ctx),
    causalityVerified: expectBooleanField(raw, 'causality_verified', ctx),
    causalityDriven: expectBooleanField(raw, 'causality_driven', ctx),
  }
}

function decodeClockGroup(raw: Record<string, unknown>, index: number): RuntimeLensClockGroup {
  const ctx = `runtime_lens.clock_groups[${index}]`
  return {
    groupType: expectSentCode(raw.group_type, RUNTIME_LENS_CLOCK_GROUP_TYPES, `${ctx}.group_type`),
    groupId: expectRequiredStringField(raw, 'group_id', ctx),
    edgeCount: expectNonNegativeIntField(raw, 'edge_count', ctx),
    expectedCount: expectOptionalNullableIntField(raw, 'expected_count', ctx),
    edgeIds: expectRequiredStringArrayField(raw, 'edge_ids', ctx),
    executionIds: expectOptionalStringArrayFieldStrict(raw, 'execution_ids', ctx),
    lanes: expectRequiredStringArrayField(raw, 'lanes', ctx),
    events: expectRequiredStringArrayField(raw, 'events', ctx),
    statuses: expectRequiredStringArrayField(raw, 'statuses', ctx),
    firstObservedAt: expectNullableStringField(raw, 'first_observed_at', ctx),
    lastObservedAt: expectNullableStringField(raw, 'last_observed_at', ctx),
    closed: expectBooleanField(raw, 'closed', ctx),
    terminalEvents: expectRequiredStringArrayField(raw, 'terminal_events', ctx),
    parentEventIds: expectRequiredStringArrayField(raw, 'parent_event_ids', ctx),
    causedBy: expectRequiredStringArrayField(raw, 'caused_by', ctx),
    eventBusEventCount: expectNonNegativeIntField(raw, 'event_bus_event_count', ctx),
    eventBusPayloadKinds: expectRequiredStringArrayField(raw, 'event_bus_payload_kinds', ctx),
  }
}

function decodeGap(raw: Record<string, unknown>, index: number): RuntimeLensGap {
  const ctx = `runtime_lens.gaps[${index}]`
  return {
    code: expectSentCode(raw.code, RUNTIME_LENS_GAP_CODES, `${ctx}.code`),
    severity: expectStrictCode(raw.severity, RUNTIME_LENS_GAP_SEVERITIES, `${ctx}.severity`),
    lane: expectStrictCode(raw.lane, RUNTIME_LENS_LANES, `${ctx}.lane`),
    detail: expectNullableStringField(raw, 'detail', ctx),
  }
}

function decodeRuntimeLens(raw: unknown): RuntimeLens {
  const ctx = 'runtime_trace.runtime_lens'
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }

  const turnClockRaw = expectRequiredRecordField(raw, 'turn_clock', ctx)
  const turnClock = {
    traceId: expectRequiredStringField(turnClockRaw, 'trace_id', `${ctx}.turn_clock`),
    keeperTurnId: expectNullableIntField(turnClockRaw, 'keeper_turn_id', `${ctx}.turn_clock`),
    maxAgentCoreTurnCount: expectNullableIntField(turnClockRaw, 'max_agent_core_turn_count', `${ctx}.turn_clock`),
    terminalEventPresent: expectBooleanField(turnClockRaw, 'terminal_event_present', `${ctx}.turn_clock`),
    terminalEvent: expectNullableStringField(turnClockRaw, 'terminal_event', `${ctx}.turn_clock`),
  }

  const axesRaw = expectRequiredRecordField(raw, 'axes', ctx)
  const lifecycleRaw = expectRequiredRecordField(axesRaw, 'lifecycle', `${ctx}.axes`)
  const providerLaneRaw = expectRequiredRecordField(axesRaw, 'provider_lane', `${ctx}.axes`)
  const configDriftRaw = expectRequiredRecordField(axesRaw, 'config_drift', `${ctx}.axes`)
  const contextRaw = expectRequiredRecordField(axesRaw, 'context', `${ctx}.axes`)

  const axes: RuntimeLens['axes'] = {
    lifecycle: {
      turnStartedCount: expectNonNegativeIntField(lifecycleRaw, 'turn_started_count', `${ctx}.axes.lifecycle`),
      phaseGateDecidedCount: expectNonNegativeIntField(lifecycleRaw, 'phase_gate_decided_count', `${ctx}.axes.lifecycle`),
      preDispatchBlockedCount: expectNonNegativeIntField(lifecycleRaw, 'pre_dispatch_blocked_count', `${ctx}.axes.lifecycle`),
      receiptAppendedCount: expectNonNegativeIntField(lifecycleRaw, 'receipt_appended_count', `${ctx}.axes.lifecycle`),
      turnFinishedCount: expectNonNegativeIntField(lifecycleRaw, 'turn_finished_count', `${ctx}.axes.lifecycle`),
      terminalStatus: expectRequiredStringField(lifecycleRaw, 'terminal_status', `${ctx}.axes.lifecycle`),
    },
    providerLane: {
      resolved: expectBooleanField(providerLaneRaw, 'resolved', `${ctx}.axes.provider_lane`),
      status: expectNullableStringField(providerLaneRaw, 'status', `${ctx}.axes.provider_lane`),
      resolvedLane: expectNullableStringField(providerLaneRaw, 'resolved_lane', `${ctx}.axes.provider_lane`),
    },
    configDrift: {
      present: expectBooleanField(configDriftRaw, 'present', `${ctx}.axes.config_drift`),
      status: expectRequiredStringField(configDriftRaw, 'status', `${ctx}.axes.config_drift`),
      error: expectNullableStringField(configDriftRaw, 'error', `${ctx}.axes.config_drift`),
      hasLiveOverride: expectBooleanField(configDriftRaw, 'has_live_override', `${ctx}.axes.config_drift`),
      runtimeOverride: expectBooleanField(configDriftRaw, 'runtime_override', `${ctx}.axes.config_drift`),
      overrideFields: expectRequiredStringArrayField(configDriftRaw, 'override_fields', `${ctx}.axes.config_drift`),
      defaultRuntimeId: expectNullableStringField(configDriftRaw, 'default_runtime_id', `${ctx}.axes.config_drift`),
      liveRuntimeId: expectNullableStringField(configDriftRaw, 'live_runtime_id', `${ctx}.axes.config_drift`),
    },
    context: {
      contextInjectedCount: expectNonNegativeIntField(contextRaw, 'context_injected_count', `${ctx}.axes.context`),
      eventBusCorrelatedCount: expectNonNegativeIntField(contextRaw, 'event_bus_correlated_count', `${ctx}.axes.context`),
      checkpointLoadedCount: expectNonNegativeIntField(contextRaw, 'checkpoint_loaded_count', `${ctx}.axes.context`),
      checkpointSavedCount: expectNonNegativeIntField(contextRaw, 'checkpoint_saved_count', `${ctx}.axes.context`),
    },
  }

  const swimlanesRaw = expectRequiredRecordField(raw, 'swimlanes', ctx)
  const swimlanes: Record<RuntimeLensLane, RuntimeLensSwimlane> = {
    keeper: decodeSwimlane(swimlanesRaw.keeper, 'keeper'),
    masc_policy_runtime: decodeSwimlane(swimlanesRaw.masc_policy_runtime, 'masc_policy_runtime'),
    agent_core_agent: decodeSwimlane(swimlanesRaw.agent_core_agent, 'agent_core_agent'),
    tool_runtime: decodeSwimlane(swimlanesRaw.tool_runtime, 'tool_runtime'),
    memory_context: decodeSwimlane(swimlanesRaw.memory_context, 'memory_context'),
  }

  const toolCoverage = decodeToolCoverage(raw.tool_coverage)
  const clockEdges = expectRecordElements(
    expectRequiredArrayField(raw, 'clock_edges', ctx),
    'clock_edges',
    ctx,
  ).map((edge, idx) => decodeClockEdge(edge, idx))

  const clockGroups = expectRecordElements(
    expectRequiredArrayField(raw, 'clock_groups', ctx),
    'clock_groups',
    ctx,
  ).map((group, idx) => decodeClockGroup(group, idx))

  const gaps = expectRecordElements(
    expectRequiredArrayField(raw, 'gaps', ctx),
    'gaps',
    ctx,
  ).map((gap, idx) => decodeGap(gap, idx))

  return {
    turnClock,
    axes,
    swimlanes,
    toolCoverage,
    clockEdges,
    clockGroups,
    gaps,
  }
}

function decodeLinkedArtifactList(
  rawList: unknown,
  expectedKind: LinkedArtifactKind,
  context: string,
): readonly LinkedArtifact[] {
  if (!Array.isArray(rawList)) {
    throw new Error(`${context}: 배열이어야 합니다 (${describeWireType(rawList)} 수신).`)
  }
  return expectRecordElements(rawList, expectedKind, context).map((item, idx) => {
    const itemCtx = `${context}[${idx}]`
    const kind = expectStrictCode(item.kind, LINKED_ARTIFACT_KINDS, `${itemCtx}.kind`)
    if (kind !== expectedKind) {
      throw new Error(`${itemCtx}.kind: "${expectedKind}" 이어야 합니다 ("${kind}" 수신).`)
    }
    const path = expectRequiredStringField(item, 'path', itemCtx)
    if (path.trim() === '') {
      throw new Error(`${itemCtx}.path: 비어 있을 수 없습니다.`)
    }
    const present = expectBooleanField(item, 'present', itemCtx)
    const rawStat = item.file_stat
    let fileStat: LinkedArtifactFileStat | null = null
    if (rawStat !== null) {
      if (!isRecord(rawStat)) {
        throw new Error(`${itemCtx}.file_stat: 객체나 null 이어야 합니다 (${describeWireType(rawStat)} 수신).`)
      }
      fileStat = {
        sizeBytes: expectNonNegativeIntField(rawStat, 'size_bytes', `${itemCtx}.file_stat`),
        mtime: expectRequiredNumberField(rawStat, 'mtime', `${itemCtx}.file_stat`),
      }
    }
    return { kind, path, present, fileStat }
  })
}

function decodeLinkedArtifacts(raw: unknown): LinkedArtifacts {
  const ctx = 'runtime_trace.linked_artifacts'
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  return {
    receipts: decodeLinkedArtifactList(raw.receipts, 'execution_receipt', `${ctx}.receipts`),
    checkpoints: decodeLinkedArtifactList(raw.checkpoints, 'agent_core_checkpoint', `${ctx}.checkpoints`),
    toolCallLogs: decodeLinkedArtifactList(raw.tool_call_logs, 'tool_call_log', `${ctx}.tool_call_logs`),
  }
}

function decodeSourceOutcomes(raw: unknown): SourceOutcomes {
  const ctx = 'runtime_trace.source_outcomes'
  if (!isRecord(raw)) {
    throw new Error(`${ctx}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  const schema = expectRequiredStringField(raw, 'schema', ctx)
  const observedAt = expectRequiredNumberField(raw, 'observed_at', ctx)
  const state = expectStrictCode(raw.state, ['unavailable', 'observed'] as const, `${ctx}.state`)
  if (state === 'unavailable') {
    return {
      state: 'unavailable',
      schema,
      observedAt,
      reason: expectSentCode(raw.reason, SOURCE_OUTCOME_UNAVAILABLE_REASONS, `${ctx}.reason`),
    }
  }
  const coverageRaw = expectRequiredRecordField(raw, 'coverage', ctx)
  const coverage: SourceOutcomeCoverage = {
    state: expectStrictCode(coverageRaw.state, SOURCE_OUTCOME_COVERAGE_STATES, `${ctx}.coverage.state`),
    rowsInspected: expectNonNegativeIntField(coverageRaw, 'rows_inspected', `${ctx}.coverage`),
    invalidJsonRows: expectNonNegativeIntField(coverageRaw, 'invalid_json_rows', `${ctx}.coverage`),
    invalidLedgerRows: expectNonNegativeIntField(coverageRaw, 'invalid_ledger_rows', `${ctx}.coverage`),
    storageError: expectBooleanField(coverageRaw, 'storage_error', `${ctx}.coverage`),
  }
  const rawSources = expectRecordElements(expectRequiredArrayField(raw, 'sources', ctx), 'sources', ctx)
  const sources: SourceOutcomeEntry[] = rawSources.map((entry, idx) => {
    const entryCtx = `${ctx}.sources[${idx}]`
    const rawReceipts = expectRecordElements(
      expectRequiredArrayField(entry, 'receipts', entryCtx),
      'receipts',
      entryCtx,
    )
    const receipts: SourceOutcomeReceipt[] = rawReceipts.map((receipt, rIdx) => {
      const rCtx = `${entryCtx}.receipts[${rIdx}]`
      return {
        transitionId: expectRequiredStringField(receipt, 'transition_id', rCtx),
        eventId: expectRequiredStringField(receipt, 'event_id', rCtx),
        appliedAt: expectRequiredNumberField(receipt, 'applied_at', rCtx),
        kind: expectSentCode(receipt.kind, SOURCE_OUTCOME_RECEIPT_KINDS, `${rCtx}.kind`),
      }
    })
    return {
      stimulusId: expectRequiredStringField(entry, 'stimulus_id', entryCtx),
      sourceSnapshotRef: expectRequiredStringField(entry, 'source_snapshot_ref', entryCtx),
      admittedRevision: expectRequiredStringField(entry, 'admitted_revision', entryCtx),
      receipts,
    }
  })
  return { state: 'observed', schema, observedAt, coverage, sources }
}

export function decodeKeeperTraceResponse(
  raw: unknown,
  scope: TraceTurn,
  cursor: string | null,
): TracePage {
  if (!isRecord(raw) || raw.keeper !== scope.keeper || raw.trace_id !== scope.trace || raw.turn_id !== scope.turn
    || !Array.isArray(raw.manifest_rows) || typeof raw.health !== 'string' || raw.health.trim() === '') {
    throw new Error('선택한 턴의 실행 기록을 확인할 수 없습니다.')
  }
  const older = raw.older_cursor
  if (older != null && (typeof older !== 'string' || older.length === 0 || older === cursor)) {
    throw new Error('이전 실행 기록의 위치를 확인할 수 없습니다.')
  }
  const events = raw.manifest_rows.map((row: unknown) => {
    if (!isRecord(row) || row.keeper_name !== scope.keeper || row.trace_id !== scope.trace
      || row.keeper_turn_id !== scope.turn || typeof row.event !== 'string'
      || typeof row.ts !== 'string' || typeof row.status !== 'string') {
      throw new Error('선택한 턴과 실행 이벤트가 일치하지 않습니다.')
    }
    return { ts: row.ts, event: row.event, status: row.status }
  })

  const rowsExact = raw.manifest_total_rows_exact !== undefined
    && expectBooleanField(raw, 'manifest_total_rows_exact', 'runtime_trace')
  const health = expectSentCode(raw.health, TRACE_HEALTH_CODES, 'runtime_trace.health')
  const staleReason = raw.stale_reason === undefined || raw.stale_reason === null
    ? null
    : expectSentCode(raw.stale_reason, TRACE_STALE_REASON_CODES, 'runtime_trace.stale_reason')
  const turnIdentity = raw.turn_identity === undefined ? null : decodeTurnIdentity(raw.turn_identity)
  const eventBus = raw.event_bus === undefined ? null : decodeEventBus(raw.event_bus)
  const runtimeLens = raw.runtime_lens === undefined ? null : decodeRuntimeLens(raw.runtime_lens)
  const linkedArtifacts = raw.linked_artifacts === undefined ? null : decodeLinkedArtifacts(raw.linked_artifacts)
  const sourceOutcomes = raw.source_outcomes === undefined ? null : decodeSourceOutcomes(raw.source_outcomes)

  return {
    events,
    older: older ?? null,
    rowsExact,
    health,
    staleReason,
    turnIdentity,
    eventBus,
    runtimeLens,
    linkedArtifacts,
    sourceOutcomes,
  }
}

export function readKeeperTrace(scope: TraceTurn, cursor: string | null, signal: AbortSignal) {
  const query = new URLSearchParams({ trace_id: scope.trace, turn_id: String(scope.turn), limit: '50' })
  if (cursor !== null) query.set('cursor', cursor)
  return apiGet<TracePage>(`/api/v1/keepers/${encodeURIComponent(scope.keeper)}/runtime-trace?${query}`, {
    signal,
    decode(raw) {
      return decodeKeeperTraceResponse(raw, scope, cursor)
    },
  })
}
