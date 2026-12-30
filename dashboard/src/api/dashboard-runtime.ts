// MASC Dashboard — runtime.toml text and live parameters.

import { graphql } from 'relay-runtime'
import { batch } from '@preact/signals-react'
import { ApiRequestError, type AbortableRequestOptions } from './core'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { fetchRelayQuery } from '../core/relay-environment'
import { apiMutate } from '../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { announceRuntimeTomlWritten, announceRuntimeTomlWriteUncertain } from '../lib/runtime-toml-source-generation'
import { asBoolean, asNonEmptyString, asString, asStringArray } from '../lib/json-coerce'
import { isRecord } from '../lib/type-guards'
import type { dashboardRuntimeConfigRawQuery } from '../__generated__/dashboardRuntimeConfigRawQuery.graphql'

// --- Runtime config (raw runtime.toml editor) ---

export interface RuntimeTomlConfig {
  ok: boolean
  path: string | null
  source_text: string
  source_revision: string
}

export type RuntimeConfigCommit = {
  source_revision: string
  order: string
  warnings: Array<{ code: string; detail: string }>
} & (
  | { durability: 'durable'; durability_detail: null }
  | { durability: 'unconfirmed'; durability_detail: string }
)

export type CommittedRuntimeSkillApplication =
  | { state: 'invalid_workspace' }
  | { state: 'superseded'; commit_order: string; applied_order: string }
  | {
      state: 'published' | 'unchanged'
      input_source_revision: string
      snapshot_revision: string
      catalog_revision: string
      config_state: 'configured' | 'rejected' | 'unreadable'
    }

export type RuntimeConfigRoutingStatus = 'active' | 'applied'
export type RuntimeConfigKeeperOverlayStatus =
  | 'not_configured'
  | 'pending_restart'
  | 'applied'
  | 'preempted_by_env'
  | 'mixed'

export interface CommittedRuntimeConfigApplicationLane {
  status: RuntimeConfigRoutingStatus
  requires_restart: boolean
  applied_at: string | number | null
}

