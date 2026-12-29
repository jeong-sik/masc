import { html } from '../../lib/html'
import { Suspense, useEffect, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { isDismissEscape } from '../../lib/keyboard'
import { graphql } from 'relay-runtime'
import { useFragment, usePreloadedQuery, useQueryLoader, type PreloadedQuery } from 'react-relay'
import type { WikiSearchQuery } from '../../__generated__/WikiSearchQuery.graphql'
import type { WikiSearchResult_hit$data, WikiSearchResult_hit$key } from '../../__generated__/WikiSearchResult_hit.graphql'
import type { WikiSearchResults_search$key } from '../../__generated__/WikiSearchResults_search.graphql'
import { ErrorBoundary } from '../../components/common/error-boundary'

export const wikiSearchQuery = graphql`
  query WikiSearchQuery($query: String!, $limit: Int = 30) {
    wikiSearch(query: $query, limit: $limit) {
      ...WikiSearchResults_search
    }
  }
`

export const wikiSearchResultsFragment = graphql`
  fragment WikiSearchResults_search on WikiSearch {
    query
    limit
    results {
      ...WikiSearchResult_hit
    }
  }
`

export const wikiSearchHitFragment = graphql`
  fragment WikiSearchResult_hit on WikiSearchHit {
    page {
      id
      slug
      title
      summary
      source
      updated
      revision
      tags
    }
    score
    matchTier
    snippets {
      line
      text
    }
  }
`

type RelayWikiSearchTier = WikiSearchResult_hit$data['matchTier']

function mapWikiSearchTier(tier: RelayWikiSearchTier): 'whole_query' | 'every_term' {
  switch (tier) {
    case 'WHOLE_QUERY': return 'whole_query'
    case 'EVERY_TERM': return 'every_term'
    default: {
      const unnamed: '%future added value' = tier
      throw new Error(`알 수 없는 Wiki 검색 일치 등급입니다: ${String(unnamed)}`)
    }
  }
}

function WikiSearchResultRow(props: {
  readonly hit: WikiSearchResult_hit$key
  readonly selectedSlug: string | null
  readonly onSelectPage: (slug: string) => void
}) {
  const hit = useFragment<WikiSearchResult_hit$key>(wikiSearchHitFragment, props.hit)
  return html`
    <button
      type="button"
      className="kn-row-btn"
      data-selected=${props.selectedSlug === hit.page.slug ? 'true' : 'false'}
      data-opens-detail
      onClick=${() => props.onSelectPage(hit.page.slug)}
    >
      <div className="kn-row-top">
        <span className="kn-row-title" title=${hit.page.title}>${hit.page.title}</span>
        <span className="kn-badge kn-badge--info">${mapWikiSearchTier(hit.matchTier)}</span>
      </div>
      <div className="kn-row-meta">
        <span className="mono">${hit.page.slug}</span>
        <span>rev ${hit.page.revision}</span>
      </div>
      ${hit.snippets[0] && html`
        <div className="kn-sub-line">L${hit.snippets[0].line}: ${hit.snippets[0].text}</div>
      `}
    </button>
  `
}

function WikiSearchAnswer(props: {
  readonly queryRef: PreloadedQuery<WikiSearchQuery>
  readonly selectedSlug: string | null
  readonly onSelectPage: (slug: string) => void
  readonly onClose: () => void
}) {
  const searchRef = usePreloadedQuery<WikiSearchQuery>(wikiSearchQuery, props.queryRef).wikiSearch
  const search = useFragment<WikiSearchResults_search$key>(wikiSearchResultsFragment, searchRef)
  return html`
    <div className="kn-search-results">
      <div className="kn-row-meta">
        <span>검색 결과: <strong>${search.results.length}</strong>건 ("${search.query}")</span>
        <button type="button" className="btn-ghost kn-btn-compact" onClick=${props.onClose}>검색 닫기</button>
      </div>
      ${search.results.map((hit, index) => html`
        <${WikiSearchResultRow}
          key=${index}
          hit=${hit}
          selectedSlug=${props.selectedSlug}
          onSelectPage=${props.onSelectPage}
        />
      `)}
    </div>
  `
}

export function WikiSearchResults(props: {
  readonly selectedSlug: string | null
  readonly onSelectPage: (slug: string) => void
  readonly onActiveChange?: (active: boolean) => void
}) {
  const [query, setQuery] = useState('')
  const [submitted, setSubmitted] = useState<{ readonly query: string; readonly version: number } | null>(null)
  const [queryRef, loadQuery, disposeQuery] = useQueryLoader<WikiSearchQuery>(wikiSearchQuery)
  const [retryVersion, setRetryVersion] = useState(0)

  useEffect(() => {
    if (!submitted) {
      disposeQuery()
      return
    }
    loadQuery({ query: submitted.query, limit: 30 }, { fetchPolicy: 'store-or-network' })
    return () => disposeQuery()
  }, [submitted, loadQuery, disposeQuery])

  const close = () => {
    setQuery('')
    setSubmitted(null)
    setRetryVersion(0)
    props.onActiveChange?.(false)
  }

  return html`
    <form
        className="kn-search-row"
        onSubmit=${(event: SyntheticEvent) => {
          event.preventDefault()
          const text = query.trim()
          if (!text) {
            close()
            return
          }
          setSubmitted((previous) => ({ query: text, version: (previous?.version ?? 0) + 1 }))
          setRetryVersion(0)
          props.onActiveChange?.(true)
        }}
      >
        <input
          type="search"
          enterKeyHint="search"
          className="kn-input kn-search-input"
          placeholder="Wiki 전문 검색…"
          value=${query}
          onInput=${(event: SyntheticEvent) => {
            const value = (event.target as HTMLInputElement).value
            setQuery(value)
            if (!value.trim()) close()
          }}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
            if (!isDismissEscape(e)) return
            if (query !== '' || submitted !== null) {
              e.preventDefault()
              e.stopPropagation()
              setQuery('')
              close()
            } else {
              e.currentTarget.blur()
            }
          }}
          aria-label="Wiki 검색"
        />
        <button type="submit" className="btn-ghost" disabled=${!query.trim()}>검색</button>
      </form>
      ${submitted && html`
        <${ErrorBoundary}
          key=${`${submitted.version}:${retryVersion}`}
          label="Wiki 검색"
          fallback=${(error: Error, reset: () => void) => html`
            <div className="kn-notice kn-notice--err">
              <span role="alert">Wiki 검색 실패: ${error.message}</span>
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => {
                  loadQuery({ query: submitted.query, limit: 30 }, { fetchPolicy: 'network-only' })
                  setRetryVersion((value) => value + 1)
                  reset()
                }}
              >다시 시도</button>
            </div>
          `}
        >
          <${Suspense} fallback=${html`<span className="dtable-absent">검색 중…</span>`}>
            ${queryRef
              ? html`<${WikiSearchAnswer}
                  queryRef=${queryRef}
                  selectedSlug=${props.selectedSlug}
                  onSelectPage=${props.onSelectPage}
                  onClose=${close}
                />`
              : html`<span className="dtable-absent">검색 중…</span>`}
          <//>
        <//>
      `}
  `
}
