/**
 * FocusScope — framework-agnostic focus trap + restore primitive.
 *
 * Replaces the inline `useRef + useEffect + document.addEventListener
 * ("mousedown")` pattern that every Drawer/Popover/Dialog reimplements.
 * The React hook (use-focus-scope.ts) calls activate() on mount and deactivate() on unmount.
 *
 * Scope:
 *   - Enabled controls in document order, including disclosure summaries
 *   - Tab / Shift+Tab cycling within the container
 *   - Focus restoration: stash activeElement on activate, restore on
 *     deactivate
 *   - initialFocus: 'first' | 'container' | () => HTMLElement | null
 *
 * Out of scope (will land later):
 *   - Roving Tabindex (tablist, radiogroup, toolbar)
 *   - Focus guard marker pair around the container (used when the
 *     container isn't `position: fixed`); deferred until first consumer
 *     needs it
 */

const TABBABLE_SELECTOR = [
  'a[href]',
  'button',
  'input',
  'select',
  'textarea',
  'iframe',
  'summary:first-of-type',
  '[tabindex]',
  '[contenteditable=""]',
  '[contenteditable="true"]',
].join(', ')

/** The element that has the focus. `document.activeElement` names only the host when the focus is in a shadow root. */
export function deepestActiveElement(doc: Document = document): Element | null {
  let active = doc.activeElement
  while (active?.shadowRoot?.activeElement) active = active.shadowRoot.activeElement
  return active
}

/** Restore focus only while the initiating control still owns it or the browser has lost it. */
export function canRestoreFocus(origin: Element | null): boolean {
  const active = deepestActiveElement()
  return active === origin || !active?.isConnected || active === document.body || active === document.documentElement
}

export type InitialFocus =
  | 'first'
  | 'container'
  | (() => HTMLElement | null)

export interface FocusScopeOptions {
  /**
   * Returns the container element. Function form (not raw element) lets
   * the caller defer until activate() time, mirroring a nullable
   * `ref.current`.
   */
  containerRef: () => HTMLElement | null
  /** Tab cycles within the container. Default true. */
  loop?: boolean
  /** On deactivate, restore focus to the element focused before activate. Default true. */
  restoreFocus?: boolean
  /** Where to land focus on activate. Default 'first'. */
  initialFocus?: InitialFocus
}

export interface FocusScope {
  activate(): void
  deactivate(): void
  focusFirst(): void
  focusLast(): void
  contains(el: Element): boolean
  /** Snapshot of currently tabbable descendants (debug / test hook). */
  tabbables(): HTMLElement[]
}

function collectTabbables(container: HTMLElement): HTMLElement[] {
  const matches = container.querySelectorAll<HTMLElement>(TABBABLE_SELECTOR)
  return Array.from(matches).filter((el) => {
    if (el.hasAttribute('tabindex') && el.tabIndex < 0) return false
    if (el.tagName === 'SUMMARY' && !el.hasAttribute('tabindex') && el.parentElement?.tagName !== 'DETAILS') return false
    if (el.matches(':disabled, input[type="hidden"]') || el.closest('[hidden], [inert]')) return false
    let closed = el.parentElement?.closest('details:not([open])')
    while (closed) {
      if (!closed.querySelector(':scope > summary')?.contains(el)) return false
      closed = closed.parentElement?.closest('details:not([open])')
    }
    return el.checkVisibility?.({ visibilityProperty: true }) !== false
  })
}

function focusElement(el: HTMLElement | null | undefined): void {
  if (el && typeof el.focus === 'function') el.focus()
}

export function createFocusScope(opts: FocusScopeOptions): FocusScope {
  const loop = opts.loop ?? true
  const restoreFocus = opts.restoreFocus ?? true
  const initialFocus: InitialFocus = opts.initialFocus ?? 'first'

  let active = false
  let priorFocus: HTMLElement | null = null
  let keydownHandler: ((e: KeyboardEvent) => void) | null = null
  let attachedTo: HTMLElement | null = null

  function getContainer(): HTMLElement | null {
    return opts.containerRef()
  }

  function applyInitialFocus(container: HTMLElement): void {
    if (typeof initialFocus === 'function') {
      focusElement(initialFocus())
      return
    }
    if (initialFocus === 'container') {
      focusElement(container)
      return
    }
    // 'first'
    const tabbables = collectTabbables(container)
    focusElement(tabbables[0] ?? container)
  }

  function handleKeydown(e: KeyboardEvent): void {
    if (e.key !== 'Tab' || !loop || e.defaultPrevented || e.isComposing || e.keyCode === 229
      || e.altKey || e.metaKey || e.ctrlKey) return
    const container = getContainer()
    if (!container) return
    const tabbables = collectTabbables(container)
    if (tabbables.length === 0) {
      // Nothing tabbable — pin focus on container itself.
      e.preventDefault()
      focusElement(container)
      return
    }
    const first = tabbables[0]!
    const last = tabbables[tabbables.length - 1]!
    const activeEl = (container.ownerDocument?.activeElement ?? null) as HTMLElement | null

    if (!activeEl || !container.contains(activeEl)) return
    // Arrow navigation can put focus on a menu item with a negative
    // tabindex beyond the last Tab stop. Keep the next Tab inside the scope.
    const edge = e.shiftKey ? first : last
    const beyond = e.shiftKey ? Node.DOCUMENT_POSITION_PRECEDING : Node.DOCUMENT_POSITION_FOLLOWING
    if (activeEl === edge || (edge.compareDocumentPosition(activeEl) & beyond) !== 0) {
      e.preventDefault()
      focusElement(e.shiftKey ? last : first)
    }
  }

  return {
    activate(): void {
      if (active) return
      const container = getContainer()
      if (!container) return
      const doc = container.ownerDocument ?? document
      priorFocus = deepestActiveElement(doc) as HTMLElement | null
      keydownHandler = handleKeydown
      container.addEventListener('keydown', keydownHandler)
      attachedTo = container
      applyInitialFocus(container)
      active = true
    },

    deactivate(): void {
      if (!active) return
      if (attachedTo && keydownHandler) {
        attachedTo.removeEventListener('keydown', keydownHandler)
      }
      keydownHandler = null
      attachedTo = null
      if (restoreFocus) focusElement(priorFocus)
      priorFocus = null
      active = false
    },

    focusFirst(): void {
      const container = getContainer()
      if (!container) return
      focusElement(collectTabbables(container)[0])
    },

    focusLast(): void {
      const container = getContainer()
      if (!container) return
      const tabbables = collectTabbables(container)
      focusElement(tabbables[tabbables.length - 1])
    },

    contains(el: Element): boolean {
      const container = getContainer()
      return container ? container.contains(el) : false
    },

    tabbables(): HTMLElement[] {
      const container = getContainer()
      return container ? collectTabbables(container) : []
    },
  }
}
