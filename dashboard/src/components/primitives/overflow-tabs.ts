/**
 * OverflowTabs — horizontally scrollable tab strip with edge scroll shadows
 * and explicit left/right overflow controls (UI Pattern Atlas).
 *
 * - Implements WAI-ARIA `tablist` / `tab` semantics (`aria-selected`, roving `tabIndex`,
 *   `ArrowLeft`/`ArrowRight`/`Home`/`End` keyboard navigation, IME-safe).
 * - Optional `badge`, `dirty` indicator dot, and `closable` + `onClose` action for
 *   multi-document / multi-category tab strips.
 */

import { html } from '../../lib/html'
import {
  type ReactNode,
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { tCommon } from '../../lib/copy'
import { isImeComposing } from '../../lib/keyboard'

export interface OverflowTabItem<T extends string = string> {
  readonly id: T
  readonly label: ReactNode
  readonly badge?: string | number
  readonly dirty?: boolean
  readonly disabled?: boolean
  readonly closable?: boolean
  readonly title?: string
  readonly testId?: string
}

export interface OverflowTabsProps<T extends string = string> {
  readonly tabs: readonly OverflowTabItem<T>[]
  readonly activeId: T
  readonly onSelect: (id: T) => void
  readonly onClose?: (id: T) => void
  readonly ariaLabel: string
  readonly className?: string
  readonly testId?: string
}

const SCROLL_STEP_PX = 180

export function OverflowTabs<T extends string = string>(props: OverflowTabsProps<T>): ReactElement {
  const { tabs, activeId, onSelect, onClose, ariaLabel, className, testId } = props
  const trackRef = useRef<HTMLDivElement>(null)
  const tabRefs = useRef<(HTMLButtonElement | null)[]>([])
  const [canScrollLeft, setCanScrollLeft] = useState(false)
  const [canScrollRight, setCanScrollRight] = useState(false)

  const syncOverflow = useCallback(() => {
    const el = trackRef.current
    if (!el) return
    const maxScroll = Math.max(0, el.scrollWidth - el.clientWidth)
    setCanScrollLeft(el.scrollLeft > 1)
    setCanScrollRight(maxScroll - el.scrollLeft > 1)
  }, [])

  useEffect(() => {
    syncOverflow()
    const el = trackRef.current
    if (!el || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(() => syncOverflow())
    observer.observe(el)
    return () => observer.disconnect()
  }, [tabs.length, syncOverflow])

  const scrollTrack = (delta: number) => {
    const el = trackRef.current
    if (!el) return
    if (typeof el.scrollBy === 'function') {
      el.scrollBy({ left: delta, behavior: 'smooth' })
    } else {
      el.scrollLeft += delta
    }
    syncOverflow()
  }

  const activeIndex = tabs.findIndex((t) => t.id === activeId && !t.disabled)
  const firstEnabled = tabs.findIndex((t) => !t.disabled)
  const focusableIndex = activeIndex >= 0 ? activeIndex : firstEnabled

  const activateIndex = (idx: number) => {
    const tab = tabs[idx]
    if (!tab || tab.disabled) return
    if (tab.id !== activeId) onSelect(tab.id)
    const btn = tabRefs.current[idx]
    btn?.focus?.()
    btn?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  }

  const moveFocus = (from: number, step: 1 | -1) => {
    const n = tabs.length
    if (n === 0) return
    for (let offset = 1; offset <= n; offset += 1) {
      const idx = (from + step * offset + n * 2) % n
      if (!tabs[idx]?.disabled) {
        activateIndex(idx)
        return
      }
    }
  }

  const onTabKeyDown = (event: ReactKeyboardEvent, index: number) => {
    if (event.defaultPrevented || isImeComposing(event)) return
    if (event.key === 'ArrowRight') {
      event.preventDefault()
      moveFocus(index, 1)
      return
    }
    if (event.key === 'ArrowLeft') {
      event.preventDefault()
      moveFocus(index, -1)
      return
    }
    if (event.key === 'Home') {
      event.preventDefault()
      if (firstEnabled >= 0) activateIndex(firstEnabled)
      return
    }
    if (event.key === 'End') {
      event.preventDefault()
      for (let i = tabs.length - 1; i >= 0; i -= 1) {
        if (!tabs[i]?.disabled) {
          activateIndex(i)
          return
        }
      }
    }
  }

  const closeLabel = tCommon('close')

  return html`
    <div className=${`ap-otabs ${className ?? ''}`.trim()} data-testid=${testId}>
      ${canScrollLeft && html`
        <button
          type="button"
          className="ap-otabs-btn"
          aria-label=${tCommon('scrollTabsLeft')}
          onClick=${() => scrollTrack(-SCROLL_STEP_PX)}
        >
          ‹
        </button>
      `}

      <div
        ref=${trackRef}
        className="ap-otabs-track ap-scroll-shadow-x"
        role="tablist"
        aria-label=${ariaLabel}
        onScroll=${syncOverflow}
      >
        ${tabs.map((tab, idx) => {
          const isSelected = tab.id === activeId
          return html`
            <div
              key=${tab.id}
              className=${`ap-otab-item${isSelected ? ' is-selected' : ''}`}
            >
              <button
                ref=${(el: HTMLButtonElement | null) => { tabRefs.current[idx] = el }}
                type="button"
                role="tab"
                className="ap-otab"
                aria-selected=${isSelected ? 'true' : 'false'}
                tabIndex=${idx === focusableIndex ? 0 : -1}
                disabled=${tab.disabled}
                title=${tab.title}
                data-testid=${tab.testId}
                onClick=${() => {
                  if (!tab.disabled) onSelect(tab.id)
                }}
                onKeyDown=${(e: ReactKeyboardEvent) => onTabKeyDown(e, idx)}
              >
                ${tab.dirty && html`<span className="ap-otab-dirty" aria-hidden="true" />`}
                <span>${tab.label}</span>
                ${tab.badge !== undefined && tab.badge !== '' && html`
                  <span className="ap-otab-badge">${tab.badge}</span>
                `}
              </button>
              ${tab.closable && onClose && html`
                <button
                  type="button"
                  className="ap-otab-close"
                  aria-label=${closeLabel}
                  title=${closeLabel}
                  onClick=${() => onClose(tab.id)}
                >
                  ×
                </button>
              `}
            </div>
          `
        })}
      </div>

      ${canScrollRight && html`
        <button
          type="button"
          className="ap-otabs-btn"
          aria-label=${tCommon('scrollTabsRight')}
          onClick=${() => scrollTrack(SCROLL_STEP_PX)}
        >
          ›
        </button>
      `}
    </div>
  `
}
