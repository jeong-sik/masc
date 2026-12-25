/**
 * The operator's read of GraphQL Hive (RFC the-registry-knows-who-reads-each-field
 * §3.2, §3.4 and §3.5): the `[graphql_hive]` settings, layer 1, the schema
 * publish (graphql-hive-publish-read.ts), layer 4's upload of the Dashboard's
 * documents (graphql-hive-deployment-read.ts), and layer 3, the usage report
 * (graphql-hive-usage-read.ts), from `Query.graphqlHiveStatus` via Relay GraphQL.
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
import { mapGraphqlHiveDeployment, type GraphqlHiveDeployment } from './graphql-hive-deployment-read'
import { mapGraphqlHivePublish, type GraphqlHivePublish } from './graphql-hive-publish-read'
import { mapGraphqlHiveUsage, type GraphqlHiveUsage } from './graphql-hive-usage-read'
import { decodeFailed } from '../../core/transport'

export const GRAPHQL_HIVE_STATUS_KEY = 'runtime:graphql-hive-status'

const NEEDS_ADMIN = 'graphql_hive_status_needs_admin'

/** No notice follows a publish, so the read lives as long as the accounts read
 *  and the tab reads it again on load and on the button. */
const GRAPHQL_HIVE_STATUS_TTL_MS = 15_000

export type GraphqlHiveSettingsState = 'not_read' | 'absent' | 'refused' | 'configured'
export interface GraphqlHiveStatus {
  readonly settings: GraphqlHiveSettingsState
  readonly target: string | null
  readonly settingsProblems: readonly string[]
  readonly publish: GraphqlHivePublish
  /** Null until the schema is published and the first upload has ended. */
  readonly deployment: GraphqlHiveDeployment | null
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
        ... on GraphqlHivePublishEnded {
          at
          detail
        }
      }
      deployment {
        __typename
        ... on GraphqlHiveDeploymentNoDocuments {
          detail
        }
        ... on GraphqlHiveDeploymentWaiting {
          at
          detail
        }
        ... on GraphqlHiveDeploymentSkipped {
          appVersion
        }
        ... on GraphqlHiveDeploymentDeployed {
          at
          appVersion
          documents
          pairWriteError
        }
        ... on GraphqlHiveDeploymentRetired {
          at
          appVersion
        }
        ... on GraphqlHiveDeploymentRetrying {
          at
          retryReason
          httpStatus
          nextInSeconds
          detail
        }
        ... on GraphqlHiveDeploymentStopped {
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
        ... on GraphqlHiveUsageEnded {
          at
          detail
        }
      }
    }
  }
`

type RelayStatus = GraphqlHiveStatusReadQuery$data['graphqlHiveStatus']

function decodeError(detail: string): ApiError {
  return decodeFailed(`Query.graphqlHiveStatus: ${detail}`, 'invalid_graphql_hive_status')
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
    default: {
      const unnamed: '%future added value' = raw
      void unnamed
      return null
    }
  }
}

export function mapGraphqlHiveStatusData(raw: RelayStatus): Result<GraphqlHiveStatus, ApiError> {
  const settings = mapSettings(raw.settings)
  if (settings === null) return err(decodeError(`unknown settings ${raw.settings}`))
  const publish = mapGraphqlHivePublish(raw.publish)
  if (!publish.ok) return err(decodeError(publish.error))
  const deployment = mapGraphqlHiveDeployment(raw.deployment)
  if (!deployment.ok) return err(decodeError(deployment.error))
  const usage = mapGraphqlHiveUsage(raw.usage)
  if (!usage.ok) return err(decodeError(usage.error))
  return ok({
    settings,
    target: raw.target ?? null,
    settingsProblems: [...raw.settingsProblems],
    publish: publish.value,
    deployment: deployment.value,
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
