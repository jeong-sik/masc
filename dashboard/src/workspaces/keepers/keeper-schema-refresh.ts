import { useId, useRef, useState, type MouseEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'

export function KeeperSchemaRefresh({ hasEdits, reading, onRead, onDiscard }: {
  readonly hasEdits: boolean
  readonly reading: boolean
  readonly onRead: () => Promise<void>
  /** Reads the settings again, and drops the edits once they are read. */
  readonly onDiscard: () => Promise<void>
}) {
  const [confirming, setConfirming] = useState(false)
  const close = () => setConfirming(false)
  // The editor is locked during a read, and starting that read again keeps
  // every edit. A failed read leaves the draft for another try.
  const ask = hasEdits && !reading
  return html`
    <${RefreshButton} targetLabel="설정" reading=${reading} onRefresh=${onRead}
      openConfirmation=${ask ? () => setConfirming(true) : undefined} />
    ${ask && confirming && html`<${DiscardKeeperEdits} action="reload" onCancel=${close}
      onDiscard=${() => { close(); void onDiscard() }} />`}
  `
}

export function DiscardKeeperEdits({ action, onCancel, onDiscard }: {
  readonly action: 'close' | 'reload'
  readonly onCancel: () => void
  readonly onDiscard: () => void
}) {
  const heading = useId()
  const description = useId()
  const cancel = useRef<HTMLButtonElement>(null)
  const discard = (event: MouseEvent<HTMLButtonElement>) => {
    if (event.detail > 1) return
    onDiscard()
  }
  return createPortal(html`
    <${DialogOverlay} labelledBy=${heading} describedBy=${description} initialFocusRef=${cancel}
      onClose=${onCancel} overlayClass="kp-modal-backdrop" panelClass="kp-modal kp-config-reload">
      <h2 id=${heading}>${action === 'close' ? '그룹 설정을 닫으시겠습니까?' : '설정을 새로고침하시겠습니까?'}</h2>
      <p id=${description}>저장하지 않은 변경이 사라집니다.</p>
      <div className="kp-lifecycle-bar">
        <button type="button" className="kp-btn-danger"
          onKeyDown=${preventRepeatedEnter} onClick=${discard}>${action === 'close' ? '버리고 닫기' : '버리고 새로고침'}</button>
        <button type="button" className="btn-primary" ref=${cancel}
          onKeyDown=${preventRepeatedEnter} onClick=${onCancel}>계속 편집</button>
      </div>
    <//>
  `, document.body)
}
