/**
 * The shared observer-notice scripts (RFC a-notice-names-the-read-that-changed §5.2) as the dashboard
 * harness reads them. The OCaml tests read the same files for the columns this side ignores: the
 * state change and the server inputs. This side uses each step's time, the frames the server sends
 * for it, and the reads whose answer it changes. A malformed script throws, naming the path.
 */
import s0Json from '../core/observer-notice-scripts/s0.json'
import s1Json from '../core/observer-notice-scripts/s1.json'
import s2Json from '../core/observer-notice-scripts/s2.json'

/** The five reads the RFC measures, by the name the script uses. */
export const FIVE_READS = ['patchbay', 'host_disk', 'tool_approvals', 'gate_queue', 'pulse_keepers'] as const
export type ReadName = (typeof FIVE_READS)[number]

/** The GraphQL operation each read sends. */
export const READ_OPERATION: Readonly<Record<ReadName, string>> = {
  patchbay: 'PatchbayRelayQuery',
  host_disk: 'ShellStateHostDiskQuery',
  tool_approvals: 'KeeperToolApprovalsQuery',
  gate_queue: 'DashboardGateQueueQuery',
  pulse_keepers: 'PulseDataKeepersQuery',
}

/**
 * `computed`: the server test makes the step's change and compares the read's answers before and after
 * (RFC §5.2).
 * `declared`: review keeps it.
 */
export type ReadBasis = 'computed' | 'declared'

/** A server worker whose rebuild announces the notice after the step's own notices. */
export type NoticeVia = 'shell' | 'tools' | 'telemetry'

/**
 * A server worker that announces a dataset when what it compares changed: a group lamp
 * (`patchbay_lamp_watch.ml`), or the cable rows that left a Keeper's queue (`patchbay_cable_line_watch.ml`).
 */
export type DatasetVia = 'patchbay_lamp' | 'patchbay_cable_line'

export type ScriptFrame =
  | { readonly kind: 'notice'; readonly topic: string; readonly keeper: string | null; readonly via: NoticeVia | null }
  | { readonly kind: 'raw'; readonly event: Readonly<Record<string, unknown>> }
  | { readonly kind: 'dataset'; readonly dataset: string; readonly keeper: string | null; readonly via: DatasetVia | null }
  | { readonly kind: 'board' }

export type Disruption = 'transport_loss' | 'replay_gap_open' | 'replay_gap_close'

export type ScriptStep =
  | {
      readonly kind: 'change'
      readonly id: string
      readonly atMs: number
      /** The stream is down: the frames fall in the replay gap and are never delivered. */
      readonly duringGap: boolean
      readonly frames: readonly ScriptFrame[]
      readonly reads: ReadonlyMap<ReadName, ReadBasis>
    }
  | { readonly kind: 'disruption'; readonly id: string; readonly atMs: number; readonly disruption: Disruption }

export interface Script {
  readonly name: ScriptName
  readonly durationMs: number
  readonly steps: readonly ScriptStep[]
}

export const SCRIPT_NAMES = ['S0', 'S1', 'S2'] as const
export type ScriptName = (typeof SCRIPT_NAMES)[number]

function fail(path: string, what: string): never {
  throw new Error(`observer-notice-scripts ${path}: ${what}`)
}

function record(value: unknown, path: string): Readonly<Record<string, unknown>> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return fail(path, 'is not an object')
  return value as Readonly<Record<string, unknown>>
}

function list(value: unknown, path: string): readonly unknown[] {
  if (!Array.isArray(value)) return fail(path, 'is not a list')
  return value
}

function text(value: unknown, path: string): string {
  if (typeof value !== 'string' || value === '') return fail(path, 'is not a non-empty string')
  return value
}

function millis(value: unknown, path: string): number {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) return fail(path, 'is not a whole number of ms')
  return value
}

function parseVia(value: unknown, path: string): NoticeVia | null {
  switch (value) {
    case undefined: return null
    case 'shell': case 'tools': case 'telemetry': return value
    default: return fail(path, `names no rebuilding worker: ${String(value)}`)
  }
}

function parseDatasetVia(value: unknown, path: string): DatasetVia | null {
  switch (value) {
    case undefined: return null
    case 'patchbay_lamp': case 'patchbay_cable_line': return value
    default: return fail(path, `names no announcing watcher: ${String(value)}`)
  }
}

function parseFrame(value: unknown, path: string): ScriptFrame {
  const frame = record(value, path)
  switch (frame.kind) {
    case 'notice':
      return {
        kind: 'notice',
        topic: text(frame.topic, `${path}.topic`),
        keeper: frame.keeper === undefined ? null : text(frame.keeper, `${path}.keeper`),
        via: parseVia(frame.via, `${path}.via`),
      }
    case 'raw': {
      const event = record(frame.event, `${path}.event`)
      text(event.type, `${path}.event.type`)
      return { kind: 'raw', event }
    }
    case 'dataset':
      return {
        kind: 'dataset',
        dataset: text(frame.dataset, `${path}.dataset`),
        keeper: frame.keeper === undefined ? null : text(frame.keeper, `${path}.keeper`),
        via: parseDatasetVia(frame.via, `${path}.via`),
      }
    case 'board':
      return { kind: 'board' }
    default:
      return fail(`${path}.kind`, `is no frame kind: ${String(frame.kind)}`)
  }
}

