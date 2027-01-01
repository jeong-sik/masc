/**
 * Shared Relay readers for `Query.keeperAsks`.
 *
 * Shell (`shell-state`), Work Inbox (`inbox-tab`), and Shell Notifications
 * (`shell/notifications/feed`) all consume open Keeper asks through this one
 * `KeeperAsksOpenQuery` so identical requests coalesce cleanly and decode with
 * identical fail-closed semantics.
 */

import { graphql } from 'relay-runtime'
import type {
  KeeperAskMode,
  KeeperAskReturnsTo,
  KeeperAsksOpenQuery,
} from '../__generated__/KeeperAsksOpenQuery.graphql'
import type { KeeperAskResolutionQuery } from '../__generated__/KeeperAskResolutionQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions, type FetchRelaySnapshotOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isKeeperRequestId } from '../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../lib/json-coerce'
import { decodeFailed } from '../core/transport'

export interface OpenKeeperAskChoice {
  readonly choiceId: string
  readonly label: string
  readonly description: string | null
}

export interface OpenKeeperAskQuestion {
  readonly questionId: string
  readonly header: string
  readonly prompt: string
  readonly mode: 'single' | 'multi'
  readonly freeTextHint: string | null
  readonly choices: readonly OpenKeeperAskChoice[]
}

export interface OpenKeeperAsk {
  readonly askId: string
  readonly keeper: string
  /** Unix seconds; null when the row carries no readable time. */
  readonly askedAt: number | null
  readonly context: string | null
  readonly promptSummary: string | null
  readonly questionCount: number
  readonly questions: readonly OpenKeeperAskQuestion[]
  readonly revision: string
  readonly returnsTo: KeeperAskReturnsTo
  /** Whether the server pushes this wait to the browsers of the operator's
   *  Admin accounts; null when it cannot say whose Keeper asks. */
  readonly pushedToOperator: boolean | null
  /** Whether the server lets this session answer it: an Admin for an Operator Keeper, only the owner for a Person's Keeper. */
  readonly viewerCanAnswer: boolean
}

export type RelayAskResolution =
  | { readonly state: 'answered'; readonly at: number | null }
  | { readonly state: 'withdrawn'; readonly at: number | null; readonly reason: string | null }

const keeperAsksOpenQuery = graphql`
  query KeeperAsksOpenQuery {
    keeperAsks(includeResolved: false) {
      __typename
      ... on KeeperAsksList {
        asks {
          askId
          keeperName
          askedAt
          pushedToOperator
          viewerCanAnswer
          context
          returnsTo
          questions {
            questionId
            header
            prompt
            mode
            freeText {
              hint
            }
            choices {
              choiceId
              label
              description
            }
          }
          resolution {
            __typename
            ... on KeeperAskOpen {
              open
            }
            ... on KeeperAskAnswered {
              answeredAt
            }
            ... on KeeperAskWithdrawn {
              withdrawnAt
            }
          }
        }
      }
      ... on KeeperAsksNotFound {
        keeperName
        detail
      }
      ... on KeeperAsksUnavailable {
        detail
      }
    }
  }
`

const keeperAskResolutionQuery = graphql`
  query KeeperAskResolutionQuery($keeper: String!) {
    keeperAsks(includeResolved: true, keeper: $keeper) {
      __typename
      ... on KeeperAsksList {
        asks {
          askId
          resolution {
            __typename
            ... on KeeperAskOpen {
              open
            }
            ... on KeeperAskAnswered {
              answeredAt
            }
            ... on KeeperAskWithdrawn {
              withdrawnAt
              reason
            }
          }
        }
      }
      ... on KeeperAsksNotFound {
        detail
      }
      ... on KeeperAsksUnavailable {
        detail
      }
    }
  }
`

function secondsToMs(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value > 0
    ? Math.round(value * 1000)
    : null
}

function mapKeeperAskMode(mode: KeeperAskMode): 'single' | 'multi' | null {
  switch (mode) {
    case 'SINGLE':
      return 'single'
    case 'MULTI':
      return 'multi'
    default: {
      const unnamed: '%future added value' = mode
      void unnamed
      return null
    }
  }
}

type RelayOpenAskRow = Extract<
  KeeperAsksOpenQuery['response']['keeperAsks'],
  { readonly __typename: 'KeeperAsksList' }
>['asks'][number]

/** Whether the question still waits, or `null` for a state this build does not know. */
function isOpenAskResolution(resolution: RelayOpenAskRow['resolution']): boolean | null {
  if (!resolution) return null
  switch (resolution.__typename) {
    case 'KeeperAskOpen':
      return resolution.open === true ? true : null
    case 'KeeperAskAnswered':
    case 'KeeperAskWithdrawn':
      return false
    default: {
      const unnamed: '%other' = resolution.__typename
      void unnamed
      return null
    }
  }
}

/** The server treats identifiers as opaque. Never redirect an answer by trimming one. */
function uniqueAskPart(value: string, seen: Set<string>): boolean {
  if (!isKeeperRequestId(value) || seen.has(value)) return false
  seen.add(value)
  return true
}

