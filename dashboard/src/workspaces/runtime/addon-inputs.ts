import type { WebhookProtocol } from './webhook-protocols'
/**
 * Lanes → Add-ons: the inputs a declaration file names, beside the inputs its worker runs with, and the one
 * entry an admin puts in, moves or takes out (`POST /api/v1/lane-addons/declaration/edit`,
 * `Lane_addon_binding_edit`).
 *
 * The file is ahead of the worker from a save until the server applies it, and stays ahead when the server
 * refuses the connection. So the two are read separately and matched by the whole entry: an input the file moved
 * to another producer is one the file holds and another the worker still holds.
 *
 * The server edits the text. Nothing here knows TOML, and nothing here decides whether a connection is valid.
 */

import { apiMutate } from '../../core'
import { err, ok, type Result } from '../../lib/result'
import { expectRequiredStringField, expectWireRecord } from '../../lib/wire-decode'
import { decodeInput, decodeRecord, modulesOf, RECORD_KINDS, type Rack, type RackInput, type RackRecord, type RackRecordKind, type RackSourceKind, type RackVisibility } from './addon-rack'
import { isRecord } from '../../lib/type-guards'
import { conditionFields, type WebhookCondition } from './webhook-condition'
import type { TurnContext } from './webhook-turn-context'

export const DECLARATION_EDIT_PATH = '/api/v1/lane-addons/declaration/edit'

/** Where an input stands: in the file and the worker alike, in the file only, or in the worker only. */
export type InputStanding = 'applied' | 'file_only' | 'worker_only'

export interface InputRow {
  readonly standing: InputStanding
  readonly input: RackInput
  /** The fields the source form edits: null for a `lane_output`, which is joined, and for an entry it cannot hold. */
  readonly spec: NonLaneSourceSpec | null
  /** The whole entry as it was read. A change to an input the file holds names it, so it is not made to another. */
  readonly entry: string
}

/** One entry of `binding.sources` or `binding.records` as the server wrote it. */
type BindingEntry = Readonly<Record<string, unknown>>

/** One value with its object keys in order, so two entries with the same fields read the same. */
function canonical(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(canonical)
  if (!isRecord(value)) return value
  return Object.fromEntries(Object.keys(value).sort().map((key) => [key, canonical(value[key])]))
}

const entryOf = (raw: unknown): string => JSON.stringify(canonical(raw))

function sourcesOf(what: string, binding: unknown): Result<readonly BindingEntry[], string> {
  if (!isRecord(binding)) return err(`${what} binding is not an object`)
  return Array.isArray(binding.sources) && binding.sources.every(isRecord)
    ? ok(binding.sources)
    : err(`${what} binding.sources is not a list of objects`)
}

/**
 * The file's inputs in the file's order, then the inputs only the worker holds. `workerBinding` is null when no
 * worker record states a binding, and then every input of the file is the file's alone.
 */
export function inputRowsOf(fileBinding: unknown, workerBinding: unknown): Result<readonly InputRow[], string> {
  const fileSources = sourcesOf('the file\'s', fileBinding)
  if (!fileSources.ok) return fileSources
  const workerSources = workerBinding === null ? ok<readonly BindingEntry[]>([]) : sourcesOf('the worker\'s', workerBinding)
  if (!workerSources.ok) return workerSources
  const inFile = new Set(fileSources.value.map(entryOf))
  const inWorker = new Set(workerSources.value.map(entryOf))
  const rows: InputRow[] = []
  for (const raw of fileSources.value) {
    const input = decodeInput(raw)
    if (!input.ok) return input
    const entry = entryOf(raw)
    rows.push({ standing: inWorker.has(entry) ? 'applied' : 'file_only', input: input.value, spec: sourceSpecOf(input.value, raw), entry })
  }
  for (const raw of workerSources.value) {
    const entry = entryOf(raw)
    if (inFile.has(entry)) continue
    const input = decodeInput(raw)
    if (!input.ok) return input
    rows.push({ standing: 'worker_only', input: input.value, spec: sourceSpecOf(input.value, raw), entry })
  }
  return ok(rows)
}

