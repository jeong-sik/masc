/**
 * The operator's read of GraphQL Hive (RFC the-registry-knows-who-reads-each-field
 * §3.2 and §3.4, stages 1c and 3b): the `[graphql_hive]` settings, layer 1, the
 * schema publish, and layer 3, the usage report (graphql-hive-usage-read.ts),
 * from `Query.graphqlHiveStatus` via Relay GraphQL.
 *
 * Only an Admin reads it, as the operator accounts (operator-accounts-read.ts):
 * a session that is not Admin sends no request, and a `FORBIDDEN` denial to an
 * Admin session is a failed read whose role re-check the Relay transport starts.
 *
 * Every state is a closed enum or a union member. A value this build does not
 * know is a decode error, not a guess.
 */

import { graphql } from 'relay-runtime'
import type {
  GraphqlHiveStatusReadQuery,
  GraphqlHiveStatusReadQuery$data,
} from '../../__generated__/GraphqlHiveStatusReadQuery.graphql'
import { authSession, canAccessAdmin } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import {
  observedAbsent,
  resourceCache,
  type FetchReason,
  type Observed,
} from '../../core/resource-cache'
import { err, ok, type Result } from '../../lib/result'
import { mapGraphqlHiveUsage, type GraphqlHiveUsage } from './graphql-hive-usage-read'

export const GRAPHQL_HIVE_STATUS_KEY = 'runtime:graphql-hive-status'

const NEEDS_ADMIN = 'graphql_hive_status_needs_admin'

/** No notice follows a publish, so the read lives as long as the accounts read
 *  and the tab reads it again on load and on the button. */
const GRAPHQL_HIVE_STATUS_TTL_MS = 15_000

export type GraphqlHiveSettingsState = 'not_read' | 'absent' | 'refused' | 'configured'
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

export interface GraphqlHiveStatus {
  readonly settings: GraphqlHiveSettingsState
  readonly target: string | null
  readonly settingsProblems: readonly string[]
  readonly publish: GraphqlHivePublish
  readonly usage: GraphqlHiveUsage
}

const graphqlHiveStatusReadQuery = graphql`
  query GraphqlHiveStatusReadQuery {
    graphqlHiveStatus {
      settings
      target
      settingsProblems
      publish {
        __typename
        ... on GraphqlHivePublishOff {
          offReason
        }
        ... on GraphqlHivePublishWaiting {
          at
          detail
        }
        ... on GraphqlHivePublishSkipped {
          sdlSha256
        }
        ... on GraphqlHivePublishPublished {
          at
          initial
          valid
          link
          pairWriteError
        }
        ... on GraphqlHivePublishRetrying {
          at
          retryReason
          httpStatus
          nextInSeconds
          detail
        }
        ... on GraphqlHivePublishStopped {
          at
          stopReason
          httpStatus
          detail
        }
      }
      usage {
        __typename
        ... on GraphqlHiveUsageOff {
          offReason
        }
        ... on GraphqlHiveUsageTokenUnread {
          detail
        }
        ... on GraphqlHiveUsageRunning {
          startedAt
          mode
          waitingReason
          sent
          bufferFull
          hiveRejected
          resultUnknown
          buffered
          oldestUnsentAt
          lastSuccessAt
          lastFailure {
            at
            failureReason
            httpStatus
            detail
          }
        }
      }
    }
  }
`

type RelayStatus = GraphqlHiveStatusReadQuery$data['graphqlHiveStatus']
type RelayPublish = RelayStatus['publish']

function decodeError(detail: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'invalid_graphql_hive_status',
    message: `Query.graphqlHiveStatus: ${detail}`,
    retryable: false,
  }
}

function mapSettings(raw: RelayStatus['settings']): GraphqlHiveSettingsState | null {
  switch (raw) {
    case 'NOT_READ':
      return 'not_read'
    case 'ABSENT':
      return 'absent'
    case 'REFUSED':
      return 'refused'
    case 'CONFIGURED':
      return 'configured'
    case '%future added value':
      return null
  }
}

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
    case '%future added value':
      return null
  }
}

function mapRetryReason(raw: RelayRetrying['retryReason']): GraphqlHiveRetryReason | null {
  switch (raw) {
    case 'NO_RESPONSE':
      return 'no_response'
    case 'SERVER_ERROR':
      return 'server_error'
    case 'RATE_LIMITED':
      return 'rate_limited'
    case 'PUBLISH_BUSY':
      return 'publish_busy'
    case '%future added value':
      return null
  }
}

function mapStopReason(raw: RelayStopped['stopReason']): GraphqlHiveStopReason | null {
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
    case '%future added value':
      return null
  }
}

function mapPublish(raw: RelayPublish): Result<GraphqlHivePublish, ApiError> {
  switch (raw.__typename) {
    case 'GraphqlHivePublishOff': {
      const reason = mapOffReason(raw.offReason)
      return reason === null ? err(decodeError(`unknown offReason ${raw.offReason}`)) : ok({ kind: 'off', reason })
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
      if (reason === null) return err(decodeError(`unknown retryReason ${raw.retryReason}`))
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
      if (reason === null) return err(decodeError(`unknown stopReason ${raw.stopReason}`))
      return ok({ kind: 'stopped', at: raw.at, reason, httpStatus: raw.httpStatus ?? null, detail: raw.detail })
    }
    case '%other':
      return err(decodeError('unknown publish member'))
  }
}

export function mapGraphqlHiveStatusData(raw: RelayStatus): Result<GraphqlHiveStatus, ApiError> {
  const settings = mapSettings(raw.settings)
  if (settings === null) return err(decodeError(`unknown settings ${raw.settings}`))
  const publish = mapPublish(raw.publish)
  if (!publish.ok) return publish
  const usage = mapGraphqlHiveUsage(raw.usage)
  if (!usage.ok) return err(decodeError(usage.error))
  return ok({
    settings,
    target: raw.target ?? null,
    settingsProblems: [...raw.settingsProblems],
    publish: publish.value,
    usage: usage.value,
  })
}

export function loadGraphqlHiveStatus(reason: FetchReason): Promise<Observed<GraphqlHiveStatus>> {
  if (!canAccessAdmin(authSession.peek())) return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  return resourceCache.fetch<GraphqlHiveStatus>(
    GRAPHQL_HIVE_STATUS_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<GraphqlHiveStatusReadQuery>(graphqlHiveStatusReadQuery, {}, { signal })
      if (!res.ok) return res
      return mapGraphqlHiveStatusData(res.value.graphqlHiveStatus)
    },
    { ttlMs: GRAPHQL_HIVE_STATUS_TTL_MS, reason },
  )
}

/** A session that lost Admin after the read sees nothing. */
export function readGraphqlHiveStatus(): Observed<GraphqlHiveStatus> {
  if (!canAccessAdmin(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observe<GraphqlHiveStatus>(GRAPHQL_HIVE_STATUS_KEY).value
}
