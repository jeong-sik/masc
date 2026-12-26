// The Skills the catalog left out, each with why.
import { html } from '../../lib/html'

/** `Query.skills` rejections, as the Skills screen reads them. */
export interface SkillRejectionRow {
  readonly sourceId: string
  /** null when the folder's name cannot name a Skill. */
  readonly packageId: string | null | undefined
  readonly kind:
    | 'DOCUMENT_REJECTED'
    | 'DOCUMENT_UNREADABLE'
    | 'EXACT_IDENTITY_DUPLICATE'
    | 'INVALID_PACKAGE_ID'
    | '%future added value'
  /** The server's sentences on a document it read and refused. */
  readonly diagnostics: readonly string[]
}

export function skillRejectionReason({ kind, diagnostics }: SkillRejectionRow): string {
  switch (kind) {
    case 'DOCUMENT_REJECTED':
      return diagnostics.join(' · ')
    case 'DOCUMENT_UNREADABLE':
      return 'SKILL.md 파일을 읽지 못했습니다.'
    case 'EXACT_IDENTITY_DUPLICATE':
      return '같은 소스에 같은 스킬이 이미 있습니다.'
    case 'INVALID_PACKAGE_ID':
      return '폴더 이름이 스킬 이름 규칙에 맞지 않습니다.'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return '알 수 없는 이유입니다. 페이지를 새로고침하세요.'
    }
  }
}

export function SkillRejections({ rows }: { readonly rows: readonly SkillRejectionRow[] }) {
  if (rows.length === 0) return null
  return html`
    <div className="ap-error sev-warn" role="note" data-testid="tools-skills-rejected">
      <div>목록에서 빠진 스킬 ${rows.length}개</div>
      <ul style=${{ margin: 0, paddingLeft: 'var(--sp-4)', overflowWrap: 'anywhere' }}>
        ${rows.map((row, index) => html`
          <li key=${`${row.sourceId}:${row.packageId ?? ''}:${index}`}>
            <span className="mono">${row.packageId ?? row.sourceId}</span> · ${skillRejectionReason(row)}
          </li>
        `)}
      </ul>
    </div>
  `
}
