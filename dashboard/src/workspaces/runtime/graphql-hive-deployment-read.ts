/**
 * Layer 4's upload in the operator's Hive status (RFC
 * the-registry-knows-who-reads-each-field §3.5): the `deployment` member of
 * `Query.graphqlHiveStatus`, which graphql-hive-status-read.ts selects. It is
 * null until layer 1 has published the schema and the first upload has ended. The retry and stop reasons are
 * layer 1's, since the server reads both answers by one rule.
 */

import type { GraphqlHiveStatusReadQuery$data } from '../../__generated__/GraphqlHiveStatusReadQuery.graphql'
import { err, ok, type Result } from '../../lib/result'
import {
  mapRetryReason,
  mapStopReason,
  type GraphqlHiveRetryReason,
  type GraphqlHiveStopReason,
} from './graphql-hive-publish-read'

export type GraphqlHiveDeployment =
  | { readonly kind: 'no_documents'; readonly detail: string }
  | { readonly kind: 'waiting'; readonly at: number; readonly detail: string }
  | { readonly kind: 'skipped'; readonly appVersion: string }
  | {
      readonly kind: 'deployed'
      readonly at: number
      readonly appVersion: string
      readonly documents: number
      readonly pairWriteError: string | null
    }
  | { readonly kind: 'retired'; readonly at: number; readonly appVersion: string }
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

type RelayDeployment = GraphqlHiveStatusReadQuery$data['graphqlHiveStatus']['deployment']

/** The error is the decode problem; the status read names the field. */
export function mapGraphqlHiveDeployment(raw: RelayDeployment): Result<GraphqlHiveDeployment | null, string> {
  if (raw === null || raw === undefined) return ok(null)
  switch (raw.__typename) {
    case 'GraphqlHiveDeploymentNoDocuments':
      return ok({ kind: 'no_documents', detail: raw.detail })
    case 'GraphqlHiveDeploymentWaiting':
      return ok({ kind: 'waiting', at: raw.at, detail: raw.detail })
    case 'GraphqlHiveDeploymentSkipped':
      return ok({ kind: 'skipped', appVersion: raw.appVersion })
    case 'GraphqlHiveDeploymentDeployed':
      return ok({
        kind: 'deployed',
        at: raw.at,
        appVersion: raw.appVersion,
        documents: raw.documents,
        pairWriteError: raw.pairWriteError ?? null,
      })
    case 'GraphqlHiveDeploymentRetired':
      return ok({ kind: 'retired', at: raw.at, appVersion: raw.appVersion })
    case 'GraphqlHiveDeploymentRetrying': {
      const reason = mapRetryReason(raw.retryReason)
      if (reason === null) return err(`unknown deployment retryReason ${raw.retryReason}`)
      return ok({
        kind: 'retrying',
        at: raw.at,
        reason,
        httpStatus: raw.httpStatus ?? null,
        nextInSeconds: raw.nextInSeconds,
        detail: raw.detail,
      })
    }
    case 'GraphqlHiveDeploymentStopped': {
      const reason = mapStopReason(raw.stopReason)
      if (reason === null) return err(`unknown deployment stopReason ${raw.stopReason}`)
      return ok({ kind: 'stopped', at: raw.at, reason, httpStatus: raw.httpStatus ?? null, detail: raw.detail })
    }
    default: {
      const unnamed: '%other' = raw.__typename
      return err(`unknown deployment member ${String(unnamed)}`)
    }
  }
}
