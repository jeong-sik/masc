/**
 * Moving settings between servers
 * (RFC a-servers-settings-move-in-one-file):
 * what can go into the settings file (GET /api/v1/settings/transfer/items),
 * the file itself (POST /api/v1/settings/transfer/export), what a file would do
 * on this server (POST /api/v1/settings/transfer/preview), and writing the
 * chosen documents of it (POST /api/v1/settings/transfer/apply).
 */

import { apiMutate, apiReadOnce } from '../core/transport'
import { readRepeat, type ScheduleRepeat } from '../lib/schedule-repeat'
import { asString } from '../lib/json-coerce'
import { isRecord } from '../lib/type-guards'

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
  | { readonly kind: 'next_due'; readonly dueAt: string }
  | { readonly kind: 'goals_dropped'; readonly goals: readonly string[] }
  | { readonly kind: 'tables_of_this_server'; readonly tables: readonly string[] }
  | { readonly kind: 'key_files_of_this_server'; readonly providers: readonly string[] }
  | { readonly kind: 'settings_left_out'; readonly settings: readonly string[] }

/** What an account of runtime.toml needs from the machine and does not find. */
export type AccountNotReady =
  | { readonly provider: string; readonly missing: 'key_file' }
  | { readonly provider: string; readonly missing: 'environment'; readonly variable: string }
  | { readonly provider: string; readonly missing: 'login' }

/** What the operator should know of a document. */
export type PlanNote = { readonly kind: 'accounts_not_ready'; readonly accounts: readonly AccountNotReady[] }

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

function decodeItemName(raw: unknown): SettingsItem {
  const item = SETTINGS_ITEMS.find((known) => known === raw)
  if (item === undefined) throw new Error('Expected a settings item this dashboard knows')
  return item
}

function decodeItem(row: unknown): TransferItem {
  if (!isRecord(row)) throw new Error('Expected a settings item')
  return { item: decodeItemName(row.item), holding: decodeHolding(row) }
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
    case 'next_due':
      return { kind: raw.kind, dueAt: decodeText(raw.due_at, 'when it is next due') }
    case 'goals_dropped':
      return { kind: raw.kind, goals: decodeTexts(raw.goals, 'Goal ids') }
    case 'key_files_of_this_server':
      return { kind: raw.kind, providers: decodeTexts(raw.providers, 'the providers') }
    case 'tables_of_this_server':
      return { kind: raw.kind, tables: decodeTexts(raw.tables, 'table names') }
    case 'settings_left_out':
      return { kind: raw.kind, settings: decodeTexts(raw.settings, 'the names of settings') }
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
  if (!isRecord(raw) || raw.kind !== 'accounts_not_ready') throw new Error('Expected a known note')
  return { kind: raw.kind, accounts: decodeList(raw.accounts, 'the accounts', decodeAccountNotReady) }
}

