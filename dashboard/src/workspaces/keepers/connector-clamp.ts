import { useId, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { html } from '../../lib/html'

// Text a CSS line clamp may cut. The toggle appears only when the clamp
// actually hides something, and opening it lifts the clamp in place, so every
// clipped line in the timeline can be read without leaving the row.
export function Clamped({ as = 'div', className, open: controlledOpen, onOpenChange, children }: {
  readonly as?: 'p' | 'div'
  readonly className: string
  readonly open?: boolean
  readonly onOpenChange?: (open: boolean) => void
  readonly children: ReactNode
}) {
  const box = useRef<HTMLElement>(null)
  const id = useId()
  const [uncontrolledOpen, setUncontrolledOpen] = useState(false)
  const open = controlledOpen ?? uncontrolledOpen
  const [cut, setCut] = useState(false)
  const toggle = () => {
    const next = !open
    if (onOpenChange) onOpenChange(next)
    else setUncontrolledOpen(next)
  }
  // New text can overflow a box that keeps its clamped height, which no
  // resize reports, so each render measures again; a resize does too.
  useLayoutEffect(() => {
    const element = box.current
    if (element && !open) setCut(element.scrollHeight > element.clientHeight + 1)
  })
  useLayoutEffect(() => {
    const element = box.current
    if (!element || open || typeof ResizeObserver === 'undefined') return undefined
    const observer = new ResizeObserver(() => setCut(element.scrollHeight > element.clientHeight + 1))
    observer.observe(element)
    return () => observer.disconnect()
  }, [open])
  return html`
    <${as} ref=${box} id=${id} className=${className} data-open=${open ? 'true' : undefined}>${children}<//>
    ${(cut || open) && html`<button type="button" className="ct-clamp-toggle" aria-expanded=${open} aria-controls=${id}
      onClick=${toggle}>${open ? '접기' : '더 보기'}</button>`}
  `
}
