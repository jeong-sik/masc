/**
 * Layer 3 of GraphQL Hive in the operator's status read (RFC
 * the-registry-knows-who-reads-each-field §3.4 "상태", stage 3b): the `usage`
 * member of `Query.graphqlHiveStatus`, which graphql-hive-status-read.ts
 * selects. Counts start at 0 with the server process; `startedAt` says from
 * when. A value this build does not know is a decode error, not a guess.
 */

import type { GraphqlHiveStatusReadQuery$data } from '../../__generated__/GraphqlHiveStatusReadQuery.graphql'
import { err, ok, type Result } from '../../lib/result'

export type GraphqlHiveUsageOffReason = 'settings' | 'not_started'
export type GraphqlHiveUsageMode =
  | 'sending'
  | 'retrying'
  | 'rate_limited'
  | 'waiting_for_token'
  | 'stopped_until_new_record'
  | 'stopped_until_restart'
export type GraphqlHiveUsageFailureReason =
  | 'no_response'
  | 'server_error'
  | 'rate_limited'
  | 'refused_status'
  | 'answer_too_large'
  | 'not_sent'
  | 'unreadable_answer'
  | 'count_mismatch'

/** The last send that did not end in a counted 200. While retrying, rate
 *  limited or stopped it is the answer that put the buffer there. */
export interface GraphqlHiveUsageFailure {
  readonly at: number
  readonly reason: GraphqlHiveUsageFailureReason
  readonly httpStatus: number | null
  readonly detail: string
}

export type GraphqlHiveUsage =
  | { readonly kind: 'off'; readonly reason: GraphqlHiveUsageOffReason }
  | { readonly kind: 'token_unread'; readonly detail: string }
  | {
      readonly kind: 'running'
      readonly startedAt: number
      readonly mode: GraphqlHiveUsageMode
      readonly waitingReason: string | null
      readonly sent: number
      readonly bufferFull: number
      readonly hiveRejected: number
      readonly resultUnknown: number
      readonly buffered: number
      readonly oldestUnsentAt: number | null
      readonly lastSuccessAt: number | null
      readonly lastFailure: GraphqlHiveUsageFailure | null
    }
  /** The sending fiber died by an exception: requests no longer add and
   *  nothing is sent until a restart. */
  | { readonly kind: 'ended'; readonly at: number; readonly detail: string }

type RelayUsage = GraphqlHiveStatusReadQuery$data['graphqlHiveStatus']['usage']
type RelayOff = Extract<RelayUsage, { readonly __typename: 'GraphqlHiveUsageOff' }>
type RelayRunning = Extract<RelayUsage, { readonly __typename: 'GraphqlHiveUsageRunning' }>
type RelayFailure = NonNullable<RelayRunning['lastFailure']>

function mapOffReason(raw: RelayOff['offReason']): GraphqlHiveUsageOffReason | null {
  switch (raw) {
    case 'SETTINGS':
      return 'settings'
    case 'NOT_STARTED':
      return 'not_started'
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

function mapMode(raw: RelayRunning['mode']): GraphqlHiveUsageMode | null {
  switch (raw) {
    case 'SENDING':
      return 'sending'
    case 'RETRYING':
      return 'retrying'
    case 'RATE_LIMITED':
      return 'rate_limited'
    case 'WAITING_FOR_TOKEN':
      return 'waiting_for_token'
    case 'STOPPED_UNTIL_NEW_RECORD':
      return 'stopped_until_new_record'
    case 'STOPPED_UNTIL_RESTART':
      return 'stopped_until_restart'
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

function mapFailureReason(raw: RelayFailure['failureReason']): GraphqlHiveUsageFailureReason | null {
  switch (raw) {
    case 'NO_RESPONSE':
      return 'no_response'
    case 'SERVER_ERROR':
      return 'server_error'
    case 'RATE_LIMITED':
      return 'rate_limited'
    case 'REFUSED_STATUS':
      return 'refused_status'
    case 'ANSWER_TOO_LARGE':
      return 'answer_too_large'
    case 'NOT_SENT':
      return 'not_sent'
    case 'UNREADABLE_ANSWER':
      return 'unreadable_answer'
    case 'COUNT_MISMATCH':
      return 'count_mismatch'
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

function mapFailure(raw: RelayRunning['lastFailure']): Result<GraphqlHiveUsageFailure | null, string> {
  if (raw === null || raw === undefined) return ok(null)
  const reason = mapFailureReason(raw.failureReason)
  if (reason === null) return err(`unknown failureReason ${raw.failureReason}`)
  return ok({ at: raw.at, reason, httpStatus: raw.httpStatus ?? null, detail: raw.detail })
}

/** The error is the decode problem; the status read names the field. */
export function mapGraphqlHiveUsage(raw: RelayUsage): Result<GraphqlHiveUsage, string> {
  switch (raw.__typename) {
    case 'GraphqlHiveUsageOff': {
      const reason = mapOffReason(raw.offReason)
      return reason === null ? err(`unknown usage offReason ${raw.offReason}`) : ok({ kind: 'off', reason })
    }
    case 'GraphqlHiveUsageTokenUnread':
      return ok({ kind: 'token_unread', detail: raw.detail })
    case 'GraphqlHiveUsageRunning': {
      const mode = mapMode(raw.mode)
      if (mode === null) return err(`unknown usage mode ${raw.mode}`)
      const lastFailure = mapFailure(raw.lastFailure)
      if (!lastFailure.ok) return lastFailure
      return ok({
        kind: 'running',
        startedAt: raw.startedAt,
        mode,
        waitingReason: raw.waitingReason ?? null,
        sent: raw.sent,
        bufferFull: raw.bufferFull,
        hiveRejected: raw.hiveRejected,
        resultUnknown: raw.resultUnknown,
        buffered: raw.buffered,
        oldestUnsentAt: raw.oldestUnsentAt ?? null,
        lastSuccessAt: raw.lastSuccessAt ?? null,
        lastFailure: lastFailure.value,
      })
    }
    case 'GraphqlHiveUsageEnded':
      return ok({ kind: 'ended', at: raw.at, detail: raw.detail })
    default: {
      const unnamed: '%other' = raw.__typename
      return err(`unknown usage member ${String(unnamed)}`)
    }
  }
}
