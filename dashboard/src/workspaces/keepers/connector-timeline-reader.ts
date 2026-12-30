import { useId, type ReactNode, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { ChevronDown, ChevronRight, ChevronUp, MessageCircleQuestion, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { html } from '../../lib/html'
import { receiptDelivery } from './external-activity'
import { eventStatus, ServiceMark } from './connector-timeline-event'
import { rowKeeper } from './connector-timeline-model'
import { useTimelineDock } from './connector-timeline-questions'
import { TimelineStamp, type TimelineSelection } from './connector-timeline-selection'
import { leadingRow, streamItemId, type StreamItem } from './connector-timeline-turns'
import './connector-timeline-reader.css'

function members(item: StreamItem) {
  return item.kind === 'row' ? [item.row] as const : item.rows
}

// Summarize only data that the timeline already owns. In particular a tool's
// log preview is neither its stored result nor proof that the call succeeded.
function description(item: StreamItem): { title: string; detail?: string; status?: string; issue?: boolean } {
  const row = leadingRow(item)
  switch (item.kind) {
    case 'turn': {
      const failures = item.rows.filter(r => r.outcome === 'failed').length
      return {
        title: '턴 #' + item.turn + ' · 보이는 호출 ' + item.rows.length + '건',
        detail: Array.from(new Set(item.rows.map(r => r.connection.providerLabel + ' ' + r.operation))).join(' · '),
        status: failures ? '실패 ' + failures + '건' : undefined,
        issue: failures > 0,
      }
    }
    case 'approvals':
      return { title: '자동 승인 ' + item.rows.length + '건', detail: item.rows[0].operationLabel ?? row.operation }
    case 'webhooks': {
      const first = item.rows[0].receipt
      return { title: '웹훅 수신 ' + item.rows.length + '건',
        detail: [first.installation, first.label, first.delivery?.githubEvent ?? first.delivery?.cloudEvent?.type].filter(Boolean).join(' · '),
        status: first.kept ? '넘기지 않음' : undefined }
    }
    case 'chat': {
      const { receipt } = item.rows[0]
      const message = receipt.message
      const issues = item.rows.filter(r => r.outcome !== 'succeeded' || receiptDelivery(r.receipt).hasFileIssues)
      const group = (item.scope === 'thread' ? '스레드 ' : '대화 ') + item.rows.length + '건'
      return { title: [receipt.label, group].filter(Boolean).join(' · '),
        detail: message?.status === 'shown' ? message.text : undefined,
        status: issues.length ? '확인 필요 ' + issues.length + '건' : undefined, issue: issues.length > 0 }
    }
    case 'row': {
      if (row.flow === 'in' || row.flow === 'out') {
        const { receipt } = row
        const message = receipt.service !== 'webhook' ? receipt.message : undefined
        return { title: [receipt.label, row.operation].filter(Boolean).join(' · '),
          detail: receipt.service === 'webhook' ? receipt.installation
            : message?.status === 'shown' ? message.text
            : message?.status === 'withheld' ? '미리보기 없음'
            : message?.status === 'missing' ? '원본 기록 없음'
            : receipt.kind === 'message' && receipt.reservedBotTs ? '추가 멘션 생략' : '본문 연결 미확인',
          status: receiptDelivery(receipt).headline, issue: row.outcome !== 'succeeded' }
      }
      return { title: row.operation, detail: row.flow === 'patch' ? row.from + ' → ' + row.to
        : row.flow === 'decision' ? row.operationLabel : undefined,
        status: eventStatus(row), issue: row.outcome === 'failed' || row.outcome === 'rejected' }
    }
  }
}

export function OutputLine({ item, current, onOpen, names }: {
  item: StreamItem; current: boolean; onOpen: () => void; names?: ReadonlyMap<string, string>
}) {
  const row = leadingRow(item)
  const { providerId, providerLabel } = row.connection
  const desc = description(item)
  const id = rowKeeper(row)
  const keeper = id && (names?.get(id) ?? id)
  return html`<div className="ct-output-line">
    <${TimelineStamp} rows=${members(item)} />
    <button type="button" aria-current=${current ? 'true' : undefined} onClick=${onOpen}>
      <span className="ct-output-title">
        <${ServiceMark} id=${providerId} label=${providerLabel} />
        <strong><bdi>${item.kind === 'turn' ? keeper : providerLabel}</bdi></strong>
        <bdi>${desc.title}</bdi>
        ${desc.status && html`<small data-issue=${desc.issue}>${desc.status}</small>`}
        <${ChevronRight} size=${14} aria-hidden="true" />
      </span>
      <span className="ct-output-summary">
        ${keeper && item.kind !== 'turn' && html`<bdi>${keeper}</bdi>`}
        ${desc.detail && html`<bdi dir="auto">${desc.detail}</bdi>`}
      </span>
    </button>
  </div>`
}

export function OutputPanel({ view, item, previous, next, close, selection, children }: {
  view: RefObject<HTMLElement | null>; item: StreamItem; previous?: () => void; next?: () => void
  close: () => void; selection: TimelineSelection; children: ReactNode
}) {
  const title = useId()
  const height = useTimelineDock(view, true)
  const modal = height === null
  const keeper = rowKeeper(leadingRow(item))
  const count = selection.picked.size
  const canAsk = count ? !!selection.keeper : keeper && selection.permits(keeper)
  const ask = () => {
    if (!count && keeper) selection.change(keeper, members(item), true)
    selection.setOpen(true)
  }
  const panel = html`<${DialogOverlay} modal=${modal} labelledBy=${title} onClose=${close}
    overlayClass=${modal ? 'ct-output-overlay' : 'ct-output-side'} panelClass="ct-output-dialog">
    <div className="ct-output-shell" style=${height === null ? undefined : { height }}>
      <header>
        <h2 id=${title}>기록 상세</h2>
        <button type="button" disabled=${!previous} onClick=${previous} aria-label="이전 기록"><${ChevronUp} size=${17} aria-hidden="true" /></button>
        <button type="button" disabled=${!next} onClick=${next} aria-label="다음 기록"><${ChevronDown} size=${17} aria-hidden="true" /></button>
        <button type="button" onClick=${close} aria-label="기록 상세 닫기"><${X} size=${17} aria-hidden="true" /></button>
      </header>
      <div className="ct-view ct-output-body" key=${streamItemId(item)}>
        <div className="ct-list">${children}</div>
      </div>
      ${canAsk && html`<footer>
        ${count > 0 && html`<span><bdi>${selection.label}</bdi> · ${count}건 선택</span>`}
        <button type="button" className="btn-primary" onClick=${ask}>
          <${MessageCircleQuestion} size=${16} aria-hidden="true" />${count ? '선택한 기록으로 묻기' : '이 기록으로 묻기'}
        </button>
      </footer>`}
    </div>
  <//>`
  return modal ? createPortal(panel, document.body) : panel
}
