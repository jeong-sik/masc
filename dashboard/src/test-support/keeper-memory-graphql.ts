/**
 * Test fixture builders for the three Memory reads of a Keeper:
 * `KeeperMemoryFactsReadQuery`, `KeeperMemoryJournalReadQuery` and
 * `KeeperMemoryInternalsReadQuery`.
 *
 * Each `…FromLegacy` takes the payload the REST route used to send (snake_case,
 * lowercase tokens) and builds the GraphQL answer, so a test keeps the payload it
 * always wrote. Fields the payload leaves out take the value a quiet server sends.
 */

import { isRecord } from '../lib/type-guards'

export const KEEPER_MEMORY_FACTS_GQL_OP = 'KeeperMemoryFactsReadQuery'
export const KEEPER_MEMORY_JOURNAL_GQL_OP = 'KeeperMemoryJournalReadQuery'
export const KEEPER_MEMORY_INTERNALS_GQL_OP = 'KeeperMemoryInternalsReadQuery'

const isOperation = (url: string, operation: string): boolean =>
  url.includes('/graphql') && url.includes(`operationName=${operation}`)

export const isKeeperMemoryFactsGqlUrl = (url: string): boolean => isOperation(url, KEEPER_MEMORY_FACTS_GQL_OP)
export const isKeeperMemoryJournalGqlUrl = (url: string): boolean => isOperation(url, KEEPER_MEMORY_JOURNAL_GQL_OP)
export const isKeeperMemoryInternalsGqlUrl = (url: string): boolean => isOperation(url, KEEPER_MEMORY_INTERNALS_GQL_OP)

/** The variables a read sent, or `null` when the URL carries none. */
export function keeperMemoryVariables(url: string): Record<string, unknown> | null {
  const raw = new URL(url, 'http://localhost').searchParams.get('variables')
  return raw === null ? null : (JSON.parse(raw) as Record<string, unknown>)
}

/** The Keeper a Memory read asked for. */
export function keeperMemoryKeeper(url: string): string {
  const keeper = keeperMemoryVariables(url)?.keeper
  if (typeof keeper !== 'string') throw new Error(`no keeper in ${url}`)
  return keeper
}

type Legacy = Record<string, unknown>

const records = (value: unknown): Legacy[] => (Array.isArray(value) ? value.filter(isRecord) : [])
const text = (value: unknown, fallback: string): string => (typeof value === 'string' ? value : fallback)
const nullableText = (value: unknown): string | null => (typeof value === 'string' ? value : null)
const count = (value: unknown, fallback = 0): number => (typeof value === 'number' ? value : fallback)
const nullableCount = (value: unknown): number | null => (typeof value === 'number' ? value : null)
const strings = (value: unknown): string[] =>
  Array.isArray(value) ? value.filter((item): item is string => typeof item === 'string') : []

function basisOf(raw: unknown): Legacy {
  if (!isRecord(raw)) return { __typename: 'KeeperMemoryBasisObserved', kind: 'observed' }
  if (raw.kind === 'observed' && isRecord(raw.board)) {
    return {
      __typename: 'KeeperMemoryBasisObservedBoard',
      kind: 'observed',
      board: { postId: text(raw.board.post_id, ''), commentId: nullableText(raw.board.comment_id) },
    }
  }
  if (raw.kind === 'observed') return { __typename: 'KeeperMemoryBasisObserved', kind: 'observed' }
  if (raw.kind === 'personal') {
    const scope = isRecord(raw.scope) ? raw.scope : {}
    const destination = isRecord(scope.destination) ? scope.destination : {}
    return {
      __typename: 'KeeperMemoryBasisPersonal',
      kind: 'personal',
      scope: { connector: text(destination.kind, 'discord'), channelId: text(destination.channel_id, '') },
      messageIds: strings(raw.message_ids),
    }
  }
  if (raw.kind === 'derived') {
    return {
      __typename: 'KeeperMemoryBasisDerived',
      kind: 'derived',
      derivations: records(raw.derivations).map((row) => ({
        ruleId: text(row.rule_id, ''),
        premiseIds: strings(row.premise_ids),
      })),
    }
  }
  return { __typename: 'KeeperMemoryBasisFuture', kind: text(raw.kind, '') }
}

function originOf(raw: unknown): string {
  const token = typeof raw === 'string' ? raw : isRecord(raw) ? raw.kind : undefined
  return typeof token === 'string' ? token.toUpperCase() : 'AUTHORED'
}

