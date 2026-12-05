/**
 * Runtime → Add-ons: the rack model.
 *
 * One module per installation, grouped by `run_id`, with the connections its
 * binding names. `run_id` is the group because the server joins outputs only
 * inside one run (`Lane_addon_runtime.depends_on`), so a group is exactly the
 * set of modules that can be patched to each other.
 *
 * A module's run and wiring are read from a worker record, never guessed: the
 * live worker, or for a stopped declaration a retained record whose
 * configuration revision equals the declaration's `desired_revision`. That
 * revision covers id, run, package and binding, so such a record states what
 * the declaration says today. Without one the module is `unplaced`.
 */

import { err, ok, type Result } from '../../lib/result'
import { describeWireType, isJsonRecord } from '../../lib/wire-decode'
import { configurationView, type DeclarationLine, type RefusedFileLine } from './addon-configuration'
import type { LaneAddonApplication, LaneAddonAskRow, LaneAddonDeclaration, LaneAddonInstanceRow, LaneAddonsPayload } from './types'

/** Mirrors `Lane_addon_sources.kind_to_string`. */
const SOURCE_KINDS = ['lane_output', 'snapshot_file', 'msx_capture', 'dos_capture', 'browser_document', 'fusion_run'] as const
/** Mirrors the kinds `Lane_addon_records` reads from `binding.records`. */
const RECORD_KINDS = ['board', 'repository', 'wiki', 'github_pulls'] as const
const CONTRIBUTIONS = ['observe', 'derive', 'act'] as const
const REFRESH_POLICIES = ['every_hint', 'source_changes'] as const
/** Mirrors `Lane_addon_runtime.visibility_to_json`. */
const VISIBILITIES = ['shared', 'operator', 'keeper'] as const

export type RackSourceKind = (typeof SOURCE_KINDS)[number]
export type RackRecordKind = (typeof RECORD_KINDS)[number]
export type RackContribution = (typeof CONTRIBUTIONS)[number]

export type RackInput =
  | { readonly kind: 'lane_output'; readonly sourceId: string; readonly installationId: string; readonly outputId: string | null }
  | { readonly kind: Exclude<RackSourceKind, 'lane_output'>; readonly sourceId: string }

export interface RackRecord {
  readonly kind: RackRecordKind
  readonly sourceId: string
}

export interface RackWiring {
  readonly inputs: readonly RackInput[]
  readonly records: readonly RackRecord[]
  readonly outputs: readonly string[]
  readonly exportedTools: readonly string[]
  readonly contributions: readonly RackContribution[]
  readonly exactOutputs: readonly string[]
  readonly refreshPolicy: (typeof REFRESH_POLICIES)[number]
  readonly visibility: (typeof VISIBILITIES)[number]
}

export type RackLamp = 'on' | 'busy' | 'off' | 'trouble'

export interface RackModule {
  /** Unique in the rack: the declaration id; the instance id for a worker no declaration names. */
  readonly id: string
  /**
   * The name a `lane_output` source, an ask and the address use: the declaration id, or the id of the
   * declaration a worker was started from when that declaration is no longer listed. Null for a manual attach.
   */
  readonly installationId: string | null
  readonly declared: boolean
  readonly title: string
  readonly sourcePath: string | null
  /** The declaration's `enabled`; null for a worker no declaration names. */
  readonly enabled: boolean | null
  readonly lamp: RackLamp
  /** What the last configuration pass did with the declaration; null for a worker no declaration names. */
  readonly application: LaneAddonApplication['kind'] | null
  readonly reasons: readonly string[]
  /** The record run and wiring were read from. */
  readonly instance: LaneAddonInstanceRow | null
  readonly live: boolean
  /** The declaration names a running worker whose record this session is not given: it runs, and cannot be read here. */
  readonly workerHidden: boolean
  readonly runId: string | null
  /** null when no record states the wiring; an error when a record does and this dashboard cannot read it. */
  readonly wiring: Result<RackWiring, string> | null
  readonly uiCategory: string | null
  readonly openAsks: number
  readonly pastRecords: number
}

