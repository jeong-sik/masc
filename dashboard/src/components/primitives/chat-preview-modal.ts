import { html } from '../../lib/html'
import { type ReactNode, useEffect, useRef, type SyntheticEvent } from 'react'
import { createPortal } from 'react-dom'
import { useFocusScope } from '../../../design-system/headless-preact/use-focus-scope'
import { isDismissEscape } from '../../lib/keyboard'

export function ChatPreviewModal({
  title,
  subtitle,
  actions,
  footer,
  onClose,
  children,
}: {
  title: string
  subtitle?: string
  actions?: ReactNode
  footer?: ReactNode
  onClose: () => void
  children: ReactNode
}) {
  const modalRef = useRef<HTMLDivElement>(null)
  const onCloseRef = useRef(onClose)
  onCloseRef.current = onClose

  useFocusScope({ containerRef: modalRef, active: true })

  useEffect(() => {
    const handler = (e: KeyboardEvent) => {
      if (isDismissEscape(e)) {
        e.preventDefault()
        e.stopPropagation()
        onCloseRef.current()
      }
    }
    window.addEventListener('keydown', handler, true)
    return () => window.removeEventListener('keydown', handler, true)
  }, [])

  // Keep the fixed overlay relative to the viewport, outside transcript row
  // layout/paint containment and the transcript scroll clip.
  return createPortal(html`
    <div
      ref=${modalRef}
      className="fixed inset-0 z-[var(--z-modal)] flex items-center justify-center bg-black/60 p-4 backdrop-blur-sm"
      onClick=${onClose}
      role="dialog"
      aria-modal="true"
      aria-label=${title}
    >
      <div
        className="relative flex max-h-[92vh] max-w-[92vw] flex-col overflow-hidden rounded-[var(--r-2)] border border-[var(--color-border-default)] bg-[var(--color-bg-surface)] p-4 shadow-[var(--shadow-raised)]"
        onClick=${(e: SyntheticEvent) => e.stopPropagation()}
      >
        <div className="mb-3 flex flex-wrap items-center justify-between gap-3">
          <div className="min-w-0 flex-1">
            <div className="truncate text-sm font-semibold text-[var(--color-fg-primary)]">${title}</div>
            ${subtitle && html`
              <div className="mono truncate text-xs text-[var(--color-fg-secondary)]">${subtitle}</div>
            `}
          </div>
          <div className="flex shrink-0 items-center gap-2">
            ${actions}
            <button
              type="button"
              className="rounded-[var(--r-0)] px-2 py-1 text-xs text-[var(--color-fg-secondary)] hover:bg-[var(--color-bg-hover)] hover:text-[var(--color-fg-primary)]"
              onClick=${onClose}
              aria-label="닫기"
            >
              ✕
            </button>
          </div>
        </div>
        <div className="chat-preview-modal-body min-h-0 flex-1 overflow-auto">${children}</div>
        ${footer && html`
          <div className="chat-preview-modal-footer mt-3 flex flex-wrap items-center justify-between gap-2 border-t border-[var(--line-1)] pt-2 text-xs text-[var(--fg-2)]">
            ${footer}
          </div>
        `}
      </div>
    </div>
  `, document.body)
}
