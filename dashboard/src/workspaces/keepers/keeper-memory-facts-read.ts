/**
 * The Memory facts of one Keeper (`Query.keeperMemoryFacts`): the ordinary
 * branch with every fact's basis and events, the source-bound branch, and how
 * much of the decision log the search turns could be read from.
 *
 * Each branch is a union the schema names (absent, present, read error), so the
 * screen never has to guess a branch from missing fields. A value this screen
 * cannot read fails the whole read, except where the data has a place for "not
 * known": a basis, an origin and a search-history status each have one.
 */

import { graphql } from 'relay-runtime'
import type { KeeperMemoryFactsReadQuery } from '../../__generated__/KeeperMemoryFactsReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import type {
  FactDerivationLink,
  KeeperFactBasis,
  KeeperGraphInvalidation,
} from '../knowledge/memory-graph-model'
import type {
  KeeperMemoryFactsGraphData,
  MemorySearchTurn,
  RichOrdinaryMemoryBranch,
  RichOrdinaryMemoryFact,
} from './keeper-memory-graph-data'
import type { SourceBoundInvalidation, SourceBoundMemoryBranch } from './types'

const keeperMemoryFactsReadQuery = graphql`
  query KeeperMemoryFactsReadQuery($keeper: String!) {
    keeperMemoryFacts(keeper: $keeper) {
      keeper
      ordinary {
        __typename
        ... on KeeperMemoryOrdinaryAbsent {
          present
        }
        ... on KeeperMemoryOrdinaryReadError {
          readError
        }
        ... on KeeperMemoryOrdinaryPresent {
          revision
          snapshotSha256
          updatedAt
          facts {
            memoryId
            claim
            category
            origin
            firstSeen
            lastSeen
            mergedFrom
            basis {
              __typename
              ... on KeeperMemoryBasisObserved {
                kind
              }
              ... on KeeperMemoryBasisObservedBoard {
                board {
                  postId
                  commentId
                }
              }
              ... on KeeperMemoryBasisPersonal {
                scope {
                  connector
                  channelId
                }
                messageIds
              }
              ... on KeeperMemoryBasisDerived {
                derivations {
                  ruleId
                  premiseIds
                }
              }
            }
            events {
              retrievedCount
              revisedFrom
              searchTurns {
                turnRef
                recordedAt
                count
              }
            }
          }
          supportInvalidations {
            memoryId
            claim
            missingPremiseIds
          }
        }
      }
      sourceBound {
        __typename
        ... on KeeperMemorySourceBoundAbsent {
          present
        }
        ... on KeeperMemorySourceBoundReadError {
          readError
        }
        ... on KeeperMemorySourceBoundPresent {
          revision
          updatedAt
          facts {
            claim
            firstSeen
            path
            sha256
          }
          invalidations {
            sourcePath
            invalidatedAt
            reason
          }
        }
      }
      searchHistory {
        source
        scope
        status
      }
      eventsUnreadableLines
      eventsReadError
    }
  }
`

type FactsAnswer = KeeperMemoryFactsReadQuery['response']['keeperMemoryFacts']
type OrdinaryAnswer = FactsAnswer['ordinary']
type OrdinaryPresent = Extract<OrdinaryAnswer, { readonly __typename: 'KeeperMemoryOrdinaryPresent' }>
type FactAnswer = OrdinaryPresent['facts'][number]
type BasisAnswer = FactAnswer['basis']
type SourceBoundAnswer = FactsAnswer['sourceBound']
type SourceBoundPresent = Extract<SourceBoundAnswer, { readonly __typename: 'KeeperMemorySourceBoundPresent' }>
type SearchHistory = NonNullable<KeeperMemoryFactsGraphData['searchHistory']>

/** What the server names the search history the turns of a fact are read from. */
const SEARCH_HISTORY_SOURCE = 'keeper_memory_search'
const SEARCH_HISTORY_SCOPE = 'current_decision_log'

const UNREADABLE = '기억 응답의 형식을 해석하지 못했습니다.'

function decodeFailure(message: string): ApiError {
  return { kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false }
}

function unknownBasis(rawKind: string | null): KeeperFactBasis {
  return { kind: 'unknown', rawKind }
}

function trimmedOrNull(text: string | null | undefined): string | null {
  const trimmed = (text ?? '').trim()
  return trimmed === '' ? null : trimmed
}

function idsOf(ids: readonly string[]): readonly string[] {
  return ids.map((id) => id.trim()).filter((id) => id !== '')
}

/**
 * A basis the screen can draw, or `unknown` with the reason it could not be
 * read; an unrecognized basis never turns into `observed`.
 */