export interface RackGroup {
  readonly runId: string
  readonly modules: readonly RackModule[]
}

export type RackCable =
  | {
      readonly kind: 'lane_output'
      readonly toModuleId: string
      readonly sourceId: string
      readonly installationId: string
      readonly outputId: string | null
      /** The module the state was judged against; null when nothing lists the producer or several workers claim it. */
      readonly fromModuleId: string | null
      /**
       * As `Lane_addon_runtime.resolve_lane_output` decides among running workers: only `connected` is served.
       * `producer_stopped` is a listed installation with no running worker, `producer_missing` one nothing lists,
       * and `producer_ambiguous` several running workers under one installation id.
       */
      readonly state: 'connected' | 'other_run' | 'producer_stopped' | 'producer_missing' | 'producer_ambiguous'
    }
  | { readonly kind: 'source'; readonly toModuleId: string; readonly sourceId: string; readonly source: Exclude<RackSourceKind, 'lane_output'> }
  | { readonly kind: 'record'; readonly toModuleId: string; readonly sourceId: string; readonly record: RackRecordKind }

export interface Rack {
  /** Runs two or more modules name: outputs can be joined inside each. */
  readonly shared: readonly RackGroup[]
  /** Modules alone in their run. */
  readonly solo: readonly RackModule[]
  /** Modules whose run no worker record states. */
  readonly unplaced: readonly RackModule[]
  readonly refusedFiles: readonly RefusedFileLine[]
  readonly cables: readonly RackCable[]
}

function oneOf<T extends string>(allowed: readonly T[], value: unknown): T | null {
  return typeof value === 'string' && (allowed as readonly string[]).includes(value) ? (value as T) : null
}

function each<T>(items: readonly unknown[], decode: (raw: unknown) => Result<T, string>): Result<readonly T[], string> {
  const values: T[] = []
  for (const item of items) {
    const decoded = decode(item)
    if (!decoded.ok) return decoded
    values.push(decoded.value)
  }
  return ok(values)
}

function names<T extends string>(what: string, allowed: readonly T[], raw: unknown): Result<readonly T[], string> {
  if (!Array.isArray(raw)) return err(`${what} is ${describeWireType(raw)}, not a list`)
  return each(raw, (item) => {
    const name = oneOf(allowed, item)
    return name === null ? err(`${what} names ${JSON.stringify(item)}, which this dashboard does not know`) : ok(name)
  })
}

function strings(what: string, raw: unknown): Result<readonly string[], string> {
  if (!Array.isArray(raw) || !raw.every((item): item is string => typeof item === 'string')) {
    return err(`${what} is not a list of names`)
  }
  return ok(raw)
}

function decodeInput(raw: unknown): Result<RackInput, string> {
  if (!isJsonRecord(raw)) return err('a binding source is not an object')
  const kind = oneOf(SOURCE_KINDS, raw.kind)
  if (kind === null) return err(`binding source kind ${JSON.stringify(raw.kind)} is not one this dashboard knows`)
  const sourceId = raw.source_id
  if (typeof sourceId !== 'string') return err(`a ${kind} source has no source_id`)
  if (kind !== 'lane_output') return ok({ kind, sourceId })
  const installationId = raw.installation_id
  if (typeof installationId !== 'string') return err(`lane_output source ${sourceId} names no installation`)
  const outputId = raw.output_id
  if (outputId !== undefined && typeof outputId !== 'string') return err(`lane_output source ${sourceId} has an unreadable output_id`)
  return ok({ kind, sourceId, installationId, outputId: outputId ?? null })
}

function decodeRecord(raw: unknown): Result<RackRecord, string> {
  if (!isJsonRecord(raw)) return err('a binding record is not an object')
  const kind = oneOf(RECORD_KINDS, raw.kind)
  if (kind === null) return err(`binding record kind ${JSON.stringify(raw.kind)} is not one this dashboard knows`)
  const sourceId = raw.source_id
  return typeof sourceId === 'string' ? ok({ kind, sourceId }) : err(`a ${kind} record has no source_id`)
}