function decodePlanRow(row: unknown): PlanRow {
  if (!isRecord(row)) throw new Error('Expected a row of the preview')
  return {
    item: decodeItemName(row.item),
    name: decodeText(row.name, 'a document name'),
    standing: decodeStanding(row.standing),
    seen: row.seen === null ? null : decodeText(row.seen, 'what the row was compared with'),
    changes: decodeList(row.changes, 'the changes', decodeChange),
    notes: decodeList(row.notes, 'the notes', decodeNote),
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

/** A same-workspace edit. Messages, return channels and the arguments of direct Add-on actions stay on the server. */
export const WORKFLOW_ITEMS = [
  'patches', 'schedules', 'lane_subscriptions', 'lane_addons', 'runtime', 'groups', 'keepers',
] as const satisfies readonly SettingsItem[]
export type WorkflowItem = (typeof WORKFLOW_ITEMS)[number]

export interface WorkflowSchedule {
  readonly id: string
  readonly keeper: string
  readonly delivery: 'queue' | 'patchbay'
  readonly urgency: string | null
  readonly hasReply: boolean
  readonly repeat: Exclude<ScheduleRepeat, { kind: 'one_shot' }>
}

export type DraftWake = 'now' | 'at_tick' | 'carry'

interface WorkflowExport {
  readonly schedules: readonly WorkflowSchedule[]
  readonly toml: string
  readonly omitted: number
  readonly warnings: readonly string[]
}

function workflowSchedule(raw: unknown): WorkflowSchedule {
  if (!isRecord(raw) || typeof raw.has_reply !== 'boolean'
      || (raw.delivery !== 'queue' && raw.delivery !== 'patchbay')
      || typeof raw.id !== 'string' || !raw.id.trim()) throw new Error('Expected a recurring wake')
  const repeat = readRepeat(raw.recurrence)
  if (!repeat || repeat.kind === 'one_shot') throw new Error('Expected a recurrence')
  return {
    repeat, id: raw.id, keeper: decodeText(raw.keeper, 'Keeper'), delivery: raw.delivery,
    hasReply: raw.has_reply, urgency: raw.urgency === null ? null : decodeText(raw.urgency, 'urgency'),
  }
}

function workflowFile(raw: unknown): string {
  if (!isRecord(raw) || raw.ok !== true || typeof raw.toml !== 'string' || !raw.toml.trim()) {
    throw new Error('Expected a workflow file')
  }
  return raw.toml
}

export function draftWorkflow(patch: string, wake: DraftWake, targets: readonly WorkflowSchedule[], signal: AbortSignal) {
  const schedules = targets.map(({ id, keeper }) => ({ id, keeper }))
  return apiReadOnce<string>(
    { method: 'POST', path: '/api/v1/settings/workflow/draft', body: { patch, wake, schedules }, cache: 'no-store' },
    { decode: workflowFile, signal },
  )
}

export interface WorkflowOutput {
  readonly patch_only?: boolean
  readonly installation_id: string
  readonly output: string
  readonly run_id: string
  readonly enabled: boolean
}

export interface OutputOptions {
  readonly unreadable: number
  readonly outputs: readonly WorkflowOutput[]
  readonly keepers: readonly string[]
}

export interface OutputDraft {
  readonly target: WorkflowOutput
  readonly patch: string
  readonly keeper: string
  readonly instructions: string
}

export function workflowOutputOptions(signal: AbortSignal) {
  return apiReadOnce<OutputOptions>(
    { method: 'POST', path: '/api/v1/settings/workflow/output-options', body: {}, cache: 'no-store' },
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.ok !== true) throw new Error('Expected installed outputs')
        const unreadable = raw.unreadable === undefined ? 0 : raw.unreadable
        if (typeof unreadable !== 'number' || !Number.isSafeInteger(unreadable) || unreadable < 0) {
          throw new Error('Expected a count of unavailable outputs')
        }
        const outputs = decodeList(raw.outputs, 'assigned outputs', row => {
          if (!isRecord(row) || typeof row.enabled !== 'boolean'
              || (row.patch_only !== undefined && typeof row.patch_only !== 'boolean')) {
            throw new Error('Expected a model assignment and its routing policy')
          }
          return {
            ...(row.patch_only === undefined ? {} : { patch_only: row.patch_only }),
            installation_id: decodeText(row.installation_id, 'installation'),
            output: decodeText(row.output, 'output'),
            run_id: decodeText(row.run_id, 'run'),
            enabled: row.enabled,
          }
        })
        const keepers = decodeTexts(raw.keepers, 'hosts')
        const keys = outputs.map(o => JSON.stringify([o.installation_id, o.output]))
        if (new Set(keys).size !== outputs.length || new Set(keepers).size !== keepers.length) {
          throw new Error('Repeated output or host')
        }
        return { outputs, keepers, unreadable }
      },
    },
  )
}

export function draftWorkflowOutput({ target, patch, keeper, instructions }: OutputDraft, signal: AbortSignal) {
  return apiReadOnce<string>(
    { method: 'POST', path: '/api/v1/settings/workflow/output-draft', cache: 'no-store',
      body: { ...target, patch, keeper, instructions } },
    { decode: workflowFile, signal },
  )
}

