/**
 * Reusable keyboard navigation hook for master-detail lists and timelines.
 *
 * Supports:
 * - `j` / `ArrowDown` (next item, IME-safe via physical `event.code === 'KeyJ'`)
 * - `k` / `ArrowUp` (previous item, IME-safe via physical `event.code === 'KeyK'`)
 * - `Home` / `End` (first / last item)
 * - `Enter` (activate current item)
 * - `Escape` (clear selection or dismiss)
 * - Automatic `scrollIntoView({ block: 'nearest' })` on the active row
 * - ARIA coordination (`id`, `aria-selected`, `data-kbd-active`, `tabIndex`)
 */

import {
  useCallback,
  useEffect,
  useId,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type RefObject,
} from 'react'
import {
  isDismissEscape,
  isEditableTarget,
  isNonEditableKeyCode,
  isSubmitEnter,
  isUnmodifiedKeyDown,
  type KeyEvent,
} from './keyboard'
import { useShortcutHandler } from '../core/shortcut-dispatcher'

export interface UseKeyboardListNavOptions<T> {
  readonly items: readonly T[]
  readonly initialIndex?: number
  readonly activeIndex?: number
  readonly onActiveIndexChange?: (index: number) => void
  readonly onActivate?: (item: T, index: number) => void
  readonly onDismiss?: () => void
  readonly wrap?: boolean
  readonly disabled?: boolean
  readonly listenOnWindow?: boolean
  /**
   * ARIA contract for item props (`SPEC.md` §5.7):
   * - `'listbox'` (default): emits `aria-selected` for `role="option"` / `role="tab"` hosts.
   * - `'list'`: omits `aria-selected` and marks active row via `data-kbd-active` only.
   */
  readonly roleMode?: 'listbox' | 'list'
  /** Allow `ArrowDown`/`ArrowUp` to move the list highlight while focused in an editable control (keeps `j`/`k`/`Home`/`End`/`Enter` editable-safe). */
  readonly allowArrowsInEditable?: boolean
}

export interface KeyboardListItemProps {
  readonly id: string
  readonly 'aria-selected'?: 'true' | 'false'
  readonly 'data-kbd-active': 'true' | undefined
  readonly tabIndex: 0 | -1
  readonly ref: (el: HTMLElement | null) => void
}

export interface UseKeyboardListNavResult {
  readonly activeIndex: number
  readonly activeDescendantId: string | undefined
  readonly setActiveIndex: (index: number) => void
  readonly containerRef: RefObject<HTMLElement | null>
  readonly onKeyDown: (event: ReactKeyboardEvent) => void
  readonly getItemProps: (index: number) => KeyboardListItemProps
}

function clampIndex(index: number, count: number): number {
  if (count <= 0) return -1
  if (index < 0) return -1
  return Math.min(index, count - 1)
}

