import { apiGetV2, apiMutateV2, type ApiError } from '../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import type { Result } from '../lib/result'
import { isRecord, isStringArray } from '../lib/type-guards'
import { parseWireDecimal } from '../lib/wire-decimal'

/** When a saved field takes effect, in the order a page lists them. */
export const CONFIG_RELOAD_SCOPES = ['hot_reload', 'next_turn', 'restart_required'] as const
export type ConfigReloadScope = (typeof CONFIG_RELOAD_SCOPES)[number]

/** Where a field's value comes from, as the server names it
 *  (`provenance_to_string`, server_dashboard_http_candle_config.ml). */
const WIRE_PROVENANCES = ['default', 'global', 'project', 'keeper', 'env_override'] as const

/** A wire provenance, or `unknown` when the field carries none or one this
 *  dashboard does not know. Unknown is never read as `default`. */
export type ConfigProvenance = (typeof WIRE_PROVENANCES)[number] | 'unknown'

function decodeProvenance(raw: unknown): ConfigProvenance {
  return WIRE_PROVENANCES.find((provenance) => provenance === raw) ?? 'unknown'
}

/** Whether the target's own file writes a field, and for the workspace
 *  runtime.toml whether the written value is the one this build ships
 *  (`value_state_to_string`, config_schema_projection.ml). */
const WIRE_VALUE_STATES = ['optional_unset', 'inherited', 'written_as_shipped', 'written_unlike_shipped', 'written_unshipped'] as const

export type ConfigValueState = (typeof WIRE_VALUE_STATES)[number]

/** A value written unlike this build always comes with what the build
 *  ships there: the summary shows it as the value before. */
function decodeShippedValue(fullKey: string, state: ConfigValueState, raw: unknown): unknown {
  const shipped = raw ?? null
  if (state === 'written_unlike_shipped' && shipped === null) {
    throw new Error(`Configuration field ${fullKey} is written unlike the shipped file but carries no shipped_value`)
  }
  return shipped
}

function decodeValueState(fullKey: string, raw: unknown): ConfigValueState {
  const state = WIRE_VALUE_STATES.find((known) => known === raw)
  if (state === undefined) {
    throw new Error(`Configuration field ${fullKey} has unknown value_state ${JSON.stringify(raw)}`)
  }
  return state
}

/** Which side decides a field both an environment variable and the file can
 *  set: `env_over_file` keeps the variable's value while it is set,
 *  `file_over_env` lets a key the file writes win. */
const WIRE_ENV_PRECEDENCES = ['env_over_file', 'file_over_env'] as const
export type ConfigEnvPrecedence = (typeof WIRE_ENV_PRECEDENCES)[number]

export interface ConfigEnvBinding {
  readonly name: string
  readonly precedence: ConfigEnvPrecedence
}

/** A field names its variable together with which side wins, or neither. */
function decodeEnvBinding(fullKey: string, name: unknown, precedence: unknown): ConfigEnvBinding | null {
  if (name === undefined && precedence === undefined) return null
  const known = WIRE_ENV_PRECEDENCES.find((value) => value === precedence)
  if (typeof name !== 'string' || !name || known === undefined) {
    throw new Error(`Configuration field ${fullKey} has env ${JSON.stringify(name)} with precedence ${JSON.stringify(precedence)}`)
  }
  return { name, precedence: known }
}

/** What a runtime field belongs to, as the server's `entity` object names it. */
const WIRE_ENTITY_KINDS = ['provider', 'exact_lane', 'addon_lane', 'ssh_pool', 'section'] as const
export interface ConfigEntity {
  readonly kind: (typeof WIRE_ENTITY_KINDS)[number]
  readonly id: string
}

/** A runtime field's entity and the entity's title. Fields from Keeper
 *  files and explicit connector fields have none. */
export interface ConfigEntityMeta {
  readonly entity: ConfigEntity
  readonly title: string
}

function decodeEntity(fullKey: string, raw: unknown): ConfigEntity {
  if (isRecord(raw)) {
    const kind = WIRE_ENTITY_KINDS.find((value) => value === raw.kind)
    if (kind !== undefined && typeof raw.id === 'string' && raw.id) return { kind, id: raw.id }
  }
  throw new Error(`Configuration field ${fullKey} has unknown entity ${JSON.stringify(raw)}`)
}

