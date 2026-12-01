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
  readonly lock_warnings?: readonly unknown[]
  readonly error?: string
}

/**
 * TUI v2.6 canonical 7 settings categories (#6).
 * Server categories matching by id or title are merged cleanly; any extra server
 * category is preserved rather than dropped.
 */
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

const CANONICAL_CATEGORY_IDS: ReadonlySet<string> = new Set(CANONICAL_SETTINGS_CATEGORIES.map((c) => c.id))

/**
 * Closed server category ID map matching `server_dashboard_http_candle_config.ml`
 * and `wire_config.ml:config_category_of_string`.
 */
const SERVER_CATEGORY_ID_MAP: Readonly<Record<string, string>> = {
  general_ui: 'general',
  general_server: 'general',
  observability_ops: 'general',
  providers_models: 'providers',
  providers_accounts: 'providers',
  runtime_providers: 'providers',
  routing_failover: 'routing',
  runtime_cascades: 'routing',
  runtime_media: 'routing',
  media: 'routing',
  keepers_companies: 'keepers',
  keepers_fleet: 'keepers',
  keepers_autonomy: 'keepers',
  sandbox_ssh: 'sandbox',
  sandbox_ssh_microvm: 'sandbox',
  sandbox_infra: 'sandbox',
  voice_integrations: 'voice',
  voice_audio: 'voice',
  connectors: 'voice',
  economy_connectors: 'voice',
  board_memory_candle: 'board_memory_candle',
  memory_librarian: 'board_memory_candle',
  board_candle: 'board_memory_candle',
  memory_knowledge: 'board_memory_candle',
}

export function matchCanonicalCategoryId(cat: ConfigCategory): string {
  const id = cat.id.trim().toLowerCase()
  if (CANONICAL_CATEGORY_IDS.has(id)) return id
  const mapped = SERVER_CATEGORY_ID_MAP[id]
  if (mapped) return mapped
  const title = cat.title.toLowerCase()
  if (id.includes('general') || title.includes('general') || /\bui\b/.test(title)) return 'general'
  if (id.includes('provider') || title.includes('provider') || title.includes('model')) return 'providers'
  if (id.includes('rout') || id.includes('lane') || id.includes('failover') || title.includes('routing')) return 'routing'
  if (id.includes('keeper') || id.includes('compan') || title.includes('keeper')) return 'keepers'
  if (id.includes('sandbox') || id.includes('ssh') || id.includes('docker') || title.includes('sandbox')) return 'sandbox'
  if (id.includes('voice') || id.includes('integrat') || id.includes('gate') || title.includes('voice')) return 'voice'
  if (id.includes('board') || id.includes('memory') || id.includes('candle') || title.includes('candle')) return 'board_memory_candle'
  return cat.id
}

export function organizeCategoriesIntoSeven(
  serverCategories: readonly ConfigCategory[],
): readonly ConfigCategory[] {
  const buckets = new Map<string, { title: string; fields: ConfigField[] }>()
  for (const c of CANONICAL_SETTINGS_CATEGORIES) {
    buckets.set(c.id, { title: c.title, fields: [] })
  }

  for (const cat of serverCategories) {
    const mappedId = matchCanonicalCategoryId(cat)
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
