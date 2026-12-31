import { html } from '../../lib/html'
import { type ReactNode, useId, useRef, type SyntheticEvent } from 'react'
import { createPortal } from 'react-dom'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { DialogOverlay } from '../common/dialog'
import { usePinVirtualRow } from './virtual-row-pin'

export function previewTrigger(open: () => void) {
  return {
    'aria-haspopup': 'dialog' as const,
    onKeyDown: preventRepeatedEnter,
    onClick: (event: SyntheticEvent<HTMLButtonElement>) => {
      // A pointer click does not focus buttons on every platform.
      event.currentTarget.focus({ preventScroll: true })
      open()
    },
  }
}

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
  const titleId = useId()
  const close = useRef<HTMLButtonElement>(null)
  usePinVirtualRow(true)

  // Escape the transcript's paint containment. Keep preview actions from
  // propagating through the React portal to the row that opened it.
  return createPortal(html`
    <${DialogOverlay} labelledBy=${titleId} onClose=${onClose} initialFocusRef=${close}
      overlayClass="fixed inset-0 z-[var(--z-modal)] flex items-center justify-center bg-[var(--dialog-overlay-bg)] p-4 backdrop-blur-sm"
      panelClass="relative flex max-h-[92dvh] max-w-[92vw] min-w-0 flex-col overflow-auto rounded-[var(--radius-xl)] border border-[var(--dialog-panel-border)] bg-[var(--dialog-panel-bg)] p-4 shadow-[var(--shadow-3)]"
    >
      <div className="contents" onClick=${(e: SyntheticEvent) => e.stopPropagation()}>
        <div className="mb-3 flex flex-wrap items-center justify-between gap-3 border-b border-[var(--line-1)] pb-3">
          <div className="min-w-0 flex-auto">
            <div id=${titleId} className="truncate text-sm font-semibold text-[var(--color-fg-primary)]">${title}</div>
            ${subtitle && html`
              <div className="mono truncate text-xs text-[var(--color-fg-secondary)]">${subtitle}</div>
            `}
          </div>
          <div className="flex min-w-0 flex-wrap items-center gap-2">
            ${actions}
            <button
              type="button"
              ref=${close}
              onKeyDown=${preventRepeatedEnter}
              className="shrink-0 rounded-[var(--button-radius)] px-2 py-1 text-xs text-[var(--color-fg-secondary)] hover:bg-[var(--color-bg-hover)] hover:text-[var(--color-fg-primary)]"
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
    <//>
  `, document.body)
}
