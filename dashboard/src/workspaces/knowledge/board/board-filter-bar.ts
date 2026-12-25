/** The search field and the filters above the Board's list. They are there before the list is. */

import { useEffect, useRef, useState, type ChangeEvent, type KeyboardEvent, type ReactNode } from 'react'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { isMobileViewport } from '../../../shell/shell-state'
import { SORT_LABELS, type BoardFilters } from './board-filters'

/** The search waits this long for the next letter. */
const TYPING_MS = 250

export function BoardFilterBar(props: {
  readonly filters: BoardFilters
  readonly onFilter: (change: Partial<BoardFilters>) => void
  /** The buttons of the list. A phone puts them beside the search. */
  readonly buttons: ReactNode
  /** The Hearths, which the server has to tell. */
  readonly children: ReactNode
}) {
  const { filters, onFilter } = props
  const mobile = isMobileViewport.value
  const [text, setText] = useState(filters.search)
  const typing = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  useEffect(() => () => clearTimeout(typing.current), [])

  const search = (next: string, delay: number) => {
    setText(next)
    clearTimeout(typing.current)
    typing.current = setTimeout(() => onFilter({ search: next.trim() }), delay)
  }
  const field = html`
    <input
      type="search"
      className="kn-input"
      data-shortcut-search="true"
      aria-label="게시판 검색"
      placeholder="제목, 본문, 작성자 검색…"
      value=${text}
      onInput=${(event: ChangeEvent<HTMLInputElement>) => search(event.currentTarget.value, TYPING_MS)}
      onKeyDown=${(event: KeyboardEvent<HTMLInputElement>) => {
        if (!isDismissEscape(event)) return
        if (text === '') {
          event.currentTarget.blur()
          return
        }
        event.preventDefault()
        event.stopPropagation()
        search('', 0)
      }}
    />
  `
  return html`
    <div className="kn-filter-bar kn-board-filter-bar">
      ${mobile && html`<div className="list-head-row">${field}${props.buttons}</div>`}
      <div className="kn-toolbar">
        <div className="kn-chips" role="group" aria-label="피드 신호 필터">
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${filters.signalOnly} onClick=${() => onFilter({ signalOnly: true })}>
            신호 글만
          </button>
          <button type="button" className="btn-ghost btn-sm" aria-pressed=${!filters.signalOnly} onClick=${() => onFilter({ signalOnly: false })}>
            전체 글
          </button>
        </div>
        <select
          className="kn-select"
          aria-label="정렬 기준"
          value=${filters.sortBy}
          onChange=${(event: ChangeEvent<HTMLSelectElement>) => onFilter({ sortBy: event.currentTarget.value as keyof typeof SORT_LABELS })}
        >
          ${Object.entries(SORT_LABELS).map(([order, label]) => html`<option key=${order} value=${order}>${label}</option>`)}
        </select>
      </div>
      ${!mobile && field}
      ${props.children}
    </div>
  `
}