export function mapRelayOpenKeeperAsksResult(
  result: KeeperAsksOpenQuery['response']['keeperAsks'] | null | undefined,
): Result<readonly OpenKeeperAsk[], ApiError> {
  if (!result) {
    return err(decodeFailed('Keeper 질문 응답에서 질문 목록을 확인할 수 없습니다.'))
  }
  switch (result.__typename) {
    case 'KeeperAsksList': {
      if (!Array.isArray(result.asks as unknown)) {
        return err(decodeFailed('Keeper 질문 응답에서 질문 목록을 확인할 수 없습니다.'))
      }
      const asks: OpenKeeperAsk[] = []
      // Each journal issues its own Ask IDs. Do not merge namesakes or
      // change the spelling of a key the store compares literally.
      const byKeeper = new Map<string, Set<string>>()
      for (const [index, row] of result.asks.entries()) {
        const invalid = () => err(decodeFailed(
          `Keeper 질문 목록 ${index + 1}번째 요청의 대상이나 문항을 확인할 수 없습니다.`, 'invalid_keeper_ask',
        ))
        if (!row || !asNonEmptyString(row.keeperName) || row.keeperName !== row.keeperName.trim()) return invalid()
        const seen = byKeeper.get(row.keeperName) ?? new Set<string>()
        if (!uniqueAskPart(row.askId, seen)) return invalid()
        byKeeper.set(row.keeperName, seen)
        const open = isOpenAskResolution(row.resolution)
        // A state added on the server after this build may still wait on a person, so the list is not
        // given without it.
        if (open === null) {
          return err(decodeFailed('알 수 없는 Keeper 질문 상태입니다. 페이지를 다시 불러오세요.', 'unknown_keeper_ask_resolution'))
        }
        if (!open) continue
        const { askId, keeperName: keeper, questions: rawQuestions } = row
        const askedAt = asFiniteNumber(row.askedAt)
        if (askedAt === null || !Array.isArray(rawQuestions as unknown) || !rawQuestions.length) return invalid()
        const questions: OpenKeeperAskQuestion[] = []
        const seenQuestions = new Set<string>()
        for (const q of rawQuestions) {
          if (!q || !uniqueAskPart(q.questionId, seenQuestions) || !asNonEmptyString(q.prompt)
            || !asNonEmptyString(q.header) || !Array.isArray(q.choices as unknown)
            || !asNonEmptyString(q.mode)) return invalid()
          const mode = mapKeeperAskMode(q.mode)
          if (mode === null) continue
          const choices: OpenKeeperAskChoice[] = []
          const seenChoices = new Set<string>()
          for (const choice of q.choices) {
            if (!choice || !uniqueAskPart(choice.choiceId, seenChoices) || !asNonEmptyString(choice.label)) return invalid()
            choices.push({
              choiceId: choice.choiceId,
              label: choice.label,
              description: asNonEmptyString(choice.description),
            })
          }
          questions.push({
            questionId: q.questionId,
            header: q.header,
            prompt: q.prompt,
            mode,
            freeTextHint: asNonEmptyString(q.freeText?.hint),
            choices,
          })
        }

        const promptSummary = questions[0]?.prompt ?? asNonEmptyString(rawQuestions[0]?.prompt)
        asks.push({
          askId,
          keeper,
          askedAt,
          context: asNonEmptyString(row.context),
          returnsTo: row.returnsTo,
          promptSummary,
          questionCount: rawQuestions.length,
          questions,
          revision: `a-${askedAt}`,
          pushedToOperator: typeof row.pushedToOperator === 'boolean' ? row.pushedToOperator : null,
          viewerCanAnswer: row.viewerCanAnswer === true,
        })
      }
      return ok(asks)
    }
    case 'KeeperAsksNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'keeper_not_found',
        message: asNonEmptyString(result.detail) ?? 'Keeper를 찾을 수 없습니다.',
        retryable: false,
      })
    case 'KeeperAsksUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'keeper_asks_unavailable',
        message: asNonEmptyString(result.detail) ?? 'Keeper 질문 저장소를 읽을 수 없습니다.',
        retryable: true,
      })
    default: {
      const unnamed: '%other' = result.__typename
      return err(decodeFailed(`알 수 없는 Keeper 질문 응답 형식입니다: ${String(unnamed)}`, 'invalid_keeper_asks_union'))
    }
  }
}

export async function readOpenKeeperAsks(
  opts: FetchRelaySnapshotOptions = {},
): Promise<Result<readonly OpenKeeperAsk[], ApiError>> {
  const res = await fetchRelaySnapshot<KeeperAsksOpenQuery>(keeperAsksOpenQuery, {}, opts)
  if (!res.ok) return res
  return mapRelayOpenKeeperAsksResult(res.value?.keeperAsks)
}

export function mapRelayKeeperAskResolutionResult(
  result: KeeperAskResolutionQuery['response']['keeperAsks'] | null | undefined,
  askId: string,
): RelayAskResolution | null {
  if (!result) return null
  switch (result.__typename) {
    case 'KeeperAsksList': {
      if (!Array.isArray(result.asks as unknown)) return null
      const matches = result.asks.filter(row => row?.askId === askId)
      const resolution = matches[0]?.resolution
      if (matches.length !== 1 || !resolution) return null
      switch (resolution.__typename) {
        case 'KeeperAskAnswered':
          return { state: 'answered', at: secondsToMs(resolution.answeredAt) }
        case 'KeeperAskWithdrawn':
          return {
            state: 'withdrawn',
            at: secondsToMs(resolution.withdrawnAt),
            reason: typeof resolution.reason === 'string' ? resolution.reason : null,
          }
        case 'KeeperAskOpen':
          return null
        default: {
          const unnamed: '%other' = resolution.__typename
          void unnamed
          return null
        }
      }
    }
    case 'KeeperAsksNotFound':
    case 'KeeperAsksUnavailable':
      return null
    default: {
      const unnamed: '%other' = result.__typename
      void unnamed
      return null
    }
  }
}

export async function readKeeperAskResolutionRelay(
  keeper: string,
  askId: string,
  opts: FetchRelayQueryOptions = {},
): Promise<RelayAskResolution | null> {
  const res = await fetchRelaySnapshot<KeeperAskResolutionQuery>(
    keeperAskResolutionQuery,
    { keeper },
    opts,
  )
  if (!res.ok) return null
  return mapRelayKeeperAskResolutionResult(res.value?.keeperAsks, askId)
}
