/**
 * Moving settings between servers
 * (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off):
 * what can go into the settings file (GET /api/v1/settings/transfer/items),
 * the file itself (POST /api/v1/settings/transfer/export), what a file would do
 * on this server (POST /api/v1/settings/transfer/preview), and writing the
 * chosen documents of it (POST /api/v1/settings/transfer/apply).
 */

import { apiMutate, apiReadOnce } from '../core/transport'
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

/** What an import would do with one document of the file. */
export type Standing =
  | { readonly kind: 'add' }
  | { readonly kind: 'same' }
  | { readonly kind: 'change'; readonly diff: string }
  | { readonly kind: 'refused'; readonly reason: string }

/** How the written document would differ from the one in the file. */
export type ArrivalChange =
  | { readonly kind: 'patch_enabled' | 'addon_enabled' | 'auto_sync'; readonly enabled: boolean }
  | { readonly kind: 'next_due'; readonly dueAt: string }
  | { readonly kind: 'activation_mode'; readonly mode: string | null }
  | { readonly kind: 'goals_dropped'; readonly goals: readonly string[] }
  | { readonly kind: 'tables_of_this_server'; readonly tables: readonly string[] }
  | { readonly kind: 'key_files_of_this_server'; readonly providers: readonly string[] }

/** What an account of runtime.toml needs from the machine and does not find. */
export type AccountNotReady =
  | { readonly provider: string; readonly missing: 'key_file' }
  | { readonly provider: string; readonly missing: 'environment'; readonly variable: string }
  | { readonly provider: string; readonly missing: 'login' }

/** What the operator should look at before taking the document. */
export type PlanNote =
  | { readonly kind: 'needs_group'; readonly group: string }
  | { readonly kind: 'needs_services'; readonly services: readonly string[] }
  | { readonly kind: 'allows_every_tool' }
  | { readonly kind: 'everyone_reads_transcripts' }
  | { readonly kind: 'approval_rules_off' }
  | { readonly kind: 'runs_without_asking' }
  | { readonly kind: 'already_registered' }
  | { readonly kind: 'starts_at_once' }
  | { readonly kind: 'accounts_not_ready'; readonly accounts: readonly AccountNotReady[] }

export interface PlanRow {
  readonly item: SettingsItem
  readonly name: string
  readonly standing: Standing
  /** Which text of this server the row was compared with. An apply sends it back. */
  readonly seen: string | null
  readonly changes: readonly ArrivalChange[]
  readonly notes: readonly PlanNote[]
}

/** What became of a chosen document. */
export type Outcome =
  | { readonly kind: 'written' }
  | { readonly kind: 'unchanged' }
  | { readonly kind: 'conflict' }
  | { readonly kind: 'refused'; readonly reason: string }
  | { readonly kind: 'unconfirmed'; readonly reason: string }

export interface AppliedRow {
  readonly item: SettingsItem
  readonly name: string
  readonly outcome: Outcome
}

export function decodeText(raw: unknown, what: string): string {
  const text = asString(raw)
  if (text === undefined) throw new Error(`Expected ${what}`)
  return text
}

