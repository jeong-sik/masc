// MASC Dashboard — runtime.toml text and live parameters.

import { graphql } from 'relay-runtime'
import { batch } from '@preact/signals-react'
import { ApiRequestError, type AbortableRequestOptions } from './core'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { fetchRelayQuery } from '../core/relay-environment'
import { apiMutate } from '../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { announceRuntimeTomlWritten, announceRuntimeTomlWriteUncertain } from '../lib/runtime-toml-source-generation'
import { isRecord, asBoolean, asNumber, asNullableString, asString, asStringArray } from '../components/common/normalize'
import type { dashboardRuntimeConfigRawQuery } from '../__generated__/dashboardRuntimeConfigRawQuery.graphql'
import type {
  dashboardRuntimeParamsQuery,
  dashboardRuntimeParamsQuery$data,
} from '../__generated__/dashboardRuntimeParamsQuery.graphql'

// --- Runtime config (raw runtime.toml editor) ---

export interface RuntimeTomlConfig {
  ok: boolean
  matches_loaded_config?: boolean
  path: string | null
  file_name: string
  source_text: string
  source_revision: string
  application?: RuntimeConfigApplication
  validation?: RuntimeConfigValidation
  keeper_setting_schema?: unknown
  keeper_settings?: RuntimeKeeperSetting[]
  message?: string | null
  reason?: string | null
  issues?: unknown
  state?: 'committed'
  commit?: RuntimeConfigCommit
}

export type RuntimeConfigCommit = {
  source_revision: string
  order: string
  warnings: Array<{ code: string; detail: string }>
  // Legacy keys the committed text still carries and the server reads past
  // without a value (Runtime.Config_commit_wire writes them on every commit).
  ignored_legacy_keys: string[]
} & (
  | { durability: 'durable'; durability_detail: null }
  | { durability: 'unconfirmed'; durability_detail: string }
)

export type RuntimeSkillApplication =
  | { state: 'invalid_workspace' }
  | { state: 'workspace_retired'; input_source_revision: string | null }
  | { state: 'superseded'; commit_order: string; applied_order: string }
  | {
      state: 'published' | 'unchanged'
      input_source_revision: string
      snapshot_revision: string
      catalog_revision: string
      config_state: 'configured' | 'rejected' | 'unreadable'
    }

export type CommittedRuntimeSkillApplication =
  | { state: 'invalid_workspace' }
  | { state: 'workspace_retired'; input_source_revision: string }
  | { state: 'superseded'; commit_order: string; applied_order: string }
  | {
      state: 'published' | 'unchanged'
      input_source_revision: string
      snapshot_revision: string
      catalog_revision: string
      config_state: 'configured' | 'rejected' | 'unreadable'
    }

export interface RuntimeConfigApplicationLane {
  status: string
  requires_restart: boolean
  applied_at: string | number | null
}

export type RuntimeConfigRoutingStatus = 'active' | 'applied'
export type RuntimeConfigKeeperOverlayStatus =
  | 'not_configured'
  | 'pending_restart'
  | 'applied'
  | 'preempted_by_env'
  | 'mixed'

export interface CommittedRuntimeConfigApplicationLane
  extends RuntimeConfigApplicationLane {
  status: RuntimeConfigRoutingStatus
}

export interface CommittedRuntimeConfigKeeperOverlayApplication
  extends RuntimeConfigKeeperOverlayApplication {
  status: RuntimeConfigKeeperOverlayStatus
}

// What the commit did to the exact-output registry.
// - `applied`: rebuilt from the committed text.
// - `unpublished`: none is published. `reason` says why the committed text
//   builds none, now or at the next boot; it is null for a text with no
//   internal job.
// - `kept`: neither the committed text nor the file it replaced rebuilds the
//   registry, so the published one stays; `reason` says why, and
//   `next_boot_publishes: false` says the file on disk publishes none at the
//   next boot.
export type CommittedRuntimeExactOutputRegistryApplication =
  | { status: 'applied'; requires_restart: false }
  | { status: 'unpublished'; requires_restart: false; reason: string | null }
  | { status: 'kept'; requires_restart: false; next_boot_publishes: false; reason: string }

export interface CommittedRuntimeConfigApplication extends RuntimeConfigApplication {
  operation: string
  routing: CommittedRuntimeConfigApplicationLane
  keeper_overlay: CommittedRuntimeConfigKeeperOverlayApplication
  skills: CommittedRuntimeSkillApplication
  exact_output_registry: CommittedRuntimeExactOutputRegistryApplication
}

