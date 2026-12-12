import { isDismissEscape } from '../../lib/keyboard'
import { html } from '../../lib/html'
import { type ReactNode, useEffect, useEffectEvent, useRef, useState, type SyntheticEvent } from 'react'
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

// A parent can disappear while its preview is still open. Hand the
// parent's return target to the preview instead of focusing the background.
const dialogs: { panel: HTMLElement; opener: HTMLElement | null }[] = []
let previousOverflow = ''

function registerDialog(panel: HTMLElement) {
  if (!dialogs.length) {
    previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
  }
  const opener = document.activeElement
  const entry = { panel, opener: opener instanceof HTMLElement ? opener : null }
  dialogs.push(entry)
  return () => {
    const index = dialogs.indexOf(entry)
    if (index < 0) return
    dialogs.splice(index, 1)
    const child = dialogs[index]
    if (child) {
      child.opener = entry.opener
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
  useEffect(() => {
    const panel = panelRef.current
    if (!panel) return
    const unregister = registerDialog(panel)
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
  }, [])

  // Capture the return target above before the scope moves focus inside.
  useFocusScope({
    containerRef: panelRef,
    restoreFocus: false,
    initialFocus: () => initialFocusRef?.current ?? panelRef.current,
  })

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