function isReadName(value: string): value is ReadName {
  return (FIVE_READS as readonly string[]).includes(value)
}

function parseReads(value: unknown, path: string): ReadonlyMap<ReadName, ReadBasis> {
  const reads = new Map<ReadName, ReadBasis>()
  for (const [name, basis] of Object.entries(record(value, path))) {
    if (!isReadName(name)) return fail(`${path}.${name}`, 'is not one of the five reads')
    if (basis !== 'computed' && basis !== 'declared') return fail(`${path}.${name}`, `has no basis: ${String(basis)}`)
    reads.set(name, basis)
  }
  return reads
}

function parseDisruption(value: unknown, path: string): Disruption {
  switch (value) {
    case 'transport_loss': case 'replay_gap_open': case 'replay_gap_close': return value
    default: return fail(path, `is no disruption: ${String(value)}`)
  }
}

function parseStep(value: unknown, path: string): ScriptStep {
  const step = record(value, path)
  const id = text(step.id, `${path}.id`)
  const atMs = millis(step.at_ms, `${path}.at_ms`)
  if (step.disruption !== undefined) {
    return { kind: 'disruption', id, atMs, disruption: parseDisruption(step.disruption, `${path}.disruption`) }
  }
  const duringGap = step.during_gap === true
  const frames = list(step.frames, `${path}.frames`).map((frame, i) => parseFrame(frame, `${path}.frames[${i}]`))
  if (duringGap && frames.length > 0) return fail(`${path}.frames`, 'lists frames for a step inside the replay gap')
  return { kind: 'change', id, atMs, duringGap, frames, reads: parseReads(step.reads, `${path}.reads`) }
}

function parseSteps(value: unknown, path: string): readonly ScriptStep[] {
  return list(value, path).map((step, i) => parseStep(step, `${path}[${i}]`))
}

/** S2 is S1 with steps put in after named S1 steps. */
function withInserts(base: readonly ScriptStep[], value: unknown, path: string): readonly ScriptStep[] {
  const steps = [...base]
  for (const [i, raw] of list(value, path).entries()) {
    const insert = record(raw, `${path}[${i}]`)
    const after = text(insert.after, `${path}[${i}].after`)
    const at = steps.findIndex((step) => step.id === after)
    if (at < 0) return fail(`${path}[${i}].after`, `names no step: ${after}`)
    steps.splice(at + 1, 0, ...parseSteps(insert.steps, `${path}[${i}].steps`))
  }
  return steps
}

function parseScripts(): ReadonlyMap<ScriptName, Script> {
  const s0 = record(s0Json, 's0.json')
  const s1 = record(s1Json, 's1.json')
  const s2 = record(s2Json, 's2.json')
  if (s2.base !== 'S1') return fail('s2.json base', 'is not S1')
  const s1Steps = parseSteps(s1.steps, 's1.json steps')
  const s1Duration = millis(s1.duration_ms, 's1.json duration_ms')
  const built: readonly Script[] = [
    { name: 'S0', durationMs: millis(s0.duration_ms, 's0.json duration_ms'), steps: parseSteps(s0.steps, 's0.json steps') },
    { name: 'S1', durationMs: s1Duration, steps: s1Steps },
    { name: 'S2', durationMs: s1Duration, steps: withInserts(s1Steps, s2.inserts, 's2.json inserts') },
  ]
  for (const script of built) {
    const ids = new Set<string>()
    script.steps.forEach((step, i) => {
      if (ids.has(step.id)) fail(`${script.name}.${step.id}`, 'repeats a step id')
      ids.add(step.id)
      const previous = script.steps[i - 1]
      if (previous !== undefined && previous.atMs >= step.atMs) fail(`${script.name}.${step.id}`, 'does not come after the step before it')
      if (step.atMs >= script.durationMs) fail(`${script.name}.${step.id}`, 'falls after the end of the script')
    })
  }
  return new Map(built.map((script) => [script.name, script]))
}

/** Every script, parsed once. */
export const SCRIPTS: ReadonlyMap<ScriptName, Script> = parseScripts()

/** The SSE `data` the server sends for a frame. */
export function frameData(frame: ScriptFrame, tsUnix: number): unknown {
  switch (frame.kind) {
    case 'notice':
      return {
        type: 'workspace_dataset_changed',
        dataset: 'dashboard_observation',
        topic: frame.topic,
        scope: frame.keeper === null ? 'workspace' : ['keeper', frame.keeper],
        ts_unix: tsUnix,
      }
    case 'raw':
      return frame.event
    case 'dataset':
      return frame.keeper === null
        ? { type: 'workspace_dataset_changed', dataset: frame.dataset, ts_unix: tsUnix }
        : { type: 'workspace_dataset_changed', dataset: frame.dataset, keeper: frame.keeper, ts_unix: tsUnix }
    case 'board':
      return { jsonrpc: '2.0', method: 'notifications/board', params: { type: 'board_changed', event_type: 'board.changed' } }
  }
}
