import '../styles/features/fast-approval-strip.css'
import { html } from '../lib/html'
import { hitlSourceStatus, recheckToolApprovals } from './shell-state'

/** Only a fresh list can tell whether the server still needs this decision. */
export function ApprovalRecheck() {
  if (hitlSourceStatus.value.approvals.kind !== 'failed') {
    return html`<span role="status">승인 요청을 다시 확인하는 중입니다.</span>`
  }
  return html`
    <button type="button" className="btn-ghost ap-fast-btn" onClick=${() => void recheckToolApprovals()}>
      승인 목록 다시 읽기
    </button>
  `
}