function ordinaryFactOf(raw: Legacy): Legacy {
  const events = isRecord(raw.events) ? raw.events : {}
  return {
    memoryId: text(raw.memory_id, ''),
    claim: text(raw.claim, ''),
    category: text(raw.category, 'fact'),
    origin: originOf(raw.origin),
    firstSeen: count(raw.first_seen),
    lastSeen: count(raw.last_seen),
    mergedFrom: strings(raw.merged_from),
    basis: basisOf(raw.basis),
    events: {
      retrievedCount: count(events.retrieved_count),
      revisedFrom: strings(events.revised_from),
      searchTurns: records(events.search_turns).map((row) => ({
        turnRef: text(row.turn_ref, ''),
        recordedAt: count(row.recorded_at),
        count: count(row.count, 1),
      })),
    },
  }
}

function ordinaryBranchOf(raw: unknown): Legacy {
  const branch = isRecord(raw) ? raw : {}
  if (typeof branch.read_error === 'string') {
    return { __typename: 'KeeperMemoryOrdinaryReadError', readError: branch.read_error }
  }
  if (branch.present !== true) return { __typename: 'KeeperMemoryOrdinaryAbsent', present: false }
  return {
    __typename: 'KeeperMemoryOrdinaryPresent',
    revision: count(branch.revision),
    snapshotSha256: text(branch.snapshot_sha256, ''),
    updatedAt: count(branch.updated_at),
    facts: records(branch.facts).map(ordinaryFactOf),
    supportInvalidations: records(branch.support_invalidations).map((row) => ({
      memoryId: text(row.memory_id, ''),
      claim: text(row.claim, ''),
      missingPremiseIds: strings(row.missing_premise_ids),
    })),
  }
}

function sourceBoundBranchOf(raw: unknown): Legacy {
  const branch = isRecord(raw) ? raw : {}
  if (typeof branch.read_error === 'string') {
    return { __typename: 'KeeperMemorySourceBoundReadError', readError: branch.read_error }
  }
  if (branch.present !== true) return { __typename: 'KeeperMemorySourceBoundAbsent', present: false }
  return {
    __typename: 'KeeperMemorySourceBoundPresent',
    revision: count(branch.revision),
    updatedAt: count(branch.updated_at),
    facts: records(branch.facts).map((row) => ({
      claim: text(row.claim, ''),
      firstSeen: count(row.first_seen),
      path: text(row.path, ''),
      sha256: text(row.sha256, ''),
    })),
    invalidations: records(branch.invalidations).map((row) => ({
      sourcePath: text(row.source_path, ''),
      invalidatedAt: count(row.invalidated_at),
      reason: text(row.reason, 'source_changed').toUpperCase(),
    })),
  }
}

/**
 * The answer envelope for a facts payload in the REST route's shape. A payload
 * with no `search_history` reads as a history the server could not read.
 */
export function keeperMemoryFactsFromLegacy(legacy: Legacy, keeper?: string): { data: { keeperMemoryFacts: Legacy } } {
  const history = isRecord(legacy.search_history) ? legacy.search_history : null
  return {
    data: {
      keeperMemoryFacts: {
        keeper: keeper ?? text(legacy.keeper, 'test'),
        ordinary: ordinaryBranchOf(legacy.ordinary),
        sourceBound: sourceBoundBranchOf(legacy.source_bound),
        searchHistory: {
          source: text(history?.source, 'keeper_memory_search'),
          scope: text(history?.scope, 'current_decision_log'),
          status: text(history?.status, 'unavailable').toUpperCase(),
        },
        eventsUnreadableLines: count(legacy.events_unreadable_lines),
        eventsReadError: nullableText(legacy.events_read_error),
      },
    },
  }
}

/** A list of facts a pass named: an array as sent, or a count, which becomes that many facts. */
function namedFactsOf(raw: unknown): Legacy[] {
  if (typeof raw === 'number') {
    return Array.from({ length: raw }, (_, index) => ({ memoryId: `sha256:named-${index}`, category: 'fact' }))
  }
  return records(raw).map((row) => ({ memoryId: text(row.memory_id, ''), category: text(row.category, 'fact') }))
}

function journalEntryOf(raw: Legacy): Legacy {
  if (raw.ok === false || typeof raw.error === 'string') {
    return {
      __typename: 'KeeperMemoryJournalUndecodableEntry',
      structuralId: text(raw.structural_id, ''),
      ok: false,
      error: text(raw.error, 'undecodable'),
    }
  }
  const source = isRecord(raw.source) ? raw.source : {}
  const change = isRecord(raw.change) ? raw.change : {}
  return {
    __typename: 'KeeperMemoryJournalCommittedEntry',
    structuralId: text(raw.structural_id, ''),
    ok: true,
    recordedAt: count(raw.recorded_at),
    revision: count(raw.revision),
    source: { kind: text(source.kind, 'librarian').toUpperCase() },
    change: {
      added: namedFactsOf(change.added),
      removed: namedFactsOf(change.removed),
      retained: count(change.retained),
      invalidated: Array.isArray(change.invalidated)
        ? change.invalidated.map(() => ({ missingPremiseIds: [] as string[] }))
        : Array.from({ length: count(change.invalidated) }, () => ({ missingPremiseIds: [] as string[] })),
    },
  }
}