export function decodeFactBasis(basis: BasisAnswer): KeeperFactBasis {
  switch (basis.__typename) {
    case 'KeeperMemoryBasisObserved':
      return { kind: 'observed' }
    case 'KeeperMemoryBasisObservedBoard': {
      const postId = trimmedOrNull(basis.board.postId)
      const commentId = trimmedOrNull(basis.board.commentId)
      const commentGiven = basis.board.commentId !== null && basis.board.commentId !== undefined
      if (postId === null || (commentGiven && commentId === null)) {
        return unknownBasis('observed:invalid_board')
      }
      return { kind: 'observed_board', postId, commentId }
    }
    case 'KeeperMemoryBasisPersonal': {
      const connector = trimmedOrNull(basis.scope.connector)
      const channelId = trimmedOrNull(basis.scope.channelId)
      if (connector === null) return unknownBasis('personal:invalid')
      return {
        kind: 'personal',
        scopeLabel: channelId === null ? connector : `${connector}:#${channelId}`,
        messageIds: idsOf(basis.messageIds),
      }
    }
    case 'KeeperMemoryBasisDerived': {
      const derivations: FactDerivationLink[] = []
      for (const derivation of basis.derivations) {
        const premiseIds = idsOf(derivation.premiseIds)
        if (premiseIds.length > 0) derivations.push({ ruleId: derivation.ruleId.trim(), premiseIds })
      }
      return derivations.length === 0 ? unknownBasis('derived:empty') : { kind: 'derived', derivations }
    }
    case '%other':
      return unknownBasis(null)
    default: {
      const exhaustive: never = basis
      void exhaustive
      return unknownBasis(null)
    }
  }
}

/** The origin token the screen shows; a value this build does not know is "not known". */
export function decodeFactOrigin(origin: FactAnswer['origin']): string | null {
  switch (origin) {
    case 'AUTHORED':
      return 'authored'
    case 'INJECTED':
      return 'injected'
    default: {
      const unnamed: '%future added value' = origin
      void unnamed
      return null
    }
  }
}

function searchHistoryOf(history: FactsAnswer['searchHistory']): SearchHistory | null {
  if (history.source !== SEARCH_HISTORY_SOURCE || history.scope !== SEARCH_HISTORY_SCOPE) return null
  switch (history.status) {
    case 'AVAILABLE':
      return 'available'
    case 'PARTIAL':
      return 'partial'
    case 'ABSENT':
      return 'absent'
    case 'UNAVAILABLE':
      return 'unavailable'
    default: {
      const unnamed: '%future added value' = history.status
      void unnamed
      return null
    }
  }
}

/** Turns that name one turn once each, with a time and a count of at least one. */
function searchTurnsOf(
  turns: FactAnswer['events']['searchTurns'],
): Result<readonly MemorySearchTurn[], ApiError> {
  const seen = new Set<string>()
  const out: MemorySearchTurn[] = []
  for (const turn of turns) {
    if (
      turn.turnRef.trim() === '' || seen.has(turn.turnRef) || !Number.isFinite(turn.recordedAt)
      || !Number.isSafeInteger(turn.count) || turn.count < 1
    ) {
      return err(decodeFailure('기억 검색의 턴 기록이 올바르지 않습니다.'))
    }
    seen.add(turn.turnRef)
    out.push({ turn_ref: turn.turnRef, recorded_at: turn.recordedAt, count: turn.count })
  }
  return ok(out)
}

function ordinaryFactOf(fact: FactAnswer): Result<RichOrdinaryMemoryFact, ApiError> {
  const turns = searchTurnsOf(fact.events.searchTurns)
  if (!turns.ok) return turns
  return ok({
    memory_id: fact.memoryId,
    claim: fact.claim,
    category: fact.category,
    origin: decodeFactOrigin(fact.origin),
    first_seen: fact.firstSeen,
    last_seen: fact.lastSeen,
    basis: decodeFactBasis(fact.basis),
    merged_from: idsOf(fact.mergedFrom),
    retrieved_count: fact.events.retrievedCount,
    searchTurns: turns.value,
    revised_from: idsOf(fact.events.revisedFrom),
  })
}

