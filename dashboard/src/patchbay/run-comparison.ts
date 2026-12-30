import type { TurnApprovals } from '../api/patchbay-turn-approvals'
import { reportedInputScope } from '../lib/turn-usage-scope'
import { isCount } from '../lib/type-guards'
import type { PassageAttempt, PassageTurnHistory } from './cable-passages'
import type { TurnCalls } from './passage-evidence'
import { overlapOfDelegates, type RunContext, type TurnComposition } from './run-context'
import { coversDelivery, waitBreakdown } from './run-replay'

export interface RecordedRun {
  readonly keeper: string
  readonly event: string
  readonly delivered: number
  readonly turn: PassageAttempt
  readonly history: PassageTurnHistory
  readonly mention: boolean
  readonly gate?: TurnApprovals | null
  readonly calls?: TurnCalls | null
}

function approvals(gate: RecordedRun['gate']) {
  if (!gate) return null
  const decisions = gate.rows.filter(row => row.kind === 'decided')
  const times = decisions.flatMap(row => {
    const request = row.steps?.filter(item => item.kind === 'REQUESTED')
    if (request?.length !== 1 || request[0]!.at > row.at) return []
    return [row.at - request[0]!.at]
  })
  return {
    approved: decisions.filter(row => row.decision === 'approve').length,
    rejected: decisions.filter(row => row.decision === 'reject').length,
    pending: gate.rows.length - decisions.length,
    longest: times.length ? Math.max(...times) : null,
    partial: !gate.queueRead || gate.windowMinutes === null || gate.partial, measured: times.length,
  }
}

function tools(calls: RecordedRun['calls']) {
  if (!calls) return null
  const { entries } = calls
  return {
    count: entries.length,
    successes: entries.filter(row => row.outcome === 'succeeded').length,
    failures: entries.filter(row => row.outcome === 'failed').length,
    receipts: entries.filter(row => row.outcome === 'succeeded' && row.tool === 'keeper_surface_post'
      && row.post?.kind === 'posted' && row.post.hasReceipt).length,
    partial: calls.truncated || calls.gap || calls.reversed,
  }
}

// This projection only lives in the open cable. No raw calls, original
// prompts, member names of the swarm or approval ids go into a pin.
export function summarizeRun(source: RecordedRun, context: RunContext | null) {
  const { turn, keeper, history, delivered, event } = source
  const selected = context?.keeper === keeper && context.ref === turn.ref ? context : null
  const record = selected?.record
  const body = selected?.captured
  const swarm = selected?.collaboration
  const index = history.attempts.findIndex(attempt => attempt.ref === turn.ref)
  const prior = history.attempts[index - 1]
  const start = prior?.end ?? delivered
  const covered = coversDelivery(history, delivered)
  const valid = history.keeper === keeper && history.waitCoverage !== 'CLOCK_CONFLICT'
    && start >= delivered && turn.end >= turn.start
    && (!prior || prior.end >= prior.start) && index >= 0
  const timing = valid ? waitBreakdown(start, turn.start, history.overlaps ?? []) : null
  const memory = body?.memory?.facts.map(item => [item.memoryId, item.factVersion] as const) ?? null
  const world = body?.world?.facts.map(item => [item.factId, item.revision + '/' + item.updatedSeq] as const) ?? null
  const launches = swarm?.branches.filter(row => row.relation === 'DISPATCHED')
  return {
    event, keeper, delivered, ref: turn.ref, outcome: turn.outcome, attempt: covered && index >= 0 ? index + 1 : null,
    runtime: turn.end >= turn.start ? turn.end - turn.start : null,
    wait: timing?.total ?? null,
    clockConflict: history.waitCoverage === 'CLOCK_CONFLICT',
    waitPartial: !prior && !covered && history.waitCoverage !== 'CLOCK_CONFLICT',
    occupied: history.overlaps && covered ? timing?.occupied ?? null : null,
    tools: tools(source.calls), gate: approvals(source.gate),
    usage: record && {
      scope: record.usage_scope, provenance: record.input_provenance, model: record.selected_model,
      input: record.input_tokens, output: record.output_tokens, cache: record.cache_read_input_tokens,
      latency: record.request_latency_ms, blocks: record.blocks,
      bytes: record.blocks.length ? record.blocks.reduce((sum, block) => sum + block.bytes, 0) : null,
    },
    body: body && { hash: body.bodyHash, bytes: body.bodyBytes, reply: body.replyRequest },
    memory, world,
    swarm: swarm && launches && {
      partial: swarm.partial, dispatched: launches.length,
      answered: launches.filter(row => row.returns.length > 0).length,
      ...overlapOfDelegates(launches),
    },
  }
}

export type RunSample = ReturnType<typeof summarizeRun>
export type PinBoard = { readonly pinned: RunSample | null; readonly pin: (run: RunSample | null) => void }

export function sameRun(a: RunSample, b: RunSample) {
  return a.keeper === b.keeper && a.ref === b.ref && a.event === b.event && a.delivered === b.delivered
}

// Equal bytes alone cannot establish equality. A pre-dispatch capture is
// sufficient for comparing serialized bodies, not for proving actual receipt.
export function sameBody(a: RunSample, b: RunSample) {
  if (!a.body || !b.body) return null
  return a.body.bytes === b.body.bytes && a.body.hash === b.body.hash
}

export function comparableUsage(a: RunSample, b: RunSample) {
  const left = a.usage
  const right = b.usage
  if (!left?.model?.trim() || !right || left.model !== right.model
    || !isCount(left.input) || !isCount(right.input)) return false
  const scope = reportedInputScope(left.scope, left.provenance)
  return scope !== null && scope === reportedInputScope(right.scope, right.provenance)
}

export function matchingBlocks(a?: TurnComposition['blocks'], b?: TurnComposition['blocks']) {
  if (!a?.length || !b?.length) return null
  const remaining = a.slice()
  const matching = b.filter(current => {
    if (!current.digest || !current.bytes) return false
    const index = remaining.findIndex(old => old.block === current.block && old.bytes === current.bytes
      && old.digest === current.digest)
    if (index < 0) return false
    remaining.splice(index, 1)
    return true
  })
  return { names: matching.map(row => row.block), bytes: matching.reduce((sum, row) => sum + row.bytes, 0) }
}

export function matchingMemory(a: RunSample['memory'], b: RunSample['memory']) {
  if (!a || !b) return null
  const prior = new Map(a)
  let same = 0
  let changed = 0
  for (const [id, version] of b) {
    if (prior.get(id) === version) same++
    else if (prior.has(id)) changed++
  }
  return { same, changed, added: b.length - same - changed, absent: a.length - same - changed }
}