export function exportWorkflow(items: readonly WorkflowItem[], signal: AbortSignal) {
  return apiReadOnce<WorkflowExport>(
    { method: 'POST', path: '/api/v1/settings/workflow/export', body: { items }, cache: 'no-store' },
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || typeof raw.omitted !== 'number' || !Number.isSafeInteger(raw.omitted) || raw.omitted < 0) {
          throw new Error('Expected a workflow file')
        }
        const schedules = decodeList(raw.schedules, 'recurring wakes', workflowSchedule)
        if (new Set(schedules.map(row => row.id)).size !== schedules.length) throw new Error('Repeated schedule')
        return {
          toml: workflowFile(raw), omitted: raw.omitted, schedules,
          warnings: decodeTexts(raw.lock_warnings, 'lock warnings'),
        }
      },
    },
  )
}

interface WorkflowPatch {
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  readonly cables: number
}

export type WorkflowGroup = Exclude<WorkflowItem, 'schedules'> | 'queue_wakes' | 'patchbay_wakes' | 'addon_schedules'

export interface WorkflowRow extends PlanRow {
  readonly saveGroup: WorkflowGroup
  readonly patch?: WorkflowPatch
}

function workflowRow(raw: unknown): WorkflowRow {
  if (!isRecord(raw)) throw new Error('Expected a workflow row')
  const row = decodePlanRow(raw)
  const item = WORKFLOW_ITEMS.find(key => key === row.item)
  const saveGroup = raw.save_group
  if (item === 'schedules') {
    if (saveGroup !== 'queue_wakes' && saveGroup !== 'patchbay_wakes' && saveGroup !== 'addon_schedules') {
      throw new Error('Expected a schedule destination')
    }
    return { ...row, saveGroup }
  }
  if (!item || saveGroup !== item) throw new Error('Unexpected workflow group')
  if (item === 'runtime' && row.name !== 'runtime.addon_exact_lanes') throw new Error('Unexpected runtime settings')
  return { ...row, saveGroup: item }
}

export function previewWorkflow(toml: string, signal: AbortSignal) {
  return apiReadOnce<readonly WorkflowRow[]>(
    { method: 'POST', path: '/api/v1/settings/workflow/preview', body: { toml }, cache: 'no-store' },
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.ok !== true) throw new Error('Expected the workflow preview')
        const patches = new Map<string, WorkflowPatch>()
        for (const entry of decodeList(raw.patches, 'patches', value => value)) {
          if (!isRecord(entry) || typeof entry.enabled !== 'boolean' || typeof entry.operator_authority !== 'boolean'
              || typeof entry.cables !== 'number' || !Number.isSafeInteger(entry.cables) || entry.cables < 0) {
            throw new Error('Expected a patch summary')
          }
          const name = decodeText(entry.name, 'patch name')
          if (patches.has(name)) throw new Error('Repeated patch')
          patches.set(name, { enabled: entry.enabled, cables: entry.cables, operatorAuthority: entry.operator_authority })
        }
        const rows = decodeList(raw.rows, 'workflow rows in save order', workflowRow)
        const names = new Set<string>()
        for (const row of rows) {
          const key = row.item + '/' + row.name
          if (names.has(key)) throw new Error('Repeated workflow row')
          names.add(key)
        }
        return rows.map(row => {
          if (row.item !== 'patches' || row.standing.kind === 'refused') return row
          const patch = patches.get(row.name)
          if (!patch) throw new Error('Missing patch summary')
          return { ...row, patch }
        })
      },
    },
  )
}

export function applyWorkflow(toml: string, rows: readonly PlanRow[], signal: AbortSignal) {
  return apiMutate<readonly AppliedRow[]>(
    'POST', '/api/v1/settings/workflow/apply',
    { toml, selected: rows.map(({ item, name, seen }) => ({ item, name, seen })) },
    { decode: (raw) => {
      if (!isRecord(raw) || raw.ok !== true) throw new Error('Expected the workflow outcomes')
      const outcomes = decodeApplied(raw)
      const remaining = new Set(rows.map((row) => row.item + '/' + row.name))
      for (const row of outcomes) {
        if (!remaining.delete(row.item + '/' + row.name)) throw new Error('Unexpected workflow outcome')
      }
      if (remaining.size) throw new Error('Missing workflow outcome')
      return outcomes
    }, signal },
  )
}
