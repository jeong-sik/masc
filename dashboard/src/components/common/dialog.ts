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

function registerDialog(panel: HTMLElement, parent: HTMLElement | null, initial: HTMLElement) {
  if (!dialogs.length) {
    previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
  }
  // If both mount in one commit, the child's effect runs first. Insert the
  // parent underneath it and preserve the original external return target.
  const childIndex = dialogs.findIndex(dialog => dialog.parent === panel)
  const child = dialogs[childIndex]
  const opener = child ? child.opener : deepestActiveElement()
  const entry = { panel, parent, opener: opener instanceof HTMLElement ? opener : null }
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
    if (entry.opener?.isConnected && (!parent || parent.contains(entry.opener))) entry.opener.focus()
    if (parent && !parent.contains(document.activeElement)) parent.focus()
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
      if (dialogs.at(-1)?.panel !== panel || !isDismissEscape(event)) return
      const target = event.target instanceof Element ? event.target : document.activeElement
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

  // Capture the return target above before the scope moves focus inside.
  useFocusScope({
    containerRef: panelRef,
    restoreFocus: false,
    initialFocus: () => dialogs.at(-1)?.panel === panelRef.current
      ? initialFocusRef?.current ?? panelRef.current
      : null,
  })

  const backdrop = useBackdropPress(onClose)
  const overlayCls = `${OVERLAY_BASE}${overlayClass ? ` ${overlayClass}` : ''}`
  const panelCls = `${PANEL_BASE}${panelClass ? ` ${panelClass}` : ''}`

  return html`
    <div
      className=${overlayCls}
      data-dialog-overlay=""
      data-state=${state}
      onPointerDown=${(event: PointerEvent) => {
        backdrop.onPointerDown(event)
        // Outside clicks may be declined while saving. Keep focus in the
        // dialog from the initial press, even if no click follows.
        if (event.target === event.currentTarget) event.preventDefault()
      }}
      onClick=${backdrop.onClick}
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
        <${ParentPanel.Provider} value=${panelRef}>${children}<//>
      </div>
    </div>
  `
}