/** The whole entry the file holds under this source id; null when it holds none, or the binding is not one to read. */
export function fileEntryOf(fileBinding: unknown, sourceId: string): string | null {
  const sources = sourcesOf('the file\'s', fileBinding)
  if (!sources.ok) return null
  const held = sources.value.find((raw) => raw.source_id === sourceId)
  return held === undefined ? null : entryOf(held)
}

export interface RecordRow {
  readonly standing: InputStanding
  readonly record: RackRecord
  /** The fields the record form edits; null for an entry it cannot hold. */
  readonly spec: RecordSpec | null
  /** The whole entry as it was read. A change names it so concurrent edits under the same id are refused. */
  readonly entry: string
}

function recordsOf(what: string, binding: unknown): Result<readonly BindingEntry[], string> {
  if (!isRecord(binding)) return err(`${what} binding is not an object`)
  // Mirrors `Lane_addon_records.grants_of_binding`: absent `records` key is no grant.
  if (binding.records === undefined) return ok([])
  return Array.isArray(binding.records) && binding.records.every(isRecord)
    ? ok(binding.records)
    : err(`${what} binding.records is not a list of objects`)
}

/**
 * The file's record grants in file order, then any grants only the worker still holds.
 * An omitted `binding.records` key is read as an empty list.
 */
export function recordRowsOf(fileBinding: unknown, workerBinding: unknown): Result<readonly RecordRow[], string> {
  const fileRecords = recordsOf('the file\'s', fileBinding)
  if (!fileRecords.ok) return fileRecords
  const workerRecords = workerBinding === null ? ok<readonly BindingEntry[]>([]) : recordsOf('the worker\'s', workerBinding)
  if (!workerRecords.ok) return workerRecords
  const inFile = new Set(fileRecords.value.map(entryOf))
  const inWorker = new Set(workerRecords.value.map(entryOf))
  const rows: RecordRow[] = []
  for (const raw of fileRecords.value) {
    const record = decodeRecord(raw)
    if (!record.ok) return record
    const entry = entryOf(raw)
    rows.push({ standing: inWorker.has(entry) ? 'applied' : 'file_only', record: record.value, spec: recordSpecOf(record.value.kind, raw), entry })
  }
  for (const raw of workerRecords.value) {
    const entry = entryOf(raw)
    if (inFile.has(entry)) continue
    const record = decodeRecord(raw)
    if (!record.ok) return record
    rows.push({ standing: 'worker_only', record: record.value, spec: recordSpecOf(record.value.kind, raw), entry })
  }
  return ok(rows)
}

/** The whole record grant entry the file holds under this source id; null when absent or unreadable. */
export function fileRecordEntryOf(fileBinding: unknown, sourceId: string): string | null {
  const records = recordsOf('the file\'s', fileBinding)
  if (!records.ok) return null
  const held = records.value.find((raw) => raw.source_id === sourceId)
  return held === undefined ? null : entryOf(held)
}

/** An output a module can be joined to. `outputId` null is the producer's whole completed output. */
export interface InputCandidate {
  readonly installationId: string
  readonly outputId: string | null
  /** Read visibility of the live producer worker, used for pre-save narrowing notices. */
  readonly producerVisibility?: RackVisibility
}

/**
 * What a module of `runId` can be joined to: every other installation of that run whose worker runs, as the rack's
 * lamp says, and whose record this dashboard can read. Its whole output comes first, then each named port. The
 * server joins outputs only inside one run. `installationId` is the module's own, which is never offered to itself.
 */
export function inputCandidatesOf(installationId: string | null, runId: string, rack: Rack): readonly InputCandidate[] {
  const offered = new Map<string, InputCandidate>()
  for (const module of modulesOf(rack)) {
    const producer = module.installationId
    if (producer === null || producer === installationId || module.runId !== runId) continue
    if (!module.live || module.lamp !== 'on' || module.wiring === null || !module.wiring.ok) continue
    const producerVisibility = module.wiring.value.visibility
    for (const outputId of [null, ...module.wiring.value.outputs]) {
      const candidate: InputCandidate = {
        installationId: producer,
        outputId,
        ...(producerVisibility === null ? {} : { producerVisibility }),
      }
      // Two records under one installation id offer the same outputs once.
      if (!offered.has(candidateKey(candidate))) offered.set(candidateKey(candidate), candidate)
    }
  }
  return [...offered.values()]
}

