import type { AutomaticMemoryDigest, AutomaticWorldRecall, ProviderInputSnapshot } from '../api/dashboard-provider-input'
import type { TurnRecordEntry } from '../api/dashboard-turn-records'
import { fetchTurnCollaboration, type Collaboration } from '../api/keeper-turn-collaboration'

export type TurnComposition = Pick<TurnRecordEntry, 'blocks' | 'input_provenance' | 'input_tokens'
  | 'output_tokens' | 'cache_read_input_tokens' | 'usage_scope' | 'request_latency_ms' | 'ttfrc_ms'
  | 'request_body_bytes' | 'selected_model' | 'transmitted_atoms' | 'model_input_measurement'>

export interface CapturedInput {
  readonly partCount: number
  readonly bodyBytes: number
  readonly bodyHash: string
  readonly replyRequest: boolean
  readonly memory: AutomaticMemoryDigest | null
  readonly world: AutomaticWorldRecall | null
}

export interface RunContext {
  readonly keeper: string
  readonly ref: string
  readonly record: TurnComposition | null
  readonly captured: CapturedInput | null
  readonly collaboration: Collaboration | null
}

function capture(snapshot: ProviderInputSnapshot): CapturedInput {
  return {
    partCount: snapshot.parts.length,
    bodyBytes: snapshot.wire.bodyBytes,
    bodyHash: snapshot.wire.bodySha256,
    replyRequest: !!snapshot.replyRequest,
    memory: snapshot.automaticMemoryDigest,
    world: snapshot.automaticWorldRecall,
  }
}

// Request the manifest, never a part body. There is no fallback to the
// Keeper's current memory snapshot or the newest model invocation.
export async function readRunContext(keeper: string, ref: string, signal: AbortSignal): Promise<RunContext | null> {
  const api = await import('../workspaces/keepers/keeper-turn-evidence-api')
  if (signal.aborted) return null
  const [record, manifest, collaboration] = await Promise.all([
    api.fetchKeeperTurnRecordApi(keeper, ref, signal).catch(() => null),
    api.fetchKeeperProviderInputApi(keeper, ref, signal).catch(() => null),
    fetchTurnCollaboration(keeper, ref, signal).catch(() => null),
  ])
  if (signal.aborted) return null
  const result = record?.ok ? record.value : null
  const captured = manifest?.ok ? capture(manifest.value) : null
  if (!result && !captured && !collaboration) return null
  return { keeper, ref, captured, collaboration, record: result && {
    blocks: result.blocks, input_provenance: result.input_provenance, input_tokens: result.input_tokens,
    output_tokens: result.output_tokens, cache_read_input_tokens: result.cache_read_input_tokens,
    usage_scope: result.usage_scope, request_latency_ms: result.request_latency_ms,
    ttfrc_ms: result.ttfrc_ms, request_body_bytes: result.request_body_bytes, selected_model: result.selected_model,
    transmitted_atoms: result.transmitted_atoms, model_input_measurement: result.model_input_measurement,
  } }
}

export type ReadRunContext = typeof readRunContext

// A batch can satisfy several operations in a single turn. Zero-width
// intervals and still-running operations cannot demonstrate concurrency.
export function delegateExecutions(rows: Collaboration['branches']) {
  const used = new Set<string>()
  let pending = 0
  let missing = 0
  let zero = 0
  const observed = rows.flatMap(row => {
    if (row.relation !== 'DISPATCHED') return []
    if (row.state === 'QUEUED' || row.state === 'RUNNING') {
      pending++
      return []
    }
    const run = row.execution
    if (!run || run.closedAt < run.openedAt) {
      missing++
      return []
    }
    const identity = JSON.stringify([row.peer, run.turnRef])
    if (used.has(identity)) return []
    used.add(identity)
    if (run.closedAt === run.openedAt) {
      zero++
      return []
    }
    return [{ row, run }]
  }).sort((a, b) => a.run.openedAt - b.run.openedAt)
  return { observed, pending, zero, missing }
}

export function overlapOfDelegates(rows: Collaboration['branches']) {
  const { observed } = delegateExecutions(rows)
  const edges: { at: number; delta: number }[] = []
  for (const { run } of observed) {
    edges.push({ at: run.openedAt, delta: 1 }, { at: run.closedAt, delta: -1 })
  }
  edges.sort((a, b) => a.at - b.at || a.delta - b.delta)
  let active = 0
  let previous = 0
  let overlapped = 0
  let peak = 0
  let total = 0
  let duration = 0
  for (const { at, delta } of edges) {
    const span = at - previous
    if (active >= 2) overlapped += span
    if (active) duration += span
    total += span * active
    active += delta
    peak = Math.max(peak, active)
    previous = at
  }
  return { count: observed.length, peak, overlapped, total, duration }
}
