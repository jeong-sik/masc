import { useEffect, useId, useRef, type ReactNode } from 'react'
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
  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    dialog.showModal()
    return () => dialog.close()
  }, [])
  return html`
    <dialog ref=${ref} className="sm-dialog" aria-labelledby=${label}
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
