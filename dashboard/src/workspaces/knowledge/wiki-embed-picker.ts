/**
 * Quick Embed Picker (`위키·아티팩트 삽입`) for the Librarian Wiki Markdown editor.
 *
 * Inserts canonical Obsidian-style embed syntax (`![[wiki:<slug>]]` or
 * `![[artifact:<id>]]`) with one click so authors never type raw IDs by hand.
 *
 * - Wiki pages come from the editor's loaded Connection (`wikiPages`). Empty
 *   searches filter those nodes locally; submitted searches use `WikiSearchQuery`.
 *   A failed Connection read retries through the editor's shared recovery path.
 * - Published artifacts lazily read `Query.publishedArtifacts` via the shared
 *   `PUBLISHED_ARTIFACTS_LIST_KEY` `resourceCache` entry, gated by
 *   `canAccessMemberWorkspace(session)` (zero speculative 401/403 calls). The
 *   list renders from that entry's state, so every outcome of a read is shown.
 */

import { html } from '../../lib/html'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { Suspense, useEffect, useMemo, useState, type SyntheticEvent } from 'react'
import { useFragment, usePreloadedQuery, useQueryLoader, type PreloadedQuery } from 'react-relay'
import {
  authSession,
  canAccessMemberWorkspace,
  sessionEpoch,
} from '../../core/auth'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { PopoverMenu } from '../../components/primitives'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { artifactFormatLabel } from '../../api/artifact-format'
import type { WikiSearchQuery } from '../../__generated__/WikiSearchQuery.graphql'
import type { WikiSearchResult_hit$key } from '../../__generated__/WikiSearchResult_hit.graphql'
import type { WikiSearchResults_search$key } from '../../__generated__/WikiSearchResults_search.graphql'
import { wikiSearchHitFragment, wikiSearchQuery, wikiSearchResultsFragment } from './wiki-search-results'
import {
  PUBLISHED_ARTIFACTS_LIST_KEY,
  readPublishedArtifactsList,
  type ArtifactListBundle,
} from './artifact-observations'
import type { PublishedArtifactItem } from './types'

type EmbedPickerTab = 'wiki' | 'artifact'

export interface WikiEmbedPage {
  readonly slug: string
  readonly title: string
  readonly revision: number
  readonly tags: readonly string[]
}

/** The canonical Connection nodes already loaded by the Wiki editor. */
export type WikiEmbedPages =
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly pages: readonly WikiEmbedPage[] }
  | { readonly kind: 'failed'; readonly message: string }

const MAX_PICKER_RESULTS = 40

const NO_ARTIFACT_LIST_MESSAGE = '발행된 산출물 목록을 받지 못했습니다.'

const NO_PAGES: readonly WikiEmbedPage[] = []
const NO_ARTIFACTS: readonly PublishedArtifactItem[] = []

export interface WikiEmbedPickerProps {
  readonly wikiPages: WikiEmbedPages
  /** Reads the wiki page list: `mount` when the wiki tab opens, `manual` from the retry button. */
  readonly onLoadWikiPages: (reason: 'mount' | 'manual') => void
  readonly currentSlug?: string | null
  readonly disabled?: boolean
  readonly onInsertEmbed: (markdown: string) => void
}

export function formatWikiEmbed(slug: string): string {
  return `![[wiki:${slug.trim()}]]`
}

export function formatArtifactEmbed(id: string): string {
  return `![[artifact:${id.trim()}]]`
}

function artifactsOf(obs: Observed<ArtifactListBundle> | null): readonly PublishedArtifactItem[] {
  return obs !== null && obs.kind === 'value' ? obs.data.artifacts : NO_ARTIFACTS
}

/** The message for a read that ended without a list, or null when there is a list or a read is running. */
function artifactListProblem(obs: Observed<ArtifactListBundle>): string | null {
  switch (obs.kind) {
    case 'loading':
    case 'value':
      return null
    case 'failed':
      return obs.error.message
    case 'absent':
    case 'unreported':
      return obs.reason ?? NO_ARTIFACT_LIST_MESSAGE
  }
}

function RetryNotice({ message, testId, onRetry }: {
  readonly message: string
  readonly testId: string
  readonly onRetry: () => void
}) {
  return html`
    <div className="kn-notice kn-notice--err" data-testid=${testId}>
      <span role="alert">${message}</span>
      <button
        type="button"
        className="btn-ghost kn-btn-compact"
        data-testid=${`${testId}-retry`}
        onClick=${onRetry}
      >
        다시 불러오기
      </button>
    </div>
  `
}

