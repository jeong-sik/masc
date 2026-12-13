/**
 * Lanes → Add-ons: the rack model.
 *
 * One module per installation, grouped by `run_id`, with the connections its
 * binding names. `run_id` is the group because the server joins outputs only
 * inside one run (`Lane_addon_runtime.depends_on`), so a group is exactly the
 * set of modules that can be patched to each other.
 *
 * A module's run and wiring come from its worker record when one matches: the
 * live worker, or for a stopped declaration a retained record whose
 * configuration revision equals the declaration's `desired_revision`. When no
 * worker record exists, the server's declaration summary (`run_id`, `package`,
 * `visibility`, `binding` — minimal rack-wiring projection for non-operator
 * callers, shipped in #57822) places and wires it; without those fields the
 * module is `unplaced`.
 *
 * Data-plane `lane_output` ports (`installation_id`, `output_id`) within one
 * `run_id` map to Patchbay RFC (#57817) Stage-5 output jack grammar
 * `addon:<run_id>/<installation_id>.out.<output_id>`.
 */

import { err, ok, type Result } from '../../lib/result'
import { describeWireType, isJsonRecord } from '../../lib/wire-decode'
import { configurationView, type DeclarationLine, type RefusedFileLine } from './addon-configuration'
import { isDynamicWebhookPackage } from './addon-webhooks'
import type { LaneAddonApplication, LaneAddonAskRow, LaneAddonDeclaration, LaneAddonInstanceRow, LaneAddonsPayload } from './types'

/** Mirrors `Lane_addon_sources.kind_to_string`. */
const SOURCE_KINDS = ['lane_output', 'snapshot_file', 'msx_capture', 'dos_capture', 'browser_document', 'fusion_run'] as const
/** Mirrors the kinds `Lane_addon_records` reads from `binding.records`. */
export const RECORD_KINDS = ['board', 'repository', 'wiki', 'github_pulls'] as const
const CONTRIBUTIONS = ['observe', 'derive', 'act'] as const
const REFRESH_POLICIES = ['every_hint', 'source_changes'] as const
/** Mirrors `Lane_addon_runtime.visibility_to_json`. */
const VISIBILITIES = ['shared', 'operator', 'keeper'] as const
/** Mirrors `model_access` in `Lane_addon_types.package_to_json`, which every package record carries. */
const MODEL_ACCESS = ['disabled', 'host_sampling'] as const

export type RackSourceKind = (typeof SOURCE_KINDS)[number]
export type RackRecordKind = (typeof RECORD_KINDS)[number]
export type RackContribution = (typeof CONTRIBUTIONS)[number]

/** Who may read a worker's rows and tools. */
export type RackVisibility =
  | { readonly kind: 'shared' }
  | { readonly kind: 'operator' }
  | { readonly kind: 'keeper'; readonly keeper: string }

export type RackInput =
  | { readonly kind: 'lane_output'; readonly sourceId: string; readonly installationId: string; readonly outputId: string | null }
  /** `installationId` is the browser installation whose document the source reads. */
  | { readonly kind: 'browser_document'; readonly sourceId: string; readonly installationId: string }
  | { readonly kind: Exclude<RackSourceKind, 'lane_output' | 'browser_document'>; readonly sourceId: string }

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
  /** Read visibility, or `null` for a worker-less declaration whose upstream producer is unresolved. */
  readonly visibility: RackVisibility | null
  /** The worker may ask the host's model on its own, apart from the model answers the package names. */
  readonly hostSampling: boolean
  /** The worker may ask the host to search the web. */
  readonly webSearch: boolean
  /** A browser service: the browser host calls its exports, and they are not Keeper tools. */
  readonly browserService: boolean
}

export type RackLamp = 'on' | 'busy' | 'off' | 'trouble'

export interface BrowserConnection {
  readonly clientId: string
  readonly space: { readonly id: number; readonly name: string } | null
  readonly pending: number | null
  readonly lastActivities: readonly BrowserActivity[] | null
}

