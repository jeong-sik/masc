import {
  patchOpForField,
  type ConfigCategorySpec as ConfigCategory,
  type ConfigFieldSpec as ConfigField,
  type ConfigReloadScope as ReloadScope,
} from '../../api/config-schema'
import {
  RELOAD_SCOPE_COPY,
  SETTINGS_CATEGORY_COPY,
  resolveCopy,
  type SettingsCategoryKey,
  type UiLang,
} from '../../lib/copy'

export { patchOpForField }

/** The settings sections, in sidebar order. */
export const CANONICAL_SETTINGS_CATEGORIES: readonly { readonly id: SettingsCategoryKey; readonly title: string }[] = [
  { id: 'general', title: SETTINGS_CATEGORY_COPY.general.en },
  { id: 'keepers', title: SETTINGS_CATEGORY_COPY.keepers.en },
  { id: 'sandbox', title: SETTINGS_CATEGORY_COPY.sandbox.en },
  { id: 'voice', title: SETTINGS_CATEGORY_COPY.voice.en },
  { id: 'board_memory_candle', title: SETTINGS_CATEGORY_COPY.board_memory_candle.en },
]

export function settingsCategoryLabel(id: string, fallbackTitle: string, lang?: UiLang): string {
  if (id in SETTINGS_CATEGORY_COPY) {
    return resolveCopy(SETTINGS_CATEGORY_COPY[id as SettingsCategoryKey], lang)
  }
  return fallbackTitle
}

/**
 * The settings section each server category opens. The server's
 * `config_category` is a closed sum of these seven
 * (`config_category_to_string`, config_schema_projection.ml). A category id
 * outside it keeps its own section under the server's title. The Models screen
 * edits most of `runtime_providers` and `routing_failover`. What is left of the
 * first are integrations: the official clients, sign-in, MCP and secrets.
 */
const SERVER_CATEGORY_SECTION: Readonly<Record<string, SettingsCategoryKey>> = {
  observability_ops: 'general',
  runtime_providers: 'voice',
  routing_failover: 'keepers',
  keepers_autonomy: 'keepers',
  sandbox_infra: 'sandbox',
  economy_connectors: 'voice',
  memory_knowledge: 'board_memory_candle',
}

export function sectionOfServerCategory(cat: ConfigCategory): string {
  return SERVER_CATEGORY_SECTION[cat.id] ?? cat.id
}

/** Tables of runtime.toml that the Models screen edits, by the section id the server gives them
 *  (`classify_entity_metadata`, config_schema_projection.ml). */
const SECTIONS_ON_THE_MODELS_SCREEN: ReadonlySet<string> = new Set([
  'runtime:default', 'runtime:assignments', 'model_sets',
])

/** Whether the Models screen edits the field, so this page leaves it out. Every other table stays
 *  here, one the server has no category for included. */
function isOnTheModelsScreen(field: ConfigField): boolean {
  if (field.entity === null) return false
  const { entity } = field.entity
  switch (entity.kind) {
    case 'provider':
    case 'model':
    case 'binding':
    case 'lane':
    case 'exact_lane':
    case 'addon_lane':
      return true
    case 'section':
      return SECTIONS_ON_THE_MODELS_SCREEN.has(entity.id)
    case 'ssh_pool':
      return false
  }
}

export function settingsCategories(
  serverCategories: readonly ConfigCategory[],
): readonly ConfigCategory[] {
  const buckets = new Map<string, { title: string; fields: ConfigField[] }>()
  for (const c of CANONICAL_SETTINGS_CATEGORIES) {
    buckets.set(c.id, { title: c.title, fields: [] })
  }

  for (const cat of serverCategories) {
    const mappedId = sectionOfServerCategory(cat)
    const fields = cat.fields.filter((field) => !isOnTheModelsScreen(field))
    const existing = buckets.get(mappedId)
    if (existing) {
      existing.fields.push(...fields)
    } else {
      buckets.set(mappedId, { title: cat.title, fields })
    }
  }

  return [...buckets.entries()].map(([id, entry]) => ({
    id,
    title: entry.title,
    field_count: entry.fields.length,
    fields: entry.fields,
  }))
}

export function reloadScopeNotice(
  scope: ReloadScope,
  lang?: UiLang,
): { label: string; detail: string; tone: 'ok' | 'info' | 'warn' } {
  const entry = RELOAD_SCOPE_COPY[scope]
  return {
    label: resolveCopy(entry.label, lang),
    detail: resolveCopy(entry.detail, lang),
    tone: entry.tone,
  }
}