/** A field names its entity together with the entity's title, or neither. */
function decodeEntityMeta(fullKey: string, entity: unknown, title: unknown): ConfigEntityMeta | null {
  if (entity === undefined && title === undefined) return null
  if (typeof title !== 'string' || !title) {
    throw new Error(`Configuration field ${fullKey} names an entity without a title`)
  }
  return { entity: decodeEntity(fullKey, entity), title }
}

/**
 * What a settings field holds, as the server's `type` names it. A screen picks
 * the editor from this alone. `string` is one line; `text` keeps line breaks,
 * so it opens in a `<textarea>` (an `<input>` drops them). `runtime_target`
 * is one of the listed runtime or lane ids, whose standing a screen may show.
 */
/** What a number measures, as the server's `unit` names it. A number the
 *  file holds under a key no schema row declares has none. */
const WIRE_NUMBER_UNITS = [
  'count', 'tokens', 'pixels', 'bytes', 'kibibytes', 'seconds', 'seconds_between',
  'days', 'per_second', 'multiple', 'percent', 'plain',
] as const
export type ConfigNumberUnit = (typeof WIRE_NUMBER_UNITS)[number]

/** The bounds the server checks a number against. `min` is exclusive when
 *  `min_exclusive` says so and `max` when `max_exclusive` does; either side
 *  may be open. */
export interface ConfigNumberRange {
  readonly min: number | null
  readonly min_exclusive: boolean
  readonly max: number | null
  readonly max_exclusive: boolean
}

export type ConfigFieldKind =
  | { readonly type: 'boolean' }
  | { readonly type: 'integer'; readonly unit: ConfigNumberUnit | null; readonly range: ConfigNumberRange }
  | { readonly type: 'float'; readonly unit: ConfigNumberUnit | null; readonly range: ConfigNumberRange }
  | { readonly type: 'string' }
  | { readonly type: 'text' }
  | { readonly type: 'enum'; readonly values: readonly [string, ...string[]] }
  | { readonly type: 'runtime_target'; readonly values: readonly [string, ...string[]] }
  | { readonly type: 'string_list' }
  | { readonly type: 'structured' }
  | { readonly type: 'secret' }

export const KEEPER_NETWORK_FIELD = 'keeper.network_mode'

export interface ConfigFieldSpec {
  readonly table: string
  readonly key: string
  readonly full_key: string
  readonly env: ConfigEnvBinding | null
  readonly kind: ConfigFieldKind
  /** Only keeper.network_mode names the runtimes that can start an authenticated proxy. */
  readonly policy_backends?: readonly string[]
  /** SSH endpoints that launch a private offline Firecracker guest. */
  readonly workspace_pools?: readonly string[]
  readonly current_value: unknown
  readonly default_value: unknown
  readonly provenance: ConfigProvenance
  readonly value_state: ConfigValueState
  /** What this build's config/runtime.toml holds at the key, shown as
   *  `current_value` is; `null` where it ships none and for a Keeper or
   *  group field. `value_state` compares the written value with it. */
  readonly shipped_value: unknown
  readonly reload_scope: ConfigReloadScope
  readonly secret: boolean
  readonly writable: boolean
  readonly description: string
  readonly label?: string
  /** Why the setting does nothing as it stands, though the file holds no wrong value. For the order of a Keeper, why nobody knows it. */
  readonly problem?: string
  readonly entity: ConfigEntityMeta | null
}

export interface ConfigCategorySpec {
  readonly id: string
  readonly title: string
  readonly field_count: number
  readonly fields: readonly ConfigFieldSpec[]
}

export interface ConfigSchemaData {
  readonly target: string
  readonly keeper?: string | null
  readonly file_exists: boolean
  readonly file_sha256: string
  readonly categories: readonly ConfigCategorySpec[]
}

export interface ConfigPatchChange {
  readonly op: 'set' | 'set_string' | 'set_int' | 'set_float' | 'set_bool' | 'set_string_array' | 'remove'
  readonly table: string
  readonly key: string
  readonly full_key?: string
  readonly value?: unknown
}

