/**
 * Layer 1 of GraphQL Hive in the operator's status read (RFC
 * the-registry-knows-who-reads-each-field §3.2, stage 1c): the `publish`
 * member of `Query.graphqlHiveStatus`, which graphql-hive-status-read.ts
 * selects. A value this build does not know is a decode error, not a guess.
 */

import type { GraphqlHiveStatusReadQuery$data } from '../../__generated__/GraphqlHiveStatusReadQuery.graphql'
import { err, ok, type Result } from '../../lib/result'

export type GraphqlHiveOffReason = 'settings' | 'no_stamped_commit' | 'not_started'
export type GraphqlHiveRetryReason = 'no_response' | 'server_error' | 'rate_limited' | 'publish_busy'
export type GraphqlHiveStopReason =
  | 'refused_status'
  | 'errors_in_body'
  | 'rejected'
  | 'unknown_typename'
  | 'unreadable_body'
  | 'answer_too_large'
  | 'not_sent'

export type GraphqlHivePublish =
  | { readonly kind: 'off'; readonly reason: GraphqlHiveOffReason }
  | { readonly kind: 'waiting'; readonly at: number; readonly detail: string }
  | { readonly kind: 'skipped'; readonly sdlSha256: string }
  | {
      readonly kind: 'published'
      readonly at: number
      readonly initial: boolean
      readonly valid: boolean
      readonly link: string | null
      readonly pairWriteError: string | null
    }
  | {
      readonly kind: 'retrying'
      readonly at: number
      readonly reason: GraphqlHiveRetryReason
      readonly httpStatus: number | null
      readonly nextInSeconds: number
      readonly detail: string
    }
  | {
      readonly kind: 'stopped'
      readonly at: number
      readonly reason: GraphqlHiveStopReason
      readonly httpStatus: number | null
      readonly detail: string
    }
  /** The publish fiber died by an exception; nothing publishes until a restart. */
  | { readonly kind: 'ended'; readonly at: number; readonly detail: string }

type RelayPublish = GraphqlHiveStatusReadQuery$data['graphqlHiveStatus']['publish']
type RelayOff = Extract<RelayPublish, { readonly __typename: 'GraphqlHivePublishOff' }>
type RelayRetrying = Extract<RelayPublish, { readonly __typename: 'GraphqlHivePublishRetrying' }>
type RelayStopped = Extract<RelayPublish, { readonly __typename: 'GraphqlHivePublishStopped' }>

function mapOffReason(raw: RelayOff['offReason']): GraphqlHiveOffReason | null {
  switch (raw) {
    case 'SETTINGS':
      return 'settings'
    case 'NO_STAMPED_COMMIT':
      return 'no_stamped_commit'
    case 'NOT_STARTED':
      return 'not_started'
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

export function mapRetryReason(raw: RelayRetrying['retryReason']): GraphqlHiveRetryReason | null {
  switch (raw) {
    case 'NO_RESPONSE':
      return 'no_response'
    case 'SERVER_ERROR':
      return 'server_error'
    case 'RATE_LIMITED':
      return 'rate_limited'
    case 'PUBLISH_BUSY':
      return 'publish_busy'
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

export function mapStopReason(raw: RelayStopped['stopReason']): GraphqlHiveStopReason | null {
  switch (raw) {
    case 'REFUSED_STATUS':
      return 'refused_status'
    case 'ERRORS_IN_BODY':
      return 'errors_in_body'
    case 'REJECTED':
      return 'rejected'
    case 'UNKNOWN_TYPENAME':
      return 'unknown_typename'
    case 'UNREADABLE_BODY':
      return 'unreadable_body'
    case 'ANSWER_TOO_LARGE':
      return 'answer_too_large'
    case 'NOT_SENT':
      return 'not_sent'
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

/** The error is the decode problem; the status read names the field. */
export function mapGraphqlHivePublish(raw: RelayPublish): Result<GraphqlHivePublish, string> {
  switch (raw.__typename) {
    case 'GraphqlHivePublishOff': {
      const reason = mapOffReason(raw.offReason)
      return reason === null ? err(`unknown offReason ${raw.offReason}`) : ok({ kind: 'off', reason })
    }
    case 'GraphqlHivePublishWaiting':
      return ok({ kind: 'waiting', at: raw.at, detail: raw.detail })
    case 'GraphqlHivePublishSkipped':
      return ok({ kind: 'skipped', sdlSha256: raw.sdlSha256 })
    case 'GraphqlHivePublishPublished':
      return ok({
        kind: 'published',
        at: raw.at,
        initial: raw.initial,
        valid: raw.valid,
        link: raw.link ?? null,
        pairWriteError: raw.pairWriteError ?? null,
      })
    case 'GraphqlHivePublishRetrying': {
      const reason = mapRetryReason(raw.retryReason)
      if (reason === null) return err(`unknown retryReason ${raw.retryReason}`)
      return ok({
        kind: 'retrying',
        at: raw.at,
        reason,
        httpStatus: raw.httpStatus ?? null,
        nextInSeconds: raw.nextInSeconds,
        detail: raw.detail,
      })
    }
    case 'GraphqlHivePublishStopped': {
      const reason = mapStopReason(raw.stopReason)
      if (reason === null) return err(`unknown stopReason ${raw.stopReason}`)
      return ok({ kind: 'stopped', at: raw.at, reason, httpStatus: raw.httpStatus ?? null, detail: raw.detail })
    }
    case 'GraphqlHivePublishEnded':
      return ok({ kind: 'ended', at: raw.at, detail: raw.detail })
    default: {
      const unnamed: '%other' = raw.__typename
      return err(`unknown publish member ${String(unnamed)}`)
    }
  }
}
