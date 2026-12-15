/**
 * The Memory journal of one Keeper (`Query.keeperMemoryJournal`): what each
 * librarian pass added, removed and kept, and the activity events derived from
 * the same lines.
 *
 * An entry or source this screen cannot read fails the whole read. A shorter
 * list that looks complete would hide the pass an operator opens this for.
 * Only an activity event of an unknown kind has a way out: the data keeps a
 * count of dropped events, so the screen can say it dropped them.
 */

import { graphql } from 'relay-runtime'
import type { KeeperMemoryJournalReadQuery } from '../../__generated__/KeeperMemoryJournalReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import {
  normalizeCategory,
  type ActivityEventKind,
  type KeeperActivityFactRef,
  type KeeperGraphEvent,
} from '../knowledge/memory-graph-model'
import type {
  KeeperMemoryJournalEntrySummary,
  KeeperMemoryJournalGraphData,
} from './keeper-memory-graph-data'

const keeperMemoryJournalReadQuery = graphql`
  query KeeperMemoryJournalReadQuery($keeper: String!, $limit: Int, $includeActivity: Boolean) {
    keeperMemoryJournal(keeper: $keeper, limit: $limit, includeActivity: $includeActivity) {
      __typename
      ... on KeeperMemoryJournalReadError {
        keeper
        readError
      }
      ... on KeeperMemoryJournalSnapshot {
        keeper
        returned
        undecodableLines
        entries {
          __typename
          ... on KeeperMemoryJournalCommittedEntry {
            structuralId
            recordedAt
            revision
            source {
              kind
            }
            change {
              added {
                memoryId
                category
              }
              removed {
                memoryId
                category
              }
              retained
              invalidated {
                missingPremiseIds
              }
            }
          }
          ... on KeeperMemoryJournalUndecodableEntry {
            structuralId
            error
          }
        }
        activity {
          events {
            identity
            recordedAt
            revision
            kind
            before {
              memoryId
              claim
            }
            after {
              memoryId
              claim
            }
            reason
          }
          notes
        }
      }
    }
  }
`

type JournalAnswer = KeeperMemoryJournalReadQuery['response']['keeperMemoryJournal']
type SnapshotAnswer = Extract<JournalAnswer, { readonly __typename: 'KeeperMemoryJournalSnapshot' }>
type EntryAnswer = SnapshotAnswer['entries'][number]
type CommittedEntry = Extract<EntryAnswer, { readonly __typename: 'KeeperMemoryJournalCommittedEntry' }>
type ActivityAnswer = NonNullable<SnapshotAnswer['activity']>
type EventAnswer = ActivityAnswer['events'][number]
type FactRefAnswer = EventAnswer['before'][number]

const UNREADABLE = '메모리 저널 응답의 형식을 해석하지 못했습니다.'

function decodeFailure(message: string): ApiError {
  return { kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false }
}

