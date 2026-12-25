import { html } from '../../lib/html'
import type { RefObject } from 'react'
import type { WorldMemoryReplyLink } from '../../routes/world-memory-link'
import type { WorldMemoryChangeState } from './world-memory-change'
import type { WorldClaimRow } from './types'

export function WorldMemoryLinkContext({
  link, claim, railRef, showCurrentText, change, onOpenClaim, onOpenReplacement, onOpenChange, onClose,
}: {
  readonly link: WorldMemoryReplyLink
  readonly claim: WorldClaimRow | undefined
  readonly railRef: RefObject<HTMLElement>
  readonly showCurrentText: boolean
  /** What became of the linked change. `null` until the reader asks for it. */
  readonly change: WorldMemoryChangeState | null
  readonly onOpenClaim: () => void
  readonly onOpenReplacement?: () => void
  readonly onOpenChange: () => void
  readonly onClose: () => void
}) {
  const reading = change?.kind === 'loading'
  return html`
    <section className="wm-reply-link" ref=${railRef} tabIndex="-1" aria-label="연결된 공유 기억">
      <div className="wm-reply-link-content">
        <h4>답변에 쓰인 기억</h4>
        <p className="wm-reply-link-versions">
          ${link.version && html`<span className="wm-reply-link-version wm-reply-link-version--reply">링크 버전 ${link.version.revision}</span>`}
          ${claim && html`<span className="wm-reply-link-version">현재 지도${claim.revision === null ? '' : ` · 버전 ${claim.revision}`}</span>`}
        </p>
        ${claim && showCurrentText && html`<p className="wm-reply-link-origin"><span>현재 원문</span> <strong>${claim.claim}</strong></p>`}
        ${!claim && !onOpenReplacement && html`<p role="status" data-testid="world-memory-link-unavailable">현재 공개 지도에서 이 기억을 확인할 수 없습니다.</p>`}
        ${change?.kind === 'unavailable' && html`<p role="status">공개 변경 기록에서 이 버전을 확인할 수 없습니다.</p>`}
        ${change?.kind === 'failed' && html`<p role="status">이 버전의 변경 기록을 불러오지 못했습니다.</p>`}
      </div>
      <div className="wm-reply-link-actions">
        ${claim && html`<button type="button" className="btn-ghost" onClick=${onOpenClaim}>현재 지도 열기</button>`}
        ${onOpenReplacement && html`<button type="button" className="btn-ghost" onClick=${onOpenReplacement}>최근 대체 관계 보기</button>`}
        ${link.version && html`<button type="button" className="btn-ghost" disabled=${reading} onClick=${onOpenChange}>
          ${reading ? '변경 기록을 불러오는 중…' : '연결된 변경 열기'}
        </button>`}
        <button type="button" className="wm-reply-link-dismiss" aria-label="연결된 공유 기억 닫기" onClick=${onClose}>×</button>
      </div>
    </section>
  `
}
