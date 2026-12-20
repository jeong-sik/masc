import { useEffect, useMemo, useState } from 'react'
import { useFragment, usePreloadedQuery, useQueryLoader, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import type { ApiError } from '../../core/transport'
import { isJsonRecord } from '../../lib/wire-decode'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { MergedActivityRelayQuery } from '../../__generated__/MergedActivityRelayQuery.graphql'
import activityNextQuery, { type MergedActivityRelayNextQuery } from '../../__generated__/MergedActivityRelayNextQuery.graphql'
import type {
  MergedActivityRelay_query$data,
  MergedActivityRelay_query$key,
  MergedActivitySource,
} from '../../__generated__/MergedActivityRelay_query.graphql'

export type ActivitySource = Exclude<MergedActivitySource, '%future added value'>
export type ActivityConnection = MergedActivityRelay_query$data['mergedActivityConnection']

export interface ActivityFilter {
  readonly source: ActivitySource | 'ALL'
  readonly keeper: string
  readonly search: string
}

const PAGE_SIZE = 80

const activityQuery = graphql`
  query MergedActivityRelayQuery(
    $first: Int!
    $sources: [MergedActivitySource!]
    $keeper: String
    $search: String
  ) {
    ...MergedActivityRelay_query @arguments(first: $first, sources: $sources, keeper: $keeper, search: $search)
  }
`

const activityFragment = graphql`
  fragment MergedActivityRelay_query on Query
  @argumentDefinitions(
    first: { type: "Int!" }
    after: { type: "String" }
    sources: { type: "[MergedActivitySource!]" }
    keeper: { type: "String" }
    search: { type: "String" }
  )
  @refetchable(queryName: "MergedActivityRelayNextQuery") {
    mergedActivityConnection(
      first: $first
      after: $after
      sources: $sources
      keeper: $keeper
      search: $search
    ) @connection(key: "MergedActivityRelay_mergedActivityConnection", filters: ["sources", "keeper", "search"]) {
      generatedAt
      totalLoaded
      edges {
        cursor
        node {
          entryId
          source
          severity
          observedAt
          keeper
          title
          detailCode
          correlationId
          routeHref
          fieldsJson
        }
      }
      pageInfo {
        hasNextPage
        endCursor
      }
      sourceCounts {
        source
        count
      }
      degradedSources
    }
  }
`

export type ActivityQueryRef = PreloadedQuery<MergedActivityRelayQuery>

type Opening =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly error: ApiError }
  | { readonly kind: 'ready'; readonly queryRef: ActivityQueryRef }

/** One mounted opening owns one filter and its retained first page. Changing
 * filters or reloading unmounts the fragment, cancelling both network reads. */
export function useActivityOpening({ source, keeper, search }: ActivityFilter): Opening {
  const environment = useRelayEnvironment()
  const [queryRef, load] = useQueryLoader<MergedActivityRelayQuery>(activityQuery)
  const [result, setResult] = useState<'loading' | 'ready' | ApiError>('loading')
  useEffect(() => {
    const controller = new AbortController()
    const variables = {
      first: PAGE_SIZE,
      sources: source === 'ALL' ? null : [source],
      keeper: keeper || null,
      search: search || null,
    }
    load(variables, { fetchPolicy: 'store-only' })
    void fetchRelayQuery<MergedActivityRelayQuery>(activityQuery, variables, {
      environment,
      signal: controller.signal,
    }).then(reply => {
      if (!controller.signal.aborted) setResult(reply.ok ? 'ready' : reply.error)
    })
    return () => controller.abort()
  }, [source, keeper, search, environment, load])

  if (typeof result === 'object') return { kind: 'failed', error: result }
  if (result === 'loading' || !queryRef) return { kind: 'loading' }
  return { kind: 'ready', queryRef }
}

export function accessLost(error: ApiError | null): boolean {
  return error?.kind === 'unauthorized' || error?.kind === 'forbidden' || error?.kind === 'epoch_stale'
}

function nullableString(value: unknown): boolean {
  return value == null || typeof value === 'string'
}

// Validate the containers that are read by the list and count effect. A
// malformed data envelope must never take down the surrounding Logs screen.
function readable(connection: ActivityConnection): boolean {
  return isJsonRecord(connection)
    && Number.isFinite(connection.generatedAt)
    && Number.isInteger(connection.totalLoaded)
    && Array.isArray(connection.sourceCounts)
    && connection.sourceCounts.every(count => isJsonRecord(count)
      && typeof count.source === 'string' && Number.isInteger(count.count))
    && Array.isArray(connection.degradedSources)
    && connection.degradedSources.every(source => typeof source === 'string')
    && isJsonRecord(connection.pageInfo)
    && typeof connection.pageInfo.hasNextPage === 'boolean'
    && (!connection.pageInfo.hasNextPage || typeof connection.pageInfo.endCursor === 'string')
    && Array.isArray(connection.edges)
    && connection.edges.every(edge => isJsonRecord(edge) && isJsonRecord(edge.node)
      && typeof edge.node.entryId === 'string'
      && typeof edge.node.source === 'string'
      && typeof edge.node.severity === 'string'
      && typeof edge.node.title === 'string'
      && nullableString(edge.node.keeper)
      && nullableString(edge.node.detailCode)
      && nullableString(edge.node.correlationId)
      && nullableString(edge.node.routeHref)
      && Number.isFinite(edge.node.observedAt))
}

export function useActivityPage(queryRef: ActivityQueryRef) {
  const query = usePreloadedQuery<MergedActivityRelayQuery>(activityQuery, queryRef)
  const environment = useRelayEnvironment()
  const { mergedActivityConnection: answer } = useFragment<MergedActivityRelay_query$key>(activityFragment, query)
  const [after, setAfter] = useState<string | null>(null)
  const [error, setError] = useState<ApiError | null>(null)

  // In react-relay 21.0.1, loadNext's Disposable can be empty. An abandoned
  // read can then overwrite counts or append to a refreshed page with the
  // same cursor. Subscribe to Relay's generated query with a cancellable
  // lifetime. The connection handler still owns merging all the edges.
  useEffect(() => {
    if (after === null) return
    const controller = new AbortController()
    void fetchRelayQuery<MergedActivityRelayNextQuery>(
      activityNextQuery,
      { ...queryRef.variables, after },
      { environment, signal: controller.signal },
    ).then(reply => {
      if (controller.signal.aborted) return
      setAfter(null)
      if (!reply.ok) setError(reply.error)
    })
    return () => controller.abort()
  }, [after, environment, queryRef])

  const checked = useMemo(() => readable(answer) ? answer : null, [answer])
  const connection = accessLost(error) ? null : checked
  const next = connection?.pageInfo.hasNextPage ? connection.pageInfo.endCursor : null
  const loadMore = () => {
    if (next == null || after !== null) return
    setError(null)
    setAfter(next)
  }
  return { connection, hasNext: next != null, loadMore, isLoadingNext: after !== null, error }
}
