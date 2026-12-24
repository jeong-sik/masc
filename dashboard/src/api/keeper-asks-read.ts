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
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'

interface OpenKeeperAskChoice {
  readonly choiceId: string
  readonly label: string
  readonly description: string | null
}

interface OpenKeeperAskQuestion {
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

function asNonEmptyString(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : null
}

function asFiniteNumber(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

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
  switch (resolution.__typename) {
    case 'KeeperAskOpen':
      return true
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

export function mapRelayOpenKeeperAsksResult(
  result: KeeperAsksOpenQuery['response']['keeperAsks'] | null | undefined,
): Result<readonly OpenKeeperAsk[], ApiError> {
  if (!result) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: 'Keeper 질문 응답에서 질문 목록을 확인할 수 없습니다.',
      retryable: false,
    })
  }
  switch (result.__typename) {
    case 'KeeperAsksList': {
      if (!Array.isArray(result.asks as unknown)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'decode_failed',
          message: 'Keeper 질문 응답에서 질문 목록을 확인할 수 없습니다.',
          retryable: false,
        })
      }
      const asks: OpenKeeperAsk[] = []
      for (const row of result.asks) {
        const open = isOpenAskResolution(row.resolution)
        // A state added on the server after this build may still wait on a person, so the list is not
        // given without it.
        if (open === null) {
          return err({
            kind: 'decode',
            status: 200,
            code: 'unknown_keeper_ask_resolution',
            message: '이 화면이 모르는 Keeper 질문 상태가 있습니다. 페이지를 다시 불러오세요.',
            retryable: false,
          })
        }
        if (!open) continue
        const askId = asNonEmptyString(row.askId)
        const keeper = asNonEmptyString(row.keeperName)
        if (!askId || !keeper) continue

        const rawQuestions = Array.isArray(row.questions as unknown) ? row.questions : []
        const questions: OpenKeeperAskQuestion[] = []
        let fallbackQuestionPrompt: string | null = null
        for (const q of rawQuestions) {
          const qPrompt = asNonEmptyString(q.prompt)
          if (!fallbackQuestionPrompt && qPrompt) fallbackQuestionPrompt = qPrompt
          const qid = asNonEmptyString(q.questionId)
          if (!qid || !qPrompt) continue
          const mode = mapKeeperAskMode(q.mode)
          if (mode === null) continue
          const choices: OpenKeeperAskChoice[] = []
          if (Array.isArray(q.choices as unknown)) {
            for (const c of q.choices) {
              const cid = asNonEmptyString(c.choiceId)
              const label = asNonEmptyString(c.label)
              if (!cid || !label) continue
              choices.push({
                choiceId: cid,
                label,
                description: asNonEmptyString(c.description),
              })
            }
          }
          questions.push({
            questionId: qid,
            header: typeof q.header === 'string' && q.header.trim() ? q.header : qid,
            prompt: qPrompt,
            mode,
            freeTextHint: asNonEmptyString(q.freeText?.hint),
            choices,
          })
        }

        const askedAt = asFiniteNumber(row.askedAt)
        const promptSummary = questions[0]?.prompt ?? fallbackQuestionPrompt
        asks.push({
          askId,
          keeper,
          askedAt,
          context: asNonEmptyString(row.context),
          returnsTo: row.returnsTo,
          promptSummary,
          questionCount: Math.max(1, rawQuestions.length),
          questions,
          revision: `a-${askedAt ?? 0}`,
          pushedToOperator: row.pushedToOperator ?? null,
          viewerCanAnswer: row.viewerCanAnswer,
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
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_asks_union',
        message: `알 수 없는 Keeper 질문 응답 형식입니다: ${String(unnamed)}`,
        retryable: false,
      })
    }
  }
}

export async function readOpenKeeperAsks(
  opts: FetchRelayQueryOptions = {},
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
      for (const row of result.asks) {
        if (row.askId !== askId) continue
        const resolution = row.resolution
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
      return null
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