/** The connections one worker record states. An unknown kind is an error, not an empty list. */
export function decodeWiring(instance: LaneAddonInstanceRow): Result<RackWiring, string> {
  const binding = instance.binding
  const pkg = instance.package
  if (!isJsonRecord(binding)) return err(`binding is ${describeWireType(binding)}`)
  if (pkg === undefined) return err('the record carries no package')
  if (!Array.isArray(binding.sources)) return err('binding.sources is not a list')
  const inputs = each(binding.sources, decodeInput)
  if (!inputs.ok) return inputs
  // `records` is absent from a binding that reads none.
  const rawRecords = binding.records ?? []
  if (!Array.isArray(rawRecords)) return err('binding.records is not a list')
  const records = each(rawRecords, decodeRecord)
  if (!records.ok) return records
  if (!isJsonRecord(pkg.outputs)) return err('package.outputs is not an object')
  const exportedTools = strings('package.exported_tools', pkg.exported_tools)
  if (!exportedTools.ok) return exportedTools
  const contributions = names('package.contributions', CONTRIBUTIONS, pkg.contributions)
  if (!contributions.ok) return contributions
  // A package that asks the host for no model answer leaves the field out.
  const exact = pkg.exact_outputs ?? {}
  if (!isJsonRecord(exact)) return err('package.exact_outputs is not an object')
  const refreshPolicy = oneOf(REFRESH_POLICIES, pkg.refresh_policy)
  if (refreshPolicy === null) return err(`refresh policy ${JSON.stringify(pkg.refresh_policy)} is not one this dashboard knows`)
  const visibility = isJsonRecord(instance.visibility) ? oneOf(VISIBILITIES, instance.visibility.kind) : null
  if (visibility === null) return err('the read visibility is not one this dashboard knows')
  return ok({
    inputs: inputs.value,
    records: records.value,
    outputs: Object.keys(pkg.outputs),
    exportedTools: exportedTools.value,
    contributions: contributions.value,
    exactOutputs: Object.keys(exact),
    refreshPolicy,
    visibility,
  })
}

/** The declaration a worker record was started from. */
function configurationOf(instance: LaneAddonInstanceRow): { readonly id: string; readonly revision: string } | null {
  const configuration = instance.configuration
  if (!isJsonRecord(configuration)) return null
  const { id, revision } = configuration
  return typeof id === 'string' && typeof revision === 'string' ? { id, revision } : null
}

const isLive = (instance: LaneAddonInstanceRow): boolean => instance.runtime_presence === 'live'

function lampOf(line: DeclarationLine | null, live: LaneAddonInstanceRow | null, workerHidden: boolean): RackLamp {
  if (live !== null) {
    switch (live.phase.kind) {
      case 'attached':
      case 'observing':
        return 'on'
      case 'detaching':
      case 'detached':
        return 'busy'
      default:
        return 'trouble'
    }
  }
  if (line === null) return 'off'
  if (line.state === 'starting' || line.state === 'cleaning') return 'busy'
  if (line.state === 'failed' || line.reasons.length > 0) return 'trouble'
  return workerHidden ? 'on' : 'off'
}