export interface RuntimeConfigKeeperOverlayApplication extends RuntimeConfigApplicationLane {
  configured_count: number
  pending_keys: string[]
  applied_keys: string[]
  preempted_keys: string[]
}

export interface RuntimeConfigApplication {
  operation: string
  routing: RuntimeConfigApplicationLane
  keeper_overlay: RuntimeConfigKeeperOverlayApplication
  skills?: RuntimeSkillApplication
}

export interface CommittedRuntimeTomlConfig extends RuntimeTomlConfig {
  ok: true
  path: string
  state: 'committed'
  commit: RuntimeConfigCommit
  application: CommittedRuntimeConfigApplication
}

export interface RuntimeConfigValidationIssue {
  key: string
  kind: string
  severity: 'error' | 'warning'
  detail: string
}

export interface RuntimeConfigValidation {
  valid: boolean
  schema_version: number
  current_schema_version: number
  forward_schema: boolean
  issues: RuntimeConfigValidationIssue[]
}

export interface RuntimeKeeperSetting {
  key: string | null
  env: string
  configured_value: string | null
  source: string
  effective_value: string | null
  effective_error: string | null
  applied_at: number | null
  application_status: string
  consumers: string[]
}

export interface RuntimeConfigPreview {
  ok: boolean
  can_save: boolean
  validation: RuntimeConfigValidation
  runtime_validation: string | null
  exact_output_warnings: string[]
  keeper_setting_schema?: unknown
}

function hasExactKeys(raw: unknown, allowed: readonly string[]): raw is Record<string, unknown> {
  if (!isRecord(raw)) return false
  const keys = Object.keys(raw)
  return keys.length === allowed.length && keys.every(key => allowed.includes(key))
}

function normalizeRuntimeTomlConfig(raw: unknown): RuntimeTomlConfig {
  const record = isRecord(raw) ? raw : {}
  const sourceRevision = asString(record.source_revision)
  if (!sourceRevision || !/^[0-9a-f]{64}$/.test(sourceRevision)) {
    throw new Error('runtime.toml source_revision이 없습니다')
  }
  if (typeof record.source_text !== 'string') throw new Error('runtime.toml 원문이 없습니다')
  return {
    ok: asBoolean(record.ok) ?? true,
    path: asNullableString(record.path),
    file_name: asString(record.file_name) ?? 'runtime.toml',
    source_text: record.source_text,
    source_revision: sourceRevision,
    application: normalizeRuntimeConfigApplication(record.application),
    validation: normalizeRuntimeConfigValidation(record.validation),
    keeper_setting_schema: record.keeper_setting_schema,
    keeper_settings: normalizeRuntimeKeeperSettings(record.keeper_settings),
    message: asNullableString(record.message),
    reason: asNullableString(record.reason),
    issues: record.issues,
  }
}

// OCaml String.trim treats only these ASCII characters as whitespace.
function isCommitDetail(value: unknown): value is string {
  return typeof value === 'string' && /[^ \t\n\r\f]/.test(value)
}

export function decodeRuntimeConfigCommit(raw: unknown): RuntimeConfigCommit | undefined {
  if (!hasExactKeys(raw, ['source_revision', 'order', 'durability', 'durability_detail', 'warnings',
    'ignored_legacy_keys'])) return undefined
  const sourceRevision = raw.source_revision
  const order = raw.order
  if (typeof sourceRevision !== 'string' || !/^[0-9a-f]{64}$/.test(sourceRevision)) return undefined
  if (typeof order !== 'string' || !/^[1-9][0-9]{0,18}$/.test(order)
    || BigInt(order) > 9223372036854775807n) return undefined
  if (!Array.isArray(raw.warnings)) return undefined
  if (!Array.isArray(raw.ignored_legacy_keys)) return undefined
  const ignoredLegacyKeys: string[] = []
  for (const key of raw.ignored_legacy_keys) {
    if (typeof key !== 'string') return undefined
    ignoredLegacyKeys.push(key)
  }
  const warnings: RuntimeConfigCommit['warnings'] = []
  for (const warning of raw.warnings) {
    if (!hasExactKeys(warning, ['code', 'detail'])) return undefined
    const { code, detail } = warning
    if (code !== 'runtime_config_lock_release_unconfirmed' || !isCommitDetail(detail)) return undefined
    warnings.push({ code, detail })
  }
  const identity = { source_revision: sourceRevision, order, warnings, ignored_legacy_keys: ignoredLegacyKeys }
  if (raw.durability === 'durable' && raw.durability_detail === null) {
    return { ...identity, durability: 'durable', durability_detail: null }
  }
  if (raw.durability === 'unconfirmed' && isCommitDetail(raw.durability_detail)) {
    return { ...identity, durability: 'unconfirmed', durability_detail: raw.durability_detail }
  }
  return undefined
}

