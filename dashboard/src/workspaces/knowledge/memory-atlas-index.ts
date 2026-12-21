import { html } from '../../lib/html'
import { useMemo, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { isDismissEscape } from '../../lib/keyboard'
import type { GraphClusterBox } from './memory-graph-model'

interface AtlasIndexProps {
  readonly clusters: readonly GraphClusterBox[]
  readonly onEnter: (cluster: GraphClusterBox) => void
  readonly onShowMap: () => void
}

const PAGE_SIZE = 6

export function AtlasIndex({ clusters, onEnter, onShowMap }: AtlasIndexProps) {
  const [query, setQuery] = useState('')
  const [page, setPage] = useState(0)
  const search = query.trim().normalize().toLowerCase()
  const matches = useMemo(
    () => search === '' ? clusters : clusters.filter((cluster) => cluster.label.normalize().toLowerCase().includes(search)),
    [clusters, search],
  )
  const lastPage = Math.max(0, Math.ceil(matches.length / PAGE_SIZE) - 1)
  const activePage = Math.min(page, lastPage)
  const start = activePage * PAGE_SIZE
  const end = Math.min(start + PAGE_SIZE, matches.length)

  return html`
    <section className="mg-atlas-index" aria-label="기억 묶음" data-testid="mg-atlas-index">
      <header className="mg-atlas-index-head">
        <h3 className="mg-atlas-index-heading">기억 묶음</h3>
        <div className="mg-atlas-index-tools">
          <input
            className="mg-atlas-index-search"
            type="search"
            aria-label="기억 묶음 검색"
            placeholder="기억 묶음 검색"
            value=${query}
            onInput=${(event: SyntheticEvent) => {
              setQuery((event.currentTarget as HTMLInputElement).value)
              setPage(0)
            }}
            onKeyDown=${(event: ReactKeyboardEvent<HTMLInputElement>) => {
              if (!isDismissEscape(event)) return
              if (query !== '') {
                event.preventDefault()
                event.stopPropagation()
                setQuery('')
                setPage(0)
              }
            }}
          />
          <button type="button" className="mg-atlas-index-show-map" onClick=${onShowMap}>전체 관계도</button>
        </div>
      </header>
      ${matches.length === 0 ? html`
        <p className="mg-atlas-index-empty" role="status">${search ? '검색 결과가 없습니다.' : '표시할 기억 묶음이 없습니다.'}</p>
      ` : html`
        <ul className="mg-atlas-index-list" role="list">
          ${matches.slice(start, end).map((cluster) => html`
            <li key=${cluster.id}>
              <button
                type="button"
                className=${`mg-atlas-index-item mg-atlas-territory--${cluster.tone}`}
                onClick=${() => onEnter(cluster)}
              >
                <span className="mg-atlas-index-title">${cluster.label}</span>${' '}
                <span className="mg-atlas-index-count">${cluster.nodeIds.length.toLocaleString()}건</span>
                <span className="mg-atlas-index-open" aria-hidden="true">↗</span>
              </button>
            </li>
          `)}
        </ul>
        <div className="mg-atlas-index-pages" role="group" aria-label="기억 묶음 페이지">
          <span className="mg-atlas-index-range" role="status">${start + 1}–${end} / ${matches.length.toLocaleString()}</span>
          ${lastPage > 0 && html`
            <button
              type="button"
              className="mg-atlas-index-page"
              aria-label="이전 페이지"
              aria-disabled=${activePage === 0}
              onClick=${() => {
                if (activePage > 0) setPage(activePage - 1)
              }}
            >이전</button>
            <button
              type="button"
              className="mg-atlas-index-page"
              aria-label="다음 페이지"
              aria-disabled=${activePage === lastPage}
              onClick=${() => {
                if (activePage < lastPage) setPage(activePage + 1)
              }}
            >다음</button>
          `}
        </div>
      `}
    </section>
  `
}