function moduleOf(
  identity: {
    readonly id: string
    readonly declaration: LaneAddonDeclaration | null
    readonly line: DeclarationLine | null
    readonly workerHidden: boolean
  },
  record: LaneAddonInstanceRow | null,
  instances: readonly LaneAddonInstanceRow[],
  asks: readonly LaneAddonAskRow[],
): RackModule {
  const { id, declaration, line, workerHidden } = identity
  const live = record !== null && isLive(record) ? record : null
  const installationId = declaration !== null ? id : record === null ? null : configurationOf(record)?.id ?? null
  const phaseMessage = live !== null && live.phase.kind === 'failed' && live.phase.message !== undefined ? [live.phase.message] : []
  return {
    id,
    installationId,
    declared: declaration !== null,
    title: declaration?.title ?? record?.title ?? id,
    sourcePath: declaration?.source_path ?? null,
    enabled: declaration?.enabled ?? null,
    lamp: lampOf(line, live, workerHidden),
    application: line?.state ?? null,
    reasons: [...new Set([...(line?.reasons ?? []), ...phaseMessage])],
    instance: record,
    live: live !== null,
    workerHidden,
    runId: record?.run_id ?? null,
    wiring: record === null ? null : decodeWiring(record),
    uiCategory: declaration?.ui_category ?? null,
    openAsks: installationId === null ? 0 : asks.filter((ask) => ask.declaration_id === installationId).length,
    pastRecords: installationId === null
      ? 0
      : instances.filter((instance) => !isLive(instance) && configurationOf(instance)?.id === installationId).length,
  }
}

type Join = Pick<Extract<RackCable, { kind: 'lane_output' }>, 'state' | 'fromModuleId'>

function joinOf(consumer: RackModule, installationId: string, modules: readonly RackModule[]): Join {
  const named = modules.filter((module) => module.installationId === installationId)
  const running = named.filter((module) => module.live)
  if (running.length > 1) return { state: 'producer_ambiguous', fromModuleId: null }
  const producer = running[0] ?? named[0]
  if (producer === undefined) return { state: 'producer_missing', fromModuleId: null }
  // A run mismatch stays after the producer starts, so it is named before a stopped producer.
  const state = producer.runId !== null && producer.runId !== consumer.runId ? 'other_run'
    : producer.live ? 'connected'
      : 'producer_stopped'
  return { state, fromModuleId: producer.id }
}

function cablesOf(modules: readonly RackModule[]): readonly RackCable[] {
  return modules.flatMap((module): readonly RackCable[] => {
    const wiring = module.wiring
    if (wiring === null || !wiring.ok) return []
    const inputs = wiring.value.inputs.map((input): RackCable => {
      if (input.kind !== 'lane_output') {
        return { kind: 'source', toModuleId: module.id, sourceId: input.sourceId, source: input.kind }
      }
      return {
        kind: 'lane_output', toModuleId: module.id, sourceId: input.sourceId,
        installationId: input.installationId, outputId: input.outputId,
        ...joinOf(module, input.installationId, modules),
      }
    })
    const records = wiring.value.records.map((record): RackCable => ({
      kind: 'record', toModuleId: module.id, sourceId: record.sourceId, record: record.kind,
    }))
    return [...inputs, ...records]
  })
}

export function rackOf(payload: LaneAddonsPayload, asks: readonly LaneAddonAskRow[]): Rack {
  const instances = payload.instances
  const view = payload.configuration === null
    ? { declarations: [], refusedFiles: [] }
    : configurationView(payload.configuration)
  const lines = new Map(view.declarations.map((line) => [line.id, line]))
  const declarations = payload.configuration?.declarations ?? []
  const claimed = new Set<string>()
  const declared = declarations.map((declaration) => {
    const named = declaration.instance_id === null
      ? undefined
      : instances.find((instance) => instance.instance_id === declaration.instance_id)
    // Records are listed oldest first; the newest one of the asked revision is what the declaration last ran as.
    const record = named ?? (declaration.desired_revision === null
      ? undefined
      : instances.filter((instance) => {
          const configuration = configurationOf(instance)
          return configuration?.id === declaration.id && configuration.revision === declaration.desired_revision
        }).at(-1))
    if (record !== undefined) claimed.add(record.instance_id)
    // The server names an instance only while one worker of the declaration runs, and lists records by the
    // caller's read access: a named instance that is not listed is running out of this session's sight.
    const workerHidden = declaration.instance_id !== null && named === undefined
    return moduleOf({ id: declaration.id, declaration, line: lines.get(declaration.id) ?? null, workerHidden }, record ?? null, instances, asks)
  })
  // A live worker no declaration names: a manual attach, or one whose declaration this session cannot read.
  const undeclared = instances
    .filter((instance) => isLive(instance) && !claimed.has(instance.instance_id))
    .map((instance) => moduleOf({ id: instance.instance_id, declaration: null, line: null, workerHidden: false }, instance, instances, asks))
  const modules = [...declared, ...undeclared]

  const byRun = new Map<string, RackModule[]>()
  for (const module of modules) {
    if (module.runId === null) continue
    const group = byRun.get(module.runId) ?? []
    group.push(module)
    byRun.set(module.runId, group)
  }
  const groups = Array.from(byRun, ([runId, members]): RackGroup => ({ runId, modules: members }))
  return {
    shared: groups.filter((group) => group.modules.length > 1),
    solo: groups.filter((group) => group.modules.length === 1).flatMap((group) => group.modules),
    unplaced: modules.filter((module) => module.runId === null),
    refusedFiles: view.refusedFiles,
    cables: cablesOf(modules),
  }
}

