import { html } from '../../lib/html'
import type { WebhookDelivery, WebhookReceiptEvidence } from './external-activity'
import './connector-webhook-delivery.css'

const localTime = new Intl.DateTimeFormat('ko-KR', {
  year: 'numeric', month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
})

function when(seconds: number) {
  const date = new Date(seconds * 1000)
  return html`<time dateTime=${date.toISOString()} title=${date.toISOString()}>${localTime.format(date)}</time>`
}

export function DeliverySummary({ delivery, byOccurrence, showSource }: {
  readonly delivery: WebhookDelivery
  readonly byOccurrence?: boolean
  readonly showSource?: boolean
}) {
  const { count, firstAt, lastAt, cloudEvent: event, githubEvent } = delivery
  if (!event && !githubEvent && count === 1) return null
  return html`<div className="wh-delivery">
    ${githubEvent && html`<strong><bdi>${githubEvent}</bdi></strong>`}
    ${event && html`<strong><bdi>${event.type ?? 'CloudEvents'}</bdi></strong>
      ${showSource && event.source && html`<bdi>${event.source}</bdi>`}
      ${event.occurredAt == null
        ? html`<span>발생 시각 미제공</span>`
        : byOccurrence ? html`<span>최초 수신 ${when(firstAt)}</span>`
          : html`<span>발생 ${when(event.occurredAt)}</span>`}`}
    ${count > 1 && html`<span className="wh-repeated">총 ${count.toLocaleString()}회 수신</span>
      <span>마지막 수신 ${when(lastAt)}</span>`}
  </div>`
}

export function DeliveryHistory({ evidence }: { readonly evidence: Pick<WebhookReceiptEvidence, 'delivery' | 'attempts'> }) {
  const { attempts, delivery } = evidence
  if (!attempts?.length || !delivery || delivery.count < 2) return null
  return html`<details className="wh-receipts">
    <summary>수신 이력 · ${attempts.length < delivery.count
      ? `전체 ${delivery.count.toLocaleString()}회 중 최근 ${attempts.length}회`
      : `총 ${delivery.count}회`}</summary>
    <ol reversed start=${delivery.count} tabIndex=${0} aria-label="수신 시각">
      ${attempts.map(a => html`<li key=${a.number} value=${a.number}>
        ${when(a.at)} <small>${a.number === 1 ? '최초 수신' : '재수신'}</small>
      </li>`)}
    </ol>
  </details>`
}