function ordinaryBranchOf(branch: OrdinaryAnswer): Result<RichOrdinaryMemoryBranch, ApiError> {
  switch (branch.__typename) {
    case 'KeeperMemoryOrdinaryAbsent':
      return ok({ state: 'absent' })
    case 'KeeperMemoryOrdinaryReadError':
      return ok({ state: 'read_error', read_error: branch.readError })
    case 'KeeperMemoryOrdinaryPresent': {
      const facts: RichOrdinaryMemoryFact[] = []
      for (const fact of branch.facts) {
        const decoded = ordinaryFactOf(fact)
        if (!decoded.ok) return decoded
        facts.push(decoded.value)
      }
      const supportInvalidations: KeeperGraphInvalidation[] = branch.supportInvalidations.map((row) => ({
        memoryId: row.memoryId,
        claim: row.claim,
        missingPremiseIds: idsOf(row.missingPremiseIds),
      }))
      return ok({
        state: 'present',
        revision: branch.revision,
        // The revision a table row can be retracted against: only a read whose
        // facts all carry an id says which revision it saw.
        ...(branch.revision >= 0 && branch.facts.every((fact) => fact.memoryId.length > 0)
          ? { observedRevision: branch.revision }
          : {}),
        snapshot_sha256: branch.snapshotSha256,
        updated_at: branch.updatedAt,
        facts,
        support_invalidations: supportInvalidations,
      })
    }
    case '%other':
      return err(decodeFailure(UNREADABLE))
    default: {
      const exhaustive: never = branch
      void exhaustive
      return err(decodeFailure(UNREADABLE))
    }
  }
}

function invalidationReason(
  reason: SourceBoundPresent['invalidations'][number]['reason'],
): SourceBoundInvalidation['reason'] | null {
  switch (reason) {
    case 'SOURCE_CHANGED':
      return 'source_changed'
    case 'SOURCE_UNAVAILABLE':
      return 'source_unavailable'
    default: {
      const unnamed: '%future added value' = reason
      void unnamed
      return null
    }
  }
}

function sourceBoundBranchOf(branch: SourceBoundAnswer): Result<SourceBoundMemoryBranch, ApiError> {
  switch (branch.__typename) {
    case 'KeeperMemorySourceBoundAbsent':
      return ok({ state: 'absent' })
    case 'KeeperMemorySourceBoundReadError':
      return ok({ state: 'read_error', read_error: branch.readError })
    case 'KeeperMemorySourceBoundPresent': {
      const invalidations: SourceBoundInvalidation[] = []
      for (const row of branch.invalidations) {
        const reason = invalidationReason(row.reason)
        if (reason === null) return err(decodeFailure(`${UNREADABLE} (원본 무효화 사유: ${String(row.reason)})`))
        invalidations.push({ source_path: row.sourcePath, invalidated_at: row.invalidatedAt, reason })
      }
      return ok({
        state: 'present',
        revision: branch.revision,
        updated_at: branch.updatedAt,
        facts: branch.facts.map((fact) => ({
          claim: fact.claim,
          first_seen: fact.firstSeen,
          path: fact.path,
          sha256: fact.sha256,
        })),
        invalidations,
      })
    }
    case '%other':
      return err(decodeFailure(UNREADABLE))
    default: {
      const exhaustive: never = branch
      void exhaustive
      return err(decodeFailure(UNREADABLE))
    }
  }
}

function decodeKeeperMemoryFacts(
  answer: FactsAnswer,
  keeper: string,
): Result<KeeperMemoryFactsGraphData, ApiError> {
  if (answer.keeper !== keeper) {
    return err(decodeFailure('요청한 키퍼와 기억 기록의 소유자가 다릅니다.'))
  }
  const ordinary = ordinaryBranchOf(answer.ordinary)
  if (!ordinary.ok) return ordinary
  const sourceBound = sourceBoundBranchOf(answer.sourceBound)
  if (!sourceBound.ok) return sourceBound
  return ok({
    keeper: answer.keeper,
    searchHistory: searchHistoryOf(answer.searchHistory),
    ordinary: ordinary.value,
    source_bound: sourceBound.value,
    events_unreadable_lines: answer.eventsUnreadableLines,
    events_read_error: trimmedOrNull(answer.eventsReadError),
  })
}

export async function readKeeperMemoryFacts(
  keeper: string,
  opts: FetchRelayQueryOptions,
): Promise<Result<KeeperMemoryFactsGraphData, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperMemoryFactsReadQuery>(
    keeperMemoryFactsReadQuery,
    { keeper },
    opts,
  )
  if (!res.ok) return res
  // An answer without the object is a broken contract, not an empty Memory. The
  // check reads an `unknown` alias so the decoder keeps the generated type.
  const answered: unknown = res.value.keeperMemoryFacts
  if (!isRecord(answered) || !isRecord(answered.ordinary)
    || !isRecord(answered.sourceBound) || !isRecord(answered.searchHistory)) {
    return err(decodeFailure(UNREADABLE))
  }
  return decodeKeeperMemoryFacts(res.value.keeperMemoryFacts, keeper)
}