function WikiEmbedPageOption(props: {
  readonly page: WikiEmbedPage
  readonly currentSlug?: string | null
  readonly onSelectPage: (slug: string) => void
}) {
  const { page } = props
  return html`
    <div role="listitem">
      <button
        type="button"
        className="kn-embed-picker-item"
        data-testid=${`wiki-embed-option-wiki-${page.slug}`}
        onClick=${() => props.onSelectPage(page.slug)}
      >
        <span className="kn-embed-picker-title">
          ${page.title}
          ${props.currentSlug === page.slug ? ' (현재 페이지)' : ''}
        </span>
        <span className="kn-embed-picker-meta">
          <span className="mono">${page.slug}</span>
          <span>rev ${page.revision}</span>
        </span>
      </button>
    </div>
  `
}

function WikiEmbedSearchHit(props: {
  readonly hit: WikiSearchResult_hit$key
  readonly currentSlug?: string | null
  readonly onSelectPage: (slug: string) => void
}) {
  const hit = useFragment<WikiSearchResult_hit$key>(wikiSearchHitFragment, props.hit)
  return html`<${WikiEmbedPageOption} page=${hit.page} currentSlug=${props.currentSlug} onSelectPage=${props.onSelectPage} />`
}

function WikiEmbedSearchAnswer(props: {
  readonly queryRef: PreloadedQuery<WikiSearchQuery>
  readonly currentSlug?: string | null
  readonly onSelectPage: (slug: string) => void
}) {
  const searchRef = usePreloadedQuery<WikiSearchQuery>(wikiSearchQuery, props.queryRef).wikiSearch
  const search = useFragment<WikiSearchResults_search$key>(wikiSearchResultsFragment, searchRef)
  if (search.results.length === 0) {
    return html`<div className="kn-embed-picker-list"><span className="dtable-absent">일치하는 Wiki 페이지가 없습니다.</span></div>`
  }
  return html`
    <div className="kn-embed-picker-list" role="list" aria-label="삽입할 Wiki 페이지 검색 결과">
      ${search.results.map((hit, index) => html`
        <${WikiEmbedSearchHit}
          key=${index}
          hit=${hit}
          currentSlug=${props.currentSlug}
          onSelectPage=${props.onSelectPage}
        />
      `)}
    </div>
  `
}

