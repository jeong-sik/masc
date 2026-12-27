import { useMemo } from 'react'
import { html } from '../../lib/html'
import { computeMarkdownLineDiff } from './wiki-diff'
import { wikiDraftContent } from './wiki-save'
import type { CasConflictState, WikiDraftState } from './wiki-unsaved-drafts'

interface WikiConflictProps {
  readonly draft: WikiDraftState
  readonly busy: boolean
  readonly openPage: { readonly label: string; readonly open: () => void }
  readonly onRetry: (conflict: CasConflictState) => void
}

/** The server returned one version. The other side is what Retry will send,
 * including any edits made after the conflict was reported. */
export function WikiConflict({ draft, busy, openPage, onRetry }: WikiConflictProps) {
  const conflict = draft.casConflict
  const serverBody = conflict?.serverPage.body_markdown
  const { body, title, summary, tags } = wikiDraftContent(draft)
  const changes = useMemo(() => serverBody === undefined || serverBody === body
    ? [] : computeMarkdownLineDiff(serverBody, body), [serverBody, body])
  if (!conflict) return null

  const { serverPage } = conflict
  const saved = serverPage.frontmatter
  const fields = [
    { name: '제목', before: saved.title, after: title },
    { name: '요약', before: saved.summary, after: summary },
    { name: '태그', before: saved.tags.join(', '), after: tags.join(', ') },
  ].filter(field => field.before !== field.after)

  return html`
    <section className="kn-section kn-conflict-box" aria-label="서버 문서와 내 초안 비교">
      <div className="kn-section-head">
        <strong className="kn-conflict-title" role="alert">다른 수정본이 먼저 저장됐습니다.</strong>
        <span className="mono kn-sub-id">서버 버전 ${saved.revision} · ${serverPage.sha256.slice(0, 10)}…</span>
      </div>
      <div className="kn-body-sm">내 수정본을 저장하면 아래 초안으로 서버 문서를 바꿉니다. 남길 내용은 직접 합쳐 주세요.</div>
      <details className="kn-body-sm"><summary>서버 응답</summary>${conflict.message}</details>
      ${draft.base.kind === 'new' && html`
        <div className="kn-body-sm">다시 저장하면 기존 문서의 출처 유형을 유지합니다.</div>
      `}
      ${fields.length > 0 && html`
        <div className="kn-grid-auto">
          ${fields.map(({ name, before, after }) => html`
            <div className="kn-field" key=${name}>
              <strong className="kn-field-label">${name}</strong>
              <del className="kn-diff-removed">${before === null ? '정보 없음' : before || '없음'}</del>
              <ins className="kn-diff-added">${after || '없음'}</ins>
            </div>
          `)}
        </div>
      `}
      ${changes.length === 0
        ? html`<div className="kn-sub-id">서버 문서와 초안의 본문이 같습니다.</div>`
        : html`
          <div className="kn-sub-id">− 서버 본문　+ 내 초안</div>
          <pre className="kn-diff-box">${changes.map((chunk, idx) => html`
            <span
              key=${idx}
              className=${chunk.kind === 'added' ? 'kn-diff-added' : chunk.kind === 'removed' ? 'kn-diff-removed' : 'kn-diff-equal'}
            >${chunk.kind === 'added' ? '+ ' : chunk.kind === 'removed' ? '- ' : '  '}${chunk.text}</span>
          `)}</pre>
        `}
      <div className="kn-actions">
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${openPage.open}>
          ${openPage.label}
        </button>
        <button type="button" className="kn-btn-warn" disabled=${busy} onClick=${() => onRetry(conflict)}>
          버전 ${saved.revision}에 내 수정본 저장
        </button>
      </div>
    </section>
  `
}
