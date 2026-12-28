/**
 * Reusable Accessible PopoverMenu Primitive.
 *
 * - Supports both structured `items` and custom `children` (or render function receiving `{ close }`).
 * - Supports uncontrolled (`defaultOpen`) and controlled (`open` + `onOpenChange`) modes.
 * - Full keyboard navigation across menu items (`ArrowDown`, `ArrowUp`, `Home`, `End`),
 *   `Escape` dismissal returning focus to trigger, and outside-click dismissal.
 */

import { html } from '../../lib/html'
import {
  Fragment,
  type ReactNode,
  type ReactElement,
  type FocusEvent,
  useEffect,
  useLayoutEffect,
  useId,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { isImeComposing, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { positionPopover } from './position-popover'

export interface PopoverMenuItem {
  readonly id: string
  readonly label: string
  readonly description?: string
  readonly icon?: ReactNode
  readonly shortcut?: string
  readonly active?: boolean
  readonly disabled?: boolean
  readonly danger?: boolean
  readonly testId?: string
  readonly separatorBefore?: boolean
  readonly onSelect: () => void
}

export interface PopoverMenuControls {
  readonly close: () => void
}

export interface PopoverMenuProps {
  readonly triggerLabel: ReactNode
  readonly triggerIcon?: ReactNode
  readonly triggerClassName?: string
  readonly triggerTestId?: string
  readonly triggerTitle?: string
  readonly triggerData?: Readonly<Record<`data-${string}`, string | undefined>>
  readonly triggerPressed?: boolean
  readonly triggerDisabled?: boolean
  /** The trigger takes no press for now, and keeps the focus. */
  readonly triggerWaits?: boolean
  readonly popoverClassName?: string
  readonly popoverTestId?: string
  readonly align?: 'left' | 'right'
  readonly fitViewport?: boolean
  readonly ariaLabel: string
  readonly role?: 'menu' | 'dialog'
  readonly items?: readonly PopoverMenuItem[]
  readonly children?: ReactNode | ((controls: PopoverMenuControls) => ReactNode)
  readonly open?: boolean
  readonly defaultOpen?: boolean
  readonly onOpenChange?: (open: boolean) => void
  readonly closeOnSelect?: boolean
}

const MENU_ITEM_SELECTOR = [
  '[role="menuitem"]:not([disabled]):not([aria-disabled="true"])',
  '[role="menuitemradio"]:not([disabled]):not([aria-disabled="true"])',
  '[role="menuitemcheckbox"]:not([disabled]):not([aria-disabled="true"])',
  '.pm-item:not([disabled]):not([aria-disabled="true"])',
].join(', ')

function focusMenuEdge(root: HTMLElement | null, edge: 'first' | 'last') {
  if (!root) return
  const items = root.querySelectorAll<HTMLElement>(MENU_ITEM_SELECTOR)
  const target = items[edge === 'last' ? items.length - 1 : 0] ?? root
  // An empty menu or a status dialog still needs a place to receive focus.
  target.focus()
}

export function PopoverMenu(props: PopoverMenuProps): ReactElement {
  const [uncontrolledOpen, setUncontrolledOpen] = useState(props.defaultOpen ?? false)
  const isControlled = props.open !== undefined
  const isOpen = isControlled ? props.open! : uncontrolledOpen

  const wrapRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const popoverRef = useRef<HTMLDivElement>(null)
  const pendingFocusRef = useRef<'first' | 'last' | null>(null)
  const leavingBackward = useRef(false)
  const onOpenChangeRef = useRef(props.onOpenChange)
  onOpenChangeRef.current = props.onOpenChange

  const popoverId = useId()
  const menuRole = props.role ?? 'menu'
  const align = props.align ?? 'left'
  const closeOnSelect = props.closeOnSelect ?? true

  const setOpen = (next: boolean) => {
    if (!isControlled) setUncontrolledOpen(next)
    onOpenChangeRef.current?.(next)
  }

  const closeAndRestoreFocus = () => {
    setOpen(false)
    // The page can have been scrolled while the menu was open.
    triggerRef.current?.focus?.({ preventScroll: true })
  }

  useLayoutEffect(() => {
    if (!isOpen || !props.fitViewport || !triggerRef.current || !popoverRef.current) return
    return positionPopover(triggerRef.current, popoverRef.current, align)
  }, [isOpen, props.fitViewport, align])

  // React commits the popup after the button's native click (including
  // Enter, Space and assistive activation). Programmatic opens don't take focus.
  useLayoutEffect(() => {
    if (!isOpen || !pendingFocusRef.current) return
    const edge = pendingFocusRef.current
    pendingFocusRef.current = null
    if (menuRole === 'dialog') popoverRef.current?.focus()
    else focusMenuEdge(popoverRef.current, edge)
  }, [isOpen, menuRole])

  useEffect(() => {
    if (!isOpen) return
    const onOutsideMouseDown = (event: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) {
        setOpen(false)
      }
    }

    const onDocumentKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.key === 'Escape') {
        const owner = event.target instanceof Element ? event.target.closest('.pm-popover') : null
        if (owner && owner !== popoverRef.current && event.target !== triggerRef.current) return
        const activeModal = typeof document !== 'undefined'
          ? document.querySelector('[role="dialog"][aria-modal="true"]')
          : null
        if (activeModal && (!wrapRef.current || !activeModal.contains(wrapRef.current))) {
          return
        }
        event.preventDefault()
        event.stopPropagation()
        event.stopImmediatePropagation()
        closeAndRestoreFocus()
      }
    }

    document.addEventListener('mousedown', onOutsideMouseDown)
    document.addEventListener('keydown', onDocumentKeyDown, true)
    return () => {
      document.removeEventListener('mousedown', onOutsideMouseDown)
      document.removeEventListener('keydown', onDocumentKeyDown, true)
    }
  }, [isOpen])

  const onTriggerKeyDown = (event: ReactKeyboardEvent) => {
    if (props.triggerDisabled || props.triggerWaits) return
    if (event.key === 'Enter' && event.repeat && !isImeComposing(event)) {
      event.preventDefault()
      return
    }
    if (menuRole === 'dialog' || !isUnmodifiedKeyDown(event)) return
    if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return
    event.preventDefault()
    const edge = event.key === 'ArrowDown' ? 'first' : 'last'
    if (isOpen) focusMenuEdge(popoverRef.current, edge)
    else {
      pendingFocusRef.current = edge
      setOpen(true)
    }
  }

  const onPopoverKeyDown = (event: ReactKeyboardEvent) => {
    if (event.defaultPrevented || isImeComposing(event)) return
    if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      event.nativeEvent.stopImmediatePropagation()
      closeAndRestoreFocus()
      return
    }
    // Dialogs may contain disclosures, roving tabs or inputs. Let the browser
    // move between them and close on actual focus departure.
    if (menuRole === 'dialog') {
      leavingBackward.current = event.key === 'Tab' && event.shiftKey
      return
    }
    // Opening with Enter moves focus into the menu before keyup. A held
    // key must not also click the newly focused (possibly destructive) item.
    if (event.key === 'Enter' && event.repeat && event.target instanceof Element && event.target.matches(MENU_ITEM_SELECTOR)) {
      event.preventDefault()
      return
    }
    if (event.key === 'Tab') {
      setOpen(false)
      return
    }
    if (!isUnmodifiedKeyDown(event)) return
    if (
      event.key !== 'ArrowDown'
      && event.key !== 'ArrowUp'
      && event.key !== 'Home'
      && event.key !== 'End'
    ) {
      return
    }

    const items = Array.from(event.currentTarget.querySelectorAll<HTMLElement>(MENU_ITEM_SELECTOR))
    if (items.length === 0) return

    const activeEl = typeof document !== 'undefined' ? document.activeElement : null
    const currentIdx = activeEl instanceof HTMLElement ? items.indexOf(activeEl) : -1

    event.preventDefault()
    if (event.key === 'Home') {
      items[0]?.focus?.()
      return
    }
    if (event.key === 'End') {
      items[items.length - 1]?.focus?.()
      return
    }
    if (event.key === 'ArrowDown') {
      const nextIdx = currentIdx < 0 ? 0 : (currentIdx + 1) % items.length
      items[nextIdx]?.focus?.()
      return
    }
    const prevIdx = currentIdx <= 0 ? items.length - 1 : currentIdx - 1
    items[prevIdx]?.focus?.()
  }

  const renderedChildren = isOpen && (typeof props.children === 'function'
    ? props.children({ close: closeAndRestoreFocus })
    : props.children)

  return html`
    <div className="pm-wrap" ref=${wrapRef}
      onBlur=${(event: FocusEvent<HTMLDivElement>) => {
        const next = event.relatedTarget
        const backToTrigger = leavingBackward.current && next === triggerRef.current
        leavingBackward.current = false
        if (next instanceof Node && (backToTrigger || !event.currentTarget.contains(next))) {
          pendingFocusRef.current = null
          if (isOpen) setOpen(false)
        }
      }}
    >
      <button
        ...${props.triggerData}
        ref=${triggerRef}
        type="button"
        className=${`pm-trigger ${props.triggerClassName ?? 'btn-ghost'}`.trim()}
        aria-haspopup=${menuRole === 'dialog' ? 'dialog' : 'menu'}
        aria-pressed=${props.triggerPressed}
        disabled=${props.triggerDisabled}
        aria-disabled=${props.triggerWaits ? 'true' : undefined}
        aria-expanded=${isOpen ? 'true' : 'false'}
        aria-controls=${isOpen ? popoverId : undefined}
        aria-label=${props.ariaLabel}
        title=${props.triggerTitle ?? props.ariaLabel}
        data-testid=${props.triggerTestId}
        onClick=${() => {
          if (props.triggerWaits) return
          pendingFocusRef.current = isOpen ? null : 'first'
          setOpen(!isOpen)
        }}
        onKeyDown=${onTriggerKeyDown}
      >
        ${props.triggerLabel}
        ${props.triggerIcon}
      </button>

      ${isOpen && html`
        <div
          ref=${popoverRef}
          id=${popoverId}
          className=${`pm-popover ap-scroll-shadow ${props.popoverClassName ?? ''}`.trim()}
          role=${menuRole}
          tabIndex=${-1}
          aria-label=${props.ariaLabel}
          data-align=${align}
          data-viewport=${props.fitViewport}
          data-testid=${props.popoverTestId}
          onKeyDown=${onPopoverKeyDown}
          onFocus=${(event: FocusEvent<HTMLDivElement>) => {
            // Give a scrolling menu one keyboard stop. The rest of the items
            // are reached with the arrow keys, including after a pointer click.
            const item = event.target
            if (menuRole !== 'menu' || !item.matches(MENU_ITEM_SELECTOR)) return
            for (const other of event.currentTarget.querySelectorAll<HTMLElement>(MENU_ITEM_SELECTOR)) {
              other.tabIndex = other === item ? 0 : -1
            }
          }}
        >
          ${props.items?.map((item) => {
            const isRadio = item.active !== undefined
            return html`
              <${Fragment} key=${item.id}>
                ${item.separatorBefore && html`<div className="pm-sep" role="separator" />`}
                <button
                  type="button"
                  tabIndex=${-1}
                  role=${isRadio ? 'menuitemradio' : 'menuitem'}
                  className=${`pm-item${item.active ? ' is-active' : ''}${item.danger ? ' is-danger' : ''}`}
                  disabled=${item.disabled}
                  aria-checked=${isRadio ? (item.active ? 'true' : 'false') : undefined}
                  data-active=${item.active ? 'true' : undefined}
                  data-testid=${item.testId}
                  onClick=${() => {
                    if (item.disabled) return
                    item.onSelect()
                    if (closeOnSelect) {
                      setOpen(false)
                      if (
                        typeof document !== 'undefined'
                        && (document.activeElement === null
                          || document.activeElement === document.body
                          || wrapRef.current?.contains(document.activeElement))
                      ) {
                        triggerRef.current?.focus?.({ preventScroll: true })
                      }
                    }
                  }}
                >
                  <span className="pm-item-main">
                    ${item.icon}
                    <span className="pm-item-text">
                      <span className="pm-item-label" title=${item.label}>${item.label}</span>
                      ${item.description && html`<span className="pm-item-desc" title=${item.description}>${item.description}</span>`}
                    </span>
                  </span>
                  ${item.shortcut && html`<kbd className="ap-kbd">${item.shortcut}</kbd>`}
                </button>
              <//>
            `
          })}
          ${renderedChildren}
        </div>
      `}
    </div>
  `
}
