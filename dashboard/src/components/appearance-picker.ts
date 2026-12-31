import { useId, useRef, useState, type KeyboardEvent, type MouseEvent, type ReactElement, type ReactNode, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { focusNavigationControl, isUnmodifiedKeyDown, preventRepeatedEnter } from '../lib/keyboard'
import { ShellIcon } from '../shell/icons'
import { DialogOverlay } from './common/dialog'

/** Between rows of different widths follow the closest centre, including after a resize. */
function moveFocus(event: KeyboardEvent<HTMLDivElement>): void {
  preventRepeatedEnter(event)
  const target = event.target
  if (!(target instanceof HTMLButtonElement) || !target.hasAttribute('data-theme-option') || !isUnmodifiedKeyDown(event)) return
  const selector = 'button[data-theme-option]'
  if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') {
    focusNavigationControl(event, selector, 'horizontal')
    return
  }
  event.preventDefault()
  const origin = target.getBoundingClientRect()
  const direction = event.key === 'ArrowUp' ? -1 : 1
  let best: HTMLButtonElement | null = null
  let row = Infinity
  let distance = Infinity
  for (const option of event.currentTarget.querySelectorAll<HTMLButtonElement>(selector)) {
    const rect = option.getBoundingClientRect()
    const dy = (rect.top - origin.top) * direction
    const dx = Math.abs((rect.left + rect.width / 2) - (origin.left + origin.width / 2))
    if (dy > 0 && (dy < row || (dy === row && dx < distance))) {
      best = option
      row = dy
      distance = dx
    }
  }
  best?.focus()
}

export function AppearanceOptions({ label, children }: { readonly label: string; readonly children: ReactNode }) {
  return html`
    <div className="dl-options" role="group" aria-label=${label}
      aria-keyshortcuts="ArrowLeft ArrowRight ArrowUp ArrowDown Home End" onKeyDown=${moveFocus}>
      ${children}
    </div>
  `
}

export interface PickerControls {
  readonly selectedRef: RefObject<HTMLButtonElement | null>
  readonly onChoose: () => void
}

/** The caller owns the choice. Only build the samples while the picker is open. */
export function AppearancePicker({ className, label, title, children, options, onPreload }: {
  readonly className: string
  readonly label: string
  readonly title: string
  readonly children: ReactNode
  readonly options: (controls: PickerControls) => ReactElement
  readonly onPreload?: () => void
}) {
  const [open, setOpen] = useState(false)
  const selectedRef = useRef<HTMLButtonElement>(null)
  const heading = useId()
  const close = () => setOpen(false)
  return html`
    <button type="button" className=${className} aria-haspopup="dialog"
      aria-expanded=${open} aria-label=${label} title=${label}
      onPointerEnter=${onPreload} onPointerDown=${onPreload} onFocus=${onPreload}
      onKeyDown=${preventRepeatedEnter} onClick=${(event: MouseEvent<HTMLButtonElement>) => {
        // Safari leaves focus on the previous control after a pointer press.
        event.currentTarget.focus({ preventScroll: true })
        setOpen(true)
      }}>
      ${children}
    </button>
    ${open && createPortal(html`
      <${DialogOverlay} labelledBy=${heading} initialFocusRef=${selectedRef} onClose=${close}
        overlayClass="dl-backdrop" panelClass="dl-gallery">
        <header className="dl-heading">
          <h2 id=${heading}>${title}</h2>
          <button className="btn-ghost dl-close" type="button" onClick=${close}
            aria-label=${resolveCopy({ ko: '닫기', en: 'Close' })}><${ShellIcon} name="x" /></button>
        </header>
        <div className="dl-gallery-body">
          <div className="dl-gallery-content">${options({ selectedRef, onChoose: close })}</div>
        </div>
      <//>
    `, document.body)}
  `
}