function decodeRuntimeSkillApplication(raw: unknown): RuntimeSkillApplication | undefined {
  if (!isRecord(raw)) return undefined
  const state = asString(raw.state)
  if (state === 'invalid_workspace') return { state }
  if (state === 'workspace_retired') {
    if (!Object.hasOwn(raw, 'input_source_revision')) return undefined
    const inputSourceRevision = raw.input_source_revision
    if (inputSourceRevision !== null && typeof inputSourceRevision !== 'string') return undefined
    return { state, input_source_revision: inputSourceRevision }
  }
  if (state === 'superseded') {
    const commitOrder = asString(raw.commit_order)
    const appliedOrder = asString(raw.applied_order)
    return commitOrder && appliedOrder
      ? { state, commit_order: commitOrder, applied_order: appliedOrder }
      : undefined
  }
  if (state !== 'published' && state !== 'unchanged') return undefined
  const inputSourceRevision = asString(raw.input_source_revision)
  const snapshotRevision = asString(raw.snapshot_revision)
  const catalogRevision = asString(raw.catalog_revision)
  const configState = asString(raw.config_state)
  if (
    !inputSourceRevision
    || !snapshotRevision
    || !catalogRevision
    || (configState !== 'configured' && configState !== 'rejected' && configState !== 'unreadable')
  ) return undefined
  return {
    state,
    input_source_revision: inputSourceRevision,
    snapshot_revision: snapshotRevision,
    catalog_revision: catalogRevision,
    config_state: configState,
  }
}

function decodeCommittedRuntimeSkillApplication(
  raw: unknown,
  commit: RuntimeConfigCommit,
): CommittedRuntimeSkillApplication | undefined {
  if (!isRecord(raw)) return undefined
  const state = asString(raw.state)
  if (state === 'invalid_workspace') {
    return hasExactKeys(raw, ['state']) ? { state } : undefined
  }
  if (state === 'workspace_retired') {
    if (!hasExactKeys(raw, ['state', 'input_source_revision'])) return undefined
    const inputSourceRevision = asString(raw.input_source_revision)
    return inputSourceRevision === commit.source_revision
      ? { state, input_source_revision: inputSourceRevision }
      : undefined
  }
  if (state === 'superseded') {
    if (!hasExactKeys(raw, ['state', 'commit_order', 'applied_order'])) return undefined
    const commitOrder = asString(raw.commit_order)
    const appliedOrder = asString(raw.applied_order)
    return commitOrder === commit.order && appliedOrder
      ? { state, commit_order: commitOrder, applied_order: appliedOrder }
      : undefined
  }
  if (state !== 'published' && state !== 'unchanged') return undefined
  if (!hasExactKeys(raw, [
    'state',
    'input_source_revision',
    'snapshot_revision',
    'catalog_revision',
    'config_state',
  ])) return undefined
  const inputSourceRevision = asString(raw.input_source_revision)
  const snapshotRevision = asString(raw.snapshot_revision)
  const catalogRevision = asString(raw.catalog_revision)
  const configState = asString(raw.config_state)
  if (
    inputSourceRevision !== commit.source_revision
    || !snapshotRevision
    || !catalogRevision
    || (configState !== 'configured' && configState !== 'rejected' && configState !== 'unreadable')
  ) return undefined
  return {
    state,
    input_source_revision: inputSourceRevision,
    snapshot_revision: snapshotRevision,
    catalog_revision: catalogRevision,
    config_state: configState,
  }
}

function strictStringArray(raw: unknown): string[] | undefined {
  if (!Array.isArray(raw) || raw.some(value => typeof value !== 'string')) return undefined
  return [...raw]
}

function strictAppliedAt(raw: unknown): string | number | null | undefined {
  if (raw === null || (typeof raw === 'string' && raw !== '')) return raw
  return typeof raw === 'number' && Number.isFinite(raw) ? raw : undefined
}

function decodeCommittedRuntimeApplicationLane(
  raw: unknown,
): CommittedRuntimeConfigApplicationLane | undefined {
  if (!hasExactKeys(raw, ['status', 'requires_restart', 'applied_at'])) return undefined
  const status = asString(raw.status)
  const requiresRestart = raw.requires_restart
  const appliedAt = strictAppliedAt(raw.applied_at)
  if (
    (status !== 'active' && status !== 'applied')
    || typeof requiresRestart !== 'boolean'
    || appliedAt === undefined
  ) return undefined
  return { status, requires_restart: requiresRestart, applied_at: appliedAt }
}

