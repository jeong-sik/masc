/**
 * Moving settings between servers
 * (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off):
 * what can go into the settings file (GET /api/v1/settings/transfer/items) and
 * the file itself (POST /api/v1/settings/transfer/export).
 */

import { apiReadOnce } from '../core/transport'
import { asString, isRecord } from '../components/common/normalize'

/** `Settings_item.to_string`, in the order an import writes them. */
export const SETTINGS_ITEMS = [
  'identity_overrides',
  'groups',
  'runtime',
  'prompt_overrides',
  'skills',
  'keepers',
  'patches',
  'lane_addons',
  'candle_policy',
  'live_parameters',
  'repositories',
  'presets',
  'approval_modes',
  'lane_subscriptions',
  'channel_bindings',
  'schedules',
] as const

export type SettingsItem = (typeof SETTINGS_ITEMS)[number]

/** What the item holds now, or why it cannot be exported. */
export type ItemHolding =
  | { readonly kind: 'documents'; readonly count: number }
  | { readonly kind: 'unreadable'; readonly message: string }

export interface TransferItem {
  readonly item: SettingsItem
  readonly selectedByDefault: boolean
  /** Its rows are taken only after their Keepers run on the other server. */
  readonly afterKeepersStart: boolean
  readonly holding: ItemHolding
}

/** Where the file may hold a secret the server can point at. */
export type SecretPlace =
  | { readonly kind: 'provider_inline_key'; readonly provider: string }
  | { readonly kind: 'provider_header'; readonly provider: string; readonly header: string }
  | { readonly kind: 'repository_url'; readonly repository: string }

export interface LeftOut {
  readonly path: string
  readonly reason: 'persons_own' | 'not_recognized'
}

export interface SettingsExport {
  /** The settings file, kept as the server wrote it. */
  readonly bundle: Readonly<Record<string, unknown>>
  readonly leftOut: readonly LeftOut[]
  readonly secretPlaces: readonly SecretPlace[]
  readonly lockWarnings: readonly string[]
}

function decodeText(raw: unknown, what: string): string {
  const text = asString(raw)
  if (text === undefined) throw new Error(`Expected ${what}`)
  return text
}

function decodeList<T>(raw: unknown, what: string, decode: (row: unknown) => T): readonly T[] {
  if (!Array.isArray(raw)) throw new Error(`Expected ${what}`)
  return raw.map(decode)
}

function decodeHolding(row: Record<string, unknown>): ItemHolding {
  if (typeof row.documents === 'number' && row.error === null) return { kind: 'documents', count: row.documents }
  if (row.documents === null) return { kind: 'unreadable', message: decodeText(row.error, 'why the item does not read') }
  throw new Error('Expected how many documents the item holds')
}

function decodeRound(raw: unknown): boolean {
  if (raw === 'first') return false
  if (raw === 'after_keepers_start') return true
  throw new Error('Expected the round of the item')
}

function decodeItem(row: unknown): TransferItem {
  if (!isRecord(row) || typeof row.selected_by_default !== 'boolean') throw new Error('Expected a settings item')
  const item = SETTINGS_ITEMS.find((known) => known === row.item)
  if (item === undefined) throw new Error('Expected a settings item this dashboard knows')
  return {
    item,
    selectedByDefault: row.selected_by_default,
    afterKeepersStart: decodeRound(row.round),
    holding: decodeHolding(row),
  }
}

function decodeItems(raw: unknown): readonly TransferItem[] {
  if (!isRecord(raw)) throw new Error('Expected the settings items')
  return decodeList(raw.items, 'the settings items', decodeItem)
}

function decodeSecretPlace(row: unknown): SecretPlace {
  if (!isRecord(row)) throw new Error('Expected where a secret may be')
  switch (row.kind) {
    case 'provider_inline_key':
      return { kind: row.kind, provider: decodeText(row.provider, 'a provider') }
    case 'provider_header':
      return { kind: row.kind, provider: decodeText(row.provider, 'a provider'), header: decodeText(row.header, 'a header') }
    case 'repository_url':
      return { kind: row.kind, repository: decodeText(row.repository, 'a repository') }
    default:
      throw new Error('Expected a known place of a secret')
  }
}

function decodeLeftOut(row: unknown): LeftOut {
  if (!isRecord(row) || (row.reason !== 'persons_own' && row.reason !== 'not_recognized')) {
    throw new Error('Expected what was left out and why')
  }
  return { path: decodeText(row.path, 'a path'), reason: row.reason }
}

function decodeExport(raw: unknown): SettingsExport {
  if (!isRecord(raw) || !isRecord(raw.bundle)) throw new Error('Expected the settings file')
  return {
    bundle: raw.bundle,
    leftOut: decodeList(raw.bundle.left_out, 'what was left out', decodeLeftOut),
    secretPlaces: decodeList(raw.secret_places, 'where secrets may be', decodeSecretPlace),
    lockWarnings: decodeList(raw.lock_warnings, 'the lock warnings', (row) => decodeText(row, 'a warning')),
  }
}

export function loadTransferItems(signal?: AbortSignal) {
  return apiReadOnce<readonly TransferItem[]>(
    { method: 'GET', path: '/api/v1/settings/transfer/items', cache: 'no-store' },
    { decode: decodeItems, signal },
  )
}

export function exportSettings(items: readonly SettingsItem[], signal?: AbortSignal) {
  return apiReadOnce<SettingsExport>(
    { method: 'POST', path: '/api/v1/settings/transfer/export', body: { items }, cache: 'no-store' },
    { decode: decodeExport, signal },
  )
}
