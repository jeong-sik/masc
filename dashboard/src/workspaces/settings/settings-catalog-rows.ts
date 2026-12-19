/**
 * The rows of the providers and models catalog, built from each field's
 * `entity` and the runtime document. A runtime belongs to the `[models.X]`
 * table its model comes from (`model_table_id`), so the ids an `efforts`
 * list expands into count for the model the file writes.
 */

import type { ConfigEntity, ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import type { RuntimeResolution, RuntimeResolvedPayload } from '../runtime/types'
import { changedFieldCount } from './settings-field-groups'

export type CatalogKey = `model:${string}` | `provider:${string}`

type BindingEntity = Extract<ConfigEntity, { kind: 'binding' }>

/** The model row a binding stands in: the `[models.X]` table of the models
 *  the runtime built from it, so `[zai.glm-5-low]` stands with `glm-5` and
 *  `[zai.solo] efforts = ["low"]` with `solo-low`. One the server could not
 *  place stands in a row of its own key. */
function bindingRowId(entity: BindingEntity): string {
  return entity.model_table ?? entity.model
}

/** The row a field's drawer belongs to. A binding opens with its model. */
export function catalogKeyOf(field: ConfigField): CatalogKey | null {
  const meta = field.entity
  if (meta === null) return null
  switch (meta.entity.kind) {
    case 'model': return `model:${meta.entity.id}`
    case 'binding': return `model:${bindingRowId(meta.entity)}`
    case 'provider': return `provider:${meta.entity.id}`
    case 'lane':
    case 'exact_lane':
    case 'addon_lane':
    case 'ssh_pool':
    case 'section':
      return null
  }
}

export interface DrawerPart {
  readonly label: string
  readonly fields: readonly ConfigField[]
}

/** Where routing uses a model: routing and Exact lanes, the default runtime,
 *  and the media readers. Unknown while the runtime document or its Exact
 *  lanes are not read, which is not the same as unused. */
export type ModelUsage =
  | { readonly kind: 'known'; readonly lanes: number; readonly isDefault: boolean; readonly media: boolean }
  | { readonly kind: 'unknown' }

interface RowCommon {
  readonly key: CatalogKey
  readonly id: string
  readonly parts: readonly DrawerPart[]
  /** Fields the server reports as unlike this build's default. */
  readonly changed: number
  /** Fields with an edit not saved yet. */
  readonly staged: number
}

export interface ModelRow extends RowCommon {
  readonly providers: readonly string[]
  readonly context: number | null
  readonly imageInput: boolean
  readonly imageOutput: boolean
  readonly usage: ModelUsage
}

/** How many models a provider serves: its own tables and what a model set
 *  gives it. The set's part is in the runtime document only. */
export type ProviderModels =
  | { readonly kind: 'known'; readonly count: number }
  | { readonly kind: 'unknown' }

export interface ProviderRow extends RowCommon {
  readonly title: string
  readonly models: ProviderModels
}

function push<K, V>(map: Map<K, V[]>, key: K, value: V) {
  const list = map.get(key)
  if (list) list.push(value)
  else map.set(key, [value])
}

function counts(parts: readonly DrawerPart[], stagedKeys: ReadonlySet<string>) {
  const fields = parts.flatMap((part) => part.fields)
  return {
    changed: changedFieldCount(fields),
    staged: fields.filter((field) => stagedKeys.has(field.full_key)).length,
  }
}

export function modelInUse(row: ModelRow): boolean {
  switch (row.usage.kind) {
    case 'known': return row.usage.isDefault || row.usage.lanes > 0 || row.usage.media
    case 'unknown': return false
  }
}

export function catalogRows(
  fields: readonly ConfigField[],
  resolved: RuntimeResolvedPayload | null,
  stagedKeys: ReadonlySet<string>,
): { readonly models: readonly ModelRow[]; readonly providers: readonly ProviderRow[] } {
  const modelFields = new Map<string, ConfigField[]>()
  // Model row → provider → binding table key → its fields.
  const bindingFields = new Map<string, Map<string, Map<string, ConfigField[]>>>()
  const providerFields = new Map<string, ConfigField[]>()
  const providerTitles = new Map<string, string>()
  for (const field of fields) {
    const meta = field.entity
    if (meta === null) continue
    const entity = meta.entity
    switch (entity.kind) {
      case 'model':
        push(modelFields, entity.id, field)
        break
      case 'binding': {
        const rowId = bindingRowId(entity)
        const byProvider = bindingFields.get(rowId) ?? new Map<string, Map<string, ConfigField[]>>()
        const byTable = byProvider.get(entity.provider) ?? new Map<string, ConfigField[]>()
        push(byTable, entity.model, field)
        byProvider.set(entity.provider, byTable)
        bindingFields.set(rowId, byProvider)
        providerTitles.set(entity.provider, meta.title)
        break
      }
      case 'provider':
        push(providerFields, entity.id, field)
        providerTitles.set(entity.id, meta.title)
        break
      case 'lane':
      case 'exact_lane':
      case 'addon_lane':
      case 'ssh_pool':
      case 'section':
        break
    }
  }
  const runtimesByModel = new Map<string, RuntimeResolution[]>()
  for (const runtime of resolved?.runtimes ?? []) push(runtimesByModel, runtime.model_table_id, runtime)
  const defaultRuntimeId = resolved?.default_runtime?.id ?? null
  // Every runtime id a lane walks, a routing lane or an Exact one. Without
  // the Exact lanes no model is known to be unused.
  const exactLanes = resolved?.exact_lanes.state === 'read' ? resolved.exact_lanes.lanes : null
  const laneRuntimeIds = resolved === null || exactLanes === null
    ? null
    : [...resolved.lanes, ...exactLanes].map((lane) => lane.runtime_ids)
  const mediaRuntimeIds = [resolved?.media?.vision_reader, resolved?.media?.image_generator]
    .filter((id): id is string => typeof id === 'string')
  const modelIds = [...new Set([...modelFields.keys(), ...bindingFields.keys()])]
  const models = modelIds.map((id): ModelRow => {
    const byProvider = bindingFields.get(id) ?? new Map<string, Map<string, ConfigField[]>>()
    const tableProviders = [...byProvider.keys()].sort()
    const served = runtimesByModel.get(id) ?? []
    const runtimeIds = new Set(served.map((runtime) => runtime.id))
    // A model set serves a model through providers that write no table for it.
    const providerNames = new Map<string, string>()
    for (const provider of tableProviders) providerNames.set(provider, providerTitles.get(provider) ?? provider)
    for (const runtime of served) {
      if (!providerNames.has(runtime.provider_id)) {
        providerNames.set(runtime.provider_id, providerTitles.get(runtime.provider_id) ?? runtime.provider)
      }
    }
    const parts: DrawerPart[] = [
      { label: '모델', fields: modelFields.get(id) ?? [] },
      // A binding table named after an expanded id (`glm-5-low`) says so.
      ...tableProviders.flatMap((provider) =>
        [...(byProvider.get(provider) ?? new Map<string, ConfigField[]>())]
          .sort(([a], [b]) => a.localeCompare(b))
          .map(([table, tableFields]) => ({
            label: table === id
              ? `${providerTitles.get(provider) ?? provider} 연결`
              : `${providerTitles.get(provider) ?? provider} 연결 · ${table}`,
            fields: tableFields,
          }))),
    ]
    return {
      key: `model:${id}`,
      id,
      providers: [...providerNames.values()],
      parts,
      ...counts(parts, stagedKeys),
      context: served.length > 0 ? Math.max(...served.map((runtime) => runtime.effective_max_context)) : null,
      imageInput: served.some((runtime) => runtime.supports_image_input === true),
      imageOutput: served.some((runtime) => runtime.supports_image_output === true),
      usage: laneRuntimeIds === null
        ? { kind: 'unknown' }
        : {
            kind: 'known',
            lanes: laneRuntimeIds.filter((ids) => ids.some((runtimeId) => runtimeIds.has(runtimeId))).length,
            isDefault: defaultRuntimeId !== null && runtimeIds.has(defaultRuntimeId),
            media: mediaRuntimeIds.some((runtimeId) => runtimeIds.has(runtimeId)),
          },
    }
  })
  // A provider counts the models it declares (a binding table the file turns
  // off with `enabled = false` does not) and the models its runtimes run,
  // which brings in a model set's models. A declared binding that does not
  // build (a missing credential) still counts: the row is where to fix it.
  const modelsPerProvider = new Map<string, Set<string>>()
  const servedBy = (provider: string, model: string) => {
    const set = modelsPerProvider.get(provider) ?? new Set<string>()
    set.add(model)
    modelsPerProvider.set(provider, set)
  }
  const turnedOff = (tableFields: readonly ConfigField[]) =>
    tableFields.some((field) => field.key === 'enabled' && field.current_value === false)
  for (const [model, byProvider] of bindingFields) {
    for (const [provider, byTable] of byProvider) {
      if ([...byTable.values()].some((tableFields) => !turnedOff(tableFields))) servedBy(provider, model)
    }
  }
  for (const runtime of resolved?.runtimes ?? []) servedBy(runtime.provider_id, runtime.model_table_id)
  const providers = [...providerFields.keys()].map((id): ProviderRow => {
    const parts = [{ label: '프로바이더', fields: providerFields.get(id) ?? [] }]
    return {
      key: `provider:${id}`,
      id,
      title: providerTitles.get(id) ?? id,
      parts,
      ...counts(parts, stagedKeys),
      models: resolved === null
        ? { kind: 'unknown' }
        : { kind: 'known', count: modelsPerProvider.get(id)?.size ?? 0 },
    }
  })
  // Rows a person changed come first, then by name.
  const byChangedThenId = (a: RowCommon, b: RowCommon) =>
    (b.changed > 0 ? 1 : 0) - (a.changed > 0 ? 1 : 0) || a.id.localeCompare(b.id)
  return { models: [...models].sort(byChangedThenId), providers: [...providers].sort(byChangedThenId) }
}
