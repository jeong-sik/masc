import { isDismissEscape } from '../../lib/keyboard'
import { html } from '../../lib/html'
import { type ReactNode, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { useFocusScope } from '../../../design-system/headless-react/use-focus-scope'

interface DialogOverlayProps {
  labelledBy: string
  describedBy?: string
  onClose: () => void
  overlayClass?: string
  panelClass?: string
  initialFocusRef?: { current: HTMLElement | null }
  children: ReactNode
}

// Animation tokens (#11747) wired through Tailwind arbitrary values.
// `data-state` toggles closed→open on the first animation frame after
// mount so the transition triggers on every open (otherwise dialogs
// mount as `open` and the transition fires zero times).
const OVERLAY_BASE =
  'transition-opacity duration-[var(--enter-duration)] ease-[var(--enter-easing)] ' +
  'data-[state=closed]:opacity-0 data-[state=open]:opacity-100'

const PANEL_BASE =
  'transition-[opacity,transform] duration-[var(--enter-duration)] ease-[var(--enter-easing)] ' +
  'data-[state=closed]:opacity-0 data-[state=closed]:scale-95 ' +
  'data-[state=open]:opacity-100 data-[state=open]:scale-100'

// Body scroll lock is shared across all mounted dialogs. A per-instance
// save/restore breaks with nested dialogs: unmounting the outer dialog
// first would unlock the page while the inner dialog is still open (and
// the inner restore would then leave the page locked forever). The depth
// counter restores the pre-lock overflow exactly once the last dialog goes.
let scrollLockDepth = 0
let scrollLockPreviousOverflow: string | null = null

function acquireScrollLock(): void {
  if (scrollLockDepth === 0) {
    scrollLockPreviousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
  }
  scrollLockDepth++
}

function releaseScrollLock(): void {
  scrollLockDepth = Math.max(0, scrollLockDepth - 1)
  if (scrollLockDepth === 0 && scrollLockPreviousOverflow !== null) {
    document.body.style.overflow = scrollLockPreviousOverflow
    scrollLockPreviousOverflow = null
  }
}

export function DialogOverlay({
  labelledBy,
  describedBy,
  onClose,
  overlayClass,
  panelClass,
  initialFocusRef,
  children,
}: DialogOverlayProps) {
  const panelRef = useRef<HTMLDivElement>(null)

  // closed→open transition on mount. Without this dance the dialog
  // mounts at `open` and the consumer's transition has no `from` state.
  const [state, setState] = useState<'closed' | 'open'>('closed')
  useEffect(() => {
    if (typeof requestAnimationFrame !== 'function') {
      setState('open')
      return
    }
    const id = requestAnimationFrame(() => setState('open'))
    return () => {
      if (typeof cancelAnimationFrame === 'function') {
        cancelAnimationFrame(id)
      }
    }
  }, [])

  // Focus trap + restore: delegated to headless-core via useFocusScope.
  // Replaces the inline FOCUSABLE_SELECTOR + focusableElements + trapFocus
  // helpers that lived here pre-migration.
  useFocusScope({
    containerRef: panelRef,
    active: true,
    initialFocus: () => initialFocusRef?.current ?? panelRef.current,
  })

  // Scroll lock + ESC-to-close are out of scope for FocusScope (it only
  // manages focus). Kept inline in the consumer so each dialog can opt
  // in/out of body-overflow behavior independently in the future.
  useEffect(() => {
    acquireScrollLock()

    const onKeyDown = (event: KeyboardEvent) => {
      if (isDismissEscape(event)) {
        event.preventDefault()
        onClose()
      }
    }

    document.addEventListener('keydown', onKeyDown)

    return () => {
      document.removeEventListener('keydown', onKeyDown)
      releaseScrollLock()
    }
  }, [onClose])

  const overlayCls = `${OVERLAY_BASE}${overlayClass ? ` ${overlayClass}` : ''}`
  const panelCls = `${PANEL_BASE}${panelClass ? ` ${panelClass}` : ''}`

  return html`
    <div
      className=${overlayCls}
      data-dialog-overlay=""
      data-state=${state}
      onPointerDown=${(event: SyntheticEvent) => {
        // Outside clicks may be declined while saving. Keep focus in the
        // dialog from the initial press, even if no click follows.
        if (event.target === event.currentTarget) event.preventDefault()
      }}
      onClick=${(event: SyntheticEvent) => {
        if (event.target === event.currentTarget) {
          onClose()
        }
      }}
    >
      <div
        ref=${panelRef}
        className=${panelCls}
        role="dialog"
        aria-modal="true"
        aria-labelledby=${labelledBy}
        aria-describedby=${describedBy}
        tabIndex=${-1}
        data-state=${state}
      >
        ${children}
      </div>
    </div>
  `
}