export function WikiEmbedPicker({
  wikiPages,
  onLoadWikiPages,
  currentSlug,
  disabled = false,
  onInsertEmbed,
}: WikiEmbedPickerProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canListArtifacts = canAccessMemberWorkspace(session)

  const [open, setOpen] = useState(false)
  const [tab, setTab] = useState<EmbedPickerTab>('wiki')
  const sourceTabs = useManualTabs(tab)
  const [query, setQuery] = useState('')
  const [submittedSearch, setSubmittedSearch] = useState<{ readonly query: string; readonly version: number } | null>(null)
  const [searchQueryRef, loadSearchQuery, disposeSearchQuery] = useQueryLoader<WikiSearchQuery>(wikiSearchQuery)
  const [searchRetryVersion, setSearchRetryVersion] = useState(0)

  // Read only while the picker is open, so a closed picker creates no cache entry.
  const artifactsObs = open && canListArtifacts
    ? resourceCache.observe<ArtifactListBundle>(PUBLISHED_ARTIFACTS_LIST_KEY).value
    : null
  const artifacts = artifactsOf(artifactsObs)

  useEffect(() => {
    if (disabled) setOpen(false)
  }, [disabled])

  useEffect(() => {
    if (!open || tab !== 'wiki' || !submittedSearch) {
      disposeSearchQuery()
      return
    }
    loadSearchQuery({ query: submittedSearch.query, limit: 30 }, { fetchPolicy: 'store-or-network' })
    return () => disposeSearchQuery()
  }, [open, tab, submittedSearch, epoch, loadSearchQuery, disposeSearchQuery])

  useEffect(() => {
    if (!open || tab !== 'artifact' || !canListArtifacts) return
    void readPublishedArtifactsList('mount')
  }, [open, tab, canListArtifacts, epoch])

  const pages = wikiPages.kind === 'ready' ? wikiPages.pages : NO_PAGES

  const matchedPages = useMemo(() => {
    const q = query.trim().toLowerCase()
    return pages.filter((page) => {
      if (!q) return true
      return (
        page.title.toLowerCase().includes(q)
        || page.slug.toLowerCase().includes(q)
        || page.tags.some((t) => t.toLowerCase().includes(q))
      )
    })
  }, [pages, query])

  const filteredPages = useMemo(
    () => matchedPages.slice(0, MAX_PICKER_RESULTS),
    [matchedPages],
  )
  const hiddenPagesCount = Math.max(0, matchedPages.length - filteredPages.length)

  const matchedArtifacts = useMemo(() => {
    const q = query.trim().toLowerCase()
    return artifacts.filter((item) => {
      if (!q) return true
      return (
        item.title.toLowerCase().includes(q)
        || item.id.toLowerCase().includes(q)
        || item.summary.toLowerCase().includes(q)
      )
    })
  }, [artifacts, query])

  const filteredArtifacts = useMemo(
    () => matchedArtifacts.slice(0, MAX_PICKER_RESULTS),
    [matchedArtifacts],
  )
  const hiddenArtifactsCount = Math.max(0, matchedArtifacts.length - filteredArtifacts.length)

  const selectEmbed = (snippet: string) => {
    setOpen(false)
    setQuery('')
    setSubmittedSearch(null)
    onInsertEmbed(snippet)
  }

  if (disabled) {
    return html`
      <button
        type="button"
        className="btn-ghost kn-btn-compact"
        data-testid="wiki-embed-picker-trigger"
        disabled
      >
        Wiki·산출물 삽입 ▾
      </button>
    `
  }

  const loadingMessage = open && (
    tab === 'wiki'
      ? !submittedSearch && wikiPages.kind === 'loading' && 'Wiki 목록 불러오는 중…'
      : artifactsObs?.kind === 'loading' && '산출물 목록 불러오는 중…'
  )

  const renderWikiPages = () => {
    if (submittedSearch) {
      return html`
        <${ErrorBoundary}
          key=${`${submittedSearch.version}:${searchRetryVersion}`}
          label="Wiki 임베드 검색"
          fallback=${(error: Error, reset: () => void) => html`
            <${RetryNotice}
              message=${error.message}
              testId="wiki-embed-picker-wiki-error"
              onRetry=${() => {
                loadSearchQuery({ query: submittedSearch.query, limit: 30 }, { fetchPolicy: 'network-only' })
                setSearchRetryVersion((value) => value + 1)
                reset()
              }}
            />
          `}
        >
          <${Suspense} fallback=${html`<span className="dtable-absent">Wiki 검색 중…</span>`}>
            ${searchQueryRef
              ? html`<${WikiEmbedSearchAnswer}
                  queryRef=${searchQueryRef}
                  currentSlug=${currentSlug}
                  onSelectPage=${(slug: string) => selectEmbed(formatWikiEmbed(slug))}
                />`
              : html`<span className="dtable-absent">Wiki 검색 중…</span>`}
          <//>
        <//>
      `
    }
    switch (wikiPages.kind) {
      case 'loading':
        return html`<span className="dtable-absent" aria-hidden="true">Wiki 목록 불러오는 중…</span>`
      case 'failed':
        return html`
          <${RetryNotice}
            message=${wikiPages.message}
            testId="wiki-embed-picker-wiki-error"
            onRetry=${() => onLoadWikiPages('manual')}
          />
        `
      case 'ready':
        break
    }
    if (filteredPages.length === 0) {
      return html`<div className="kn-embed-picker-list"><span className="dtable-absent">일치하는 Wiki 페이지가 없습니다.</span></div>`
    }
    return html`
      <div className="kn-embed-picker-list" role="list" aria-label="삽입할 Wiki 페이지 목록">
        ${filteredPages.map((page) => html`
          <${WikiEmbedPageOption}
            key=${page.slug}
            page=${page}
            currentSlug=${currentSlug}
            onSelectPage=${(slug: string) => selectEmbed(formatWikiEmbed(slug))}
          />
        `)}
      </div>
      ${hiddenPagesCount > 0 && html`
        <div className="kn-embed-picker-overflow" data-testid="wiki-embed-picker-overflow">
          +${hiddenPagesCount}건 더 있음 — 검색어로 좁혀주세요
        </div>
      `}
    `
  }

  const renderArtifacts = () => {
    if (!canListArtifacts || artifactsObs === null) {
      return html`
        <div className="kn-notice kn-notice--info" role="status">
          산출물 목록 조회는 작업 공간 구성원(Worker 또는 Admin) 권한이 필요합니다.
        </div>
      `
    }
    const problem = artifactListProblem(artifactsObs)
    if (problem !== null) {
      return html`
        <${RetryNotice}
          message=${problem}
          testId="wiki-embed-picker-artifact-error"
          onRetry=${() => { void readPublishedArtifactsList('manual') }}
        />
      `
    }
    if (artifactsObs.kind === 'loading') {
      return html`<span className="dtable-absent" aria-hidden="true">산출물 목록 불러오는 중…</span>`
    }
    if (filteredArtifacts.length === 0) {
      return html`<div className="kn-embed-picker-list"><span className="dtable-absent">일치하는 산출물이 없습니다.</span></div>`
    }
    return html`
      <div className="kn-embed-picker-list" role="list" aria-label="삽입할 산출물 목록">
        ${filteredArtifacts.map((item) => html`
          <div key=${item.id} role="listitem">
            <button
              type="button"
              className="kn-embed-picker-item"
              data-testid=${`wiki-embed-option-artifact-${item.id}`}
              onClick=${() => selectEmbed(formatArtifactEmbed(item.id))}
            >
              <span className="kn-embed-picker-title">${item.title}</span>
              <span className="kn-embed-picker-meta">
                <span className="mono">${item.id}</span>
                <span className="kn-badge">${artifactFormatLabel(item.format)}</span>
              </span>
            </button>
          </div>
        `)}
      </div>
      ${hiddenArtifactsCount > 0 && html`
        <div className="kn-embed-picker-overflow" data-testid="wiki-embed-picker-overflow">
          +${hiddenArtifactsCount}건 더 있음 — 검색어로 좁혀주세요
        </div>
      `}
    `
  }

  return html`
    <span className="sr-only" role="status">${loadingMessage}</span>
    <${PopoverMenu}
      align="right"
      role="dialog"
      open=${open}
      onOpenChange=${(next: boolean) => {
        setOpen(next)
        if (!next) {
          setQuery('')
          setSubmittedSearch(null)
        }
      }}
      closeOnSelect=${false}
      triggerLabel="Wiki·산출물 삽입 ▾"
      triggerClassName="btn-ghost kn-btn-compact"
      triggerTestId="wiki-embed-picker-trigger"
      popoverTestId="wiki-embed-picker-popover"
      popoverClassName="kn-embed-picker-popover"
      ariaLabel="Wiki·산출물 삽입"
    >
      ${() => html`
        <div className="kn-chips" ...${sourceTabs.list} aria-label="삽입 대상 종류">
          <button
            type="button"
            ...${sourceTabs.tab('wiki')}
            className="btn-ghost btn-sm"
            data-testid="wiki-embed-tab-wiki"
            onClick=${() => setTab('wiki')}
          >
            Wiki
            ${wikiPages.kind === 'ready' && html`
              <span className="kn-count">${wikiPages.pages.length}</span>
            `}
          </button>
          <button
            type="button"
            ...${sourceTabs.tab('artifact')}
            className="btn-ghost btn-sm"
            data-testid="wiki-embed-tab-artifact"
            onClick=${() => setTab('artifact')}
          >
            산출물
            ${artifacts.length > 0 && html`
              <span className="kn-count">${artifacts.length}</span>
            `}
          </button>
        </div>

        <div className="kn-stack-2" ...${sourceTabs.panel}>
          <form
            onSubmit=${(event: SyntheticEvent) => {
              event.preventDefault()
              if (tab !== 'wiki') return
              const text = query.trim()
              if (!text) return
              setSubmittedSearch((previous) => ({ query: text, version: (previous?.version ?? 0) + 1 }))
              setSearchRetryVersion(0)
            }}
          >
            <input
              type="search"
              enterKeyHint="search"
              className="kn-input"
              placeholder=${tab === 'wiki' ? 'Wiki 제목, slug, 태그 검색…' : '산출물 제목, ID 검색…'}
              value=${query}
              onInput=${(event: SyntheticEvent) => {
                setQuery((event.target as HTMLInputElement).value)
                setSubmittedSearch(null)
              }}
              aria-label=${tab === 'wiki' ? 'Wiki 임베드 검색' : '산출물 임베드 검색'}
              data-testid="wiki-embed-picker-search"
            />
          </form>

          ${tab === 'wiki' ? renderWikiPages() : renderArtifacts()}
        </div>
      `}
    <//>
  `
}
