import './world-memory-category-explorer.css'
import { html } from 'htm/preact'
import { useMemo, useState } from 'preact/hooks'
import { normalizeCategory, toneForCategory } from './memory-graph-model'
import type { WorldClaimRow } from './types'

interface CategoryExplorerProps {
  readonly claims: readonly WorldClaimRow[]
  readonly categories: readonly { category: string; count: number }[]
  readonly selectedClaimId?: string | null
  readonly onOpenClaim: (claimId: string) => void
}

const PAGE_SIZE = 8

export function WorldMemoryCategoryExplorer({ claims, categories, selectedClaimId, onOpenClaim }: CategoryExplorerProps) {
  const [chosen, setChosen] = useState<string | null>(null)
  const [page, setPage] = useState<number | null>(null)
  const focusedClaim = selectedClaimId ? claims.find((claim) => claim.claimId === selectedClaimId) : undefined
  const focusedCategory = focusedClaim && normalizeCategory(focusedClaim.category ?? 'fact')
  const selected = categories.find(({ category }) => category === (chosen ?? focusedCategory)) ?? categories[0]
  const records = useMemo(
    () => selected ? claims.filter((claim) => normalizeCategory(claim.category ?? 'fact') === selected.category) : [],
    [claims, selected],
  )
  const largest = categories[0]?.count ?? 1
  const focusedIndex = focusedClaim && chosen === null ? records.indexOf(focusedClaim) : -1
  const activePage = Math.min(page ?? Math.max(0, Math.floor(focusedIndex / PAGE_SIZE)), Math.max(0, Math.ceil(records.length / PAGE_SIZE) - 1))
  const start = activePage * PAGE_SIZE
  const stop = Math.min(start + PAGE_SIZE, records.length)

  return html`
    <section class="wm-categories" aria-label="월드 메모리 카테고리" data-testid="world-memory-categories">
      ${selected ? html`
        <div class="wm-categories-list" role="group" aria-label="기억 카테고리 선택">
          ${categories.map(({ category, count }) => html`
            <button type="button" key=${category}
              class=${`wm-categories-choice mg-atlas-territory--${toneForCategory(category)}`}
              aria-pressed=${category === selected.category}
              onClick=${() => { setChosen(category); setPage(0) }}>
              <span>${category.replaceAll('_', ' ')}</span>
              <span>${count.toLocaleString()}</span>
              <span class="wm-categories-bar" aria-hidden="true" style=${{ '--wm-share': `${count * 100 / largest}%` }} />
            </button>
          `)}
        </div>
        <div class="wm-categories-records">
          <header>
            <h4>${selected.category.replaceAll('_', ' ')}</h4>
            <span>${records.length.toLocaleString()}건</span>
          </header>
          <ul>
            ${records.slice(start, stop).map((claim) => html`
              <li key=${claim.claimId}>
                <button type="button" aria-label=${`${claim.claim} · 관계도에서 보기`}
                  aria-current=${claim.claimId === selectedClaimId ? 'true' : undefined}
                  onClick=${() => onOpenClaim(claim.claimId)}>
                  <span>${claim.claim}</span>
                  <span aria-hidden="true">↗</span>
                </button>
              </li>
            `)}
          </ul>
          ${records.length > PAGE_SIZE && html`
            <div class="wm-categories-pager" role="group" aria-label="카테고리 기억 페이지">
              <span role="status">${start + 1}–${stop} / ${records.length.toLocaleString()}</span>
              <button type="button" class="mg-zoom-btn" aria-disabled=${start === 0}
                onClick=${() => { if (start > 0) setPage(activePage - 1) }}>이전</button>
              <button type="button" class="mg-zoom-btn" aria-disabled=${stop === records.length}
                onClick=${() => { if (stop < records.length) setPage(activePage + 1) }}>다음</button>
            </div>
          `}
        </div>
      ` : html`<p class="mg-empty" role="status">분류된 기억이 없습니다.</p>`}
    </section>
  `
}
