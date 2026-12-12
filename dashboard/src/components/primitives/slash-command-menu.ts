/**
 * SlashCommandMenu — accessible grouped slash/mention command menu built on
 * `createCommandSearcher` (`@leeoniya/ufuzzy` + Hangul fallback) (UI Pattern Atlas).
 *
 * - Renders `role="listbox"` with grouped `role="option"` rows, `<mark class="ap-cmdk-mark">`
 *   match highlights, descriptions, optional shortcut keycaps, and `.ap-scroll-shadow`.
 * - Works either standalone or driven by an external `<input>`/`<textarea>` via
 *   `activeIndex` + `onSelect` + `onActiveIndexChange`.
 */

import { html } from '../../lib/html'
import { Fragment, type ReactNode, type ReactElement, useLayoutEffect, useMemo, useRef, type SyntheticEvent } from 'react'
import { tCommon } from '../../lib/copy'
import { EmptyState } from '../common/feedback-state'
import { createCommandSearcher, type CommandSearchItem, type CommandSearchMatch } from './command-search'

export interface SlashCommandItem extends CommandSearchItem {
  readonly description?: string
  readonly shortcut?: string
  readonly icon?: ReactNode
  readonly disabled?: boolean
  readonly onSelect: () => void
}

export interface SlashCommandMenuProps {
  readonly id?: string
  readonly items: readonly SlashCommandItem[]
  readonly query: string
  readonly open: boolean
  readonly activeIndex: number
  readonly onActiveIndexChange?: (index: number) => void
  readonly onSelect?: (item: SlashCommandItem) => void
  readonly ariaLabel: string
  readonly emptyLabel?: string
  readonly limit?: number
  readonly className?: string
  readonly testId?: string
}

/** Pure: split `label` into plain and `<mark>` runs from inclusive/exclusive ranges. */
export function renderHighlightedLabel(
  label: string,
  ranges: readonly [number, number][],
): ReactNode {
  if (ranges.length === 0) return label
  const parts: ReactNode[] = []
  let cursor = 0
  for (let i = 0; i < ranges.length; i += 1) {
    const [rawStart, rawEnd] = ranges[i]!
    const start = Math.max(cursor, Math.min(label.length, rawStart))
    const end = Math.max(start, Math.min(label.length, rawEnd))
    if (start > cursor) parts.push(label.slice(cursor, start))
    if (end > start) {
      parts.push(html`<mark key=${`m-${i}-${start}`} className="ap-cmdk-mark">${label.slice(start, end)}</mark>`)
    }
    cursor = end
  }
  if (cursor < label.length) parts.push(label.slice(cursor))
  return parts
}

/** Pure: filter slash command items with `createCommandSearcher`. */
export function filterSlashCommands(
  items: readonly SlashCommandItem[],
  query: string,
  limit = 20,
): readonly CommandSearchMatch<SlashCommandItem>[] {
  return createCommandSearcher(items).search(query, limit)
}

export function slashOptionId(listId: string, index: number) {
  return `${listId}-option-${index}`
}

export function SlashCommandMenu(props: SlashCommandMenuProps): ReactElement | null {
  const {
    id,
    items,
    query,
    open,
    activeIndex,
    onActiveIndexChange,
    onSelect,
    ariaLabel,
    emptyLabel,
    limit = 20,
    className,
    testId,
  } = props

  const searcher = useMemo(() => createCommandSearcher(items), [items])
  const matches = useMemo(() => searcher.search(query, limit), [searcher, query, limit])

  const clampedActive = matches.length === 0
    ? -1
    : Math.max(0, Math.min(matches.length - 1, activeIndex))

  const activeOption = useRef<HTMLButtonElement>(null)
  useLayoutEffect(() => {
    if (open && id) activeOption.current?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  }, [open, id, clampedActive, query])
  if (!open) return null

  let lastCategory: string | undefined

  return html`
    <div
      id=${id}
      className=${`ap-slash-menu ap-scroll-shadow ${className ?? ''}`.trim()}
      role="listbox"
      aria-label=${ariaLabel}
      data-testid=${testId}
    >
      ${matches.length === 0
        ? html`<${EmptyState} compact message=${emptyLabel ?? tCommon('noMatchingCommands')} />`
        : matches.map((match, idx) => {
            const { item, labelRanges } = match
            const showGroup = item.category !== undefined && item.category !== lastCategory
            if (item.category !== undefined) lastCategory = item.category
            const isActive = idx === clampedActive
            return html`
              <${Fragment} key=${item.id}>
                ${showGroup && html`<div className="ap-slash-group" role="presentation">${item.category}</div>`}
                <button
                  type="button"
                  role="option"
                  id=${id ? slashOptionId(id, idx) : undefined}
                  ref=${isActive ? activeOption : undefined}
                  tabIndex=${id ? -1 : undefined}
                  className=${`ap-slash-item${isActive ? ' is-selected' : ''}`}
                  aria-selected=${isActive ? 'true' : 'false'}
                  data-active=${isActive ? 'true' : undefined}
                  disabled=${item.disabled}
                  onMouseEnter=${() => onActiveIndexChange?.(idx)}
                  onMouseDown=${(e: SyntheticEvent) => {
                    // Prevent input blur before selection commits.
                    e.preventDefault()
                  }}
                  onClick=${() => {
                    if (item.disabled) return
                    item.onSelect()
                    onSelect?.(item)
                  }}
                >
                  <span className="ap-slash-main">
                    ${item.icon}
                    <span className="ap-slash-title">${renderHighlightedLabel(item.label, labelRanges)}</span>
                    ${item.description && html`<span className="ap-slash-desc">${item.description}</span>`}
                  </span>
                  ${item.shortcut && html`<kbd className="ap-kbd">${item.shortcut}</kbd>`}
                </button>
              <//>
            `
          })}
    </div>
  `
}
