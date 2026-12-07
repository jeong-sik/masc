// MASC Dashboard — Fusion run registry decoder.

import { isRecord } from '../components/common/normalize'

/** Status of a tracked fusion deliberation, mirroring the backend
    Fusion_run_registry.status_label vocabulary: a run is `running`, or finished
    `completed` (judge ok) / `failed` (denied / sink-failed / aborted). */
export type FusionRunStatusLabel = 'running' | 'completed' | 'failed'

/** How a run reduced its panel, mirroring the backend
    Fusion_types.fusion_topology_to_string vocabulary. */
export type FusionTopologyLabel =
  | 'simple'
  | 'refine'
  | 'conditional'
  | 'judge_of_judges'
  | 'staged_judge_of_judges'

const FUSION_TOPOLOGIES: readonly FusionTopologyLabel[] = [
  'simple',
  'refine',
  'conditional',
  'judge_of_judges',
  'staged_judge_of_judges',
]

/** One row of the fusion run registry from GET /api/v1/dashboard/fusion-runs.
    The registry tracks what the board-post view cannot: an in-progress
    deliberation has no board post yet, so only the registry shows it as
    `running`. Distinct from `FusionRunView` (board-meta-derived detail). */
export interface FusionRunRecord {
  runId: string
  keeper: string
  preset: string
  // The deliberation shape this run executed. The registry is the only place
  // that survives delivery (the obligation record carrying it is removed once
  // the result lands), so a completed run's topology is readable only here.
  // The decoder requires the topology emitted by the current registry.
  topology: FusionTopologyLabel
  startedAt: number // unix seconds
  finishedAt?: number // unix seconds, when the registry recorded a terminal result
  stage?: string
  status: FusionRunStatusLabel
  // Failure attribution, present only on `failed` rows. The backend emits both
  // as additive fields (Fusion_run_registry.run_to_yojson): `error` is the human
  // failure text, `failure_code` the closed machine tag (timeout / provider_error
  // / …). Absent on running/completed rows.
  error?: string
  failureCode?: string
}

export interface DashboardFusionRunsResponse {
  runs: FusionRunRecord[]
  count: number
  generatedAt: string
  replay: FusionReplay
  historicalEvidence: FusionHistoricalEvidence[]
}

export type FusionReplay =
  | { status: 'not_replayed' | 'absent' }
  | { status: 'complete' | 'incomplete'; linesRead: number; malformedLines: number; droppedRunning: number }

export interface FusionHistoricalEvidence {
  runId: string
  postId: string
  title: string
  createdAt: number
}

function nonnegativeNumber(value: unknown, field: string, integer = false): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0
      || (integer && !Number.isInteger(value))) throw new Error(`Invalid Fusion ${field}`)
  return value
}

function parseFusionReplay(raw: unknown): FusionReplay {
  if (!isRecord(raw)) throw new Error('Invalid Fusion replay observation')
  switch (raw.status) {
    case 'not_replayed': case 'absent': return { status: raw.status }
    case 'complete': case 'incomplete': return {
      status: raw.status,
      linesRead: nonnegativeNumber(raw.lines_read, 'replay.lines_read', true),
      malformedLines: nonnegativeNumber(raw.malformed_lines, 'replay.malformed_lines', true),
      droppedRunning: nonnegativeNumber(raw.dropped_running, 'replay.dropped_running', true),
    }
    default: throw new Error('Unknown Fusion replay status')
  }
}

function parseHistoricalEvidence(raw: unknown): FusionHistoricalEvidence[] {
  if (!Array.isArray(raw)) throw new Error('Invalid Fusion historical evidence list')
  return raw.map(row => {
    if (!isRecord(row) || typeof row.run_id !== 'string' || !row.run_id.trim()
        || typeof row.post_id !== 'string' || !row.post_id.trim() || typeof row.title !== 'string') {
      throw new Error('Fusion historical evidence requires exact run and Board post identities')
    }
    return { runId: row.run_id, postId: row.post_id, title: row.title,
      createdAt: nonnegativeNumber(row.created_at, 'historical publication time') }
  })
}

function requiredRunString(value: unknown, field: string): string {
  if (typeof value !== 'string') throw new Error(`Invalid Fusion ${field}: expected a string`)
  return value
}

function parseFusionRun(raw: unknown, index: number): FusionRunRecord {
  const context = `runs[${index}]`
  if (!isRecord(raw)) throw new Error(`Invalid Fusion ${context}: expected an object`)
  const runId = requiredRunString(raw.run_id, `${context}.run_id`)
  if (!runId.trim()) throw new Error(`Invalid Fusion ${context}.run_id: empty identity`)
  const keeper = requiredRunString(raw.keeper, `${context}.keeper`)
  const preset = requiredRunString(raw.preset, `${context}.preset`)
  const topology = requiredRunString(raw.topology, `${context}.topology`)
  if (!(FUSION_TOPOLOGIES as readonly string[]).includes(topology)) throw new Error(`Unknown Fusion ${context}.topology: ${topology}`)
  const startedAt = nonnegativeNumber(raw.started_at, `${context}.started_at`)
  const finishedAt = raw.finished_at == null ? undefined : nonnegativeNumber(raw.finished_at, `${context}.finished_at`)
  const stage = raw.stage === undefined ? undefined : requiredRunString(raw.stage, `${context}.stage`)
  const status = raw.status
  if (status !== 'running' && status !== 'completed' && status !== 'failed') {
    throw new Error(`Unknown Fusion ${context}.status: ${String(status)}`)
  }
  const error = status === 'failed' ? requiredRunString(raw.error, `${context}.error`) : undefined
  const failureCode = status === 'failed' ? requiredRunString(raw.failure_code, `${context}.failure_code`) : undefined
  if (status !== 'failed' && (raw.error != null || raw.failure_code != null)) {
    throw new Error(`Invalid Fusion ${context}: only failed runs may carry failure attribution`)
  }
  return { runId, keeper, preset, topology: topology as FusionTopologyLabel, startedAt, finishedAt, stage, status, error, failureCode }
}

export function parseFusionRunsResponse(raw: unknown): DashboardFusionRunsResponse {
  if (!isRecord(raw)) throw new Error('Invalid Fusion response: expected an object')
  if (!Array.isArray(raw.runs)) throw new Error('Invalid Fusion runs: expected an array')
  const runs = raw.runs.map(parseFusionRun)
  const count = nonnegativeNumber(raw.count, 'count', true)
  if (count !== runs.length) throw new Error(`Invalid Fusion count: ${count} does not match ${runs.length} rows`)
  if (new Set(runs.map(run => run.runId)).size !== runs.length) throw new Error('Invalid Fusion runs: duplicate run_id')
  return {
    runs,
    count,
    generatedAt: requiredRunString(raw.generated_at, 'generated_at'),
    replay: parseFusionReplay(raw.replay),
    historicalEvidence: parseHistoricalEvidence(raw.historical_evidence),
  }
}
