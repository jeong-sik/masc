import { createOperationDescriptor, getRequest, graphql } from 'relay-runtime'
import { startTransition, useMemo, useState } from 'react'
import { usePaginationFragment, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import type { WikiPageListPaginationQuery } from '../../__generated__/WikiPageListPaginationQuery.graphql'
import type { WikiPageList_query$data, WikiPageList_query$key } from '../../__generated__/WikiPageList_query.graphql'
import type { WikiTabIndexQuery } from '../../__generated__/WikiTabIndexQuery.graphql'
import { apiErrorOf } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'

export type WikiPageSort = 'updated' | 'title' | 'rank'

export interface WikiPageFilters {
  readonly sort: WikiPageSort
  readonly tag: string
  readonly source: string
}

export const DEFAULT_WIKI_PAGE_FILTERS: WikiPageFilters = {
  sort: 'updated',
  tag: '',
  source: '',
}

export const wikiTabIndexQuery = graphql`
  query WikiTabIndexQuery(
    $count: Int = 50
    $sort: WikiPageSort = UPDATED
    $tag: String
    $source: WikiSource
  ) {
    ...WikiPageList_query @arguments(
      count: $count
      sort: $sort
      tag: $tag
      source: $source
    )
  }
`

const wikiPageListFragment = graphql`
  fragment WikiPageList_query on Query
  @argumentDefinitions(
    count: { type: "Int", defaultValue: 50 }
    cursor: { type: "String" }
    sort: { type: "WikiPageSort", defaultValue: UPDATED }
    tag: { type: "String" }
    source: { type: "WikiSource" }
  )
  @refetchable(queryName: "WikiPageListPaginationQuery") {
    wikiIndex {
      pagesTotal
      pagesReadable
      pagesUnreadable
      pages(
        first: $count
        after: $cursor
        sort: $sort
        tag: $tag
        source: $source
      )
      @connection(key: "WikiPageList_pages", filters: ["sort", "tag", "source"]) {
        totalCount
        edges {
          node {
            id
            slug
            title
            summary
            source
            updated
            revision
            tags
            backlinkCount
          }
        }
      }
      tags {
        tag
        count
      }
      sources {
        source
        count
      }
      lint {
        totalFindings
      }
    }
  }
`

export type WikiPageListNode = WikiPageList_query$data['wikiIndex']['pages']['edges'][number]['node']

function relaySort(sort: WikiPageSort): 'TITLE' | 'UPDATED' | 'RANK' {
  switch (sort) {
    case 'title': return 'TITLE'
    case 'updated': return 'UPDATED'
    case 'rank': return 'RANK'
  }
}

function relaySource(source: string): 'DIRECT_EXPERIENCE' | 'RESEARCH' | 'EXPERIMENT' | 'OBSERVATION' | null {
  switch (source) {
    case '': return null
    case 'direct_experience': return 'DIRECT_EXPERIENCE'
    case 'research': return 'RESEARCH'
    case 'experiment': return 'EXPERIMENT'
    case 'observation': return 'OBSERVATION'
    default: throw new Error(`알 수 없는 Wiki 출처 필터입니다: ${source}`)
  }
}

export function wikiPageQueryVariables(filters: WikiPageFilters) {
  return {
    count: 50,
    sort: relaySort(filters.sort),
    tag: filters.tag.trim() || null,
    source: relaySource(filters.source),
  }
}

/**
 * The list that `queryRef` holds in the store, and `null` while there is none.
 *
 * The screen reads it with or without a list, so it stays the same screen when one comes or goes: the pages a person
 * has open, the cursor and an upload are kept. `usePreloadedQuery` reads the same store, but not without a query.
 * The query is looked up once: it holds only the fragment, which follows the store. A field of its own would not.
 */
export function useWikiPageList(queryRef: PreloadedQuery<WikiTabIndexQuery> | null) {
  const environment = useRelayEnvironment()
  const query = useMemo(() => {
    if (queryRef === null) return null
    const operation = createOperationDescriptor(getRequest(wikiTabIndexQuery), queryRef.variables)
    return environment.lookup(operation.fragment).data as WikiTabIndexQuery['response']
  }, [environment, queryRef])
  const {
    data,
    loadNext,
    hasNext,
    isLoadingNext,
  } = usePaginationFragment<WikiPageListPaginationQuery, WikiPageList_query$key>(
    wikiPageListFragment,
    query,
  )
  const [pageFailure, setPageFailure] = useState<{ readonly of: typeof queryRef; readonly error: ApiError } | null>(null)
  const pageRead = (error: Error | null) => setPageFailure(error && { of: queryRef, error: apiErrorOf(error) })

  const edges = data?.wikiIndex.pages.edges
  const pages = useMemo<readonly WikiPageListNode[] | undefined>(
    () => edges?.map((edge, index) => {
      if (!edge.node || typeof edge.node.slug !== 'string') {
        throw new Error(`Wiki 인덱스 응답의 pages[${index}] 항목은 객체여야 합니다.`)
      }
      return edge.node
    }),
    [edges],
  )
  const loadNextPage = () => {
    setPageFailure(null)
    startTransition(() => {
      loadNext(25, { onComplete: pageRead })
    })
  }
  if (!data || !pages) return null
  return {
    wikiIndex: data.wikiIndex,
    pages,
    hasNext,
    isLoadingNext,
    loadNextPage,
    /** Why a further page did not come. The list being read again clears it. */
    pageFailure: pageFailure?.of === queryRef ? pageFailure.error : null,
  }
}

export type WikiPageListData = NonNullable<ReturnType<typeof useWikiPageList>>