export function useKeyboardListNav<T>(options: UseKeyboardListNavOptions<T>): UseKeyboardListNavResult {
  const {
    items,
    initialIndex = -1,
    activeIndex: controlledIndex,
    onActiveIndexChange,
    onActivate,
    onDismiss,
    wrap = false,
    disabled = false,
    listenOnWindow = false,
    roleMode = 'listbox',
    allowArrowsInEditable = false,
  } = options

  const baseId = useId()
  const containerRef = useRef<HTMLElement | null>(null)
  const itemRefs = useRef<(HTMLElement | null)[]>([])
  const [uncontrolledIndex, setUncontrolledIndex] = useState<number>(() => clampIndex(initialIndex, items.length))

  const isControlled = controlledIndex !== undefined
  const activeIndex = clampIndex(isControlled ? controlledIndex : uncontrolledIndex, items.length)

  const setActiveIndex = useCallback((nextRaw: number) => {
    const next = clampIndex(nextRaw, items.length)
    if (!isControlled) setUncontrolledIndex(next)
    onActiveIndexChange?.(next)
  }, [isControlled, items.length, onActiveIndexChange])

  // Keep item refs array aligned with item count so detached rows are not retained.
  useEffect(() => {
    itemRefs.current.length = items.length
  }, [items.length])

  // Scroll the active row smoothly into view without shifting unrelated outer containers.
  useEffect(() => {
    if (disabled || activeIndex < 0) return
    const target = itemRefs.current[activeIndex]
    target?.scrollIntoView?.({ block: 'nearest' })
  }, [activeIndex, disabled, items.length])

  const handleKeyEvent = useCallback((event: KeyEvent) => {
    if (disabled || items.length === 0) return

    if (isDismissEscape(event)) {
      if (onDismiss) {
        event.preventDefault()
        onDismiss()
        return
      }
      if (activeIndex >= 0) {
        event.preventDefault()
        setActiveIndex(-1)
      }
      return
    }

    const editable = isEditableTarget(event.target)
    const isArrowDown = isUnmodifiedKeyDown(event) && event.key === 'ArrowDown'
    const isArrowUp = isUnmodifiedKeyDown(event) && event.key === 'ArrowUp'
    const isDown = isArrowDown
      || (!editable && ((isUnmodifiedKeyDown(event) && event.key === 'j') || isNonEditableKeyCode(event, 'KeyJ')))
    const isUp = isArrowUp
      || (!editable && ((isUnmodifiedKeyDown(event) && event.key === 'k') || isNonEditableKeyCode(event, 'KeyK')))

    if (editable && !(allowArrowsInEditable && (isArrowDown || isArrowUp))) return

    const isHome = !editable && isUnmodifiedKeyDown(event) && event.key === 'Home'
    const isEnd = !editable && isUnmodifiedKeyDown(event) && event.key === 'End'

    if (isDown) {
      event.preventDefault()
      if (activeIndex < 0) {
        setActiveIndex(0)
      } else if (activeIndex >= items.length - 1) {
        setActiveIndex(wrap ? 0 : items.length - 1)
      } else {
        setActiveIndex(activeIndex + 1)
      }
      return
    }

    if (isUp) {
      event.preventDefault()
      if (activeIndex < 0) {
        setActiveIndex(items.length - 1)
      } else if (activeIndex === 0) {
        setActiveIndex(wrap ? items.length - 1 : 0)
      } else {
        setActiveIndex(activeIndex - 1)
      }
      return
    }

    if (isHome) {
      event.preventDefault()
      setActiveIndex(0)
      return
    }

    if (isEnd) {
      event.preventDefault()
      setActiveIndex(items.length - 1)
      return
    }

    if (isSubmitEnter(event) && isUnmodifiedKeyDown(event) && activeIndex >= 0 && !event.repeat) {
      // Do not steal Enter from native buttons/links unless focus is on the row itself or container.
      const target = event.target as HTMLElement | null
      const activeEl = itemRefs.current[activeIndex]
      const onInteractiveChild = target !== null
        && target !== activeEl
        && target !== containerRef.current
        && target.closest('button, a, summary') !== null
      if (onInteractiveChild) return
      const item = items[activeIndex]
      if (item !== undefined && onActivate) {
        event.preventDefault()
        onActivate(item, activeIndex)
      }
    }
  }, [activeIndex, allowArrowsInEditable, disabled, items, onActivate, onDismiss, setActiveIndex, wrap])

  useShortcutHandler(
    'workspace',
    (event) => {
      handleKeyEvent(event)
      return event.defaultPrevented
    },
    {
      id: 'keyboard-list-nav',
      enabled: listenOnWindow && !disabled,
      allowInEditable: (event) =>
        event.key === 'Escape'
        || (allowArrowsInEditable && isUnmodifiedKeyDown(event) && (event.key === 'ArrowDown' || event.key === 'ArrowUp')),
    },
  )

  const onKeyDown = useCallback((event: ReactKeyboardEvent) => {
    handleKeyEvent(event)
  }, [handleKeyEvent])

  const getItemProps = useCallback((index: number): KeyboardListItemProps => {
    const selected = index === activeIndex
    return {
      id: `${baseId}-item-${index}`,
      ...(roleMode === 'listbox' ? { 'aria-selected': selected ? 'true' : 'false' } : {}),
      'data-kbd-active': selected ? 'true' : undefined,
      tabIndex: selected || (activeIndex < 0 && index === 0) ? 0 : -1,
      ref: (el: HTMLElement | null) => {
        itemRefs.current[index] = el
      },
    }
  }, [activeIndex, baseId, roleMode])

  const activeDescendantId = activeIndex >= 0 ? `${baseId}-item-${activeIndex}` : undefined

  return {
    activeIndex,
    activeDescendantId,
    setActiveIndex,
    containerRef,
    onKeyDown,
    getItemProps,
  }
}