function decodeCommittedRuntimeKeeperOverlay(
  raw: unknown,
): CommittedRuntimeConfigKeeperOverlayApplication | undefined {
  if (!hasExactKeys(raw, [
    'status',
    'configured_count',
    'requires_restart',
    'pending_keys',
    'applied_keys',
    'preempted_keys',
    'applied_at',
  ])) return undefined
  const status = asString(raw.status)
  const requiresRestart = raw.requires_restart
  const appliedAt = strictAppliedAt(raw.applied_at)
  const configuredCount = raw.configured_count
  const pendingKeys = strictStringArray(raw.pending_keys)
  const appliedKeys = strictStringArray(raw.applied_keys)
  const preemptedKeys = strictStringArray(raw.preempted_keys)
  if (
    (status !== 'not_configured'
      && status !== 'pending_restart'
      && status !== 'applied'
      && status !== 'preempted_by_env'
      && status !== 'mixed')
    || typeof requiresRestart !== 'boolean'
    || appliedAt === undefined
    || typeof configuredCount !== 'number'
    || !Number.isInteger(configuredCount)
    || configuredCount < 0
    || !pendingKeys
    || !appliedKeys
    || !preemptedKeys
  ) return undefined
  return {
    status,
    requires_restart: requiresRestart,
    applied_at: appliedAt,
    configured_count: configuredCount,
    pending_keys: pendingKeys,
    applied_keys: appliedKeys,
    preempted_keys: preemptedKeys,
  }
}

export function decodeCommittedRuntimeExactOutputRegistry(
  raw: unknown,
): CommittedRuntimeExactOutputRegistryApplication | undefined {
  if (
    hasExactKeys(raw, ['status', 'requires_restart'])
    && raw.status === 'applied'
    && raw.requires_restart === false
  ) {
    return { status: 'applied', requires_restart: false }
  }
  if (
    hasExactKeys(raw, ['status', 'requires_restart', 'reason'])
    && raw.status === 'unpublished'
    && raw.requires_restart === false
  ) {
    const reason = raw.reason === null ? null : asString(raw.reason)
    return reason === null || reason
      ? { status: 'unpublished', requires_restart: false, reason }
      : undefined
  }
  if (
    hasExactKeys(raw, ['status', 'requires_restart', 'next_boot_publishes', 'reason'])
    && raw.status === 'kept'
    && raw.requires_restart === false
    && raw.next_boot_publishes === false
  ) {
    const reason = asString(raw.reason)
    return reason
      ? { status: 'kept', requires_restart: false, next_boot_publishes: false, reason }
      : undefined
  }
  return undefined
}

function decodeCommittedRuntimeConfigApplication(
  raw: unknown,
  commit: RuntimeConfigCommit,
): CommittedRuntimeConfigApplication | undefined {
  if (!hasExactKeys(raw, [
    'operation',
    'routing',
    'keeper_overlay',
    'skills',
    'exact_output_registry',
  ])) return undefined
  const operation = asString(raw.operation)
  const routing = decodeCommittedRuntimeApplicationLane(raw.routing)
  const keeperOverlay = decodeCommittedRuntimeKeeperOverlay(raw.keeper_overlay)
  const skills = decodeCommittedRuntimeSkillApplication(raw.skills, commit)
  const exactOutputRegistry = decodeCommittedRuntimeExactOutputRegistry(raw.exact_output_registry)
  if (!operation || !routing || !keeperOverlay || !skills || !exactOutputRegistry) return undefined
  return {
    operation,
    routing,
    keeper_overlay: keeperOverlay,
    skills,
    exact_output_registry: exactOutputRegistry,
  }
}

function decodeCommittedRuntimeTomlConfig(raw: unknown): CommittedRuntimeTomlConfig {
  if (
    !isRecord(raw)
    || raw.state !== 'committed'
    || raw.ok !== true
    || typeof raw.path !== 'string'
    || typeof raw.source_text !== 'string'
  ) {
    throw new Error('runtime.toml 커밋 영수증이 없습니다')
  }
  const commit = decodeRuntimeConfigCommit(raw.commit)
  const normalized = normalizeRuntimeTomlConfig(raw)
  const application = commit
    ? decodeCommittedRuntimeConfigApplication(raw.application, commit)
    : undefined
  if (!commit || !application) {
    throw new Error('유효하지 않은 runtime.toml 적용 영수증')
  }
  return {
    ...normalized,
    ok: true,
    path: raw.path,
    state: 'committed',
    commit,
    application,
  }
}

