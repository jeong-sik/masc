import { useLayoutEffect, useId, useRef, type KeyboardEvent, type ReactNode, type RefObject } from 'react'
import { X } from 'lucide-react'
import { html } from '../../lib/html'

/** Keep the background inert, and return to the trigger on Escape or close. */
export function MarketDialog({ title, close, children, returnTo }: {
  readonly returnTo?: RefObject<HTMLElement | null>
  readonly title: string
  readonly close: () => void
  readonly children: ReactNode
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const label = useId()
  useLayoutEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    const opener = document.activeElement
    const scope = dialog.closest<HTMLElement>('.skill-marketplace')
    dialog.showModal()
    return () => {
      dialog.close()
      // The same commit can uncheck the last item in the selection filter
      // or disable the editor for a save. Wait until React has removed it.
      queueMicrotask(() => {
        // A browser keeps a control that was just disabled as the active
        // element until it next draws, and only then drops to the page.
        const lost = () => document.activeElement === document.body
          || !!document.activeElement?.matches(':disabled')
        if (!scope?.isConnected || !lost()) return
        const target = returnTo?.current ?? opener
        if (target instanceof HTMLElement && target.isConnected && !target.matches(':disabled')) {
          target.focus({ preventScroll: true })
        }
        if (lost()) {
          const search = scope.querySelector<HTMLInputElement>('.sm-browser input[type="search"]:enabled')
          const fallback = search ?? scope
          fallback.focus({ preventScroll: true })
        }
      })
    }
  }, [returnTo])
  function onKey(event: KeyboardEvent<HTMLDialogElement>) {
    // Browsers otherwise consume Escape in a non-empty search field first.
    if (event.key !== 'Escape' || event.nativeEvent.isComposing) return
    event.preventDefault()
    event.stopPropagation()
    close()
  }
  return html`
    <dialog ref=${ref} className="sm-dialog" aria-labelledby=${label} onKeyDown=${onKey}
      onCancel=${(event: Event) => { event.preventDefault(); close() }}>
      <div className="sm-dialog-title">
        <h3 id=${label}>${title}</h3>
        <button type="button" className="btn-ghost sm-icon" aria-label="닫기" onClick=${close}>
          <${X} size=${18} aria-hidden="true" />
        </button>
      </div>
      ${children}
    </dialog>
  `
}