export function decodeList<T>(raw: unknown, what: string, decode: (row: unknown) => T): readonly T[] {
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

function decodeItemName(raw: unknown): SettingsItem {
  const item = SETTINGS_ITEMS.find((known) => known === raw)
  if (item === undefined) throw new Error('Expected a settings item this dashboard knows')
  return item
}

function decodeItem(row: unknown): TransferItem {
  if (!isRecord(row) || typeof row.selected_by_default !== 'boolean') throw new Error('Expected a settings item')
  return {
    item: decodeItemName(row.item),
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

const decodeTexts = (raw: unknown, what: string) => decodeList(raw, what, (row) => decodeText(row, what))

function decodeStanding(raw: unknown): Standing {
  if (!isRecord(raw)) throw new Error('Expected what an import would do')
  switch (raw.kind) {
    case 'add':
    case 'same':
      return { kind: raw.kind }
    case 'change':
      return { kind: raw.kind, diff: decodeText(raw.diff, 'a diff') }
    case 'refused':
      return { kind: raw.kind, reason: decodeText(raw.reason, 'why it is refused') }
    default:
      throw new Error('Expected a known answer for a document')
  }
}

function decodeChange(raw: unknown): ArrivalChange {
  if (!isRecord(raw)) throw new Error('Expected how the document changes')
  switch (raw.kind) {
    case 'patch_enabled':
    case 'addon_enabled':
    case 'auto_sync':
      if (typeof raw.enabled !== 'boolean') throw new Error('Expected whether the switch is on')
      return { kind: raw.kind, enabled: raw.enabled }
    case 'next_due':
      return { kind: raw.kind, dueAt: decodeText(raw.due_at, 'when it is next due') }
    case 'activation_mode':
      return { kind: raw.kind, mode: raw.mode === null ? null : decodeText(raw.mode, 'a mode') }
    case 'goals_dropped':
      return { kind: raw.kind, goals: decodeTexts(raw.goals, 'Goal ids') }
    case 'key_files_of_this_server':
      return { kind: raw.kind, providers: decodeTexts(raw.providers, 'the providers') }
    case 'tables_of_this_server':
      return { kind: raw.kind, tables: decodeTexts(raw.tables, 'table names') }
    default:
      throw new Error('Expected a known change of a document')
  }
}

function decodeAccountNotReady(raw: unknown): AccountNotReady {
  if (!isRecord(raw)) throw new Error('Expected an account')
  const provider = decodeText(raw.provider, 'a provider')
  switch (raw.missing) {
    case 'key_file':
    case 'login':
      return { provider, missing: raw.missing }
    case 'environment':
      return { provider, missing: raw.missing, variable: decodeText(raw.variable, 'a variable') }
    default:
      throw new Error('Expected what the account does not have')
  }
}

function decodeNote(raw: unknown): PlanNote {
  if (!isRecord(raw)) throw new Error('Expected what to look at')
  switch (raw.kind) {
    case 'accounts_not_ready':
      return { kind: raw.kind, accounts: decodeList(raw.accounts, 'the accounts', decodeAccountNotReady) }
    case 'needs_group':
      return { kind: raw.kind, group: decodeText(raw.group, 'a group') }
    case 'needs_services':
      return { kind: raw.kind, services: decodeTexts(raw.services, 'services') }
    case 'allows_every_tool':
    case 'everyone_reads_transcripts':
    case 'approval_rules_off':
    case 'already_registered':
    case 'starts_at_once':
    case 'runs_without_asking':
      return { kind: raw.kind }
    default:
      throw new Error('Expected a known point to look at')
  }
}

function decodePlanRow(row: unknown): PlanRow {
  if (!isRecord(row)) throw new Error('Expected a row of the preview')
  return {
    item: decodeItemName(row.item),
    name: decodeText(row.name, 'a document name'),
    standing: decodeStanding(row.standing),
    seen: row.seen === null ? null : decodeText(row.seen, 'what the row was compared with'),
    changes: decodeList(row.changes, 'the changes', decodeChange),
    notes: decodeList(row.notes, 'the points to look at', decodeNote),
  }
}

function decodePlan(raw: unknown): readonly PlanRow[] {
  if (!isRecord(raw)) throw new Error('Expected the preview')
  return decodeList(raw.rows, 'the rows of the preview', decodePlanRow)
}

export function decodeOutcome(raw: unknown): Outcome {
  if (!isRecord(raw)) throw new Error('Expected what became of a document')
  switch (raw.kind) {
    case 'written':
    case 'unchanged':
    case 'conflict':
      return { kind: raw.kind }
    case 'refused':
    case 'unconfirmed':
      return { kind: raw.kind, reason: decodeText(raw.reason, 'a reason') }
    default:
      throw new Error('Expected a known outcome')
  }
}

function decodeApplied(raw: unknown): readonly AppliedRow[] {
  if (!isRecord(raw)) throw new Error('Expected the outcomes')
  return decodeList(raw.rows, 'the outcomes', (row) => {
    if (!isRecord(row)) throw new Error('Expected an outcome')
    return {
      item: decodeItemName(row.item),
      name: decodeText(row.name, 'a document name'),
      outcome: decodeOutcome(row.outcome),
    }
  })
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

/** `bundle` is the settings file as it was read. The server judges it. */
export function previewSettings(bundle: unknown, signal?: AbortSignal) {
  return apiReadOnce<readonly PlanRow[]>(
    { method: 'POST', path: '/api/v1/settings/transfer/preview', body: { bundle }, cache: 'no-store' },
    { decode: decodePlan, signal },
  )
}

/** Writes the chosen rows of a preview of the same `bundle`. */
export function applySettings(bundle: unknown, rows: readonly PlanRow[], signal?: AbortSignal) {
  return apiMutate<readonly AppliedRow[]>(
    'POST',
    '/api/v1/settings/transfer/apply',
    { bundle, selected: rows.map(({ item, name, seen }) => ({ item, name, seen })) },
    { decode: decodeApplied, signal },
  )
}
