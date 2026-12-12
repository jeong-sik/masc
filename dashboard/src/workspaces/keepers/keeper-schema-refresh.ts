import { useId, useRef, useState, type MouseEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'

export function KeeperSchemaRefresh({ hasEdits, reading, onRefresh }: {
  readonly hasEdits: boolean
  readonly reading: boolean
  readonly onRefresh: () => Promise<void>
}) {
  const [confirming, setConfirming] = useState(false)
  const heading = useId()
  const description = useId()
  const cancel = useRef<HTMLButtonElement>(null)
  const close = () => setConfirming(false)
  // The editor is locked during a read. Restarting that same read cannot
  // discard any new edits. A failed read leaves the draft for another try.
  const ask = hasEdits && !reading
  const discard = (event: MouseEvent<HTMLButtonElement>) => {
    if (event.detail > 1) return
    close()
    void onRefresh()
  }
  return html`
    <${RefreshButton} label="스키마 새로고침" reading=${reading} onRefresh=${onRefresh}
      openConfirmation=${ask ? () => setConfirming(true) : undefined} />
    ${ask && confirming && createPortal(html`
      <${DialogOverlay} labelledBy=${heading} describedBy=${description} initialFocusRef=${cancel}
        onClose=${close} overlayClass="kp-modal-backdrop" panelClass="kp-modal kp-config-reload">
        <h2 id=${heading}>설정을 다시 불러올까요?</h2>
        <p id=${description}>저장하지 않은 TOML 변경이 사라집니다.</p>
        <div className="kp-lifecycle-bar">
          <button type="button" className="kp-btn-danger"
            onKeyDown=${preventRepeatedEnter} onClick=${discard}>버리고 새로고침</button>
          <button type="button" className="btn-primary" ref=${cancel}
            onKeyDown=${preventRepeatedEnter} onClick=${close}>계속 편집</button>
        </div>
      <//>
    `, document.body)}
  `
}
