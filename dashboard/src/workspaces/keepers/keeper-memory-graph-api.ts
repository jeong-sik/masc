/**
 * Strict wire decoders and fetchers for Keeper Memory OS multi-node graph,
 * category provenance, merge pipeline, and live internals.
 *
 * Kept strictly standalone from `keepers-api.ts` / `keepers/types.ts` so full
 * `basis`, `origin`, `events`, `merged_from`, `activity.events[].before/after`,
 * and live `compaction.observations_count` / `pending_molt_categories` are
 * decoded without silent defaults or dead legacy fields.
 */

import { apiGet, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import {
  normalizeCategory,
  parseActivityEventKind,
  type FactDerivationLink,
  type KeeperActivityFactRef,
  type KeeperFactBasis,
  type KeeperGraphEvent,
  type KeeperGraphFact,
  type KeeperGraphInvalidation,
} from '../knowledge/memory-graph-model'
import type { SourceBoundMemoryBranch } from './types'

export interface RichOrdinaryMemoryFact {
  readonly memory_id: string
  readonly claim: string
  readonly category: string
  readonly origin: string | null
  readonly first_seen: number
  readonly last_seen: number
  readonly basis: KeeperFactBasis
  readonly merged_from: readonly string[]
  readonly retrieved_count: number
  readonly searchTurns?: readonly MemorySearchTurn[]
  readonly revised_from: readonly string[]
}

export interface MemorySearchTurn {
  readonly turn_ref: string
  readonly recorded_at: number
  readonly count: number
}

type MemorySearchHistory = 'available' | 'partial' | 'absent' | 'unavailable'

function searchHistoryStatus(raw: unknown): MemorySearchHistory | null {
  if (!isRecord(raw) || raw.source !== 'keeper_memory_search' || raw.scope !== 'current_decision_log') return null
  switch (raw.status) {
    case 'available': case 'partial': case 'absent': case 'unavailable': return raw.status
    default: return null
  }
}

function decodeSearchTurns(raw: unknown): readonly MemorySearchTurn[] | undefined {
  if (raw === undefined) return undefined
  if (!Array.isArray(raw)) throw new Error('기억 검색의 턴 기록을 읽을 수 없습니다.')
  const seen = new Set<string>()
  return raw.map(row => {
    if (!isRecord(row) || typeof row.turn_ref !== 'string' || !row.turn_ref.trim() || seen.has(row.turn_ref)
        || typeof row.recorded_at !== 'number' || !Number.isFinite(row.recorded_at)
        || typeof row.count !== 'number' || !Number.isSafeInteger(row.count) || row.count < 1) {
      throw new Error('기억 검색의 턴 기록이 올바르지 않습니다.')
    }
    seen.add(row.turn_ref)
    return { turn_ref: row.turn_ref, recorded_at: row.recorded_at, count: row.count }
  })
}

export type RichOrdinaryMemoryBranch =
  | { readonly state: 'absent' }
  | { readonly state: 'read_error'; readonly read_error: string }
  | {
      readonly state: 'present'
      readonly revision: number
      /** A response bound to this Keeper, without display fallbacks. */
      readonly observedRevision?: number
      readonly snapshot_sha256: string
      readonly updated_at: number
      readonly facts: readonly RichOrdinaryMemoryFact[]
      readonly support_invalidations: readonly KeeperGraphInvalidation[]
    }

export interface KeeperMemoryFactsGraphData {
  readonly keeper: string
  readonly searchHistory: MemorySearchHistory | null
  readonly ordinary: RichOrdinaryMemoryBranch
  readonly source_bound: SourceBoundMemoryBranch
  readonly events_unreadable_lines: number
  readonly events_read_error: string | null
}

export interface KeeperMemoryInternalsLive {
  readonly keeper: string
  readonly compaction: {
    readonly present: boolean
    readonly epoch_count: number
    readonly archived_turns_count: number
    readonly anchor_bytes: number
    readonly latest_epoch_id: number | null
    readonly observations_count: number
    readonly covers_through_turn: string | null
    readonly archived_epochs_through: number | null
    readonly read_error: string | null
  }
  readonly canonical_turns: {
    readonly present: boolean
    readonly turn_count: number
    readonly latest_turn_id: string | null
    readonly compaction_watermark_seq: number | null
    readonly compaction_watermark_epoch: number | null
    readonly history_resets_count: number
    readonly read_error: string | null
  }
  readonly memory_digest: {
    readonly present: boolean
    readonly revision: number | null
    readonly digest_sha256: string | null
    readonly bytes: number
    readonly fact_count: number
    readonly derived_count: number
  }
  readonly librarian_molt: {
    readonly writer_kind: string
    readonly writer_state: unknown
    readonly pending_molt: unknown
    readonly pending_molt_categories: readonly string[]
    readonly available_acts: readonly string[]
  }
}

export interface KeeperMemoryJournalEntrySummary {
  readonly structural_id: string
  readonly ok: boolean
  readonly error?: string
  readonly recorded_at?: number
  readonly revision?: number
  readonly source_kind?: string
  readonly added?: number
  readonly removed?: number
  readonly retained?: number
  readonly invalidated?: number
}

export interface KeeperMemoryJournalGraphData {
  readonly keeper: string
  readonly returned: number
  readonly undecodable_lines: number
  readonly entries: readonly KeeperMemoryJournalEntrySummary[]
  readonly factCategories: ReadonlyMap<string, string>
  readonly activity: {
    readonly events: readonly KeeperGraphEvent[]
    readonly dropped_unknown_events: number
    readonly notes: readonly string[]
  } | null
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function asStr(v: unknown): string | null {
  if (typeof v !== 'string') return null
  const trimmed = v.trim()
  return trimmed.length > 0 ? trimmed : null
}

function asNum(v: unknown): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null
}

function asStringArray(v: unknown): readonly string[] {
  if (!Array.isArray(v)) return []
  return v.filter((x): x is string => typeof x === 'string' && x.trim().length > 0).map((x) => x.trim())
}

export function decodeFactOrigin(raw: unknown): string | null {
  if (typeof raw === 'string' && raw.trim()) return raw.trim()
  if (isRecord(raw)) {
    const kind = asStr(raw.kind)
    if (kind) return kind
  }
  return null
}

function decodePersonalScopeLabel(raw: unknown): string | null {
  if (typeof raw === 'string' && raw.trim()) return raw.trim()
  if (!isRecord(raw)) return null
  const dest = isRecord(raw.destination) ? raw.destination : null
  if (dest) {
    const kind = asStr(dest.kind)
    const channelId = asStr(dest.channel_id)
    if (kind && channelId) return `${kind}:#${channelId}`
    if (kind) return kind
  }
  const acct = isRecord(raw.account) ? raw.account : null
  if (acct) {
    const kind = asStr(acct.kind)
    const id = asStr(acct.id)
    if (kind && id) return `${kind}:${id}`
  }
  return null
}

/**
 * Strict decoder matching `Keeper_memory_os_types.basis_to_json`
 * (`lib/keeper/keeper_memory_os_types.ml:710-727`):
 * - `{"kind":"observed"}` -> transcript observed
 * - `{"kind":"observed","board":{"post_id":"...","comment_id":"..."}}` -> board observed
 * - `{"kind":"personal","scope":...,"message_ids":[...]}` -> personal scope observed
 * - `{"kind":"derived","derivations":[...]}` -> derived
 * Missing, malformed, or unrecognized payloads decode explicitly as `{ kind: 'unknown' }`
 * with zero silent fallback to `'observed'`.
 */
export function decodeFactBasis(raw: unknown): KeeperFactBasis {
  if (!isRecord(raw)) return { kind: 'unknown', rawKind: null }
  const kind = asStr(raw.kind)?.toLowerCase() ?? null
  if (kind === 'observed') {
    if (raw.board === undefined || raw.board === null) {
      return { kind: 'observed' }
    }
    if (!isRecord(raw.board)) {
      return { kind: 'unknown', rawKind: 'observed:invalid_board' }
    }
    const postId = asStr(raw.board.post_id)
    if (!postId) {
      return { kind: 'unknown', rawKind: 'observed:invalid_board' }
    }
    const rawComment = raw.board.comment_id
    if (rawComment !== undefined && rawComment !== null && asStr(rawComment) === null) {
      return { kind: 'unknown', rawKind: 'observed:invalid_board' }
    }
    return {
      kind: 'observed_board',
      postId,
      commentId: asStr(rawComment),
    }
  }
  if (kind === 'personal') {
    const scopeLabel = decodePersonalScopeLabel(raw.scope)
    if (!scopeLabel || !Array.isArray(raw.message_ids)) {
      return { kind: 'unknown', rawKind: 'personal:invalid' }
    }
    return {
      kind: 'personal',
      scopeLabel,
      messageIds: asStringArray(raw.message_ids),
    }
  }
  if (kind === 'derived') {
    if (!Array.isArray(raw.derivations)) {
      return { kind: 'unknown', rawKind: 'derived:invalid' }
    }
    const derivations: FactDerivationLink[] = []
    for (const d of raw.derivations) {
      if (!isRecord(d)) continue
      const ruleId = asStr(d.rule_id) ?? ''
      const premiseIds = asStringArray(d.premise_ids)
      if (premiseIds.length > 0) derivations.push({ ruleId, premiseIds })
    }
    if (derivations.length === 0) {
      return { kind: 'unknown', rawKind: 'derived:empty' }
    }
    return { kind: 'derived', derivations }
  }
  return { kind: 'unknown', rawKind: kind }
}

function decodeSourceBoundBranch(raw: unknown): SourceBoundMemoryBranch {
  if (!isRecord(raw)) return { state: 'read_error', read_error: 'invalid_source_bound_payload' }
  const err = asStr(raw.read_error)
  if (err) return { state: 'read_error', read_error: err }
  if (raw.present === false) return { state: 'absent' }
  if (raw.present === true) {
    const facts = Array.isArray(raw.facts)
      ? raw.facts.filter(isRecord).map((f) => ({
          claim: typeof f.claim === 'string' ? f.claim : '',
          first_seen: asNum(f.first_seen) ?? 0,
          path: asStr(f.path) ?? '',
          sha256: asStr(f.sha256) ?? '',
        }))
      : []
    const invalidations = Array.isArray(raw.invalidations)
      ? raw.invalidations.filter(isRecord).map((inv) => ({
          source_path: asStr(inv.source_path) ?? '',
          invalidated_at: asNum(inv.invalidated_at) ?? 0,
          reason: asStr(inv.reason) ?? 'source_changed',
        }))
      : []
    return {
      state: 'present',
      revision: asNum(raw.revision) ?? 0,
      updated_at: asNum(raw.updated_at) ?? 0,
      facts,
      invalidations,
    }
  }
  return { state: 'read_error', read_error: 'unrecognized_source_bound_discriminant' }
}

export function decodeKeeperMemoryFactsGraph(raw: unknown, keeper: string): KeeperMemoryFactsGraphData {
  const rec = isRecord(raw) ? raw : {}
  if (rec.keeper !== undefined && rec.keeper !== keeper) throw new Error('요청한 키퍼와 기억 기록의 소유자가 다릅니다.')
  const ordRaw = rec.ordinary
  let ordinary: RichOrdinaryMemoryBranch
  if (!isRecord(ordRaw)) {
    ordinary = { state: 'read_error', read_error: 'invalid_ordinary_memory_payload' }
  } else if (asStr(ordRaw.read_error)) {
    ordinary = { state: 'read_error', read_error: asStr(ordRaw.read_error)! }
  } else if (ordRaw.present === false) {
    ordinary = { state: 'absent' }
  } else if (ordRaw.present === true) {
    const facts: RichOrdinaryMemoryFact[] = Array.isArray(ordRaw.facts)
      ? ordRaw.facts.filter(isRecord).map((f) => {
          const ev = isRecord(f.events) ? f.events : null
          return {
            memory_id: asStr(f.memory_id) ?? '',
            claim: typeof f.claim === 'string' ? f.claim : '',
            category: asStr(f.category) ?? 'fact',
            origin: decodeFactOrigin(f.origin),
            first_seen: asNum(f.first_seen) ?? 0,
            last_seen: asNum(f.last_seen) ?? 0,
            basis: decodeFactBasis(f.basis),
            merged_from: asStringArray(f.merged_from),
            retrieved_count: ev ? (asNum(ev.retrieved_count) ?? 0) : 0,
            searchTurns: decodeSearchTurns(ev?.search_turns),
            revised_from: ev ? asStringArray(ev.revised_from) : [],
          }
        })
      : []
    const support_invalidations: KeeperGraphInvalidation[] = Array.isArray(ordRaw.support_invalidations)
      ? ordRaw.support_invalidations.filter(isRecord).map((inv) => ({
          memoryId: asStr(inv.memory_id) ?? '',
          claim: typeof inv.claim === 'string' ? inv.claim : '',
          missingPremiseIds: asStringArray(inv.missing_premise_ids),
        }))
      : []
    ordinary = {
      state: 'present',
      revision: asNum(ordRaw.revision) ?? 0,
      ...(rec.keeper === keeper && typeof ordRaw.revision === 'number'
        && Number.isSafeInteger(ordRaw.revision) && ordRaw.revision >= 0
        && Array.isArray(ordRaw.facts) && ordRaw.facts.every(f => isRecord(f)
          && typeof f.memory_id === 'string' && f.memory_id.length > 0 && typeof f.claim === 'string')
        ? { observedRevision: ordRaw.revision } : {}),
      snapshot_sha256: asStr(ordRaw.snapshot_sha256) ?? '',
      updated_at: asNum(ordRaw.updated_at) ?? 0,
      facts,
      support_invalidations,
    }
  } else {
    ordinary = { state: 'read_error', read_error: 'unrecognized_ordinary_memory_discriminant' }
  }

  return {
    keeper: asStr(rec.keeper) ?? keeper,
    searchHistory: searchHistoryStatus(rec.search_history),
    ordinary,
    source_bound: decodeSourceBoundBranch(rec.source_bound),
    events_unreadable_lines: asNum(rec.events_unreadable_lines) ?? 0,
    events_read_error: asStr(rec.events_read_error),
  }
}

export function toKeeperGraphFacts(facts: readonly RichOrdinaryMemoryFact[]): readonly KeeperGraphFact[] {
  return facts.map((f) => ({
    memoryId: f.memory_id,
    claim: f.claim,
    category: f.category,
    origin: f.origin,
    firstSeen: f.first_seen,
    lastSeen: f.last_seen,
    retrievedCount: f.retrieved_count,
    basis: f.basis,
    revisedFrom: f.revised_from,
    mergedFrom: f.merged_from,
  }))
}

function asSafeInt(v: unknown): number | null {
  return typeof v === 'number' && Number.isSafeInteger(v) ? v : null
}

function decodeKeeperMemoryCompaction(raw: unknown): KeeperMemoryInternalsLive['compaction'] {
  if (!isRecord(raw) || typeof raw.present !== 'boolean') {
    throw new Error('Memory OS 응답의 compaction 상태가 올바르지 않습니다.')
  }
  const count = (field: string) => {
    const value = asSafeInt(raw[field])
    if (value === null || value < 0) {
      throw new Error(`Memory OS 응답의 compaction.${field} 값이 올바르지 않습니다.`)
    }
    return value
  }
  const nullableText = (field: string) => {
    const rawValue = raw[field]
    if (rawValue === null) return null
    const value = asStr(rawValue)
    if (value === null) {
      throw new Error(`Memory OS 응답의 compaction.${field} 값이 올바르지 않습니다.`)
    }
    return value
  }
  return {
    present: raw.present,
    epoch_count: count('epoch_count'),
    archived_turns_count: count('archived_turns_count'),
    anchor_bytes: count('anchor_bytes'),
    latest_epoch_id: raw.latest_epoch_id === null ? null : count('latest_epoch_id'),
    observations_count: count('observations_count'),
    covers_through_turn: nullableText('covers_through_turn'),
    archived_epochs_through: raw.archived_epochs_through === null ? null : count('archived_epochs_through'),
    read_error: nullableText('read_error'),
  }
}

export function decodeKeeperMemoryInternalsLive(raw: unknown, keeper: string): KeeperMemoryInternalsLive {
  const rec = isRecord(raw) ? raw : {}
  const canon = isRecord(rec.canonical_turns) ? rec.canonical_turns : {}
  const dig = isRecord(rec.memory_digest) ? rec.memory_digest : {}
  const molt = isRecord(rec.librarian_molt) ? rec.librarian_molt : {}
  const availableActs = Array.isArray(molt.available_acts)
    ? molt.available_acts.map((a) => (typeof a === 'string' ? a : isRecord(a) ? (asStr(a.action) ?? JSON.stringify(a)) : String(a)))
    : []

  return {
    keeper: asStr(rec.keeper) ?? keeper,
    compaction: decodeKeeperMemoryCompaction(rec.compaction),
    canonical_turns: {
      present: canon.present === true,
      turn_count: asNum(canon.turn_count) ?? 0,
      latest_turn_id: asStr(canon.latest_turn_id),
      compaction_watermark_seq: asNum(canon.compaction_watermark_seq),
      compaction_watermark_epoch: asNum(canon.compaction_watermark_epoch),
      history_resets_count: asNum(canon.history_resets_count) ?? 0,
      read_error: asStr(canon.read_error),
    },
    memory_digest: {
      present: dig.present === true,
      revision: asNum(dig.revision),
      digest_sha256: asStr(dig.digest_sha256),
      bytes: asNum(dig.bytes) ?? 0,
      fact_count: asNum(dig.fact_count) ?? 0,
      derived_count: asNum(dig.derived_count) ?? 0,
    },
    librarian_molt: {
      writer_kind: asStr(molt.writer_kind) ?? 'unknown',
      writer_state: molt.writer_state ?? null,
      pending_molt: molt.pending_molt ?? null,
      pending_molt_categories: asStringArray(molt.pending_molt_categories),
      available_acts: availableActs,
    },
  }
}

function decodeActivityRefs(raw: unknown): readonly KeeperActivityFactRef[] {
  if (!Array.isArray(raw)) return []
  const refs: KeeperActivityFactRef[] = []
  for (const item of raw) {
    if (!isRecord(item)) continue
    const memoryId = asStr(item.memory_id)
    if (!memoryId) continue
    refs.push({
      memoryId,
      claim: typeof item.claim === 'string' && item.claim.trim().length > 0 ? item.claim : null,
    })
  }
  return refs
}

export function decodeKeeperMemoryJournalGraph(raw: unknown, keeper: string): KeeperMemoryJournalGraphData {
  if (!isRecord(raw) || !Array.isArray(raw.entries) || !raw.entries.every(isRecord)) {
    throw new Error('메모리 저널 응답에 유효한 entries가 없습니다.')
  }
  if (raw.keeper !== undefined && raw.keeper !== keeper) throw new Error('요청한 키퍼와 기억 저널의 소유자가 다릅니다.')
  const factCategories = new Map<string, string>()
  const collectFactCats = (arr: unknown) => {
    if (!Array.isArray(arr)) return
    for (const item of arr) {
      if (!isRecord(item)) continue
      const id = asStr(item.memory_id)
      const cat = asStr(item.category)
      if (id && cat) factCategories.set(id, normalizeCategory(cat))
    }
  }
  const asCount = (v: unknown): number => (Array.isArray(v) ? v.length : (asNum(v) ?? 0))

  const entries: KeeperMemoryJournalEntrySummary[] = raw.entries.map((e) => {
    const source = isRecord(e.source) ? e.source : null
    const change = isRecord(e.change) ? e.change : null
    if (change) {
      collectFactCats(change.added)
      collectFactCats(change.removed)
    }
    return {
      structural_id: asStr(e.structural_id) ?? '',
      ok: e.ok === true,
      error: asStr(e.error) ?? undefined,
      recorded_at: asNum(e.recorded_at) ?? undefined,
      revision: asNum(e.revision) ?? undefined,
      source_kind: source ? (asStr(source.kind) ?? undefined) : undefined,
      added: change ? asCount(change.added) : undefined,
      removed: change ? asCount(change.removed) : undefined,
      retained: change ? (asNum(change.retained) ?? 0) : undefined,
      invalidated: change ? asCount(change.invalidated) : undefined,
    }
  })

  const actRaw = isRecord(raw.activity) ? raw.activity : null
  let activity: KeeperMemoryJournalGraphData['activity'] = null
  if (actRaw) {
    const events: KeeperGraphEvent[] = []
    let droppedUnknown = 0
    if (Array.isArray(actRaw.events)) {
      actRaw.events.filter(isRecord).forEach((ev, idx) => {
        const kind = parseActivityEventKind(ev.kind)
        if (!kind) {
          droppedUnknown += 1
          return
        }
        events.push({
          identity: asStr(ev.identity) ?? `ev-${idx}`,
          recordedAt: asNum(ev.recorded_at) ?? 0,
          revision: asNum(ev.revision) ?? 0,
          kind,
          before: decodeActivityRefs(ev.before),
          after: decodeActivityRefs(ev.after),
          reason: asStr(ev.reason),
        })
      })
    }
    activity = {
      events,
      dropped_unknown_events: droppedUnknown,
      notes: asStringArray(actRaw.notes),
    }
  }

  return {
    keeper: asStr(raw.keeper) ?? keeper,
    returned: asNum(raw.returned) ?? entries.length,
    undecodable_lines: asNum(raw.undecodable_lines) ?? 0,
    entries,
    factCategories,
    activity,
  }
}

export function fetchKeeperMemoryFactsGraph(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperMemoryFactsGraphData, ApiError>> {
  return apiGet<KeeperMemoryFactsGraphData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-facts`,
    { signal, decode: (raw) => decodeKeeperMemoryFactsGraph(raw, keeper) },
  )
}

export function fetchKeeperMemoryInternalsLive(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperMemoryInternalsLive, ApiError>> {
  return apiGet<KeeperMemoryInternalsLive>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-os-internals`,
    { signal, decode: (raw) => decodeKeeperMemoryInternalsLive(raw, keeper) },
  )
}

export function fetchKeeperMemoryJournalGraph(
  keeper: string,
  limit = 150,
  signal?: AbortSignal,
): Promise<Result<KeeperMemoryJournalGraphData, ApiError>> {
  return apiGet<KeeperMemoryJournalGraphData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory-journal?activity=1&limit=${limit}`,
    { signal, decode: (raw) => decodeKeeperMemoryJournalGraph(raw, keeper) },
  )
}