/**
 * Pre-save warning when wiring `candidate` narrows the consumer's read visibility, mirroring
 * `Lane_addon_binding_visibility.binding_visibility` `merge` (`lane_addon_runtime.ml:3613-3616`) and
 * `declared_authority` (`L3848-3864`). Returns `null` when visibility is unknown or unchanged.
 */
export function visibilityNarrowingNotice(
  consumerVisibility: RackVisibility | null,
  candidate: InputCandidate | null,
): string | null {
  const producer = candidate?.producerVisibility
  if (consumerVisibility === null || producer === undefined) return null
  switch (consumerVisibility.kind) {
    case 'operator':
      return null
    case 'shared':
      switch (producer.kind) {
        case 'shared':
          return null
        case 'operator':
          return '이 출력을 이으면 읽기 범위가 shared에서 operator로 좁아져 Keeper·일반 구성원에게 행과 도구가 숨겨지며, 선언에 operator_authority = true가 필요합니다.'
        case 'keeper':
          return `이 출력을 이으면 읽기 범위가 shared에서 Keeper ${producer.keeper} 전용으로 좁아지며, 선언에 operator_authority = true가 필요합니다.`
      }
    case 'keeper':
      switch (producer.kind) {
        case 'shared':
          return null
        case 'operator':
          return `이 출력을 이으면 읽기 범위가 Keeper ${consumerVisibility.keeper} 전용에서 operator로 좁아져 Keeper·일반 구성원에게 행과 도구가 숨겨지며, 선언에 operator_authority = true가 필요합니다.`
        case 'keeper':
          if (producer.keeper === consumerVisibility.keeper) return null
          return `이 출력을 이으면 다른 Keeper(${producer.keeper})의 출력을 함께 읽어 읽기 범위가 Keeper ${consumerVisibility.keeper} 전용에서 operator로 좁아지며, 선언에 operator_authority = true가 필요합니다.`
      }
  }
}

export const candidateKey = (candidate: InputCandidate): string => JSON.stringify([candidate.installationId, candidate.outputId])
export const candidateLabel = (candidate: InputCandidate): string =>
  candidate.outputId === null ? `${candidate.installationId} · 출력 전체` : `${candidate.installationId} / ${candidate.outputId}`

export type NonLaneSourceKind = Exclude<RackSourceKind, 'lane_output'>

export function snapshotPathProblem(path: string): string | null {
  if (path.trim() === '') return '스냅샷 파일 경로를 적어 주세요.'
  if (!path.trim().startsWith('/')) return 'snapshot_file 경로는 / 로 시작하는 절대 경로여야 합니다.'
  return null
}

/** Flat scalar non-`lane_output` source kinds accepted by `Lane_addon_sources.parse` and `Lane_addon_binding_edit`. */
export const NON_LANE_SOURCE_KINDS: readonly NonLaneSourceKind[] = [
  'snapshot_file',
  'msx_capture',
  'dos_capture',
  'browser_document',
]

const KIND_DEFAULT_BASE: Readonly<Record<NonLaneSourceKind, string>> = {
  snapshot_file: 'snapshot',
  msx_capture: 'msx',
  dos_capture: 'dos',
  browser_document: 'browser',
}

function uniqueSourceId(base: string, taken: readonly string[]): string {
  if (!taken.includes(base)) return base
  let suffix = 2
  while (taken.includes(`${base}-${suffix}`)) suffix += 1
  return `${base}-${suffix}`
}

/** A source id for a new wire to the candidate that no input of the file has. The admin may type another. */
export function suggestedSourceId(candidate: InputCandidate, taken: readonly string[]): string {
  const base = candidate.outputId === null ? candidate.installationId : `${candidate.installationId}-${candidate.outputId}`
  return uniqueSourceId(base, taken)
}

/** A source id for a new non-`lane_output` source that no input of the file has. */
export function suggestedSourceIdForKind(kind: NonLaneSourceKind, taken: readonly string[]): string {
  return uniqueSourceId(KIND_DEFAULT_BASE[kind], taken)
}

