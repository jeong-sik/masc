import { useMemo, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import type { PatchbayPendingDelivery } from './patchbay-model'

const labels = {
  READY: '전달 준비',
  RECEIVER_REFUSED: '수신 거절',
  AWAITING_RECEIPT: '접수 확인 중',
  OUTCOME_UNKNOWN: '결과 미확인',
} satisfies Record<PatchbayPendingDelivery['status'], string>

/** Workspace-wide delivery queue. The patch being edited may have changed since dispatch. */
export function PendingDeliveries({ rows }: { readonly rows: readonly PatchbayPendingDelivery[] }) {
  const [open, setOpen] = useState(false)
  const attention = useMemo(() => rows.reduce(
    (count, { status }) => status === 'RECEIVER_REFUSED' || status === 'OUTCOME_UNKNOWN' ? count + 1 : count,
    0,
  ), [rows])
  return html`
    <details
      className="pb-deliveries"
      onToggle=${(event: SyntheticEvent<HTMLDetailsElement>) => setOpen(event.currentTarget.open)}
    >
      <summary>
        전체 패치 전달 대기 <b className="tnum">${rows.length}건</b>
        ${attention > 0 && html`<span className="tnum"> · 확인 필요 ${attention}건</span>`}
      </summary>
      ${open && html`
        <ul>
          ${rows.map((row) => html`
            <li key=${row.deliveryId}>
              <strong data-status=${row.status}>${labels[row.status]}</strong>
              <div>
                <div className="mono">${row.patchId} / ${row.cableId} → ${row.target}</div>
                ${row.detail && html`<div>${row.detail}</div>`}
                <div className="pb-delivery-ids">전달 #${row.deliveryId} · 이벤트 <span className="mono">${row.eventId}</span></div>
              </div>
            </li>
          `)}
        </ul>
      `}
    </details>
  `
}