export interface CommittedRuntimeConfigKeeperOverlayApplication {
  status: RuntimeConfigKeeperOverlayStatus
  requires_restart: boolean
  applied_at: string | number | null
  configured_count: number
  pending_keys: string[]
  applied_keys: string[]
  preempted_keys: string[]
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

export interface CommittedRuntimeConfigApplication {
  operation: string
  routing: CommittedRuntimeConfigApplicationLane
  keeper_overlay: CommittedRuntimeConfigKeeperOverlayApplication
  skills: CommittedRuntimeSkillApplication
  exact_output_registry: CommittedRuntimeExactOutputRegistryApplication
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
  detail: string
}

export interface RuntimeConfigValidation {
  issues: RuntimeConfigValidationIssue[]
}

export interface RuntimeConfigPreview {
  ok: boolean
  can_save: boolean
  validation: RuntimeConfigValidation
  runtime_validation: string | null
  exact_output_warnings: string[]
}

function hasExactKeys(raw: unknown, allowed: readonly string[]): raw is Record<string, unknown> {
  if (!isRecord(raw)) return false
  const keys = Object.keys(raw)
  return keys.length === allowed.length && keys.every(key => allowed.includes(key))
}

// OCaml String.trim treats only these ASCII characters as whitespace.
function isCommitDetail(value: unknown): value is string {
  return typeof value === 'string' && /[^ \t\n\r\f]/.test(value)
}

function validCommitOrder(order: unknown): order is string {
  return typeof order === 'string' && /^[1-9][0-9]{0,18}$/.test(order)
    && BigInt(order) <= 9223372036854775807n
}

export function decodeRuntimeConfigCommit(raw: unknown): RuntimeConfigCommit | undefined {
  if (!hasExactKeys(raw, ['source_revision', 'order', 'durability', 'durability_detail', 'warnings'])) return undefined
  const sourceRevision = raw.source_revision
  const order = raw.order
  if (typeof sourceRevision !== 'string' || !/^[0-9a-f]{64}$/.test(sourceRevision)) return undefined
  if (!validCommitOrder(order)) return undefined
  if (!Array.isArray(raw.warnings)) return undefined
  const warnings: RuntimeConfigCommit['warnings'] = []
  for (const warning of raw.warnings) {
    if (!hasExactKeys(warning, ['code', 'detail'])) return undefined
    const { code, detail } = warning
    if (code !== 'runtime_config_lock_release_unconfirmed' || !isCommitDetail(detail)) return undefined
    warnings.push({ code, detail })
  }
  const identity = { source_revision: sourceRevision, order, warnings }
  if (raw.durability === 'durable' && raw.durability_detail === null) {
    return { ...identity, durability: 'durable', durability_detail: null }
  }
  if (raw.durability === 'unconfirmed' && isCommitDetail(raw.durability_detail)) {
    return { ...identity, durability: 'unconfirmed', durability_detail: raw.durability_detail }
  }
  return undefined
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
  const sourceRevision = raw.source_revision
  if (typeof sourceRevision !== 'string' || !/^[0-9a-f]{64}$/.test(sourceRevision)) {
    throw new Error('runtime.toml source_revision이 없습니다')
  }
  const commit = decodeRuntimeConfigCommit(raw.commit)
  const application = commit
    ? decodeCommittedRuntimeConfigApplication(raw.application, commit)
    : undefined
  if (!commit || !application) {
    throw new Error('유효하지 않은 runtime.toml 적용 영수증')
  }
  return {
    ok: true,
    path: raw.path,
    source_text: raw.source_text,
    source_revision: sourceRevision,
    state: 'committed',
    commit,
    application,
  }
}

/** Identifies the saved configuration. No key, file name or OS diagnostic is returned. */
export interface CredentialReceipt {
  readonly sourceRevision: string
  readonly durabilityUnconfirmed: boolean
  readonly lockReleaseUnconfirmed: boolean
}

function savedCredential(raw: unknown, provider: string, previous: string): CredentialReceipt {
  if (!hasExactKeys(raw, [
    'ok', 'configured', 'verification', 'provider_id', 'expected_source_revision',
    'source_revision', 'order', 'durability_unconfirmed', 'lock_release_unconfirmed',
  ]) || raw.ok !== true || raw.configured !== true || raw.verification !== 'not_run'
      || !provider.trim() || raw.provider_id !== provider || raw.expected_source_revision !== previous
      || !/^[0-9a-f]{64}$/.test(previous) || typeof raw.source_revision !== 'string'
      || !/^[0-9a-f]{64}$/.test(raw.source_revision) || raw.source_revision === previous
      || !validCommitOrder(raw.order) || typeof raw.durability_unconfirmed !== 'boolean'
      || typeof raw.lock_release_unconfirmed !== 'boolean') {
    throw new Error('Could not confirm the key replacement for this account and revision')
  }
  return {
    sourceRevision: raw.source_revision,
    durabilityUnconfirmed: raw.durability_unconfirmed,
    lockReleaseUnconfirmed: raw.lock_release_unconfirmed,
  }
}

export async function saveRuntimeSetupCredential(
  providerId: string,
  secret: string,
  sourceRevision: string,
  options: { readonly timeoutMs?: number } = {},
) {
  const epoch = currentSessionEpoch()
  const result = await apiMutate<CredentialReceipt>('POST', '/api/v1/setup/credential', {
    provider_id: providerId,
    secret,
    source_revision: sourceRevision,
  }, {
    ...options,
    decode: raw => savedCredential(raw, providerId, sourceRevision),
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

function decodeRuntimeConfigValidation(raw: unknown): RuntimeConfigValidation | undefined {
  if (!isRecord(raw) || !Array.isArray(raw.issues)) return undefined
  const issues: RuntimeConfigValidationIssue[] = []
  for (const issue of raw.issues) {
    if (!isRecord(issue) || typeof issue.key !== 'string' || typeof issue.detail !== 'string') return undefined
    issues.push({ key: issue.key, detail: issue.detail })
  }
  return { issues }
}

const dashboardRuntimeConfigRawQueryNode = graphql`
  query dashboardRuntimeConfigRawQuery {
    runtimeConfigRaw {
      path
      sourceRevision
      sourceText
    }
  }
`

export type RuntimeTomlRequestOptions = { beforeDispatch?: () => void; onCommitted?: () => void }

export async function fetchRuntimeTomlConfig(
  options: RuntimeTomlRequestOptions & AbortableRequestOptions = {},
): Promise<RuntimeTomlConfig> {
  options.beforeDispatch?.()
  const res = await fetchRelayQuery<dashboardRuntimeConfigRawQuery>(
    dashboardRuntimeConfigRawQueryNode,
    {},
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
  return {
    ok: true,
    path: typeof raw.path === 'string' && raw.path.length > 0 ? raw.path : null,
    source_text: raw.sourceText,
    source_revision: raw.sourceRevision,
  }
}

async function postRuntimeViaCore(path: string, body: unknown): Promise<unknown> {
  const res = await apiMutate<unknown>('POST', path, body)
  if (res.ok) return res.value
  if (res.error.kind === 'network' && res.error.status === null && res.error.cause instanceof Error) {
    throw res.error.cause
  }
  const data = isRecord(res.error.body) ? res.error.body : null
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
      && !error.timeout) {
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
  const validation = decodeRuntimeConfigValidation(raw.validation)
  if (!validation) throw new Error('유효하지 않은 runtime config validation payload')
  return {
    ok: asBoolean(raw.ok) ?? false,
    can_save: asBoolean(raw.can_save) ?? false,
    validation,
    runtime_validation: asNonEmptyString(raw.runtime_validation),
    exact_output_warnings: asStringArray(raw.exact_output_warnings) ?? [],
  }
}