/** Strict nonnegative integer parser for wire fields such as `browser_document.tab_id`. */
export function parseNonNegativeInt(raw: string): number | null {
  const trimmed = raw.trim()
  if (!/^\d+$/.test(trimmed)) return null
  const value = Number(trimmed)
  return Number.isSafeInteger(value) && value >= 0 ? value : null
}

/** Flat scalar source fields matching `Lane_addon_sources.parse_source`. */
export type SourceSpec =
  | { readonly kind: 'lane_output'; readonly to: InputCandidate }
  | { readonly kind: 'snapshot_file'; readonly path: string }
  | { readonly kind: 'msx_capture' }
  | { readonly kind: 'dos_capture' }
  | {
      readonly kind: 'browser_document'
      readonly installationId: string
      readonly lane: 'live'
      readonly clientId: string
      readonly tabId: number
      readonly targetId: string
      readonly environment: string
      readonly requestId: string
    }

type NonLaneSourceSpec = Exclude<SourceSpec, { readonly kind: 'lane_output' }>

function sourceSpecOf(input: RackInput, raw: BindingEntry): NonLaneSourceSpec | null {
  switch (input.kind) {
    case 'lane_output':
      return null
    case 'snapshot_file':
      return typeof raw.path === 'string' ? { kind: 'snapshot_file', path: raw.path } : null
    case 'msx_capture':
    case 'dos_capture':
      return { kind: input.kind }
    case 'browser_document': {
      if (
        raw.lane !== 'live'
        || typeof raw.client_id !== 'string'
        || typeof raw.tab_id !== 'number'
        || !Number.isSafeInteger(raw.tab_id)
        || raw.tab_id < 0
        || typeof raw.target_id !== 'string'
        || typeof raw.environment !== 'string'
        || typeof raw.request_id !== 'string'
      ) {
        return null
      }
      return {
        kind: 'browser_document',
        installationId: input.installationId,
        lane: 'live',
        clientId: raw.client_id,
        tabId: raw.tab_id,
        targetId: raw.target_id,
        environment: raw.environment,
        requestId: raw.request_id,
      }
    }
  }
}

/** Mirrors `Board_core_classify.visibility_of_string`. */
export const BOARD_VISIBILITIES = ['public', 'unlisted', 'internal', 'direct'] as const
export const ARTIFACT_VISIBILITIES = ['shared', 'private'] as const
export type ArtifactVisibility = (typeof ARTIFACT_VISIBILITIES)[number]
export type BoardVisibility = (typeof BOARD_VISIBILITIES)[number]
export { RECORD_KINDS }

const RECORD_KIND_DEFAULT_BASE: Readonly<Record<RackRecordKind, string>> = {
  board: 'board',
  repository: 'repo',
  wiki: 'wiki',
  github_pulls: 'pulls',
  artifacts: 'artifacts',
  tasks: 'tasks',
  goals: 'goals',
  world_memory: 'world_memory',
}

/** A source id for a new `[[binding.records]]` grant that no grant of the file has. */
export function suggestedRecordIdForKind(kind: RackRecordKind, taken: readonly string[]): string {
  return uniqueSourceId(RECORD_KIND_DEFAULT_BASE[kind], taken)
}

/** Mirrors `Lane_addon_records.valid_path`: relative to repository root, no `.` or `..` segments. */
export function isValidRecordPath(path: string): boolean {
  if (path === '' || path.startsWith('/')) return false
  return path.split('/').filter((segment) => segment !== '').every((segment) => segment !== '.' && segment !== '..')
}

/**
 * Parse repository paths, one on each line, into a non-empty unique relative path list. A comma belongs to the path:
 * the server takes a path that holds one.
 */
export function parseRecordPaths(raw: string): Result<readonly string[], string> {
  const paths = raw.split(/[\r\n]+/).map((part) => part.trim()).filter((part) => part !== '')
  if (paths.length === 0) return err('저장소 경로를 하나 이상 적어 주세요.')
  if (new Set(paths).size !== paths.length) return err('같은 경로를 두 번 적을 수 없습니다.')
  const invalid = paths.find((path) => !isValidRecordPath(path))
  if (invalid !== undefined) return err(`저장소 안의 상대 경로만 적을 수 있습니다: ${invalid}`)
  return ok(paths)
}