function activityFactsOf(raw: unknown): Legacy[] {
  return records(raw).map((row) => ({ memoryId: text(row.memory_id, ''), claim: nullableText(row.claim) }))
}

/** The answer envelope for a journal payload in the REST route's shape. */
export function keeperMemoryJournalFromLegacy(legacy: Legacy, keeper?: string): { data: { keeperMemoryJournal: Legacy } } {
  const entries = records(legacy.entries)
  const activity = isRecord(legacy.activity) ? legacy.activity : null
  return {
    data: {
      keeperMemoryJournal: {
        __typename: 'KeeperMemoryJournalSnapshot',
        keeper: keeper ?? text(legacy.keeper, 'test'),
        returned: count(legacy.returned, entries.length),
        undecodableLines: count(legacy.undecodable_lines),
        entries: entries.map(journalEntryOf),
        activity: activity === null
          ? null
          : {
              events: records(activity.events).map((row) => ({
                identity: text(row.identity, ''),
                recordedAt: count(row.recorded_at),
                revision: count(row.revision),
                kind: text(row.kind, '').toUpperCase(),
                before: activityFactsOf(row.before),
                after: activityFactsOf(row.after),
                reason: nullableText(row.reason),
              })),
              notes: strings(activity.notes),
            },
      },
    },
  }
}

/** The answer a journal read gets when the journal exists and cannot be read. */
export function keeperMemoryJournalReadError(readError: string, keeper = 'test'): { data: { keeperMemoryJournal: Legacy } } {
  return { data: { keeperMemoryJournal: { __typename: 'KeeperMemoryJournalReadError', keeper, readError } } }
}

/** The answer envelope for an internals payload in the REST route's shape. */
export function keeperMemoryInternalsFromLegacy(legacy: Legacy, keeper?: string): { data: { keeperMemoryOsInternals: Legacy } } {
  const compaction = isRecord(legacy.compaction) ? legacy.compaction : {}
  const turns = isRecord(legacy.canonical_turns) ? legacy.canonical_turns : {}
  const digest = isRecord(legacy.memory_digest) ? legacy.memory_digest : {}
  const molt = isRecord(legacy.librarian_molt) ? legacy.librarian_molt : {}
  return {
    data: {
      keeperMemoryOsInternals: {
        keeper: keeper ?? text(legacy.keeper, 'test'),
        compaction: {
          present: compaction.present === true,
          epochCount: count(compaction.epoch_count),
          archivedTurnsCount: count(compaction.archived_turns_count),
          anchorBytes: count(compaction.anchor_bytes),
          latestEpochId: nullableCount(compaction.latest_epoch_id),
          observationsCount: count(compaction.observations_count),
          coversThroughTurn: nullableText(compaction.covers_through_turn),
          archivedEpochsThrough: nullableCount(compaction.archived_epochs_through),
          readError: nullableText(compaction.read_error),
        },
        canonicalTurns: {
          present: turns.present === true,
          turnCount: count(turns.turn_count),
          latestTurnId: nullableText(turns.latest_turn_id),
          compactionWatermarkSeq: nullableCount(turns.compaction_watermark_seq),
          compactionWatermarkEpoch: nullableCount(turns.compaction_watermark_epoch),
          historyResetsCount: count(turns.history_resets_count),
          readError: nullableText(turns.read_error),
        },
        memoryDigest: {
          present: digest.present === true,
          revision: nullableCount(digest.revision),
          digestSha256: nullableText(digest.digest_sha256),
          bytes: count(digest.bytes),
          factCount: count(digest.fact_count),
          derivedCount: count(digest.derived_count),
        },
        librarianMolt: {
          writerKind: text(molt.writer_kind, 'unknown'),
          writerState: nullableText(molt.writer_state),
          pendingMoltJson: molt.pending_molt === undefined || molt.pending_molt === null ? null : JSON.stringify(molt.pending_molt),
          pendingMoltCategories: strings(molt.pending_molt_categories),
          availableActs: Array.isArray(molt.available_acts)
            ? molt.available_acts.map((act) => (isRecord(act) ? text(act.action, '') : String(act)))
            : [],
        },
      },
    },
  }
}
