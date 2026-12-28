/**
 * What the Memory tab reads from the Keeper Memory OS: the multi-node graph's
 * facts with their basis, origin and events, the live internals, and the
 * journal with its activity events.
 *
 * The reads that fill these types are `keeper-memory-facts-read.ts`,
 * `keeper-memory-journal-read.ts` and `keeper-memory-internals-read.ts`. The
 * types keep `basis`, `origin`, `events`, `merged_from`,
 * `activity.events[].before/after` and the live
 * `compaction.observations_count` / `pending_molt_categories`, so no screen
 * works from a defaulted or dropped field.
 */

import type {
  KeeperFactBasis,
  KeeperGraphEvent,
  KeeperGraphFact,
  KeeperGraphInvalidation,
} from '../knowledge/memory-graph-model'
import type { MemoryRecoveryAct } from '../../lib/memory-recovery'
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
  readonly searchTurns: readonly MemorySearchTurn[]
  readonly revised_from: readonly string[]
}

export interface MemorySearchTurn {
  readonly turn_ref: string
  readonly recorded_at: number
  readonly count: number
}

type MemorySearchHistory = 'available' | 'partial' | 'absent' | 'unavailable'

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
    readonly writer_state: string | null
    readonly pending_molt: unknown
    readonly pending_molt_categories: readonly string[]
    readonly available_acts: readonly MemoryRecoveryAct[]
  }
}

/**
 * The server sets `ok` true on a committed entry and false on a journal line
 * it could not decode, so `ok` tells the two shapes apart.
 */
export type KeeperMemoryJournalEntrySummary =
  | {
      readonly ok: true
      readonly structural_id: string
      readonly recorded_at: number
      readonly revision: number
      readonly source_kind: string
      readonly added: number
      readonly removed: number
      /** Null when the Keeper's memory file does not read or does not match the journal. */
      readonly retained: number | null
      readonly invalidated: number
    }
  | { readonly ok: false; readonly structural_id: string; readonly error: string }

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
