import '../../styles/features/chat-preview-modal.css'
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
      overlayClass="chat-preview-overlay"
      panelClass="chat-preview-panel"
    >
      <div className="chat-preview-contents" onClick=${(e: SyntheticEvent) => e.stopPropagation()}>
        <div className="chat-preview-head">
          <div className="chat-preview-titles">
            <div id=${titleId} className="chat-preview-title">${title}</div>
            ${subtitle && html`
              <div className="mono chat-preview-subtitle">${subtitle}</div>
            `}
          </div>
          <div className="chat-preview-actions">
            ${actions}
            <button
              type="button"
              ref=${close}
              onKeyDown=${preventRepeatedEnter}
              className="chat-preview-close"
              onClick=${onClose}
              aria-label="닫기"
            >
              ✕
            </button>
          </div>
        </div>
        <div className="chat-preview-modal-body">${children}</div>
        ${footer && html`
          <div className="chat-preview-modal-footer">
            ${footer}
          </div>
        `}
      </div>
    <//>
  `, document.body)
}
