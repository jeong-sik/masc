import { html } from '../../lib/html'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import type { TaskItem, VerificationLines, VerificationRequestItem } from './types'

function lineList(lines: readonly string[], markdown = false) {
  return html`
    <ul>${lines.map((line, i) => {
      const text = line.trim().length ? line : '빈 항목'
      return html`<li key=${i}>${markdown ? html`<${MarkdownContent} text=${text} />` : text}</li>`
    })}</ul>
  `
}

function submissionLines(field: VerificationLines, empty: string, markdown = false) {
  switch (field.kind) {
    case 'unreported': return '미보고'
    case 'unavailable': return html`<span className="wk-notice--warn">${field.reason ?? '확인 불가'}</span>`
    case 'reported': return field.lines.length === 0 ? empty : lineList(field.lines, markdown)
  }
}

export function TaskCriteria({ criteria }: Pick<TaskItem, 'criteria'>) {
  if (criteria === null) return null
  if (criteria.kind === 'unreadable') {
    return html`<div className="wk-notice wk-notice--warn" role="note">이 Task의 완료 조건과 필요한 증거를 읽을 수 없습니다.</div>`
  }
  if (criteria.completion.length === 0 && criteria.evidence.length === 0) return null
  return html`
    <section className="wk-section" aria-label="등록할 때 정한 기준">
      <dl className="wk-verification-submission">
        ${criteria.completion.length > 0 && html`
          <div><dt>완료 조건</dt><dd>${lineList(criteria.completion)}</dd></div>
        `}
        ${criteria.evidence.length > 0 && html`
          <div><dt>필요한 증거</dt><dd>${lineList(criteria.evidence)}</dd></div>
        `}
      </dl>
    </section>
  `
}

/** The submission the reviewer received, independently of its verdict. */
export function VerificationSubmission({ request }: { request: VerificationRequestItem }) {
  return html`
    <dl className="wk-verification-submission">
      <div><dt>완료 조건</dt><dd>${submissionLines(request.completionContract, '등록된 조건 없음')}</dd></div>
      <div><dt>필수 산출물</dt><dd>${submissionLines(request.requiredArtifacts, '필수 산출물 없음')}</dd></div>
      <div><dt>제출 근거</dt><dd>${submissionLines(request.submittedEvidence, '제출된 근거 없음', true)}</dd></div>
    </dl>
    ${request.evidenceProjectionError && html`
      <div className="wk-notice wk-notice--warn" role="status">검증 자료 일부를 표시할 수 없습니다. ${request.evidenceProjectionError}</div>
    `}
  `
}
