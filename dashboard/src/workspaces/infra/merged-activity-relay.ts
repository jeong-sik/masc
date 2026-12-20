import { useEffect, useState } from 'react'
import { useFragment, usePreloadedQuery, useQueryLoader, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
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
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'ready'; readonly queryRef: ActivityQueryRef }

/** One mounted opening owns one filter and its retained first page. Changing
 * filters or reloading unmounts the fragment, cancelling both network reads. */
export function useActivityOpening({ source, keeper, search }: ActivityFilter): Opening {
  const environment = useRelayEnvironment()
  const [queryRef, load] = useQueryLoader<MergedActivityRelayQuery>(activityQuery)
  const [result, setResult] = useState<'loading' | 'ready' | { message: string }>('loading')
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
      if (!controller.signal.aborted) setResult(reply.ok ? 'ready' : { message: reply.error.message })
    })
    return () => controller.abort()
  }, [source, keeper, search, environment, load])

  if (typeof result === 'object') return { kind: 'failed', message: result.message }
  if (result === 'loading' || !queryRef) return { kind: 'loading' }
  return { kind: 'ready', queryRef }
}

export function useActivityPage(queryRef: ActivityQueryRef) {
  const query = usePreloadedQuery<MergedActivityRelayQuery>(activityQuery, queryRef)
  const environment = useRelayEnvironment()
  const { mergedActivityConnection: connection } = useFragment<MergedActivityRelay_query$key>(activityFragment, query)
  const [after, setAfter] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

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
      if (!reply.ok) setError(reply.error.message)
    })
    return () => controller.abort()
  }, [after, environment, queryRef])

  const next = connection?.pageInfo.hasNextPage ? connection.pageInfo.endCursor : null
  const loadMore = () => {
    if (next == null || after !== null) return
    setError(null)
    setAfter(next)
  }
  return { connection, hasNext: next != null, loadMore, isLoadingNext: after !== null, error }
}
