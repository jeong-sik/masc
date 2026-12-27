import { useCallback, useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchWebhookReceipt, WebhookGone, type Receipt, type WebhookDelivery, type WebhookReceiptEvidence } from './external-activity'
import { DeliverySummary } from './connector-webhook-delivery'
import { WebhookOutput } from './connector-webhook-output'

type Inbound = Extract<Receipt, { kind: 'webhook_in' }>
type Surface = 'timeline' | 'logs'

interface Props {
  readonly receipt: Inbound
  readonly remember: (key: string, delivery: WebhookDelivery) => void
  readonly surface: Surface
  readonly expanded: boolean
  readonly byOccurrence?: boolean
}

// The owner of each list remounts on account or reader changes. Remember
// summaries only within that list, keyed by the original receipt, never by
// the selected clock, a display label, or an externally supplied event ID.
function receiptKey(row: Inbound) {
  return JSON.stringify([currentSessionEpoch(), row.id, row.receiptId, row.installation, row.label, row.keeper, row.ts])
}

export function useDeliverySummaries() {
  const [updates, setUpdates] = useState<ReadonlyMap<string, WebhookDelivery>>(() => new Map())
  const remember = useCallback((key: string, next: WebhookDelivery) => setUpdates(old => {
    const prior = old.get(key)
    if (prior && prior.count >= next.count) return old
    return new Map(old).set(key, next)
  }), [])
  const latest = useCallback((row: Inbound) => {
    const found = updates.get(receiptKey(row))
    return found && (!row.delivery || found.count > row.delivery.count) ? { ...row, delivery: found } : row
  }, [updates])
  return { remember, latest }
}

export function WebhookReceiptRow({ receipt, surface, expanded, byOccurrence, remember }: Props) {
  const delivery = receipt.delivery
  const key = receiptKey(receipt)
  const onDelivery = useCallback((next: WebhookDelivery) => remember(key, next), [remember, key])
  return html`
    ${delivery && html`<${DeliverySummary} delivery=${delivery} byOccurrence=${byOccurrence} showSource=${surface === 'logs'} />`}
    ${expanded && receipt.receiptId && html`<${ReceiptBody} receipt=${receipt} surface=${surface} onDelivery=${onDelivery}
      minimum=${delivery?.count} />`}
  `
}

const HISTORY_UNAVAILABLE = '최신 수신 이력을 확인할 수 없습니다. 다시 열어 주세요.'

function ReceiptBody({ receipt, surface, onDelivery, minimum }: Pick<Props, 'receipt' | 'surface'> & {
  readonly onDelivery: (value: WebhookDelivery) => void
  readonly minimum?: number
}) {
  const [result, setResult] = useState<WebhookReceiptEvidence | Error | null>(null)
  const { receiptId, installation, label, ts } = receipt
  useEffect(() => {
    if (!receiptId) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
    void fetchWebhookReceipt(receiptId, controller.signal).then(data => {
      if (!current() || !data) return
      if (data.installationId !== installation || data.bindingId !== label) {
        setResult(new Error('선택한 연결과 수신 기록이 일치하지 않습니다.'))
        return
      }
      // The webhook of this row was removed, and the same one came again later.
      if (data.delivery && data.delivery.firstAt !== ts) {
        setResult(new WebhookGone())
        return
      }
      if (data.delivery) onDelivery(data.delivery)
      setResult(data)
    }, err => {
      if (current()) setResult(err instanceof Error ? err : new Error('수신 원문을 불러오지 못했습니다.'))
    })
    return () => controller.abort()
  }, [receiptId, installation, label, ts, onDelivery])

  const logs = surface === 'logs'
  const box = logs ? 'pb-log-receipt-box' : 'ct-receipt-body'
  if (result === null) return html`<div className=${box} role="status">웹훅 수신 원문을 불러오는 중…</div>`
  if (result instanceof WebhookGone) return html`<div className=${box} role="status">${result.message}</div>`
  if (result instanceof Error || (result.delivery && result.delivery.count < (minimum ?? 1))) {
    return html`<div className=${logs ? 'ap-error' : 'ct-receipt-body ct-receipt-error'} role="alert">
      ${result instanceof Error ? result.message : HISTORY_UNAVAILABLE}
    </div>`
  }
  return html`<div className=${box} data-testid=${logs ? 'pb-log-receipt-body-' + receipt.id : undefined}>
    ${!result.delivery && (minimum ?? 1) > 1 && html`<div role="alert">
      ${HISTORY_UNAVAILABLE}
    </div>`}
    <${WebhookOutput} evidence=${result} className=${logs ? 'pb-receipt-pre' : 'ct-receipt-json'} />
  </div>`
}