/** Editable `[[binding.records]]` grant fields matching `Lane_addon_records.grant_of_json`. */
export type RecordSpec =
  | { readonly kind: 'board'; readonly visibilities: readonly BoardVisibility[] }
  | { readonly kind: 'repository'; readonly repositoryId: string; readonly paths: readonly string[] }
  | { readonly kind: 'artifacts'; readonly visibilities: readonly ArtifactVisibility[] }
  | { readonly kind: 'wiki' | 'tasks' | 'goals' | 'world_memory' }
  | { readonly kind: 'github_pulls'; readonly repositoryId: string }

function hasOnlyKeys(record: Readonly<Record<string, unknown>>, allowed: readonly string[]): boolean {
  return Object.keys(record).every((key) => allowed.includes(key))
}

function isTrimmedNonBlank(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== '' && value.trim() === value
}

function recordSpecOf(kind: RackRecordKind, raw: BindingEntry): RecordSpec | null {
  switch (kind) {
    case 'board': {
      if (!hasOnlyKeys(raw, ['source_id', 'kind', 'visibilities'])) return null
      if (!Array.isArray(raw.visibilities) || raw.visibilities.length === 0) return null
      const visibilities: BoardVisibility[] = []
      for (const item of raw.visibilities) {
        if (typeof item !== 'string' || !(BOARD_VISIBILITIES as readonly string[]).includes(item)) return null
        visibilities.push(item as BoardVisibility)
      }
      if (new Set(visibilities).size !== visibilities.length) return null
      return { kind: 'board', visibilities }
    }
    case 'repository': {
      if (!hasOnlyKeys(raw, ['source_id', 'kind', 'repository_id', 'paths'])) return null
      if (!isTrimmedNonBlank(raw.repository_id)) return null
      if (!Array.isArray(raw.paths) || !raw.paths.every((item) => typeof item === 'string')) return null
      // The form holds one path on each line, without the blanks around it. A path it would give back as another
      // one, or as two, is changed in the file.
      const paths = parseRecordPaths(raw.paths.join('\n'))
      if (!paths.ok || JSON.stringify(paths.value) !== JSON.stringify(raw.paths)) return null
      return { kind: 'repository', repositoryId: raw.repository_id, paths: paths.value }
    }
    case 'artifacts': {
      if (!hasOnlyKeys(raw, ['source_id', 'kind', 'visibilities'])) return null
      const scopes: unknown = raw.visibilities
      if (!Array.isArray(scopes) || scopes.length === 0 || new Set(scopes).size !== scopes.length) return null
      if (!scopes.every((item): item is ArtifactVisibility => item === 'shared' || item === 'private')) return null
      return { kind: 'artifacts', visibilities: scopes }
    }
    case 'tasks':
    case 'goals':
    case 'world_memory':
    case 'wiki':
      return hasOnlyKeys(raw, ['source_id', 'kind']) ? { kind } : null
    case 'github_pulls':
      if (!hasOnlyKeys(raw, ['source_id', 'kind', 'repository_id'])) return null
      return isTrimmedNonBlank(raw.repository_id) ? { kind: 'github_pulls', repositoryId: raw.repository_id } : null
  }
}

export type InputChange =
  /** A new input; the server refuses an id the file holds. */
  | { readonly kind: 'add_source'; readonly sourceId: string; readonly source: SourceSpec }
  /**
   * The input with this id reads `source` from now on. `shown` is the entry the admin was looking at: the
   * request names only the id, so the change is made only while the file still holds that very entry.
   */
  | { readonly kind: 'replace_source'; readonly sourceId: string; readonly source: SourceSpec; readonly shown: string }
  | { readonly kind: 'remove_source'; readonly sourceId: string; readonly shown: string }
  /** A new `[[binding.records]]` grant; keyed by `source_id`. */
  | { readonly kind: 'add_record'; readonly sourceId: string; readonly record: RecordSpec }
  | { readonly kind: 'replace_record'; readonly sourceId: string; readonly record: RecordSpec; readonly shown: string }
  | { readonly kind: 'remove_record'; readonly sourceId: string; readonly shown: string }

