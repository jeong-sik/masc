/**
 * Adding a Codex or Claude Code account the operator signed in to through a
 * client row of the setup inventory: the catalog models offered for it
 * (GET /api/v1/setup/host-accounts/models/<row>), and the runtime.toml rows
 * that declare it with the models chosen (POST /api/v1/setup/host-accounts/add).
 */

import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { apiGet, apiMutate } from '../core/transport'
import { asNumber, asString, asStringArray, isRecord } from '../components/common/normalize'
import { announceRuntimeTomlWriteUncertain } from '../lib/runtime-toml-source-generation'
import { announceRuntimeTomlCommit } from './dashboard-runtime'

export interface HostAccountModel {
  readonly id: string
  readonly maxContext: number
  /** The catalog's declaration; null when it declares none. */
  readonly supportsImageInput: boolean | null
}

export interface HostProviderModelsCatalog {
  readonly providerId: string
  readonly displayName: string
  readonly declared: boolean
  readonly declaredModels: readonly string[]
  readonly models: readonly HostAccountModel[]
}

export interface HostAccountAdded {
  readonly providerId: string
  readonly runtimeIds: readonly string[]
}

function decodeModel(row: unknown): HostAccountModel {
  if (!isRecord(row)) throw new Error('Expected a catalog model')
  const id = asString(row.id)
  const maxContext = asNumber(row.max_context)
  if (id === undefined || maxContext === undefined) throw new Error('Expected a catalog model id and context')
  const image = row.supports_image_input
  return { id, maxContext, supportsImageInput: typeof image === 'boolean' ? image : null }
}

function decodeModels(raw: unknown): readonly HostAccountModel[] {
  if (!isRecord(raw) || !Array.isArray(raw.models)) throw new Error('Expected the catalog models')
  return raw.models.map(decodeModel)
}

function decodeProviderModels(raw: unknown): HostProviderModelsCatalog {
  if (!isRecord(raw) || !Array.isArray(raw.models) || !Array.isArray(raw.declared_models)) {
    throw new Error('Expected the HTTP provider catalog models')
  }
  const providerId = asString(raw.provider_id)
  const displayName = asString(raw.display_name)
  if (providerId === undefined || displayName === undefined || typeof raw.declared !== 'boolean') {
    throw new Error('Expected the HTTP provider identity and declaration flag')
  }
  return {
    providerId,
    displayName,
    declared: raw.declared,
    declaredModels: asStringArray(raw.declared_models),
    models: raw.models.map(decodeModel),
  }
}

function decodeAdded(raw: unknown): HostAccountAdded {
  if (!isRecord(raw) || raw.ok !== true) throw new Error('Expected an account addition receipt')
  const providerId = asString(raw.provider_id)
  if (providerId === undefined || !Array.isArray(raw.runtime_ids)) throw new Error('Expected the added provider and runtimes')
  return { providerId, runtimeIds: asStringArray(raw.runtime_ids) }
}

export function loadHostAccountModels(integrationId: string, signal?: AbortSignal) {
  return apiGet<readonly HostAccountModel[]>(
    `/api/v1/setup/host-accounts/models/${encodeURIComponent(integrationId)}`,
    { decode: decodeModels, signal },
  )
}

export function loadHostProviderModels(providerId: string, signal?: AbortSignal) {
  return apiGet<HostProviderModelsCatalog>(
    `/api/v1/setup/host-providers/models/${encodeURIComponent(providerId)}`,
    { decode: decodeProviderModels, signal },
  )
}

/** The code on every refusal of an addition: the route refused before it
 *  replaced runtime.toml, whatever the status. */
const ADDITION_NOT_WRITTEN = 'runtime_config_not_written'

/** Posts an addition to [path] and tells the surfaces runtime.toml changed,
 *  or may have when no refusal of the route came back. */
export async function postAccountAddition(path: string, body: Readonly<Record<string, unknown>>) {
  const epoch = currentSessionEpoch()
  const result = await apiMutate<HostAccountAdded>('POST', path, body, { decode: decodeAdded })
  if (result.ok) {
    if (isEpochCurrent(epoch)) announceRuntimeTomlCommit(result.value)
    return { ...result, outcomeUncertain: false }
  }
  const { kind, status, code } = result.error
  const outcomeUncertain = kind === 'network' || kind === 'timeout' || kind === 'decode'
    || (status !== null && status >= 500 && code !== ADDITION_NOT_WRITTEN)
  if (outcomeUncertain && isEpochCurrent(epoch)) announceRuntimeTomlWriteUncertain()
  return { ...result, outcomeUncertain }
}

export function addHostAccount(loginId: string, models: readonly string[]) {
  return postAccountAddition('/api/v1/setup/host-accounts/add', { login_id: loginId, models })
}

export function addHostHttpProvider(providerId: string, secret: string, models: readonly string[]) {
  return postAccountAddition('/api/v1/setup/host-providers/add', {
    provider_id: providerId,
    secret,
    models,
  })
}

export function addHostHttpProviderModels(providerId: string, models: readonly string[]) {
  return postAccountAddition('/api/v1/setup/host-providers/models', {
    provider_id: providerId,
    models,
  })
}
