import { useEffect, useState } from 'react'
import { usePaginationFragment, usePreloadedQuery, useQueryLoader, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { MergedActivityRelayQuery } from '../../__generated__/MergedActivityRelayQuery.graphql'
import type { MergedActivityRelayNextQuery } from '../../__generated__/MergedActivityRelayNextQuery.graphql'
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
 * filters or reloading unmounts the fragment, including any ongoing loadNext. */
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
  const { data, hasNext, loadNext, isLoadingNext } =
    usePaginationFragment<MergedActivityRelayNextQuery, MergedActivityRelay_query$key>(activityFragment, query)
  const [error, setError] = useState<string | null>(null)
  const loadMore = () => {
    if (!hasNext || isLoadingNext) return
    setError(null)
    loadNext(PAGE_SIZE, { onComplete: failure => setError(failure?.message ?? null) })
  }
  return { connection: data.mergedActivityConnection, hasNext, loadMore, isLoadingNext, error }
}
