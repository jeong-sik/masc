import type { ConfigCategorySpec, ConfigFieldSpec } from '../../api/config-schema'
import { resolveCopy, type UiLang } from '../../lib/copy'
import {
  EDITED_ON_CONNECTION_CARDS, KEEPER_HOSTS_TABLE, PAGE_OF_SERVER_CATEGORY, SETTINGS_PAGES, settingsGroupTitle,
  type SettingsPageId, type SettingsPageSpec, type SettingsSectionSpec,
} from './settings-catalog'
import { namedInKorean } from './settings-field-names'

export interface SettingsSection {
  readonly id: string
  readonly title: string
  readonly closed: boolean
  readonly note: string | null
  readonly fields: readonly ConfigFieldSpec[]
}

export interface SettingsPage {
  readonly id: SettingsPageId
  readonly title: string
  readonly about: string
  /** The heading it stands under in the menu. */
  readonly group: string | null
  readonly sections: readonly SettingsSection[]
  /** Every field of the sections, in the order the page lists them. */
  readonly fields: readonly ConfigFieldSpec[]
}

/** Tables of runtime.toml that the Models screen edits, by the section id the server gives them
 *  (`classify_entity_metadata`, config_schema_projection.ml). */
const SECTIONS_ON_THE_MODELS_SCREEN: ReadonlySet<string> = new Set(['runtime:default', 'runtime:assignments'])

/** Whether another screen or control edits the field, so these pages leave it out. */
function isEditedElsewhere(field: ConfigFieldSpec): boolean {
  if (EDITED_ON_CONNECTION_CARDS.has(field.full_key) || field.table.startsWith(`${KEEPER_HOSTS_TABLE}.`)) return true
  if (field.entity === null) return false
  const { entity } = field.entity
  switch (entity.kind) {
    case 'provider':
    case 'exact_lane':
    case 'addon_lane':
      return true
    case 'section':
      return SECTIONS_ON_THE_MODELS_SCREEN.has(entity.id)
    case 'ssh_pool':
      return false
  }
}

/** Keys the file writes above every table. */
const NO_TABLE_TITLE = { ko: '그 밖의 값', en: 'Other values' } as const

interface Holder {
  readonly page: SettingsPageId
  readonly section: SettingsSectionSpec
  readonly place: number
}

const HOLDERS: ReadonlyMap<string, Holder> = new Map(
  SETTINGS_PAGES.flatMap((page) => page.sections.flatMap((section: SettingsSectionSpec) =>
    section.holds.map((key, place) => [key, { page: page.id, section, place }] as const))),
)

/** The section that names the field's key, its table, or the nearest table above it. */
function holderOf(field: ConfigFieldSpec): { readonly key: string; readonly holder: Holder } | null {
  const own = HOLDERS.get(field.full_key)
  if (own) return { key: field.full_key, holder: own }
  for (let table = field.table; table !== ''; table = table.slice(0, Math.max(0, table.lastIndexOf('.')))) {
    const holder = HOLDERS.get(table)
    if (holder) return { key: table, holder }
  }
  return null
}

interface Bucket {
  readonly page: SettingsPageId
  readonly id: string
  readonly title: string
  readonly closed: boolean
  readonly note: string | null
  readonly order: number
  readonly fields: { readonly place: number; readonly field: ConfigFieldSpec }[]
}

/** Puts every field these pages edit under one page and one section. A table the workspace named itself, such as
 *  one SSH endpoint, gets a section of its own, so two endpoints never list the same names side by side. A table no
 *  section names goes last on the page of its server category, under the server's title. */
export function placeSettings(categories: readonly ConfigCategorySpec[], lang: UiLang): readonly SettingsPage[] {
  const buckets = new Map<string, Bucket>()
  const put = (bucket: Omit<Bucket, 'fields'>, place: number, spec: ConfigFieldSpec) => {
    const field = lang === 'ko' ? namedInKorean(spec) : spec
    const key = `${bucket.page}/${bucket.id}`
    const existing = buckets.get(key) ?? { ...bucket, fields: [] }
    existing.fields.push({ place, field })
    buckets.set(key, existing)
  }
  for (const category of categories) {
    for (const field of category.fields) {
      if (isEditedElsewhere(field)) continue
      const found = holderOf(field)
      if (found === null) {
        const page = PAGE_OF_SERVER_CATEGORY[category.id] ?? 'server'
        const below = field.table.indexOf('.')
        const title = field.table === ''
          ? resolveCopy(NO_TABLE_TITLE, lang)
          : `${field.entity?.title ?? field.table}${below < 0 || !field.entity ? '' : ` · ${field.table.slice(below + 1).replaceAll('"', '')}`}`
        put({ page, id: field.table, title, closed: true, note: null, order: Number.MAX_SAFE_INTEGER }, 0, field)
        continue
      }
      const { page, section, place } = found.holder
      const title = resolveCopy(section.title, lang)
      const order = SETTINGS_PAGES.find((spec) => spec.id === page)!.sections.findIndex((spec) => spec.id === section.id)
      const named = found.key !== field.full_key && found.key !== field.table
      put(named
        ? { page, id: field.table, title: `${title} · ${field.table.slice(found.key.length + 1).replaceAll('"', '')}`, closed: true, note: null, order }
        : { page, id: section.id, title, closed: section.closed ?? false, note: section.note ? resolveCopy(section.note, lang) : null, order }, place, field)
    }
  }
  return SETTINGS_PAGES.map((spec: SettingsPageSpec & { readonly id: SettingsPageId }) => {
    const group = settingsGroupTitle(spec.group)
    const sections = [...buckets.values()]
      .filter((bucket) => bucket.page === spec.id)
      .sort((a, b) => a.order - b.order)
      .map((bucket) => ({
        id: bucket.id,
        title: bucket.title,
        closed: bucket.closed,
        note: bucket.note,
        fields: [...bucket.fields].sort((a, b) => a.place - b.place).map(({ field }) => field),
      }))
    return {
      id: spec.id,
      title: resolveCopy(spec.title, lang),
      about: resolveCopy(spec.about, lang),
      group: group === null ? null : resolveCopy(group, lang),
      sections,
      fields: sections.flatMap((section) => section.fields),
    }
  })
}
