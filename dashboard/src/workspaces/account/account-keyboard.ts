/** Local keyboard & filter helpers for Account workspace tabs.
 *
 *  Guards against IME composition, modifier keys, editable targets, modal
 *  dialogs, and ARIA composite widgets so `/` and physical `KeyJ`/`KeyK` +
 *  `Enter` stepping stay safe alongside Hangul input and dialog focus traps.
 */

import { html } from '../../lib/html'
import {
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  type RefObject,
  type SyntheticEvent,
  useCallback,
  useEffect,
  useRef,
  useState,
} from 'react'
import {
  type KeyEvent,
  isDismissEscape,
  isEditableTarget,
  isImeComposing,
  isUnmodifiedKeyDown,
} from '../../lib/keyboard'

const COMPOSITE_WIDGET_SELECTOR = [
  '[role="combobox"]',
  '[role="listbox"]',
  '[role="menu"]',
  '[role="menubar"]',
  '[role="tree"]',
  '[role="grid"]',
  '[role="tablist"]',
  '[role="radiogroup"]',
].join(', ')

const INTERACTIVE_ACTIVATION_SELECTOR = 'button, a, summary, [role="button"], [role="link"]'

function isBlockedContext(target: EventTarget | null): boolean {
  if (isEditableTarget(target)) return true
  if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]') !== null) {
    return true
  }
  if (target instanceof Element) {
    if (target.closest('[role="dialog"], [aria-modal="true"]') !== null) return true
    if (target.closest(COMPOSITE_WIDGET_SELECTOR) !== null) return true
  }
  return false
}

export function matchesAccountQuery(
  query: string,
  fields: readonly (string | null | undefined)[],
): boolean {
  const normalized = query.trim().toLowerCase()
  if (normalized.length === 0) return true
  const tokens = normalized.split(/\s+/).filter((t) => t.length > 0)
  if (tokens.length === 0) return true
  const haystack = fields
    .filter((f): f is string => typeof f === 'string' && f.length > 0)
    .join('\n')
    .toLowerCase()
  return tokens.every((token) => haystack.includes(token))
}

export type AccountListNavAction = 'next' | 'prev' | 'activate'

export function accountListNavAction(event: KeyEvent): AccountListNavAction | null {
  if (!isUnmodifiedKeyDown(event)) return null
  if (isBlockedContext(event.target)) return null
  if (event.code === 'KeyJ') return 'next'
  if (event.code === 'KeyK') return 'prev'
  if (event.code === 'Enter') {
    if (event.repeat) return null
    if (event.target instanceof Element && event.target.closest(INTERACTIVE_ACTIVATION_SELECTOR) !== null) {
      return null
    }
    return 'activate'
  }
  return null
}

export function nextAccountNavIndex(
  current: number,
  count: number,
  direction: 'next' | 'prev',
): number {
  if (count <= 0) return -1
  if (current < 0 || current >= count) {
    return direction === 'next' ? 0 : count - 1
  }
  return direction === 'next'
    ? Math.min(count - 1, current + 1)
    : Math.max(0, current - 1)
}

export function useAccountSlashSearchFocus(
  inputRef: RefObject<HTMLInputElement | null>,
  enabled = true,
): void {
  useEffect(() => {
    if (!enabled) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      if (event.key !== '/') return
      if (isBlockedContext(event.target)) return
      const input = inputRef.current
      if (!input || input.disabled) return
      event.preventDefault()
      input.focus()
      input.select()
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [inputRef, enabled])
}

export interface UseAccountListNavOptions {
  readonly keys: readonly string[]
  readonly rowAttr: string
  readonly containerRef: RefObject<HTMLElement | null>
  readonly enabled?: boolean
  readonly onActivate?: (key: string) => void
}

export function useAccountListNav({
  keys,
  rowAttr,
  containerRef,
  enabled = true,
  onActivate,
}: UseAccountListNavOptions): {
  readonly cursorKey: string | null
  readonly clearCursor: () => void
} {
  const [rawCursorKey, setRawCursorKey] = useState<string | null>(null)
  const keysRef = useRef(keys)
  const cursorRef = useRef<string | null>(null)
  const onActivateRef = useRef(onActivate)
  const cursorKey = rawCursorKey !== null && keys.includes(rawCursorKey) ? rawCursorKey : null
  keysRef.current = keys
  cursorRef.current = cursorKey
  onActivateRef.current = onActivate

  useEffect(() => {
    if (!enabled) return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = accountListNavAction(event)
      if (action === null) return
      const container = containerRef.current
      if (event.target instanceof Element && event.target !== document.body && event.target !== document.documentElement) {
        if (!container || !container.contains(event.target)) return
      }
      const list = keysRef.current
      if (list.length === 0) return
      if (action === 'activate') {
        const active = cursorRef.current
        if (active === null || !onActivateRef.current) return
        event.preventDefault()
        onActivateRef.current(active)
        return
      }
      const currentIdx = cursorRef.current === null ? -1 : list.indexOf(cursorRef.current)
      const nextIdx = nextAccountNavIndex(currentIdx, list.length, action)
      const nextKey = list[nextIdx]
      if (nextKey === undefined) return
      event.preventDefault()
      setRawCursorKey(nextKey)
      if (container) {
        const rows = container.querySelectorAll<HTMLElement>(`[${rowAttr}]`)
        for (const row of rows) {
          if (row.getAttribute(rowAttr) === nextKey) {
            row.scrollIntoView?.({ block: 'nearest' })
            break
          }
        }
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [containerRef, enabled, rowAttr])

  const clearCursor = useCallback(() => setRawCursorKey(null), [])

  return {
    cursorKey,
    clearCursor,
  }
}

export interface AccountFilterBarProps {
  readonly inputRef: RefObject<HTMLInputElement | null>
  readonly value: string
  readonly onChange: (next: string) => void
  readonly shown: number
  readonly total: number
  readonly label: string
  readonly placeholder: string
  readonly testId?: string
}

export function AccountFilterBar({
  inputRef,
  value,
  onChange,
  shown,
  total,
  label,
  placeholder,
  testId,
}: AccountFilterBarProps): ReactElement {
  return html`
    <div className="ap-acct-filter" role="search" data-testid=${testId}>
      <div className="ap-acct-filter-wrap">
        <input
          ref=${inputRef}
          type="search"
          className="ap-input ap-acct-filter-query"
          data-shortcut-search="true"
          aria-label=${label}
          placeholder=${placeholder}
          value=${value}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => onChange(e.currentTarget.value)}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
            if (!isDismissEscape(e)) return
            e.preventDefault()
            e.stopPropagation()
            if (value.length > 0) onChange('')
            e.currentTarget.blur()
          }}
        />
        <kbd className="ap-acct-filter-kbd" aria-hidden="true">/</kbd>
      </div>
      <div className="ap-acct-filter-meta">
        <span className="ap-acct-filter-count" data-testid="account-filter-count" aria-live="polite">
          ${shown} / ${total}
        </span>
        ${value.length > 0 && html`
          <button
            type="button"
            className="btn-ghost ap-acct-filter-clear"
            data-action="clear-account-filter"
            onClick=${() => {
              onChange('')
              inputRef.current?.focus()
            }}
          >
            지우기
          </button>
        `}
      </div>
    </div>
  `
}