function sourceKind(kind: CommittedEntry['source']['kind']): string | null {
  switch (kind) {
    case 'LIBRARIAN':
      return 'librarian'
    case 'EXPLICIT_WRITE':
      return 'explicit_write'
    case 'EXPLICIT_RETRACT':
      return 'explicit_retract'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function activityKind(kind: EventAnswer['kind']): ActivityEventKind | null {
  switch (kind) {
    case 'CREATED':
      return 'created'
    case 'REOBSERVED':
      return 'reobserved'
    case 'REVISED':
      return 'revised'
    case 'ABSORBED':
      return 'absorbed'
    case 'RETRACTED':
      return 'retracted'
    case 'REMOVED':
      return 'removed'
    case 'INVALIDATED':
      return 'invalidated'
    case 'RELATION_UNAVAILABLE':
      return 'relation_unavailable'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function factRefsOf(refs: readonly FactRefAnswer[]): readonly KeeperActivityFactRef[] {
  const out: KeeperActivityFactRef[] = []
  for (const ref of refs) {
    const memoryId = ref.memoryId.trim()
    if (memoryId === '') continue
    const claim = ref.claim ?? ''
    out.push({ memoryId, claim: claim.trim().length > 0 ? claim : null })
  }
  return out
}

function eventsOf(activity: ActivityAnswer): KeeperMemoryJournalGraphData['activity'] {
  const events: KeeperGraphEvent[] = []
  let droppedUnknown = 0
  for (const event of activity.events) {
    const kind = activityKind(event.kind)
    if (kind === null) {
      droppedUnknown += 1
      continue
    }
    const reason = (event.reason ?? '').trim()
    events.push({
      identity: event.identity,
      recordedAt: event.recordedAt,
      revision: event.revision,
      kind,
      before: factRefsOf(event.before),
      after: factRefsOf(event.after),
      reason: reason === '' ? null : reason,
    })
  }
  return {
    events,
    dropped_unknown_events: droppedUnknown,
    notes: activity.notes.map((note) => note.trim()).filter((note) => note !== ''),
  }
}

/** Remembers the category of every fact a pass named, so an event can be drawn in its category. */
function noteCategories(
  categories: Map<string, string>,
  facts: readonly { readonly memoryId: string; readonly category: string }[],
): void {
  for (const fact of facts) {
    const id = fact.memoryId.trim()
    const category = fact.category.trim()
    if (id !== '' && category !== '') categories.set(id, normalizeCategory(category))
  }
}

function entryOf(
  entry: EntryAnswer,
  categories: Map<string, string>,
): Result<KeeperMemoryJournalEntrySummary, ApiError> {
  switch (entry.__typename) {
    case 'KeeperMemoryJournalCommittedEntry': {
      const source = sourceKind(entry.source.kind)
      if (source === null) {
        return err(decodeFailure(`${UNREADABLE} (저널 ${entry.structuralId}의 출처: ${String(entry.source.kind)})`))
      }
      noteCategories(categories, entry.change.added)
      noteCategories(categories, entry.change.removed)
      const committed: KeeperMemoryJournalEntrySummary = {
        ok: true,
        structural_id: entry.structuralId,
        recorded_at: entry.recordedAt,
        revision: entry.revision,
        source_kind: source,
        added: entry.change.added.length,
        removed: entry.change.removed.length,
        retained: entry.change.retained,
        invalidated: entry.change.invalidated.length,
      }
      return ok(committed)
    }
    case 'KeeperMemoryJournalUndecodableEntry': {
      const undecodable: KeeperMemoryJournalEntrySummary = {
        ok: false,
        structural_id: entry.structuralId,
        error: entry.error,
      }
      return ok(undecodable)
    }
    case '%other':
      return err(decodeFailure(UNREADABLE))
    default: {
      const exhaustive: never = entry
      void exhaustive
      return err(decodeFailure(UNREADABLE))
    }
  }
}

function decodeKeeperMemoryJournal(
  answer: JournalAnswer,
  keeper: string,
): Result<KeeperMemoryJournalGraphData, ApiError> {
  switch (answer.__typename) {
    case 'KeeperMemoryJournalReadError':
      return err({
        kind: 'server',
        status: 500,
        code: 'memory_journal_read_failed',
        message: answer.readError,
        retryable: true,
      })
    case 'KeeperMemoryJournalSnapshot': {
      if (answer.keeper !== keeper) {
        return err(decodeFailure('요청한 키퍼와 기억 저널의 소유자가 다릅니다.'))
      }
      const factCategories = new Map<string, string>()
      const entries: KeeperMemoryJournalEntrySummary[] = []
      for (const entry of answer.entries) {
        if (!isRecord(entry)) return err(decodeFailure(UNREADABLE))
        const decoded = entryOf(entry, factCategories)
        if (!decoded.ok) return decoded
        entries.push(decoded.value)
      }
      return ok({
        keeper: answer.keeper,
        returned: answer.returned,
        undecodable_lines: answer.undecodableLines,
        entries,
        factCategories,
        activity: answer.activity ? eventsOf(answer.activity) : null,
      })
    }
    case '%other':
      return err(decodeFailure(UNREADABLE))
    default: {
      const exhaustive: never = answer
      void exhaustive
      return err(decodeFailure(UNREADABLE))
    }
  }
}

export async function readKeeperMemoryJournal(
  keeper: string,
  limit: number,
  opts: FetchRelayQueryOptions,
): Promise<Result<KeeperMemoryJournalGraphData, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperMemoryJournalReadQuery>(
    keeperMemoryJournalReadQuery,
    { keeper, limit, includeActivity: true },
    opts,
  )
  if (!res.ok) return res
  // An answer with no variant at all is a broken contract, not an empty journal.
  // The check reads an `unknown` alias so the decoder keeps the generated union.
  const answered: unknown = res.value.keeperMemoryJournal
  if (!isRecord(answered) || typeof answered.__typename !== 'string'
    || (answered.__typename === 'KeeperMemoryJournalSnapshot' && !Array.isArray(answered.entries))) {
    return err(decodeFailure(UNREADABLE))
  }
  return decodeKeeperMemoryJournal(res.value.keeperMemoryJournal, keeper)
}
