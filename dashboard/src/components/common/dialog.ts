import { useBackdropPress } from '../../lib/backdrop-press'
import { isDismissEscape } from '../../lib/keyboard'
import { html } from '../../lib/html'
import {
  createContext, useContext, useEffect, useEffectEvent, useRef, useState,
  type PointerEvent, type ReactNode, type RefObject,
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
const dialogs: { panel: HTMLElement; parent: HTMLElement | null; opener: HTMLElement | null }[] = []
let previousOverflow = ''

function registerDialog(panel: HTMLElement, parent: HTMLElement | null, initial: HTMLElement, origin: HTMLElement | null) {
  if (!dialogs.length) {
    previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
  }
  // If both mount in one commit, the child's effect runs first. Insert the
  // parent underneath it and preserve the original external return target.
  const childIndex = dialogs.findIndex(dialog => dialog.parent === panel)
  const child = dialogs[childIndex]
  const entry = { panel, parent, opener: child ? child.opener : origin }
  if (child) {
    child.opener = initial
    dialogs.splice(childIndex, 0, entry)
  } else {
    dialogs.push(entry)
  }
  return () => {
    const index = dialogs.indexOf(entry)
    if (index < 0) return
    dialogs.splice(index, 1)
    const next = dialogs[index]
    if (next) {
      // An underlying dialog disappeared. Keep focus in the current one.
      next.opener = entry.opener
      return
    }

    const parent = dialogs.at(-1)?.panel
    if (!parent) document.body.style.overflow = previousOverflow
    // Switching back to a side panel is not a dismissal.
    if (panel.isConnected && !panel.hasAttribute('aria-modal')) return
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
  const opener = useRef<HTMLElement | null>(null)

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
    const active = deepestActiveElement()
    const alreadyInside = panel.contains(active)
    if (!alreadyInside && active instanceof HTMLElement) opener.current = active
    const initial = getInitialFocus() ?? panel
    const unregister = modal ? registerDialog(panel, parentPanel?.current ?? null, initial, opener.current) : null
    if (!modal && !alreadyInside && !dialogs.length) initial.focus()
    const onKeyDown = (event: KeyboardEvent) => {
      if (!isDismissEscape(event)) return
      const target = event.target instanceof Element ? event.target : document.activeElement
      // Escape in another editor belongs to that editor.
      if (modal ? dialogs.at(-1)?.panel !== panel : dialogs.length > 0 || !panel.contains(target)) return
      const owner = target?.closest('[role="dialog"][aria-modal="true"], dialog[open]')
      if (owner && owner !== panel) return
      event.preventDefault()
      if (!event.repeat) dismiss()
    }
    document.addEventListener('keydown', onKeyDown)
    return () => {
      document.removeEventListener('keydown', onKeyDown)
      if (unregister) unregister()
      else if (!panel.isConnected && document.activeElement === document.body && !dialogs.length) {
        opener.current?.focus()
      }
    }
  }, [parentPanel, modal])

  // Capture the return target above before the scope moves focus inside.
  useFocusScope({
    active: modal,
    containerRef: panelRef,
    restoreFocus: false,
    initialFocus: () => dialogs.at(-1)?.panel === panelRef.current && !panelRef.current?.contains(deepestActiveElement())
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
        tabIndex=${-1}
        data-state=${state}
      >
        <${ParentPanel.Provider} value=${modal ? panelRef : parentPanel}>${children}<//>
      </div>
    </div>
  `
}
