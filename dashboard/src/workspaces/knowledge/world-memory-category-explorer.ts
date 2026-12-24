import './world-memory-category-explorer.css'
import { html } from '../../lib/html'
import { useMemo, useState } from 'react'
import { normalizeCategory, toneForCategory } from './memory-graph-model'
import type { WorldClaimRow } from './types'

export interface WorldMemoryCategoryPosition {
  readonly claimId: string | null
  readonly category: string
  readonly page: number
}

interface CategoryExplorerProps {
  readonly claims: readonly WorldClaimRow[]
  readonly categories: readonly { category: string; count: number }[]
  readonly selectedClaimId?: string | null
  readonly position?: { current: WorldMemoryCategoryPosition | null }
  readonly onOpenClaim: (claimId: string) => void
}

const PAGE_SIZE = 8

export function WorldMemoryCategoryExplorer({
  claims, categories, selectedClaimId = null, position, onOpenClaim,
}: CategoryExplorerProps) {
  const [draft, setDraft] = useState(() => position?.current ?? null)
  const manual = draft?.claimId === selectedClaimId ? draft : null
  const manualCategory = manual ? categories.find(({ category }) => category === manual.category) : undefined
  const focusedClaim = selectedClaimId === null ? undefined : claims.find((claim) => claim.claimId === selectedClaimId)
  const focusedCategory = focusedClaim && normalizeCategory(focusedClaim.category ?? 'fact')
  const selected = manualCategory ?? categories.find(({ category }) => category === focusedCategory) ?? categories[0]
  const selectedCategory = selected?.category
  const records = useMemo(
    () => selectedCategory === undefined ? []
      : claims.filter((claim) => normalizeCategory(claim.category ?? 'fact') === selectedCategory),
    [claims, selectedCategory],
  )
  const largest = categories[0]?.count ?? 1
  const focusedIndex = focusedClaim && !manualCategory ? records.indexOf(focusedClaim) : -1
  const focusedPage = Math.floor(Math.max(0, focusedIndex) / PAGE_SIZE)
  const activePage = Math.min((manualCategory ? manual?.page : undefined) ?? focusedPage,
    Math.max(0, Math.ceil(records.length / PAGE_SIZE) - 1))
  const start = activePage * PAGE_SIZE
  const stop = Math.min(start + PAGE_SIZE, records.length)
  const remember = (category: string, page: number, claimId = selectedClaimId) => {
    const next = { claimId, category, page }
    if (position) position.current = next
    setDraft(next)
  }

  return html`
    <section className="wm-categories" aria-label="월드 메모리 카테고리" data-testid="world-memory-categories">
      ${selected ? html`
        <div className="wm-categories-list" role="group" aria-label="기억 카테고리 선택">
          ${categories.map(({ category, count }) => html`
            <button type="button" key=${category}
              className=${`wm-categories-choice mg-atlas-territory--${toneForCategory(category)}`}
              aria-pressed=${category === selected.category}
              onClick=${() => remember(category, 0)}>
              <span>${category.replaceAll('_', ' ')}</span>
              <span>${count.toLocaleString()}</span>
              <span className="wm-categories-bar" aria-hidden="true" style=${{ '--wm-share': `${count * 100 / largest}%` }} />
            </button>
          `)}
        </div>
        <div className="wm-categories-records">
          <header>
            <h4>${selected.category.replaceAll('_', ' ')}</h4>
            <span>${records.length.toLocaleString()}건</span>
          </header>
          <ul>
            ${records.slice(start, stop).map((claim) => html`
              <li key=${claim.claimId}>
                <button type="button" aria-label=${`${claim.claim} · 관계도에서 보기`}
                  aria-current=${claim.claimId === selectedClaimId ? 'true' : undefined}
                  onClick=${() => {
                    remember(selected.category, activePage, claim.claimId)
                    onOpenClaim(claim.claimId)
                  }}>
                  <span>${claim.claim}</span>
                  <span aria-hidden="true">↗</span>
                </button>
              </li>
            `)}
          </ul>
          ${records.length > PAGE_SIZE && html`
            <div className="wm-categories-pager" role="group" aria-label="카테고리 기억 페이지">
              <span role="status">${start + 1}–${stop} / ${records.length.toLocaleString()}</span>
              <button type="button" className="mg-zoom-btn" aria-disabled=${start === 0}
                onClick=${() => { if (start > 0) remember(selected.category, activePage - 1) }}>이전</button>
              <button type="button" className="mg-zoom-btn" aria-disabled=${stop === records.length}
                onClick=${() => { if (stop < records.length) remember(selected.category, activePage + 1) }}>다음</button>
            </div>
          `}
        </div>
      ` : html`<p className="mg-empty" role="status">분류된 기억이 없습니다.</p>`}
    </section>
  `
}