/** The items of a list field that text holds. A blank item and the space around one are left out. */
export function listItemsIn(text: string, delimiter: '\n' | ','): string[] {
  return text.split(delimiter).map((item) => item.trim()).filter(Boolean)
}

/**
 * Shared typed `ConfigPatchChange` builder (SSOT across Settings, Keeper Config, and Create Keeper).
 * Returns null when a numeric or Boolean input cannot be encoded for the field.
 */
export function patchOpForField(
  field: Pick<ConfigFieldSpec, 'table' | 'key' | 'full_key' | 'kind'>,
  nextValue: unknown,
  remove = false,
  arrayDelimiter: '\n' | ',' = '\n',
): ConfigPatchChange | null {
  if (remove) {
    return { op: 'remove', table: field.table, key: field.key, full_key: field.full_key }
  }
  const kind = field.kind
  switch (kind.type) {
    case 'boolean': {
      const input = typeof nextValue === 'string' ? nextValue.trim().toLowerCase() : nextValue
      if (input !== true && input !== false && input !== 'true' && input !== 'false') return null
      const value = input === true || input === 'true'
      return { op: 'set_bool', table: field.table, key: field.key, full_key: field.full_key, value }
    }
    case 'integer': {
      if (typeof nextValue !== 'number' && typeof nextValue !== 'string') return null
      const parsed = parseWireDecimal(String(nextValue).trim())
      if (!parsed.ok) return null
      const n = parsed.value
      return Number.isSafeInteger(n) ? { op: 'set_int', table: field.table, key: field.key, full_key: field.full_key, value: n } : null
    }
    case 'float': {
      const n = typeof nextValue === 'number' ? nextValue
        : typeof nextValue === 'string' && nextValue.trim() ? Number(nextValue) : NaN
      return Number.isFinite(n) ? { op: 'set_float', table: field.table, key: field.key, full_key: field.full_key, value: n } : null
    }
    case 'string_list': {
      const arr = Array.isArray(nextValue)
        ? nextValue.map((x) => String(x))
        : listItemsIn(String(nextValue), arrayDelimiter)
      return { op: 'set_string_array', table: field.table, key: field.key, full_key: field.full_key, value: arr }
    }
    case 'string':
    case 'text':
    case 'enum':
    case 'runtime_target':
    case 'secret':
      return { op: 'set_string', table: field.table, key: field.key, full_key: field.full_key, value: String(nextValue ?? '') }
    case 'structured':
      // A table or an array of tables is edited in the file itself; the
      // server reports these fields as not writable.
      return null
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

/** The text a field's current value opens in as, the same text the operator
 * edits. An array opens as its items joined by a comma, which is also how
 * `patchOpForField` splits a list field back into items. */
export function serializeConfigValue(val: unknown): string {
  if (val === null || val === undefined) return ''
  if (Array.isArray(val)) return val.join(', ')
  return String(val)
}

export interface ConfigPatchResult {
  readonly applied: boolean
  readonly dry_run: boolean
  readonly target: string
  readonly changed: boolean
  readonly before_sha256: string
  readonly new_sha256: string
  readonly snapshot_id: string | null
  readonly snapshot_path?: string
  readonly reload_scope: ConfigReloadScope
  readonly unified_diff: string
  readonly diff_hunks: readonly unknown[]
  readonly validation_warnings: readonly string[]
}

function isReloadScope(value: unknown): value is ConfigReloadScope {
  return CONFIG_RELOAD_SCOPES.some((scope) => scope === value)
}

/**
 * Reads the field kind the server names. An unknown name fails the whole
 * schema, as the TUI does: a field opened in the wrong editor can change the
 * value on save.
 */
function decodeNumberUnit(fullKey: string, raw: unknown): ConfigNumberUnit | null {
  if (raw === undefined) return null
  const known = WIRE_NUMBER_UNITS.find((unit) => unit === raw)
  if (known === undefined) throw new Error(`Configuration field ${fullKey} has unknown unit ${JSON.stringify(raw)}`)
  return known
}

function decodeBound(fullKey: string, range: Readonly<Record<string, unknown>>, name: string): number | null {
  const raw = range[name]
  if (raw === null) return null
  if (typeof raw === 'number' && Number.isFinite(raw)) return raw
  throw new Error(`Configuration field ${fullKey} has range ${name} ${JSON.stringify(raw)}`)
}

/** The server sends every bound, open ones as null, under a range of the
 *  field's own kind. A missing range or bound fails the schema: read as open,
 *  it would let the editor offer values the server refuses. */
function decodeNumberRange(fullKey: string, type: 'integer' | 'float', raw: unknown): ConfigNumberRange {
  if (!isRecord(raw) || raw.kind !== type) {
    throw new Error(`Configuration field ${fullKey} is ${type} without a ${type} range`)
  }
  const min = decodeBound(fullKey, raw, 'min_inclusive')
  const max = decodeBound(fullKey, raw, 'max_inclusive')
  switch (type) {
    case 'integer':
      return { min, min_exclusive: false, max, max_exclusive: false }
    case 'float': {
      const lower = oneSide(fullKey, 'minimum', min, decodeBound(fullKey, raw, 'min_exclusive'))
      const upper = oneSide(fullKey, 'maximum', max, decodeBound(fullKey, raw, 'max_exclusive'))
      return { min: lower.bound, min_exclusive: lower.exclusive, max: upper.bound, max_exclusive: upper.exclusive }
    }
  }
}

/** One side of a float range, sent as an inclusive and an exclusive bound
 *  of which at most one is set. */
function oneSide(
  fullKey: string, side: 'minimum' | 'maximum', inclusive: number | null, exclusive: number | null,
): { readonly bound: number | null; readonly exclusive: boolean } {
  if (exclusive === null) return { bound: inclusive, exclusive: false }
  if (inclusive !== null) throw new Error(`Configuration field ${fullKey} has both an inclusive and an exclusive ${side}`)
  return { bound: exclusive, exclusive: true }
}

function decodeFieldKind(fullKey: string, type: string, enumValues: unknown, unit: unknown, range: unknown): ConfigFieldKind {
  switch (type) {
    case 'integer':
    case 'float':
      return { type, unit: decodeNumberUnit(fullKey, unit), range: decodeNumberRange(fullKey, type, range) }
    case 'boolean':
    case 'string':
    case 'text':
    case 'string_list':
    case 'structured':
    case 'secret':
      return { type }
    case 'enum':
    case 'runtime_target': {
      if (!isStringArray(enumValues)) throw new Error(`Configuration field ${fullKey} is an enum without enum_values`)
      const [first, ...rest] = enumValues
      if (first === undefined) throw new Error(`Configuration field ${fullKey} is an enum with no values`)
      return { type, values: [first, ...rest] }
    }
    default:
      throw new Error(`Configuration field ${fullKey} has unknown type ${JSON.stringify(type)}`)
  }
}

function decodePolicyBackends(fullKey: string, value: unknown): readonly string[] | undefined {
  if (fullKey !== KEEPER_NETWORK_FIELD) return undefined
  if (!isStringArray(value)) throw new Error(`Configuration field ${fullKey} needs policy_backends`)
  return value
}

function decodeFields(raw: unknown): ConfigFieldSpec[] {
  if (!Array.isArray(raw)) return []
  const fields: ConfigFieldSpec[] = []
  for (const field of raw) {
    if (!isRecord(field) || typeof field.table !== 'string'
        || typeof field.key !== 'string' || !field.key
        || typeof field.full_key !== 'string' || !field.full_key
        || typeof field.type !== 'string' || !field.type
        || !isReloadScope(field.reload_scope)) continue
    const valueState = decodeValueState(field.full_key, field.value_state)
    const pools = field.full_key === 'keeper.remote_endpoint' ? field.workspace_pools : undefined
    if (pools !== undefined && !isStringArray(pools)) throw new Error('Invalid workspace_pools for keeper.remote_endpoint')
    fields.push({
      table: field.table,
      key: field.key,
      full_key: field.full_key,
      env: decodeEnvBinding(field.full_key, field.env, field.env_precedence),
      kind: decodeFieldKind(field.full_key, field.type, field.enum_values, field.unit, field.range),
      policy_backends: decodePolicyBackends(field.full_key, field.policy_backends),
      workspace_pools: pools,
      current_value: field.current_value,
      default_value: field.default_value,
      provenance: decodeProvenance(field.provenance),
      value_state: valueState,
      shipped_value: decodeShippedValue(field.full_key, valueState, field.shipped_value),
      reload_scope: field.reload_scope,
      secret: field.secret !== false,
      writable: field.writable === true,
      description: typeof field.description === 'string' ? field.description : '',
      label: typeof field.label === 'string' ? field.label : undefined,
      problem: typeof field.problem === 'string' ? field.problem : undefined,
      entity: decodeEntityMeta(field.full_key, field.entity, field.entity_title),
    })
  }
  return fields
}

function decodeConfigSchema(raw: unknown): ConfigSchemaData {
  if (!isRecord(raw) || typeof raw.target !== 'string' || !raw.target
      || typeof raw.file_exists !== 'boolean' || typeof raw.file_sha256 !== 'string'
      || !Array.isArray(raw.categories)) {
    throw new Error('Invalid configuration schema')
  }
  const categories: ConfigCategorySpec[] = []
  for (const category of raw.categories) {
    if (!isRecord(category) || typeof category.id !== 'string' || typeof category.title !== 'string') continue
    const fields = decodeFields(category.fields)
    categories.push({ id: category.id, title: category.title, fields, field_count: fields.length })
  }
  return {
    target: raw.target,
    keeper: typeof raw.keeper === 'string' ? raw.keeper : null,
    file_exists: raw.file_exists,
    file_sha256: raw.file_sha256,
    categories,
  }
}

function decodeConfigPatchResult(raw: unknown, dryRun: boolean): ConfigPatchResult {
  const snapshotId = isRecord(raw) && typeof raw.snapshot_id === 'string' ? raw.snapshot_id : null
  if (!isRecord(raw) || raw.applied !== !dryRun || raw.dry_run !== dryRun
      || typeof raw.target !== 'string' || !raw.target || typeof raw.changed !== 'boolean'
      || typeof raw.before_sha256 !== 'string' || !raw.before_sha256
      || typeof raw.new_sha256 !== 'string' || !raw.new_sha256
      || !isReloadScope(raw.reload_scope) || typeof raw.unified_diff !== 'string'
      || (dryRun ? raw.snapshot_id !== null : !snapshotId)) {
    throw new Error('Invalid configuration patch receipt')
  }
  return {
    applied: raw.applied,
    dry_run: raw.dry_run,
    target: raw.target,
    changed: raw.changed,
    before_sha256: raw.before_sha256,
    new_sha256: raw.new_sha256,
    snapshot_id: snapshotId,
    snapshot_path: typeof raw.snapshot_path === 'string' ? raw.snapshot_path : undefined,
    reload_scope: raw.reload_scope,
    unified_diff: raw.unified_diff,
    diff_hunks: Array.isArray(raw.diff_hunks) ? raw.diff_hunks : [],
    validation_warnings: isStringArray(raw.validation_warnings) ? raw.validation_warnings : [],
  }
}

export function fetchConfigSchemaApi(target: string, signal?: AbortSignal): Promise<Result<ConfigSchemaData, ApiError>> {
  return apiGetV2<ConfigSchemaData>(
    '/api/v1/config/schema?target=' + encodeURIComponent(target),
    { decode: decodeConfigSchema, signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
}

// The transport also classifies other 4xx replies (such as throttling) as
// validation. Only a draft rejection becomes irrelevant after the next edit.
export function isConfigDraftRejection({ kind, status }: ApiError): boolean {
  return kind === 'validation' && (status === 400 || status === 422 || status === null)
}

export function postConfigPatchApi(params: {
  readonly target: string
  readonly keeperName?: string
  readonly expectedSha256?: string
  readonly dryRun: boolean
  readonly changes: readonly ConfigPatchChange[]
}, signal?: AbortSignal): Promise<Result<ConfigPatchResult, ApiError>> {
  return apiMutateV2<ConfigPatchResult>('POST', '/api/v1/config/patch', {
    target: params.target,
    keeper_name: params.keeperName,
    expected_sha256: params.expectedSha256,
    dry_run: params.dryRun,
    changes: params.changes,
  }, { signal, decode: (raw) => decodeConfigPatchResult(raw, params.dryRun) })
}