export async function saveRuntimeSetupCredential(
  providerId: string,
  secret: string,
  sourceRevision: string,
  options: { readonly timeoutMs?: number } = {},
) {
  const epoch = currentSessionEpoch()
  const result = await apiMutate<unknown>('POST', '/api/v1/setup/credential', {
    provider_id: providerId,
    secret,
    source_revision: sourceRevision,
  }, {
    ...options,
    decode: (raw) => {
      if (!isRecord(raw) || raw.ok !== true) {
        throw new Error('Expected a credential save receipt')
      }
      return raw
    },
  })
  if (result.ok) {
    if (isEpochCurrent(epoch)) announceRuntimeTomlWritten()
    return result
  }
  const { kind, status } = result.error
  const outcomeUncertain = kind === 'network' || kind === 'timeout' || kind === 'decode'
    || (status !== null && status >= 500)
  if (outcomeUncertain && isEpochCurrent(epoch)) announceRuntimeTomlWriteUncertain()
  return { ...result, outcomeUncertain }
}

function appliedAt(raw: unknown): string | number | null {
  return asString(raw) ?? asNumber(raw) ?? null
}

function normalizeApplicationLane(raw: unknown): RuntimeConfigApplicationLane {
  const record = isRecord(raw) ? raw : {}
  return {
    status: asString(record.status) ?? 'unknown',
    requires_restart: asBoolean(record.requires_restart) ?? false,
    applied_at: appliedAt(record.applied_at),
  }
}

function normalizeRuntimeConfigApplication(raw: unknown): RuntimeConfigApplication | undefined {
  if (!isRecord(raw)) return undefined
  const keeperOverlay = isRecord(raw.keeper_overlay) ? raw.keeper_overlay : {}
  return {
    operation: asString(raw.operation) ?? 'unknown',
    routing: normalizeApplicationLane(raw.routing),
    keeper_overlay: {
      ...normalizeApplicationLane(keeperOverlay),
      configured_count: asNumber(keeperOverlay.configured_count) ?? 0,
      pending_keys: asStringArray(keeperOverlay.pending_keys) ?? [],
      applied_keys: asStringArray(keeperOverlay.applied_keys) ?? [],
      preempted_keys: asStringArray(keeperOverlay.preempted_keys) ?? [],
    },
    skills: decodeRuntimeSkillApplication(raw.skills),
  }
}

function normalizeRuntimeConfigValidation(raw: unknown): RuntimeConfigValidation | undefined {
  if (!isRecord(raw)) return undefined
  const issues = Array.isArray(raw.issues)
    ? raw.issues.flatMap((issue): RuntimeConfigValidationIssue[] => {
      if (!isRecord(issue)) return []
      const severity = asString(issue.severity)
      if (severity !== 'error' && severity !== 'warning') return []
      return [{
        key: asString(issue.key) ?? '',
        kind: asString(issue.kind) ?? 'unknown',
        severity,
        detail: asString(issue.detail) ?? '',
      }]
    })
    : []
  return {
    valid: asBoolean(raw.valid) ?? false,
    schema_version: asNumber(raw.schema_version) ?? 0,
    current_schema_version: asNumber(raw.current_schema_version) ?? 0,
    forward_schema: asBoolean(raw.forward_schema) ?? false,
    issues,
  }
}

function normalizeRuntimeKeeperSettings(raw: unknown): RuntimeKeeperSetting[] | undefined {
  if (!Array.isArray(raw)) return undefined
  return raw.flatMap((value): RuntimeKeeperSetting[] => {
    if (!isRecord(value)) return []
    return [{
      key: asNullableString(value.key),
      env: asString(value.env) ?? '',
      configured_value: asNullableString(value.configured_value),
      source: asString(value.source) ?? 'unknown',
      effective_value: asNullableString(value.effective_value),
      effective_error: asNullableString(value.effective_error),
      applied_at: asNumber(value.applied_at) ?? null,
      application_status: asString(value.application_status) ?? 'unknown',
      consumers: asStringArray(value.consumers) ?? [],
    }]
  })
}

const dashboardRuntimeConfigRawQueryNode = graphql`
  query dashboardRuntimeConfigRawQuery($checkLoaded: Boolean!) {
    runtimeConfigRaw {
      path
      sourceRevision
      sourceText
      matchesLoadedConfig @include(if: $checkLoaded)
    }
  }
`

function fileNameOfRuntimeConfigPath(path: string): string {
  const parts = path.split('/')
  const last = parts[parts.length - 1]
  return last && last.length > 0 ? last : 'runtime.toml'
}

