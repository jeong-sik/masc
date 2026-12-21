import { html } from '../../lib/html'
import { receiptStatus, type Channel } from './external-activity'
import type { UploadReport } from './connector-upload-report'

export function UploadDetails({ report, service }: { report: UploadReport; service: Channel }) {
  const { counts, groups, total } = report
  const referencesLabel = service === 'slack' ? '파일 ID' : '메시지 ID'
  return html`<details className="ct-uploads">
    <summary>
      첨부 ${total}개 중 ${counts.confirmed}개 확인
      ${counts.unconfirmed > 0 && html`<span className="ct-outcome" data-state="unsettled">
        미확인 ${counts.unconfirmed}개</span>`}
      ${counts.not_sent > 0 && html`<span className="ct-outcome" data-state="failed">
        미발신 ${counts.not_sent}개</span>`}
    </summary>
    <ol aria-label="첨부 묶음별 전송 기록">
      ${groups.map((group, index) => html`<li key=${index}>
        <div>
          <span>${group.required ? '필수' : '보충'} 파일 ${group.count}개</span>
          <span className="ct-outcome" data-state=${group.state === 'confirmed'
            ? 'succeeded' : group.state === 'unconfirmed' ? 'unsettled' : 'failed'}>${receiptStatus[group.state]}</span>
        </div>
        ${group.state === 'confirmed' && group.remoteIds && html`<div className="ct-upload-ids">
          <span>${referencesLabel}</span>
          ${group.remoteIds.map(id => html`<code key=${id}>${id}</code>`)}
        </div>`}
      </li>`)}
    </ol>
  </details>`
}
