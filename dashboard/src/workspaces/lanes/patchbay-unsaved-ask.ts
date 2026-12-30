/** The question the rack asks before a step that would drop unsaved edits. */

import { useLayoutEffect, useRef, type KeyboardEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import { renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { pendingMoveQuestion, type PendingMove } from './patchbay-rack-helpers'

export function CopyDraftButton({ patch }: { readonly patch: PatchbayPatch }) {
  const copy = async () => {
    const copied = await copyToClipboard(renderPatchToml(patch))
    pushShellToast(copied ? '초안 TOML을 복사했습니다.' : '초안을 복사하지 못했습니다.', copied ? 'success' : 'error')
  }
  return html`
    <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" data-testid="patchbay-unsaved-copy" onClick=${copy}>
      초안 TOML 복사
    </button>
  `
}

export function UnsavedAsk(props: {
  readonly move: PendingMove
  readonly focusOnOpen?: boolean
  /** The patch whose edits are at stake. */
  readonly patch: PatchbayPatch
  readonly canSave: boolean
  readonly saving: boolean
  readonly onSave: () => void
  readonly onDiscard: () => void
  readonly onCancel: () => void
}) {
  const { move, patch, saving } = props
  const cancel = useRef<HTMLButtonElement>(null)
  useLayoutEffect(() => {
    if (props.focusOnOpen) cancel.current?.focus({ preventScroll: true })
  }, [props.focusOnOpen])
  return html`
    <div className="pb-bar2 pb-bar2--active" role="group" aria-label="저장하지 않은 변경" data-testid="patchbay-unsaved-ask"
      onKeyDown=${(event: KeyboardEvent) => {
        if (!isDismissEscape(event.nativeEvent)) return
        event.preventDefault()
        event.stopPropagation()
        if (!event.repeat) props.onCancel()
      }}>
      <span className="pb-bar-label">저장하지 않은 변경</span>
      <span className="pb-route-text pb-route-text--whole">
        ${pendingMoveQuestion(move, patch)}
      </span>
      <div className="pb-bar2-right">
      ${move.kind !== 'revert' && props.canSave && html`
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--primary"
          data-testid="patchbay-unsaved-save"
          disabled=${saving}
          onClick=${props.onSave}
        >
          ${saving ? '저장 중…' : '저장하고 계속'}
        </button>
      `}
      <${CopyDraftButton} patch=${patch} />
      <button
        type="button"
        className="pb-btn pb-btn--sm pb-btn--danger"
        data-testid="patchbay-unsaved-discard"
        disabled=${saving}
        onClick=${props.onDiscard}
      >
        ${move.kind === 'revert' ? '버리고 다시 불러오기' : '버리고 계속'}
      </button>
      <button
        type="button"
        className="pb-btn pb-btn--sm pb-btn--quiet"
        data-testid="patchbay-unsaved-cancel" ref=${cancel}
        onClick=${props.onCancel}
      >
        ${saving ? '이동 취소' : '취소'}
      </button>
      </div>
    </div>
  `
}
