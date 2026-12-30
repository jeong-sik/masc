/** The store declined this write. Another read can supply a comparison,
 * never a new revision for the same draft. */
import { useLayoutEffect, useRef, type ReactNode, type RefObject } from 'react'
import { canRestoreFocus } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import type { PatchbayPatch } from '../../patchbay/patchbay-model'
import { samePatchAuthority, storedTarget } from './patchbay-edit-rights'
import { CopyDraftButton } from './patchbay-unsaved-ask'

export function comparableReplacement(draft: PatchbayPatch, listed: PatchbayPatch | null) {
  const base = draft.editBase?.current
  if (!base?.revision || draft.id !== base.id || !listed?.revision || listed.id !== base.id
    || listed.revision === base.revision || storedTarget(listed).block !== null
    || !samePatchAuthority(base, listed)) return null
  return listed
}

const readingText = {
  reading: '저장본 확인 중…',
  failed: '저장본을 읽지 못했습니다.',
  missing: '목록에 패치가 없습니다.',
  unavailable: '저장본을 비교할 수 없습니다.',
  ready: '새 저장본과 초안을 비교하세요.',
}

interface Props {
  readonly focusDiscard: RefObject<boolean>
  readonly operation: 'save' | 'delete'
  readonly draft: PatchbayPatch
  readonly status: keyof typeof readingText
  readonly review: ReactNode
  readonly read: () => void
  readonly reopen: (() => void) | null
}

export function ConflictActions({ operation, draft, status, review, read, reopen, focusDiscard }: Props) {
  const loading = status === 'reading'
  const discard = useRef<HTMLButtonElement>(null)
  const message = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    // The action just pressed may have disappeared. Leave focus alone
    // if the user moved on while the read was in progress.
    const target = focusDiscard.current && discard.current ? discard.current : message.current
    focusDiscard.current = false
    if (canRestoreFocus(null)) target?.focus({ preventScroll: true })
  }, [focusDiscard, status])
  return html`
    <div className="pb-conflict" data-testid="pb-revision-conflict">
      <div role="alert" tabIndex=${-1} ref=${message}>
        <strong>${draft.id}</strong> · ${operation === 'save' ? '버전이 달라 저장하지 않았습니다.' : '버전이 달라 삭제하지 않았습니다.'} ${readingText[status]}
      </div>
      <div className="pb-conflict-actions">
        ${status === 'ready' ? review : html`<button type="button" className="pb-btn" disabled=${loading} onClick=${read}>다시 확인</button>`}
        ${reopen && html`
          <${CopyDraftButton} patch=${draft} />
          <button type="button" className="pb-btn" disabled=${loading} onClick=${reopen} ref=${discard}>초안 버리기…</button>
        `}
      </div>
    </div>
  `
}