export type RackTrigger = 'keeper_tool' | 'msx_change' | 'dos_change' | 'browser_change' | 'fusion_change' | 'producer_output'

/** What a module's wiring sets in motion, by the server's refresh and host-request rules. */
export type RackEffect =
  | { readonly kind: 'runs_on'; readonly trigger: RackTrigger; readonly sourceId: string; readonly installationId: string | null }
  /** Whether a hint that brings the same input as last time still runs the worker. */
  | { readonly kind: 'equal_input'; readonly runs: boolean }
  /** Records are read with the operator's access; with a model answer asked for, what was read can reach that model. */
  | { readonly kind: 'records_read'; readonly mayReachModel: boolean }
  | { readonly kind: 'tools_offered'; readonly count: number }
  | { readonly kind: 'model_asked'; readonly outputs: readonly string[] }
  /** Modules woken by each new observation of this one. */
  | { readonly kind: 'wakes'; readonly moduleIds: readonly string[] }

/** Mirrors `Lane_addon_sources.interested`: the activity that makes each source kind capture again. */
const TRIGGER_OF: Readonly<Record<RackSourceKind, RackTrigger>> = {
  snapshot_file: 'keeper_tool',
  msx_capture: 'msx_change',
  dos_capture: 'dos_change',
  browser_document: 'browser_change',
  fusion_run: 'fusion_change',
  lane_output: 'producer_output',
}

/** Mirrors `Lane_addon_sources.refresh_fingerprint`: only these captures are compared with the last committed ones. */
const COMPARABLE_SOURCES: readonly RackSourceKind[] = ['snapshot_file', 'lane_output']

export function effectsOf(module: RackModule, rack: Rack): readonly RackEffect[] {
  if (module.wiring === null || !module.wiring.ok) return []
  const { inputs, records, exportedTools, exactOutputs, refreshPolicy } = module.wiring.value
  // `wake_dependents` wakes the running consumers of the same run, which is what `connected` means.
  const woken = rack.cables.flatMap((cable) =>
    cable.kind === 'lane_output' && cable.state === 'connected' && cable.installationId === module.installationId
      ? [cable.toModuleId]
      : [])
  const skipsEqualInput = refreshPolicy === 'source_changes' && inputs.every((input) => COMPARABLE_SOURCES.includes(input.kind))
  const effects: RackEffect[] = inputs.map((input) => ({
    kind: 'runs_on',
    trigger: TRIGGER_OF[input.kind],
    sourceId: input.sourceId,
    installationId: input.kind === 'lane_output' ? input.installationId : null,
  }))
  if (inputs.length > 0) effects.push({ kind: 'equal_input', runs: !skipsEqualInput })
  if (records.length > 0) effects.push({ kind: 'records_read', mayReachModel: exactOutputs.length > 0 })
  if (exactOutputs.length > 0) effects.push({ kind: 'model_asked', outputs: exactOutputs })
  if (exportedTools.length > 0) effects.push({ kind: 'tools_offered', count: exportedTools.length })
  if (woken.length > 0) effects.push({ kind: 'wakes', moduleIds: woken })
  return effects
}
