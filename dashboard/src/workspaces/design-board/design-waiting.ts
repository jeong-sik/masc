/** 「볼 것」: the questions that wait for a person, and below them the projects, and every design that is in none. */

import { useEffect, useState, type ChangeEvent, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { focusNavigationControl, isDismissEscape } from '../../lib/keyboard'
import { designBoardPath, designGatherLink, designGuideLink, designQuestionLink, entityPath, ROUTE } from '../../routes/paths'
import { navigate } from '../../routes/router'
import type { Card, Round } from './design-answers'
import type { Board } from './design-board'
import { Bundle, Folder, Kept, projectsIn } from './design-cards'
import { useNear, useTable } from './design-leaf'
import { DesignStart } from './design-start'
import { troubleIn } from './design-store'

export type WaitingFilter = 'all' | 'waiting' | 'drawing'

const FILTER_TABS: readonly { readonly id: WaitingFilter; readonly label: string }[] = [
  { id: 'all', label: '전체' },
  { id: 'waiting', label: '선택 대기' },
  { id: 'drawing', label: '그리는 중' },
]

const needleOf = (query: string) => query.trim().toLocaleLowerCase('ko')

function matchesQuery(needle: string, fields: readonly (string | null | undefined)[]): boolean {
  if (needle === '') return true
  return fields.some(field => field?.toLocaleLowerCase('ko').includes(needle))
}

/** Filters waiting rounds and design cards by text query (name, project, brief, owner) and status tab. */
export function filterWaiting(
  waiting: readonly Round[],
  designs: readonly Card[],
  cards: Readonly<Record<string, Card>>,
  query: string,
  filter: WaitingFilter,
): { readonly waiting: readonly Round[]; readonly designs: readonly Card[] } {
  const needle = needleOf(query)
  const waitingDesigns = new Set(waiting.map(round => round.design))
  const filteredWaiting = filter === 'drawing'
    ? waiting.filter(round => {
        const card = cards[round.design]
        return card?.last.state === 'drawing'
          && matchesQuery(needle, [round.design, card.project, card.brief, card.owner, round.question, round.who])
      })
    : waiting.filter(round => {
        const card = cards[round.design]
        return matchesQuery(needle, [round.design, card?.project, card?.brief, card?.owner, round.question, round.who])
      })
  const filteredDesigns = designs.filter(card => {
    if (filter === 'waiting' && !waitingDesigns.has(card.design)) return false
    if (filter === 'drawing' && card.last.state !== 'drawing') return false
    return matchesQuery(needle, [card.design, card.project, card.brief, card.owner])
  })
  return { waiting: filteredWaiting, designs: filteredDesigns }
}

export function DesignWaiting({ board }: { board: Board }) {
  const { installationId, store, shelf, counter } = board
  const front = store.front.value
  const trouble = troubleIn(front)
  const known = front.kind === 'known' ? front.value : undefined
  const waiting = known?.waiting.filter(counter.waits) ?? []
  const designs = known?.designs ?? []
  const cards = known?.cards ?? {}
  const { table, onScroll } = useTable(installationId)
  const [starting, setStarting] = useState(false)
  const [query, setQuery] = useState('')
  const [filter, setFilter] = useState<WaitingFilter>('all')

  useEffect(() => store.watchFront(), [store])
  const hasItems = waiting.length > 0 || designs.length > 0
  const filtered = filterWaiting(waiting, designs, cards, query, filter)
  useNear(table, shelf)
  const activeFilter = query.trim() !== '' || filter !== 'all'
  // A search looks into every project, and what it finds lies side by side.
  const folders = projectsIn(designs).filter(({ name }) => !activeFilter || (filter === 'all' && matchesQuery(needleOf(query), [name])))
  const loose = activeFilter ? filtered.designs : designs.filter(({ project }) => project === undefined)
  const gather = !activeFilter && html`<a className="db-key db-soft" href=${`#${designGatherLink(installationId)}`}>프로젝트로 묶기</a>`
  const counts: Readonly<Record<WaitingFilter, number>> = {
    all: new Set([...designs.map(card => card.design), ...waiting.map(round => round.design)]).size,
    waiting: waiting.length,
    drawing: designs.filter(card => card.last.state === 'drawing').length,
  }
  const emptyFilteredMessage = query.trim() !== ''
    ? '검색 조건에 맞는 디자인이 없습니다.'
    : filter === 'waiting'
      ? '선택을 기다리는 디자인이 없습니다.'
      : '지금 그리는 중인 디자인이 없습니다.'

  return html`
    <div ref=${table} className="db-table" onScroll=${onScroll}>
      <header className="db-title">
        <a className="db-sign db-out" href=${`#${entityPath(ROUTE.lanesAddons, installationId)}`} aria-label="플러그인 보기" title="플러그인 보기">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>볼 것</h1>
        <a className="db-key db-soft db-guide-link" href=${`#${designGuideLink(installationId)}`}>쓰는 법</a>
        <button type="button" className="db-key db-start-toggle" aria-expanded=${starting}
          onClick=${() => setStarting(!starting)}>
          ${starting ? '요청 접기' : '새 디자인 요청'}
        </button>
      </header>
      ${starting && html`<${DesignStart} board=${board} designs=${designs} />`}
      ${hasItems && html`
        <div className="db-waiting-controls">
          <input
            type="search" enterKeyHint="search" className="db-search" aria-label="디자인 검색"
            placeholder="디자인 이름, 프로젝트, 담당 Keeper 검색" value=${query}
            onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => setQuery(currentTarget.value)}
            onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
              if (isDismissEscape(e) && query !== '') {
                e.preventDefault()
                e.stopPropagation()
                setQuery('')
              }
            }}
          />
          <div
            className="db-filter-tabs" role="tablist" aria-label="상태 필터"
            onKeyDown=${(e: ReactKeyboardEvent) => focusNavigationControl(e, '[role="tab"]:not(:disabled)', 'horizontal', true)}
          >
            ${FILTER_TABS.map(({ id, label }) => html`
              <button
                key=${id} type="button" role="tab" className="db-filter-tab"
                aria-label=${label} aria-selected=${filter === id} tabIndex=${filter === id ? 0 : -1}
                onClick=${() => setFilter(id)}
              >
                ${label}
                ${counts[id] > 0 && html`<span className="db-filter-count" aria-hidden="true">${counts[id]}</span>`}
              </button>`)}
          </div>
        </div>`}
      ${trouble !== undefined && html`
        <p role="alert">${trouble}</p>
        <button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
      ${front.kind === 'unread' && html`<p role="status">물음을 읽고 있습니다.</p>`}
      ${!starting && !activeFilter && front.kind === 'known' && front.whole && waiting.length === 0 && html`<p role="status">기다리는 물음이 없습니다.</p>`}
      ${activeFilter && filtered.waiting.length === 0 && filtered.designs.length === 0 && html`
        <div className="db-filter-empty">
          <p role="status">${emptyFilteredMessage}</p>
          <button type="button" className="db-key db-soft" onClick=${() => { setQuery(''); setFilter('all') }}>
            검색·필터 지우기
          </button>
        </div>`}
      ${filtered.waiting.length > 0 && html`
        <div className="db-bundles">
          ${filtered.waiting.map(round => html`<${Bundle} key=${round.ask} board=${board} round=${round} card=${cards[round.design]} away />`)}
        </div>`}
      ${folders.length > 0 && html`
        <div className="db-heads"><h2>프로젝트</h2>${loose.length === 0 && gather}</div>
        <div className="db-folders">
          ${folders.map(project => html`<${Folder}
            key=${project.name} board=${board} project=${project}
            waiting=${waiting.filter(({ design }) => cards[design]?.project === project.name).length}
          />`)}
        </div>`}
      ${loose.length > 0 && html`
        <div className="db-heads"><h2>${folders.length > 0 && !activeFilter ? '그 밖의 디자인' : '디자인'}</h2>${gather}</div>
        <div className="db-designs">
          ${loose.map(card => html`<${Kept} key=${card.design} board=${board} design=${card.design} face=${card.last} card=${card} away />`)}
        </div>`}
      ${front.kind === 'known' && !front.whole && trouble === undefined && html`<p role="status">더 있는지 확인하고 있습니다.</p>`}
    </div>`
}

/** A link that knows a question only by its id at the host, from the plugin's own card. */
export function DesignAsked({ board, ask }: { board: Board; ask: string }) {
  const { store, installationId } = board
  const front = store.front.value
  const round = front.kind === 'known' ? front.value.waiting.find(one => one.ask === ask) : undefined
  const place = round && designQuestionLink(installationId, round)

  useEffect(() => store.watchFront(), [store])
  useEffect(() => { if (place !== undefined) navigate(place, { replace: true }) }, [place])

  const trouble = troubleIn(front)
  const say = round !== undefined ? null : trouble ?? (front.kind === 'known' && front.whole ? '이미 닫힌 물음입니다.' : null)
  return html`
    <div className="db-alone">
      ${say === null
        ? html`<p role="status">물음을 읽고 있습니다.</p>`
        : html`
          <p role="alert">${say}</p>
          ${trouble !== undefined && html`<button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
          <a className="db-key" href=${`#${designBoardPath(installationId)}`}>볼 것</a>`}
    </div>`
}
