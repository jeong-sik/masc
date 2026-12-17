import { graphql } from 'relay-runtime'
import { startTransition, useEffect, useMemo, useRef, useState } from 'react'
import {
  usePaginationFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import type { WikiPageListPaginationQuery } from '../../__generated__/WikiPageListPaginationQuery.graphql'
import type { WikiPageList_query$data, WikiPageList_query$key } from '../../__generated__/WikiPageList_query.graphql'
import type { WikiTabIndexQuery } from '../../__generated__/WikiTabIndexQuery.graphql'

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

export function useWikiPageList(queryRef: PreloadedQuery<WikiTabIndexQuery>, filters: WikiPageFilters) {
  const query = usePreloadedQuery<WikiTabIndexQuery>(wikiTabIndexQuery, queryRef)
  const {
    data,
    loadNext,
    hasNext,
    isLoadingNext,
    refetch,
  } = usePaginationFragment<WikiPageListPaginationQuery, WikiPageList_query$key>(
    wikiPageListFragment,
    query,
  )
  const [paginationError, setPaginationError] = useState<string | null>(null)
  const previousFilters = useRef(filters)
  useEffect(() => {
    const previous = previousFilters.current
    if (previous.sort === filters.sort && previous.tag === filters.tag && previous.source === filters.source) return
    previousFilters.current = filters
    setPaginationError(null)
    startTransition(() => {
      refetch(
        {
          sort: relaySort(filters.sort),
          tag: filters.tag.trim() || null,
          source: relaySource(filters.source),
        },
        {
          fetchPolicy: 'network-only',
          onComplete: (error) => setPaginationError(error?.message ?? null),
        },
      )
    })
  }, [filters, refetch])

  const pages = useMemo<readonly WikiPageListNode[]>(
    () => data.wikiIndex.pages.edges.map((edge, index) => {
      if (!edge.node || typeof edge.node.slug !== 'string') {
        throw new Error(`Wiki 인덱스 응답의 pages[${index}] 항목은 객체여야 합니다.`)
      }
      return edge.node
    }),
    [data.wikiIndex.pages.edges],
  )
  const loadNextPage = () => {
    setPaginationError(null)
    startTransition(() => {
      loadNext(25, {
        onComplete: (error) => setPaginationError(error?.message ?? null),
      })
    })
  }
  return {
    wikiIndex: data.wikiIndex,
    pages,
    hasNext,
    isLoadingNext,
    loadNextPage,
    paginationError,
  }
}

export type WikiPageListData = ReturnType<typeof useWikiPageList>