export type { WebhookProtocol } from './webhook-protocols'

/** Mirrors `Lane_webhook_config.identity`. */
export type WebhookIdentity =
  | { readonly kind: 'installation' }
  | { readonly kind: 'keeper'; readonly keeper: string }

export type { WebhookCondition } from './webhook-condition'

/** Installed by the station and preserved when editing the same input. */
export type WebhookFork = { readonly kind: 'radio_panel'; readonly guest: string }

/** Editable `[[webhooks]]` connection fields matching `Lane_webhook_config.parse`. */
export type WebhookSpec =
  | {
      readonly direction: 'inbound'
      readonly outputId: string
      readonly identity: WebhookIdentity
      readonly protocol: WebhookProtocol
      readonly secretName: string
      readonly timestampToleranceSeconds?: number
      /** Omitted when every delivery passes. */
      readonly deliverWhen?: WebhookCondition
      /** JSON Pointers, as `Lane_webhook_event_key` reads them. Absent when each delivery without an ID is a new event. */
      readonly eventKey?: readonly string[]
      readonly turnContext?: TurnContext
      readonly fork?: WebhookFork
    }
  | {
      readonly direction: 'outbound'
      readonly actionId: string
      readonly destination: string
      readonly identity: WebhookIdentity
      readonly protocol: WebhookProtocol
      readonly secretName: string
    }

export type WebhookChange =
  | { readonly kind: 'add_webhook'; readonly webhookId: string; readonly webhook: WebhookSpec }
  | { readonly kind: 'replace_webhook'; readonly webhookId: string; readonly webhook: WebhookSpec }
  | { readonly kind: 'remove_webhook'; readonly webhookId: string }

/** Root-table key edits handled by `Lane_addon_binding_edit` without requiring `[binding]` array forms. */
export type RootFieldChange =
  | { readonly kind: 'set_enabled'; readonly enabled: boolean }
  | { readonly kind: 'set_run_id'; readonly runId: string }
  | { readonly kind: 'set_operator_authority'; readonly operatorAuthority: boolean }

export type BindingStringChange = { readonly kind: 'set_binding_string'; readonly key: string; readonly value: string }
export type DeclarationEditChange = InputChange | WebhookChange | RootFieldChange | BindingStringChange

export const isRecordChange = (change: InputChange): boolean =>
  change.kind === 'add_record' || change.kind === 'replace_record' || change.kind === 'remove_record'

export const isLaneOutputChange = (change: InputChange): boolean =>
  (change.kind === 'add_source' || change.kind === 'replace_source') && change.source.kind === 'lane_output'

/** Wire fields of a `[[binding.records]]` entry, as `Lane_addon_records` and `Lane_addon_binding_edit` read them. */
export function recordFields(spec: RecordSpec): Record<string, string | string[]> {
  switch (spec.kind) {
    case 'board':
    case 'artifacts':
      return { kind: spec.kind, visibilities: [...spec.visibilities] }
    case 'repository':
      return { kind: 'repository', repository_id: spec.repositoryId, paths: [...spec.paths] }
    case 'tasks':
    case 'goals':
    case 'world_memory':
    case 'wiki':
      return { kind: spec.kind }
    case 'github_pulls':
      return { kind: 'github_pulls', repository_id: spec.repositoryId }
  }
}

/** Wire fields of a `[[binding.sources]]` entry, as `Lane_addon_sources` and `Lane_addon_binding_edit` read them. */
function sourceFields(spec: SourceSpec): Record<string, string | number> {
  switch (spec.kind) {
    case 'lane_output':
      return {
        kind: 'lane_output',
        installation_id: spec.to.installationId,
        ...(spec.to.outputId === null ? {} : { output_id: spec.to.outputId }),
        selection: 'latest_completed',
      }
    case 'snapshot_file':
      return { kind: 'snapshot_file', path: spec.path }
    case 'msx_capture':
      return { kind: 'msx_capture' }
    case 'dos_capture':
      return { kind: 'dos_capture' }
    case 'browser_document':
      return {
        kind: 'browser_document',
        installation_id: spec.installationId,
        lane: spec.lane,
        client_id: spec.clientId,
        tab_id: spec.tabId,
        target_id: spec.targetId,
        environment: spec.environment,
        request_id: spec.requestId,
      }
  }
}

