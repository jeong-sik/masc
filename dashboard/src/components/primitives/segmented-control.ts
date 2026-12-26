/**
 * SegmentedControl — accessible radio-group segmented switcher (UI Pattern Atlas).
 *
 * - Implements WAI-ARIA `radiogroup` / `radio` semantics with `aria-checked`,
 *   roving `tabIndex`, and `ArrowLeft`/`ArrowRight`/`ArrowUp`/`ArrowDown`/`Home`/`End`
 *   keyboard navigation (IME-safe).
 * - Styled via `.ap-seg` / `.ap-seg-btn` in `primitives.css` (OKLCH tokens,
 *   44px touch targets under `.ap-shell[data-mobile="true"]`).
 */

import { html } from '../../lib/html'
import {
  type ReactNode,
  type ReactElement,
  useLayoutEffect,
  useRef,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'

export interface SegmentedOption<T extends string> {
  readonly value: T
  readonly label: ReactNode
  readonly icon?: ReactNode
  readonly disabled?: boolean
  readonly title?: string
  readonly testId?: string
}

export interface SegmentedControlProps<T extends string> {
  readonly value: T
  readonly options: readonly SegmentedOption<T>[]
  readonly onChange: (next: T) => void
  readonly ariaLabel: string
  readonly className?: string
  readonly testId?: string
}

function findNextEnabledIndex<T extends string>(
  options: readonly SegmentedOption<T>[],
  startIndex: number,
  step: 1 | -1,
): number {
  const len = options.length
  if (len === 0) return -1
  for (let offset = 1; offset <= len; offset += 1) {
    const idx = (startIndex + step * offset + len * 2) % len
    if (!options[idx]?.disabled) return idx
  }
  return -1
}

export function SegmentedControl<T extends string>(props: SegmentedControlProps<T>): ReactElement {
  const { value, options, onChange, ariaLabel, className, testId } = props
  const btnRefs = useRef<(HTMLButtonElement | null)[]>([])

  const selectedIndex = options.findIndex((opt) => opt.value === value && !opt.disabled)
  const fallbackIndex = options.findIndex((opt) => !opt.disabled)
  const focusableIndex = selectedIndex >= 0 ? selectedIndex : fallbackIndex

  // A deep link can select an item beyond either end of a scrolling row.
  // Move only that row. scrollIntoView would also move the page underneath.
  useLayoutEffect(() => {
    const button = btnRefs.current[selectedIndex]
    const row = button?.parentElement
    if (!button || !row || getComputedStyle(row).overflowX !== 'auto') return
    const reveal = () => {
      if (row.scrollWidth <= row.clientWidth) return
      const item = button.getBoundingClientRect()
      const left = row.getBoundingClientRect().left + row.clientLeft
      const right = left + row.clientWidth
      if (item.left < left) row.scrollLeft += item.left - left
      else if (item.right > right) row.scrollLeft += item.right - right
    }
    reveal()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(reveal)
    observer.observe(row)
    observer.observe(button)
    return () => observer.disconnect()
  }, [selectedIndex, value])

  const selectByIndex = (idx: number) => {
    const opt = options[idx]
    if (!opt || opt.disabled) return
    if (opt.value !== value) onChange(opt.value)
    btnRefs.current[idx]?.focus?.()
  }

  const onKeyDown = (event: ReactKeyboardEvent, index: number) => {
    if (!isUnmodifiedKeyDown(event)) return
    if (event.key === 'ArrowRight' || event.key === 'ArrowDown') {
      event.preventDefault()
      const next = findNextEnabledIndex(options, index, 1)
      if (next >= 0) selectByIndex(next)
      return
    }
    if (event.key === 'ArrowLeft' || event.key === 'ArrowUp') {
      event.preventDefault()
      const prev = findNextEnabledIndex(options, index, -1)
      if (prev >= 0) selectByIndex(prev)
      return
    }
    if (event.key === 'Home') {
      event.preventDefault()
      const first = options.findIndex((opt) => !opt.disabled)
      if (first >= 0) selectByIndex(first)
      return
    }
    if (event.key === 'End') {
      event.preventDefault()
      for (let i = options.length - 1; i >= 0; i -= 1) {
        if (!options[i]?.disabled) {
          selectByIndex(i)
          return
        }
      }
    }
  }

  return html`
    <div
      className=${`ap-seg ${className ?? ''}`.trim()}
      role="radiogroup"
      aria-label=${ariaLabel}
      data-testid=${testId}
    >
      ${options.map((opt, idx) => {
        const checked = opt.value === value
        return html`
          <button
            key=${opt.value}
            ref=${(el: HTMLButtonElement | null) => { btnRefs.current[idx] = el }}
            type="button"
            role="radio"
            className="ap-seg-btn"
            aria-checked=${checked ? 'true' : 'false'}
            tabIndex=${idx === focusableIndex ? 0 : -1}
            disabled=${opt.disabled}
            title=${opt.title}
            data-testid=${opt.testId}
            onClick=${() => {
              if (!opt.disabled && opt.value !== value) onChange(opt.value)
            }}
            onKeyDown=${(e: ReactKeyboardEvent) => onKeyDown(e, idx)}
          >
            ${opt.icon}
            <span>${opt.label}</span>
          </button>
        `
      })}
    </div>
  `
}
