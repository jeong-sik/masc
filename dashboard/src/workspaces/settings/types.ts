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

export interface WorldConfigExportResponse {
  readonly ok: boolean
  readonly scope?: string
  readonly bundle?: unknown
  readonly persons_keepers?: readonly string[]
  readonly lock_warnings?: readonly unknown[]
  readonly error?: string
}

/** The seven settings sections, in sidebar order. */
export const CANONICAL_SETTINGS_CATEGORIES: readonly { readonly id: SettingsCategoryKey; readonly title: string }[] = [
  { id: 'general', title: SETTINGS_CATEGORY_COPY.general.en },
  { id: 'providers', title: SETTINGS_CATEGORY_COPY.providers.en },
  { id: 'routing', title: SETTINGS_CATEGORY_COPY.routing.en },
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
 * outside it keeps its own section under the server's title.
 */
const SERVER_CATEGORY_SECTION: Readonly<Record<string, SettingsCategoryKey>> = {
  observability_ops: 'general',
  runtime_providers: 'providers',
  routing_failover: 'routing',
  keepers_autonomy: 'keepers',
  sandbox_infra: 'sandbox',
  economy_connectors: 'voice',
  memory_knowledge: 'board_memory_candle',
}

export function sectionOfServerCategory(cat: ConfigCategory): string {
  return SERVER_CATEGORY_SECTION[cat.id] ?? cat.id
}

export function organizeCategoriesIntoSeven(
  serverCategories: readonly ConfigCategory[],
): readonly ConfigCategory[] {
  const buckets = new Map<string, { title: string; fields: ConfigField[] }>()
  for (const c of CANONICAL_SETTINGS_CATEGORIES) {
    buckets.set(c.id, { title: c.title, fields: [] })
  }

  for (const cat of serverCategories) {
    const mappedId = sectionOfServerCategory(cat)
    const existing = buckets.get(mappedId)
    if (existing) {
      existing.fields.push(...cat.fields)
    } else {
      buckets.set(mappedId, { title: cat.title, fields: [...cat.fields] })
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
