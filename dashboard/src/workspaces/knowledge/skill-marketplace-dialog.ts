import { useLayoutEffect, useId, useRef, type KeyboardEvent, type ReactNode } from 'react'
import { X } from 'lucide-react'
import { html } from '../../lib/html'

/** Keep the background inert, and return to the trigger on Escape or close. */
export function MarketDialog({ title, close, children }: {
  readonly title: string
  readonly close: () => void
  readonly children: ReactNode
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const label = useId()
  useLayoutEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    dialog.showModal()
    return () => dialog.close()
  }, [])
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
