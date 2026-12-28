import { useLayoutEffect, useRef, type UIEvent } from 'react'
import { html } from '../../lib/html'
import { useWikiComparison } from './use-wiki-comparison'
import { wikiDraftContent } from './wiki-save'
import type { WikiDraftState, WikiEditedPage } from './wiki-unsaved-drafts'
import './wiki-conflict.css'

interface WikiConflictProps {
  readonly draft: WikiDraftState
  readonly busy: boolean
  readonly openPage: { readonly label: string; readonly open: () => void }
  readonly onRetry: (page: WikiEditedPage) => void
}

/** The server returned one version. The other side is what Retry will send,
 * including any edits made after the conflict was reported. */
export function WikiConflict({ draft, busy, openPage, onRetry }: WikiConflictProps) {
  const page = draft.casConflict
  const { body, title, summary, tags } = wikiDraftContent(draft)
  const { changes, local } = useWikiComparison(page?.detail.bodyMarkdown, body)
  const panel = useRef<HTMLDivElement>(null)
  const comparisonBody = useRef<HTMLDivElement>(null)
  // The response can arrive while the reader is using the keyboard here.
  // Reset the position for the new version without replacing the focused node.
  useLayoutEffect(() => {
    const region = panel.current
    if (!region) return
    region.scrollTop = 0
    region.scrollLeft = 0
    comparisonBody.current?.style.removeProperty('--kn-comparison-height')
  }, [draft.base, page?.slug, page?.revision, page?.sha256])
  if (!page) return null

  // A pending comparison replaces the entire body with a progress message.
  // Reserve its previous height only if the reader scrolled into the result.
  const rememberHeight = (event: UIEvent<HTMLDivElement>) => {
    const result = comparisonBody.current
    if (changes === null || !result) return
    const height = event.currentTarget.scrollTop > 0 ? result.offsetHeight : 0
    result.style.setProperty('--kn-comparison-height', `${height}px`)
  }
  const fields = [
    { name: '제목', before: page.title, after: title },
    { name: '요약', before: page.summary, after: summary },
    { name: '태그', before: page.tags.join(', '), after: tags.join(', ') },
  ].filter(field => field.before !== field.after)

  return html`
    <section className="kn-section kn-conflict-box" aria-label="서버 문서와 내 초안 비교">
      <div className="kn-section-head">
        <strong className="kn-conflict-title" role="alert">다른 수정본이 먼저 저장됐습니다.</strong>
        <span className="mono kn-sub-id">서버 버전 ${page.revision} · ${page.sha256.slice(0, 10)}…</span>
      </div>
      <div className="kn-body-sm">내 수정본을 저장하면 아래 초안으로 서버 문서를 바꿉니다. 남길 내용은 직접 합쳐 주세요.</div>
      ${draft.base.kind === 'new' && html`
        <div className="kn-body-sm">다시 저장하면 기존 문서의 출처 유형을 유지합니다.</div>
      `}
      <div className="kn-diff-box" role="region" aria-label="초안으로 바뀌는 내용" aria-busy=${changes === null}
        ref=${panel} onScroll=${rememberHeight} tabIndex=${0}>
        ${local && html`<div className="kn-sub-id">백그라운드 비교를 사용할 수 없어 이 창에서 비교합니다.</div>`}
        ${fields.length > 0 && html`
          <div className="kn-grid-auto">
            ${fields.map(({ name, before, after }) => html`
              <div className="kn-field" key=${name}>
                <strong className="kn-field-label">${name}</strong>
                <del className="kn-diff-removed">${before || '없음'}</del>
                <ins className="kn-diff-added">${after || '없음'}</ins>
              </div>
            `)}
          </div>
        `}
        <div className="kn-diff-body" ref=${comparisonBody}>
          ${changes === null
            ? html`<div className="kn-sub-id kn-diff-progress">지금 쓴 본문을 비교하고 있습니다.</div>`
            : changes.length === 0
              ? html`<div className="kn-sub-id">서버 문서와 초안의 본문이 같습니다.</div>`
              : html`
                <div className="kn-sub-id">− 서버 본문　+ 내 초안</div>
                <pre>${changes.map((chunk, idx) => html`
                  <span
                    key=${idx}
                    className=${chunk.kind === 'added' ? 'kn-diff-added' : chunk.kind === 'removed' ? 'kn-diff-removed' : 'kn-diff-equal'}
                  >${chunk.kind === 'added' ? '+ ' : chunk.kind === 'removed' ? '- ' : '  '}${chunk.text}</span>
                `)}</pre>
              `}
        </div>
      </div>
      <div className="kn-actions">
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${openPage.open}>
          ${openPage.label}
        </button>
        <button type="button" className="kn-btn-warn" disabled=${busy || changes === null} onClick=${() => onRetry(page)}>
          버전 ${page.revision}에 내 수정본 저장
        </button>
      </div>
    </section>
  `
}