export type RuntimeTomlRequestOptions = { beforeDispatch?: () => void; onCommitted?: () => void }

export async function fetchRuntimeTomlConfig(
  options: RuntimeTomlRequestOptions & AbortableRequestOptions & { checkLoaded?: boolean } = {},
): Promise<RuntimeTomlConfig> {
  options.beforeDispatch?.()
  const res = await fetchRelayQuery<dashboardRuntimeConfigRawQuery>(
    dashboardRuntimeConfigRawQueryNode,
    { checkLoaded: options.checkLoaded === true },
    { signal: options.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) {
    throw new ApiRequestError({
      method: 'GET',
      path: '/graphql',
      detail: res.error.message,
      status: res.error.status ?? undefined,
      timeout: res.error.kind === 'timeout',
      errorCode: res.error.code ?? undefined,
    })
  }
  const raw = res.value.runtimeConfigRaw
  if (!raw || typeof raw.sourceRevision !== 'string' || !/^[0-9a-f]{64}$/.test(raw.sourceRevision)) {
    throw new Error('runtime.toml source_revision이 없습니다')
  }
  if (typeof raw.sourceText !== 'string') {
    throw new Error('runtime.toml 원문이 없습니다')
  }
  const path = typeof raw.path === 'string' && raw.path.length > 0 ? raw.path : null
  return {
    ok: true,
    path,
    file_name: path ? fileNameOfRuntimeConfigPath(path) : 'runtime.toml',
    source_text: raw.sourceText,
    source_revision: raw.sourceRevision,
    ...(options.checkLoaded ? { matches_loaded_config: raw.matchesLoadedConfig === true } : {}),
  }
}

async function postRuntimeViaCore(path: string, body: unknown): Promise<unknown> {
  const res = await apiMutate<unknown>('POST', path, body)
  if (res.ok) return res.value
  if (res.error.kind === 'network' && res.error.status === null && res.error.cause instanceof Error) {
    throw res.error.cause
  }
  const data = isRecord(res.error.body) ? res.error.body : null
  const configApplied = data && typeof data.config_applied === 'boolean' ? data.config_applied : undefined
  const configApplicationState = data && isRecord(data.config_application)
    && data.config_application.state === 'indeterminate'
    ? 'indeterminate'
    : undefined
  const runtimeSync = data && (data.runtime_sync === 'failed' || data.runtime_sync === 'not_attempted')
    ? data.runtime_sync
    : undefined
  const authoritativeReloadRequired = data ? data.authoritative_reload_required === true : false
  const authErrorCode = data && typeof data.auth_error_code === 'string' && data.auth_error_code.trim() !== ''
    ? data.auth_error_code.trim()
    : undefined
  throw new ApiRequestError({
    method: 'POST',
    path,
    status: res.error.status ?? undefined,
    timeout: res.error.kind === 'timeout',
    detail: res.error.message,
    errorCode: res.error.code ?? undefined,
    authErrorCode,
    responseData: res.error.body,
    configApplied,
    configApplicationState,
    runtimeSync,
    authoritativeReloadRequired,
  })
}

export interface RuntimeTomlCurrentSource {
  source_path: string
  source_text: string
  source_revision: string
}

export class RuntimeTomlRevisionConflict extends Error {
  constructor(message: string, readonly current: RuntimeTomlCurrentSource) {
    super(message)
    this.name = 'RuntimeTomlRevisionConflict'
  }
}

/** Structured raw-route validation and authorization rejections occur before
 * replacement; after-rename durability failures return a committed receipt. */
export class RuntimeTomlSaveRejected extends Error {
  constructor(message: string) { super(message); this.name = 'RuntimeTomlSaveRejected' }
}

export async function saveRuntimeTomlConfig(
  sourceText: string,
  expectedSourceRevision: string,
  options: RuntimeTomlRequestOptions & { expectedSourcePath: string },
): Promise<CommittedRuntimeTomlConfig> {
  if (!/^[0-9a-f]{64}$/.test(expectedSourceRevision)) {
    throw new Error('runtime.toml 저장 기준 revision이 유효하지 않습니다. 현재 파일을 다시 읽으세요.')
  }
  if (typeof options.expectedSourcePath !== 'string' || options.expectedSourcePath === '' || options.expectedSourcePath.includes('\0')) {
    throw new Error('runtime.toml 저장 기준 path가 유효하지 않습니다. 현재 파일을 다시 읽으세요.')
  }
  options.beforeDispatch?.()
  try {
    const raw = await postRuntimeViaCore('/api/v1/runtime/config/raw', {
      source_text: sourceText,
      expected_source_revision: expectedSourceRevision,
      expected_source_path: options.expectedSourcePath,
    })
    const receipt = decodeCommittedRuntimeTomlConfig(raw)
    // The receipt proves the write whether or not the screen that sent it
    // still waits for the answer, so the request announces it, not the
    // screen. `onCommitted` runs in the same batch, before any screen hears
    // it, so the writer that adopts its own receipt can take the new
    // generation.
    batch(() => { announceRuntimeTomlWritten(); options.onCommitted?.() })
    return receipt
  } catch (error: unknown) {
    if (error instanceof ApiRequestError && error.method === 'POST'
      && error.path === '/api/v1/runtime/config/raw'
      && (error.status === 400 || error.status === 401 || error.status === 403)
      && !error.timeout && error.configApplied !== true
      && error.configApplicationState !== 'indeterminate' && !error.authoritativeReloadRequired
      && error.runtimeSync === undefined) {
      const failure = error.responseData
      if (isRecord(failure) && typeof failure.error === 'string' && failure.error.trim() !== ''
        && (failure.ok === undefined || failure.ok === false)
        && (error.status === 400 || typeof failure.auth_error_code === 'string' && failure.auth_error_code.trim() !== '')) {
        throw new RuntimeTomlSaveRejected(error.message)
      }
    }
    if (error instanceof ApiRequestError && error.status === 409) {
      const failure = error.responseData
      if (isRecord(failure) && failure.code === 'revision_conflict'
        && typeof failure.error === 'string' && isRecord(failure.current)) {
        const current = failure.current
        if (typeof current.source_path === 'string' && current.source_path !== ''
          && typeof current.source_text === 'string'
          && typeof current.source_revision === 'string'
          && /^[0-9a-f]{64}$/.test(current.source_revision)) {
          throw new RuntimeTomlRevisionConflict(failure.error, {
            source_path: current.source_path,
            source_text: current.source_text,
            source_revision: current.source_revision,
          })
        }
      }
    }
    throw error
  }
}

export async function previewRuntimeTomlConfig(sourceText: string, options: RuntimeTomlRequestOptions = {}): Promise<RuntimeConfigPreview> {
  options.beforeDispatch?.()
  const raw = await postRuntimeViaCore('/api/v1/runtime/config/raw/preview', {
    source_text: sourceText,
  })
  if (!isRecord(raw)) throw new Error('유효하지 않은 runtime config preview payload')
  const validation = normalizeRuntimeConfigValidation(raw.validation)
  if (!validation) throw new Error('유효하지 않은 runtime config validation payload')
  return {
    ok: asBoolean(raw.ok) ?? false,
    can_save: asBoolean(raw.can_save) ?? false,
    validation,
    runtime_validation: asNullableString(raw.runtime_validation),
    exact_output_warnings: asStringArray(raw.exact_output_warnings) ?? [],
    keeper_setting_schema: raw.keeper_setting_schema,
  }
}

/**
 * The Runtime_params registry: every knob this build registered, what it is
 * set to now, and what it would be with nobody overriding it.
 * The overrides are written to .masc/runtime_params.json.
 */
export interface RuntimeParamMeta {
  description: string
  value_type: string
  min_value?: number
  max_value?: number
  choices?: readonly string[]
}

export interface RuntimeParam {
  key: string
  /** What the workspace runs on right now. */
  current: unknown
  /** The configured value used when no override is present. */
  default: unknown
  has_override: boolean
  meta: RuntimeParamMeta | null
}

const dashboardRuntimeParamsQueryNode = graphql`
  query dashboardRuntimeParamsQuery {
    runtimeParams {
      key
      current {
        __typename
        ... on RuntimeParamBoolValue {
          boolValue
        }
        ... on RuntimeParamFloatValue {
          floatValue
        }
        ... on RuntimeParamIntValue {
          intValue
        }
        ... on RuntimeParamTextValue {
          textValue
        }
        ... on RuntimeParamStructuredValue {
          json
        }
      }
      default {
        __typename
        ... on RuntimeParamBoolValue {
          boolValue
        }
        ... on RuntimeParamFloatValue {
          floatValue
        }
        ... on RuntimeParamIntValue {
          intValue
        }
        ... on RuntimeParamTextValue {
          textValue
        }
        ... on RuntimeParamStructuredValue {
          json
        }
      }
      hasOverride
      meta {
        description
        valueType
        minValue {
          __typename
          ... on RuntimeParamBoolValue {
            boolValue
          }
          ... on RuntimeParamFloatValue {
            floatValue
          }
          ... on RuntimeParamIntValue {
            intValue
          }
          ... on RuntimeParamTextValue {
            textValue
          }
          ... on RuntimeParamStructuredValue {
            json
          }
        }
        maxValue {
          __typename
          ... on RuntimeParamBoolValue {
            boolValue
          }
          ... on RuntimeParamFloatValue {
            floatValue
          }
          ... on RuntimeParamIntValue {
            intValue
          }
          ... on RuntimeParamTextValue {
            textValue
          }
          ... on RuntimeParamStructuredValue {
            json
          }
        }
        choices
      }
    }
  }
`

function runtimeParamsDrift(detail: string): never {
  throw new ApiRequestError({
    method: 'GET',
    path: '/graphql',
    detail: `invalid runtime params response: ${detail}`,
    errorCode: 'protocol_drift',
  })
}

type RelayRuntimeParamValue = dashboardRuntimeParamsQuery$data['runtimeParams'][number]['current']

function decodeRelayRuntimeParamValue(value: RelayRuntimeParamValue): unknown {
  if (value === null || value === undefined) return null
  switch (value.__typename) {
    case 'RuntimeParamBoolValue':
      return value.boolValue
    case 'RuntimeParamFloatValue':
      return value.floatValue
    case 'RuntimeParamIntValue':
      return value.intValue
    case 'RuntimeParamTextValue':
      return value.textValue
    case 'RuntimeParamStructuredValue':
      try {
        return JSON.parse(value.json) as unknown
      } catch {
        return runtimeParamsDrift('structured value is not valid JSON')
      }
    default: {
      const _: '%other' = value.__typename
      return runtimeParamsDrift(`unknown RuntimeParamValue variant: ${String(_)}`)
    }
  }
}

function decodeRelayRuntimeParamMeta(
  raw: dashboardRuntimeParamsQuery$data['runtimeParams'][number]['meta'],
): RuntimeParamMeta | null {
  if (raw === null || raw === undefined) return null
  const minVal = decodeRelayRuntimeParamValue(raw.minValue)
  const maxVal = decodeRelayRuntimeParamValue(raw.maxValue)
  return {
    description: raw.description,
    value_type: raw.valueType,
    ...(typeof minVal === 'number' ? { min_value: minVal } : {}),
    ...(typeof maxVal === 'number' ? { max_value: maxVal } : {}),
    ...(raw.choices.length > 0 ? { choices: [...raw.choices] } : {}),
  }
}

export async function fetchRuntimeParams(signal?: AbortSignal): Promise<RuntimeParam[]> {
  const res = await fetchRelayQuery<dashboardRuntimeParamsQuery>(
    dashboardRuntimeParamsQueryNode,
    {},
    { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) {
    throw new ApiRequestError({
      method: 'GET',
      path: '/graphql',
      detail: res.error.message,
      status: res.error.status ?? undefined,
      timeout: res.error.kind === 'timeout',
      errorCode: res.error.code ?? undefined,
    })
  }
  const rows = res.value.runtimeParams
  if (!Array.isArray(rows)) return runtimeParamsDrift('runtimeParams must be an array')
  return rows.map((row) => {
    if (typeof row.key !== 'string' || row.key.trim() === '') {
      return runtimeParamsDrift('parameter has no key')
    }
    return {
      key: row.key,
      current: decodeRelayRuntimeParamValue(row.current),
      default: decodeRelayRuntimeParamValue(row.default),
      has_override: row.hasOverride,
      meta: decodeRelayRuntimeParamMeta(row.meta),
    }
  })
}

async function mutateRuntimeParam(path: string, body: unknown): Promise<void> {
  const raw = await postRuntimeViaCore(path, body)
  if (isRecord(raw) && raw.ok === true) return
  const detail = isRecord(raw) && typeof raw.error === 'string'
    ? raw.error
    : 'Runtime parameter write did not return a success receipt'
  throw new ApiRequestError({ method: 'POST', path, detail })
}

/** Override one knob. The server validates against the registered bounds.
 * The body field is `param_key` — `Server_runtime_param_request` rejects a
 * body without it as `Missing_param_key`, so `{ key }` never saved anything. */
export async function setRuntimeParam(key: string, value: unknown): Promise<void> {
  await mutateRuntimeParam('/api/v1/runtime/params/set', { param_key: key, value })
}

/** Drop the override so the configured default takes effect. */
export async function clearRuntimeParam(key: string): Promise<void> {
  await mutateRuntimeParam('/api/v1/runtime/params/clear', { param_key: key })
}