const OUTCOMES = ['returned', 'refused', 'partial', 'unknown'] as const
interface BrowserActivity {
  readonly actor: string | null
  readonly action: string
  readonly outcome: (typeof OUTCOMES)[number]
}

/** The worker keeps one settled command per actor, without a timestamp. */
function lastActivities(raw: unknown): readonly BrowserActivity[] | null {
  if (!Array.isArray(raw)) return null
  const rows: BrowserActivity[] = []
  for (const item of raw) {
    if (!isJsonRecord(item) || !isJsonRecord(item.work)) return null
    const { actor, action } = item.work
    const outcome = oneOf(OUTCOMES, item.outcome)
    if (!outcome || (actor !== null && typeof actor !== 'string') || typeof action !== 'string') return null
    rows.push({ actor, action, outcome })
  }
  return rows.sort((left, right) => (left.actor ?? '').localeCompare(right.actor ?? ''))
}

/** A browser service and the connections in its own committed observation.
 * A missing observation is different from a worker reporting no connections. */
export interface BrowserWorker {
  readonly instanceId: string
  readonly incarnation: string
  readonly observedAt: number | null
  readonly connections: readonly BrowserConnection[] | null
  readonly shared: boolean
}

export function browserConnection(client: unknown): BrowserConnection | null {
  if (!isJsonRecord(client) || typeof client.clientId !== 'string' || !client.clientId.trim()) return null
  const { clientId, space } = client
  const activity = {
    pending: Array.isArray(client.interactions) ? client.interactions.length : null,
    lastActivities: lastActivities(client.lastActivities),
  }
  if (space === null) return { clientId, space, ...activity }
  if (!isJsonRecord(space) || typeof space.name !== 'string' || !space.name.trim()
    || typeof space.id !== 'number' || !Number.isSafeInteger(space.id) || space.id < 0) return null
  return { clientId, space: { id: space.id, name: space.name }, ...activity }
}

function browserWorker(instance: LaneAddonInstanceRow | null, rows: LaneAddonsPayload['rows']): BrowserWorker | null {
  if (instance?.package?.service !== 'browser') return null
  const shared = isJsonRecord(instance.visibility) && instance.visibility.kind === 'shared'
  const unknown = { instanceId: instance.instance_id, incarnation: instance.incarnation, shared, connections: null, observedAt: null }
  if (instance.runtime_presence !== 'live') return unknown
  // Browser_addon_observation.of_snapshot, namespaced by the instance and
  // observation sequence at publication. Neither run_id nor space name is unique.
  const matches = rows.filter((row) =>
    row.lane_id === `${instance.instance_id}/browser/connections`
      && row.id === `${instance.instance_id}/${instance.observation_seq}/browser`)
  const fields = matches.length === 1 ? matches[0]?.fields : null
  if (!isJsonRecord(fields) || fields.state !== 'serving' || !Array.isArray(fields.clients)) return unknown
  const connections: BrowserConnection[] = []
  for (const client of fields.clients) {
    const seen = browserConnection(client)
    if (seen === null || connections.some((entry) => entry.clientId === seen.clientId)) return unknown
    connections.push(seen)
  }
  const time = matches[0]?.observed_at
  const observedAt = typeof time === 'number' && Number.isFinite(time) ? time : null
  return { ...unknown, connections, observedAt }
}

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
  /** The revision of the declaration file as the server last read it; null when no declaration names the worker. */
  readonly sourceRevision: string | null
  /** Only an opted-in declaration with a known worker revision can be assigned here. */
  readonly storageRevision?: string
  /** The declaration's `enabled`; null for a worker no declaration names. */
  readonly enabled: boolean | null
  readonly lamp: RackLamp
  /** What the last configuration pass did with the declaration; null for a worker no declaration names. */
  readonly application: LaneAddonApplication['kind'] | null
  readonly reasons: readonly string[]
  /** The record run and wiring were read from. */
  readonly instance: LaneAddonInstanceRow | null
  readonly browser: BrowserWorker | null
  readonly live: boolean
  /** The declaration names a running worker whose record this session is not given: it runs, and cannot be read here. */
  readonly workerHidden: boolean
  readonly runId: string | null
  /** null when neither a worker record nor a declaration summary states the wiring; an error when one does and this dashboard cannot read it. */
  readonly wiring: Result<RackWiring, string> | null
  readonly uiCategory: string | null
  readonly openAsks: number
  readonly pastRecords: number
  /** True when the declaration or running instance uses the carried `webhook` package. */
  readonly isWebhookPackage: boolean
  /** Output ports populated exclusively by host-signed inbound webhooks (routed via Patchbay, not Lane subscriptions). */
  readonly webhookOutputs: readonly string[]
  /** Action ports owned by host-signed outbound webhooks (invoked via Patchbay cables, not direct action form). */
  readonly webhookActions: readonly string[]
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
       * `producer_ambiguous` several running workers under one installation id, and `visibility_refused` a producer
       * whose rows the consumer's read visibility does not cover.
       */
      readonly state: 'connected' | 'visibility_refused' | 'other_run' | 'producer_stopped' | 'producer_missing' | 'producer_ambiguous'
    }
  | { readonly kind: 'source'; readonly toModuleId: string; readonly sourceId: string; readonly source: Exclude<RackSourceKind, 'lane_output'> }
  | { readonly kind: 'record'; readonly toModuleId: string; readonly sourceId: string; readonly record: RackRecordKind }

