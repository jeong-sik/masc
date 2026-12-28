import { useBackdropPress } from '../../lib/backdrop-press'
import { isDismissEscape } from '../../lib/keyboard'
import { html } from '../../lib/html'
import {
  createContext, useContext, useEffect, useEffectEvent, useRef, useState,
  type KeyboardEvent as ReactKeyboardEvent, type PointerEvent, type ReactNode, type RefObject,
} from 'react'
import { deepestActiveElement } from '../../lib/focus-scope'
import { useFocusScope } from '../../lib/use-focus-scope'

interface DialogOverlayProps {
  /** A side panel leaves the underlying workspace editable. Changing this
   * in place keeps its fields, selection and pending reads mounted. */
  modal?: boolean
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

// React preserves this relationship even when a preview portals to the body.
const ParentPanel = createContext<RefObject<HTMLElement | null> | null>(null)
const dialogs: { panel: HTMLElement; parent: HTMLElement | null; opener: HTMLElement | null; modal: boolean }[] = []
let previousOverflow: string | null = null

function topModal() {
  for (let i = dialogs.length - 1; i >= 0; i--) {
    const entry = dialogs[i]
    if (entry?.modal) return entry
  }
  return null
}

function syncScrollLock() {
  if (topModal()) {
    if (previousOverflow !== null) return
    previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
  } else if (previousOverflow !== null) {
    document.body.style.overflow = previousOverflow
    previousOverflow = null
  }
}

// A live update can remove or disable a focused control. A keystroke
// aimed at it would then go to the workspace's shortcuts on document.body.
// Only recover a lost target while the operator is still in this panel.
function watchSidePanelFocus(panel: HTMLElement) {
  const doc = panel.ownerDocument
  let target = panel.contains(doc.activeElement) ? doc.activeElement : null
  const track = (event: Event) => {
    target = event.target instanceof Element && panel.contains(event.target) ? event.target : null
  }
  const changes = new MutationObserver(() => {
    if (!target || doc.activeElement !== doc.body || !panel.isConnected || topModal()) return
    if (!target.isConnected || target.matches(':disabled')) panel.focus({ preventScroll: true })
  })
  changes.observe(panel, { subtree: true, childList: true, attributeFilter: ['disabled'] })
  doc.addEventListener('focusin', track, true)
  doc.addEventListener('pointerdown', track, true)
  return () => {
    changes.disconnect()
    doc.removeEventListener('focusin', track, true)
    doc.removeEventListener('pointerdown', track, true)
  }
}

function registerDialog(panel: HTMLElement, parent: HTMLElement | null, initial: HTMLElement) {
  // If both mount in one commit, the child's effect runs first. Insert the
  // parent underneath it and preserve the original external return target.
  const childIndex = dialogs.findIndex(dialog => dialog.parent === panel)
  const child = dialogs[childIndex]
  const opener = child ? child.opener : deepestActiveElement()
  const entry = { panel, parent, opener: opener instanceof HTMLElement ? opener : null, modal: false }
  if (child) {
    child.opener = initial
    dialogs.splice(childIndex, 0, entry)
  } else {
    dialogs.push(entry)
  }
  return () => {
    const index = dialogs.indexOf(entry)
    if (index < 0) return
    const active = topModal() === entry
    dialogs.splice(index, 1)
    syncScrollLock()
    const next = dialogs[index]
    if (next && (next.parent === panel || panel.contains(next.opener))) {
      // An underlying dialog disappeared. Return through its opener instead.
      next.opener = entry.opener
    }

    const parent = topModal()?.panel
    if (entry.modal ? !active : parent || document.activeElement !== document.body) return
    if (entry.opener?.isConnected && (!parent || parent.contains(entry.opener))) entry.opener.focus()
    if (parent && !parent.contains(document.activeElement)) parent.focus()
  }
}

export function DialogOverlay({
  modal = true,
  labelledBy,
  describedBy,
  onClose,
  overlayClass,
  panelClass,
  initialFocusRef,
  children,
}: DialogOverlayProps) {
  const panelRef = useRef<HTMLDivElement>(null)
  const parentPanel = useContext(ParentPanel)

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

  // Updating the parent's close callback must not move it above its child.
  const dismiss = useEffectEvent(onClose)
  const getInitialFocus = useEffectEvent(() => initialFocusRef?.current)
  useEffect(() => {
    const panel = panelRef.current
    if (!panel) return
    const unregister = registerDialog(panel, parentPanel?.current ?? null, getInitialFocus() ?? panel)
    const onKeyDown = (event: KeyboardEvent) => {
      if (!isDismissEscape(event)) return
      const target = event.target instanceof Element ? event.target : document.activeElement
      // Escape in another editor belongs to that editor.
      const top = topModal()
      if (top ? top.panel !== panel : !panel.contains(target)) return
      const owner = target?.closest('[role="dialog"][aria-modal="true"], dialog[open]')
      if (owner && owner !== panel) return
      event.preventDefault()
      if (!event.repeat) dismiss()
    }
    document.addEventListener('keydown', onKeyDown)
    return () => {
      document.removeEventListener('keydown', onKeyDown)
      unregister()
    }
  }, [parentPanel])

  // A resize may make a drawer modal while a picker opened later is
  // still above it. Keep that order and only change the scroll and Tab scope.
  useEffect(() => {
    const entry = dialogs.find(dialog => dialog.panel === panelRef.current)
    if (!entry) return
    const openingSide = !modal && !entry.modal
    entry.modal = modal
    syncScrollLock()
    if (openingSide && !topModal() && !entry.panel.contains(deepestActiveElement())) {
      (getInitialFocus() ?? entry.panel).focus()
    }
    return modal ? undefined : watchSidePanelFocus(entry.panel)
  }, [modal, parentPanel])

  // Capture the return target above before the scope moves focus inside.
  useFocusScope({
    active: modal,
    containerRef: panelRef,
    restoreFocus: false,
    initialFocus: () => topModal()?.panel === panelRef.current && !panelRef.current?.contains(deepestActiveElement())
      ? initialFocusRef?.current ?? panelRef.current
      : null,
  })

  const backdrop = useBackdropPress(onClose)
  const overlayCls = `${OVERLAY_BASE}${overlayClass ? ` ${overlayClass}` : ''}`
  const panelCls = `${PANEL_BASE}${panelClass ? ` ${panelClass}` : ''}`

  return html`
    <div
      className=${overlayCls}
      data-dialog-overlay=${modal ? '' : undefined}
      data-state=${state}
      onPointerDown=${modal ? (event: PointerEvent) => {
        backdrop.onPointerDown(event)
        // Outside clicks may be declined while saving. Keep focus in the
        // dialog from the initial press, even if no click follows.
        if (event.target === event.currentTarget) event.preventDefault()
      } : undefined}
      onClick=${modal ? backdrop.onClick : undefined}
    >
      <div
        ref=${panelRef}
        className=${panelCls}
        role="dialog"
        aria-modal=${modal ? 'true' : undefined}
        aria-labelledby=${labelledBy}
        aria-describedby=${describedBy}
        onKeyDown=${modal ? undefined : (event: ReactKeyboardEvent) => {
          // A side panel has no modal lock. Keys inside it must not move
          // the background list or decide a pending approval. Keep Escape
          // with the dialog stack and leave browser shortcuts available.
          if (event.key !== 'Escape' && !event.ctrlKey && !event.metaKey) event.stopPropagation()
        }}
        tabIndex=${-1}
        data-state=${state}
      >
        <${ParentPanel.Provider} value=${panelRef}>${children}<//>
      </div>
    </div>
  `
}