/** Wire fields of a `[[webhooks]]` entry, as `Lane_webhook_config` and `Lane_addon_binding_edit` read them. */
function webhookFields(spec: WebhookSpec): Record<string, unknown> {
  const identity = spec.identity.kind === 'installation'
    ? { kind: 'installation' }
    : { kind: 'keeper', keeper: spec.identity.keeper }
  if (spec.direction === 'inbound') {
    const acceptsTolerance =
      spec.protocol === 'standard_v1'
      || spec.protocol === 'stripe_v1'
      || spec.protocol === 'slack_v1'
      || spec.protocol === 'linear_v1'
    return {
      identity,
      direction: 'inbound',
      output_id: spec.outputId,
      protocol: spec.protocol,
      secret_name: spec.secretName,
      ...(acceptsTolerance && spec.timestampToleranceSeconds !== undefined
        ? { timestamp_tolerance_seconds: spec.timestampToleranceSeconds }
        : {}),
      ...(spec.deliverWhen !== undefined ? { deliver_when: conditionFields(spec.deliverWhen) } : {}),
      ...(spec.eventKey !== undefined ? { event_key: [...spec.eventKey] } : {}),
      ...(spec.turnContext !== undefined ? { turn_context: spec.turnContext } : {}),
      ...(spec.fork !== undefined ? { fork: spec.fork } : {}),
    }
  }
  return {
    identity,
    direction: 'outbound',
    action_id: spec.actionId,
    destination: spec.destination,
    protocol: spec.protocol,
    secret_name: spec.secretName,
  }
}

export function changeBody(change: DeclarationEditChange): Record<string, unknown> {
  if (change.kind === 'set_binding_string') {
    return { kind: change.kind, key: change.key, value: change.value }
  }
  if (change.kind === 'set_enabled') {
    return { kind: 'set_enabled', enabled: change.enabled }
  }
  if (change.kind === 'set_run_id') {
    return { kind: 'set_run_id', run_id: change.runId }
  }
  if (change.kind === 'set_operator_authority') {
    return { kind: 'set_operator_authority', operator_authority: change.operatorAuthority }
  }
  if (change.kind === 'remove_webhook') {
    return { kind: 'remove_webhook', webhook_id: change.webhookId }
  }
  if (change.kind === 'add_webhook' || change.kind === 'replace_webhook') {
    return { kind: change.kind, webhook_id: change.webhookId, fields: webhookFields(change.webhook) }
  }
  if (change.kind === 'remove_source' || change.kind === 'remove_record') {
    return { kind: change.kind, source_id: change.sourceId }
  }
  if (change.kind === 'add_record' || change.kind === 'replace_record') {
    return { kind: change.kind, source_id: change.sourceId, fields: recordFields(change.record) }
  }
  return { kind: change.kind, source_id: change.sourceId, fields: sourceFields(change.source) }
}

/** Why the server did not answer an edited text. */
export interface EditRefusal {
  /** The server does not edit this text line by line: the file is one to edit by hand. */
  readonly uneditableForm: boolean
  readonly message: string
  /** The request was dropped because the session moved on; nothing is to be shown. */
  readonly stale: boolean
}

/** The declaration text with the change applied. The server reads no file for this and writes none. */
export async function requestEditedText(sourceText: string, change: DeclarationEditChange): Promise<Result<string, EditRefusal>> {
  const res = await apiMutate<string>('POST', DECLARATION_EDIT_PATH, { source_text: sourceText, change: changeBody(change) }, {
    decode: (raw) => expectRequiredStringField(expectWireRecord(raw, `POST ${DECLARATION_EDIT_PATH}`), 'source_text', `POST ${DECLARATION_EDIT_PATH}`),
  })
  if (res.ok) return ok(res.value)
  return err({
    uneditableForm: res.error.code === 'uneditable_form',
    message: res.error.message,
    stale: res.error.kind === 'aborted' || res.error.kind === 'epoch_stale',
  })
}