export interface Rack {
  /** Runs two or more modules name: outputs can be joined inside each. */
  readonly shared: readonly RackGroup[]
  /** Modules alone in their run. */
  readonly solo: readonly RackModule[]
  /** Modules whose run neither a worker record nor a declaration summary states. */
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

/** One entry of `binding.sources`, of a worker record or of a declaration document alike. */
export function decodeInput(raw: unknown): Result<RackInput, string> {
  if (!isJsonRecord(raw)) return err('a binding source is not an object')
  const kind = oneOf(SOURCE_KINDS, raw.kind)
  if (kind === null) return err(`binding source kind ${JSON.stringify(raw.kind)} is not one this dashboard knows`)
  const sourceId = raw.source_id
  if (typeof sourceId !== 'string') return err(`a ${kind} source has no source_id`)
  if (kind === 'browser_document') {
    const installationId = raw.installation_id
    return typeof installationId === 'string'
      ? ok({ kind, sourceId, installationId })
      : err(`browser_document source ${sourceId} names no installation`)
  }
  if (kind !== 'lane_output') return ok({ kind, sourceId })
  const installationId = raw.installation_id
  if (typeof installationId !== 'string') return err(`lane_output source ${sourceId} names no installation`)
  const outputId = raw.output_id
  if (outputId !== undefined && typeof outputId !== 'string') return err(`lane_output source ${sourceId} has an unreadable output_id`)
  return ok({ kind, sourceId, installationId, outputId: outputId ?? null })
}

/** One entry of `binding.records`, of a worker record or of a declaration document alike. */
export function decodeRecord(raw: unknown): Result<RackRecord, string> {
  if (!isJsonRecord(raw)) return err('a binding record is not an object')
  const kind = oneOf(RECORD_KINDS, raw.kind)
  if (kind === null) return err(`binding record kind ${JSON.stringify(raw.kind)} is not one this dashboard knows`)
  const sourceId = raw.source_id
  return typeof sourceId === 'string' ? ok({ kind, sourceId }) : err(`a ${kind} record has no source_id`)
}

function decodeVisibility(raw: unknown): RackVisibility | null {
  if (!isJsonRecord(raw)) return null
  const kind = oneOf(VISIBILITIES, raw.kind)
  if (kind === null) return null
  if (kind !== 'keeper') return { kind }
  return typeof raw.keeper === 'string' ? { kind, keeper: raw.keeper } : null
}

function decodeWiringFields(
  subject: 'record' | 'declaration',
  binding: unknown,
  pkg: LaneAddonInstanceRow['package'],
  rawVisibility: unknown,
  allowNullVisibility: boolean,
): Result<RackWiring, string> {
  if (!isJsonRecord(binding)) return err(`binding is ${describeWireType(binding)}`)
  if (pkg === undefined) return err(`the ${subject} carries no package`)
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
  let visibility: RackVisibility | null
  if (allowNullVisibility && rawVisibility === null) {
    visibility = null
  } else {
    visibility = decodeVisibility(rawVisibility)
    if (visibility === null) return err('the read visibility is not one this dashboard knows')
  }
  const modelAccess = oneOf(MODEL_ACCESS, pkg.model_access)
  if (modelAccess === null) return err(`model access ${JSON.stringify(pkg.model_access)} is not one this dashboard knows`)
  // The server writes `web_search` only when it is on, and `service` only for a browser service.
  if (pkg.web_search !== undefined && typeof pkg.web_search !== 'boolean') return err('package.web_search is not a flag')
  if (pkg.service !== undefined && pkg.service !== 'browser') return err(`package service ${JSON.stringify(pkg.service)} is not one this dashboard knows`)
  return ok({
    inputs: inputs.value,
    records: records.value,
    outputs: Object.keys(pkg.outputs),
    exportedTools: exportedTools.value,
    contributions: contributions.value,
    exactOutputs: Object.keys(exact),
    refreshPolicy,
    visibility,
    hostSampling: modelAccess === 'host_sampling',
    webSearch: pkg.web_search === true,
    browserService: pkg.service === 'browser',
  })
}

/** The connections one worker record states. An unknown kind is an error, not an empty list. */
export function decodeWiring(instance: LaneAddonInstanceRow): Result<RackWiring, string> {
  return decodeWiringFields('record', instance.binding, instance.package, instance.visibility, false)
}

/**
 * The connections a worker-less declaration states (`#57822`).
 * Returns `null` when all optional declaration wiring fields are omitted (legacy fixtures),
 * accepts `visibility: null` for unresolved upstream producers, and returns `err(...)` on `binding: null`
 * or unknown field shapes.
 */
export function decodeDeclarationWiring(declaration: LaneAddonDeclaration): Result<RackWiring, string> | null {
  if (declaration.package === undefined && declaration.binding === undefined && declaration.visibility === undefined) {
    return null
  }
  return decodeWiringFields('declaration', declaration.binding, declaration.package, declaration.visibility, true)
}

/** The declaration a worker record was started from. */
/** The declaration that owns this instance, as the instance row reports it. */
export function configurationOf(instance: LaneAddonInstanceRow): { readonly id: string; readonly revision: string } | null {
  const configuration = instance.configuration
  if (!isJsonRecord(configuration)) return null
  const { id, revision } = configuration
  return typeof id === 'string' && typeof revision === 'string' ? { id, revision } : null
}

const isLive = (instance: LaneAddonInstanceRow): boolean => instance.runtime_presence === 'live'

function lampOf(line: DeclarationLine | null, live: LaneAddonInstanceRow | null, workerHidden: boolean): RackLamp {
  // `detached` is where a cleanup ends, so no worker runs. It reads as a module without a live record: the
  // declaration says whether a start or a cleanup is under way, and a bare `detached` row is `off`.
  if (live !== null && live.phase.kind !== 'detached') {
    switch (live.phase.kind) {
      case 'attached':
      case 'observing':
        return 'on'
      case 'detaching':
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

/** The category a worker's package declares, as the instance row carries it; null when it declares none. */
function packageCategory(record: LaneAddonInstanceRow | null): string | null {
  const category = record?.package?.ui_category
  return typeof category === 'string' ? category : null
}

function moduleOf(
  identity: {
    readonly id: string
    readonly declaration: LaneAddonDeclaration | null
    readonly line: DeclarationLine | null
    readonly workerHidden: boolean
  },
  record: LaneAddonInstanceRow | null,
  payload: LaneAddonsPayload,
  asks: readonly LaneAddonAskRow[],
): RackModule {
  const { id, declaration, line, workerHidden } = identity
  const { instances } = payload
  const live = record !== null && isLive(record) ? record : null
  const installationId = declaration !== null ? id : record === null ? null : configurationOf(record)?.id ?? null
  const phaseMessage = live !== null && live.phase.kind === 'failed' && live.phase.message !== undefined ? [live.phase.message] : []
  return {
    id,
    installationId,
    declared: declaration !== null,
    title: declaration?.title ?? record?.title ?? id,
    sourcePath: declaration?.source_path ?? null,
    sourceRevision: declaration?.source_revision ?? null,
    ...(declaration?.package?.shared_storage === true && declaration.desired_revision
      ? { storageRevision: declaration.desired_revision } : {}),
    enabled: declaration?.enabled ?? null,
    lamp: lampOf(line, live, workerHidden),
    application: line?.state ?? null,
    reasons: [...new Set([...(line?.reasons ?? []), ...phaseMessage])],
    instance: record,
    browser: browserWorker(record, payload.rows),
    live: live !== null,
    workerHidden,
    runId: record?.run_id ?? declaration?.run_id ?? null,
    wiring: record !== null ? decodeWiring(record) : declaration !== null ? decodeDeclarationWiring(declaration) : null,
    uiCategory: declaration !== null ? declaration.ui_category : packageCategory(record),
    openAsks: installationId === null ? 0 : asks.filter((ask) => ask.declaration_id === installationId).length,
    pastRecords: installationId === null
      ? 0
      : instances.filter((instance) => !isLive(instance) && configurationOf(instance)?.id === installationId).length,
    isWebhookPackage: (declaration?.package?.id !== undefined && isDynamicWebhookPackage(declaration.package.id))
      || (record?.addon_id !== undefined && isDynamicWebhookPackage(record.addon_id))
      || (record?.package?.id !== undefined && isDynamicWebhookPackage(record.package.id)),
    webhookOutputs: declaration?.webhook_outputs ?? [],
    webhookActions: declaration?.webhook_actions ?? [],
  }
}

type Join = Pick<Extract<RackCable, { kind: 'lane_output' }>, 'state' | 'fromModuleId'>

/** Mirrors `Lane_addon_runtime.visibility_covers`: whether a consumer may capture what a producer's readers read. */
function visibilityCovers(consumer: RackVisibility, producer: RackVisibility): boolean {
  if (consumer.kind === 'operator' || producer.kind === 'shared') return true
  return consumer.kind === 'keeper' && producer.kind === 'keeper' && consumer.keeper === producer.keeper
}

function joinOf(consumer: RackModule, installationId: string, modules: readonly RackModule[]): Join {
  const named = modules.filter((module) => module.installationId === installationId)
  const running = named.filter((module) => module.live)
  if (running.length > 1) return { state: 'producer_ambiguous', fromModuleId: null }
  const producer = running[0] ?? named[0]
  if (producer === undefined) return { state: 'producer_missing', fromModuleId: null }
  // A visibility or run mismatch stays after the producer starts, so both are named before a stopped producer,
  // in the order the server checks them.
  const reads = consumer.wiring
  const offers = producer.wiring
  const consumerVisibility = reads !== null && reads.ok ? reads.value.visibility : null
  const producerVisibility = offers !== null && offers.ok ? offers.value.visibility : null
  const refused = consumerVisibility !== null && producerVisibility !== null
    && !visibilityCovers(consumerVisibility, producerVisibility)
  const state = refused ? 'visibility_refused'
    : producer.runId !== null && producer.runId !== consumer.runId ? 'other_run'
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
    return moduleOf({ id: declaration.id, declaration, line: lines.get(declaration.id) ?? null, workerHidden }, record ?? null, payload, asks)
  })
  // A live worker no declaration names: a manual attach, or one whose declaration this session cannot read.
  const undeclared = instances
    .filter((instance) => isLive(instance) && !claimed.has(instance.instance_id))
    .map((instance) => moduleOf({ id: instance.instance_id, declaration: null, line: null, workerHidden: false }, instance, payload, asks))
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

/** Every module of the rack, in the order it is drawn. */
export function modulesOf(rack: Rack): readonly RackModule[] {
  return [...rack.shared.flatMap((group) => group.modules), ...rack.solo, ...rack.unplaced]
}

/** What moving a module to another run changes, as far as the rack can say. */
export interface RunMove {
  /** The modules already in the target run; none when the module gets a run of its own. */
  readonly joins: readonly string[]
  /** Its worker is replaced: a declaration that names a run other than the one the worker runs in is another revision. */
  readonly restarts: boolean
  /** Installations whose output it reads in the run it leaves, and installations of the target run whose output it names. */
  readonly inputsLost: readonly string[]
  readonly inputsGained: readonly string[]
  /** Modules that read its output in the run it leaves, and modules of the target run that name it. */
  readonly readersLost: readonly string[]
  readonly readersGained: readonly string[]
  /** The other ends of joins the rack cannot speak of: the run of one end is not known here. */
  readonly unknown: readonly string[]
}

/** The joins a run decides. One the server refuses for another reason stays refused wherever the module goes. */
const RUN_DECIDES: ReadonlySet<RackJoin> = new Set<RackJoin>(['connected', 'producer_stopped', 'other_run'])

/**
 * A join is served between two modules of one run, so a move is told from the runs of both ends. The module is in
 * the run its worker record or declaration summary (`#57822`) states. When neither supplies a run, it falls back
 * to the run its declaration file names (`declaredRun`); without a run on either end, those joins are `unknown`.
 */
export function runMoveOf(module: RackModule, targetRun: string, rack: Rack, declaredRun: string | null): RunMove {
  const modules = modulesOf(rack)
  const runOf = (moduleId: string | null): string | null => modules.find((other) => other.id === moduleId)?.runId ?? null
  const fromRun = module.runId ?? declaredRun
  const ends = rack.cables.flatMap((cable): readonly { readonly side: 'input' | 'reader'; readonly name: string; readonly run: string | null }[] => {
    if (cable.kind !== 'lane_output' || !RUN_DECIDES.has(cable.state)) return []
    const reads = cable.toModuleId === module.id
    const isRead = cable.fromModuleId === module.id
    // A module that reads its own output takes both ends along.
    if (reads === isRead) return []
    return reads
      ? [{ side: 'input', name: cable.installationId, run: runOf(cable.fromModuleId) }]
      : [{ side: 'reader', name: cable.toModuleId, run: runOf(cable.toModuleId) }]
  })
  const unique = (names: readonly string[]): readonly string[] => [...new Set(names)]
  const told = (side: 'input' | 'reader', changes: (joinedBefore: boolean, joinedAfter: boolean) => boolean): readonly string[] =>
    unique(ends.flatMap((end) =>
      end.side === side && end.run !== null && fromRun !== null && changes(end.run === fromRun, end.run === targetRun) ? [end.name] : []))
  return {
    joins: modules.filter((other) => other.id !== module.id && other.runId === targetRun).map((other) => other.id),
    restarts: module.live && module.runId !== targetRun,
    inputsLost: told('input', (before, after) => before && !after),
    inputsGained: told('input', (before, after) => !before && after),
    readersLost: told('reader', (before, after) => before && !after),
    readersGained: told('reader', (before, after) => !before && after),
    unknown: unique(ends.flatMap((end) => (end.run === null || fromRun === null ? [end.name] : []))),
  }
}

export type RackTrigger = 'keeper_tool' | 'msx_change' | 'dos_change' | 'browser_change' | 'fusion_change'
export type RackJoin = Extract<RackCable, { kind: 'lane_output' }>['state']
/** Who finds a module's exported tool names: the server decides it by read visibility and by the kind of service. */
export type RackToolReaders = 'every_keeper' | 'one_keeper' | 'operator_only' | 'browser_host' | 'unknown'

/** What a module's wiring sets in motion while its worker runs, by the server's refresh, wake and export rules. */
export type RackEffect =
  | { readonly kind: 'runs_on'; readonly trigger: RackTrigger; readonly sourceId: string }
  /** A lane output is read again when its producer leaves an observation; `join` says how far the server lets that happen. */
  | { readonly kind: 'follows'; readonly sourceId: string; readonly installationId: string; readonly join: RackJoin }
  /** Whether a refresh that brings the same input as last time still runs the worker. */
  | { readonly kind: 'equal_input'; readonly runs: boolean }
  /** Records are read with the operator's access; what was read can leave through a model or a web search the worker may call. */
  | { readonly kind: 'records_read'; readonly mayReachModel: boolean; readonly mayReachSearch: boolean }
  | { readonly kind: 'model_asked'; readonly outputs: readonly string[] }
  | { readonly kind: 'host_sampling' }
  | { readonly kind: 'web_search' }
  /** `clashing` names are also exported by another running module every Keeper reads, so the server withholds them from both. */
  | { readonly kind: 'tools_offered'; readonly count: number; readonly readers: RackToolReaders; readonly clashing: readonly string[] }
  /**
   * Modules whose running worker each new observation of this one wakes. A failed worker is woken only while its
   * loop still runs, which a record does not say, so the failed readers are listed apart.
   */
  | { readonly kind: 'wakes'; readonly moduleIds: readonly string[]; readonly failedModuleIds: readonly string[] }

/** Mirrors `Lane_addon_sources.interested`: the activity that makes each source kind capture again. */
const TRIGGER_OF: Readonly<Record<Exclude<RackSourceKind, 'lane_output'>, RackTrigger>> = {
  snapshot_file: 'keeper_tool',
  msx_capture: 'msx_change',
  dos_capture: 'dos_change',
  browser_document: 'browser_change',
  fusion_run: 'fusion_change',
}

/** Mirrors `Lane_addon_sources.refresh_fingerprint`: only these captures are compared with the last committed ones. */
const COMPARABLE_SOURCES: readonly RackSourceKind[] = ['snapshot_file', 'lane_output']

/** Mirrors `Lane_addon_runtime.machine_export_name`: the tool a shared machine worker exports, and the capture that reads it. */
const MACHINE_EXPORTS: readonly (readonly [tool: string, capture: RackSourceKind])[] = [
  ['masc_msx_screen', 'msx_capture'],
  ['masc_dos_screen', 'dos_capture'],
]

/** A worker the server wakes, as far as a record says: attached or observing. */
export const isRunning = (module: RackModule): boolean => module.live && module.lamp === 'on'
/** A worker whose record says it failed. The server still wakes it while its loop runs; a record does not say that. */
const hasFailed = (module: RackModule): boolean => module.live && module.lamp === 'trouble'

/** Mirrors `Lane_addon_runtime.depends_on`: whether a new observation of `producer` wakes a running `consumer`. */
function dependsOn(consumer: RackModule, reads: RackWiring, producer: RackModule, offers: RackWiring): boolean {
  const names = producer.installationId
  const laneChanged = names !== null && consumer.runId === producer.runId
    && reads.inputs.some((input) => input.kind === 'lane_output' && input.installationId === names)
  // A machine change is told to its captures and to every snapshot file, in any run.
  const machineChanged = offers.visibility?.kind === 'shared' && MACHINE_EXPORTS.some(([tool, capture]) =>
    offers.exportedTools.includes(tool) && reads.inputs.some((input) => input.kind === capture || input.kind === 'snapshot_file'))
  const browserChanged = offers.browserService && names !== null
    && reads.inputs.some((input) => input.kind === 'browser_document' && input.installationId === names)
  return laneChanged || machineChanged || browserChanged
}

/** Mirrors `can_read` and `serves_public_tools`: whose tool list the exported names are offered to. */
function toolReaders(wiring: RackWiring): RackToolReaders {
  if (wiring.browserService) return 'browser_host'
  if (wiring.visibility === null) return 'unknown'
  switch (wiring.visibility.kind) {
    case 'shared':
      return 'every_keeper'
    case 'keeper':
      return 'one_keeper'
    case 'operator':
      return 'operator_only'
  }
}

/**
 * Mirrors `Lane_addon_tool_export.isolate` where every reader of the module gets the same answer: a name another
 * running module exports to all of them is withheld from both. For a module every Keeper reads that is another
 * such module; for a module one Keeper reads it is also another module of that Keeper.
 */
function clashingTools(module: RackModule, wiring: RackWiring, modules: readonly RackModule[]): readonly string[] {
  const readers = toolReaders(wiring)
  if (readers !== 'every_keeper' && readers !== 'one_keeper') return []
  const taken = new Set(modules.flatMap((other) => {
    if (other.id === module.id || !isRunning(other) || other.wiring === null || !other.wiring.ok) return []
    const theirs = other.wiring.value
    const sameKeeper = wiring.visibility?.kind === 'keeper' && theirs.visibility?.kind === 'keeper'
      && wiring.visibility.keeper === theirs.visibility.keeper
    const reachesSameReaders = toolReaders(theirs) === 'every_keeper' || (toolReaders(theirs) === 'one_keeper' && sameKeeper)
    return reachesSameReaders ? theirs.exportedTools : []
  }))
  return wiring.exportedTools.filter((name) => taken.has(name))
}

export function effectsOf(module: RackModule, rack: Rack): readonly RackEffect[] {
  if (module.wiring === null || !module.wiring.ok) return []
  const wiring = module.wiring.value
  const { inputs, records, exportedTools, exactOutputs } = wiring
  const modules = modulesOf(rack)
  const joins = new Map(rack.cables.flatMap((cable) =>
    cable.kind === 'lane_output' && cable.toModuleId === module.id ? [[cable.sourceId, cable.state] as const] : []))
  const readers = modules.filter((other) => other.id !== module.id && other.wiring !== null && other.wiring.ok
    && dependsOn(other, other.wiring.value, module, wiring))
  const woken = readers.filter(isRunning).map((other) => other.id)
  const failed = readers.filter(hasFailed).map((other) => other.id)
  const skipsEqualInput = wiring.refreshPolicy === 'source_changes' && inputs.every((input) => COMPARABLE_SOURCES.includes(input.kind))
  const effects: RackEffect[] = inputs.flatMap((input): RackEffect[] => {
    if (input.kind !== 'lane_output') return [{ kind: 'runs_on', trigger: TRIGGER_OF[input.kind], sourceId: input.sourceId }]
    const join = joins.get(input.sourceId)
    return join === undefined ? [] : [{ kind: 'follows', sourceId: input.sourceId, installationId: input.installationId, join }]
  })
  if (inputs.length > 0) effects.push({ kind: 'equal_input', runs: !skipsEqualInput })
  if (records.length > 0) {
    effects.push({ kind: 'records_read', mayReachModel: exactOutputs.length > 0 || wiring.hostSampling, mayReachSearch: wiring.webSearch })
  }
  if (exactOutputs.length > 0) effects.push({ kind: 'model_asked', outputs: exactOutputs })
  if (wiring.hostSampling) effects.push({ kind: 'host_sampling' })
  if (wiring.webSearch) effects.push({ kind: 'web_search' })
  if (exportedTools.length > 0) {
    effects.push({ kind: 'tools_offered', count: exportedTools.length, readers: toolReaders(wiring), clashing: clashingTools(module, wiring, modules) })
  }
  if (woken.length > 0 || failed.length > 0) effects.push({ kind: 'wakes', moduleIds: woken, failedModuleIds: failed })
  return effects
}
