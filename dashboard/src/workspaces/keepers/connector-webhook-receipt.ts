import { useCallback, useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchWebhookReceipt, type Receipt, type WebhookDelivery, type WebhookReceiptEvidence } from './external-activity'
import { DeliverySummary } from './connector-webhook-delivery'
import { WebhookOutput } from './connector-webhook-output'

type Inbound = Extract<Receipt, { kind: 'webhook_in' }>
type Surface = 'timeline' | 'logs'

interface Props {
  readonly receipt: Inbound
  readonly surface: Surface
  readonly expanded: boolean
  readonly byOccurrence?: boolean
}

// This component is keyed by the receipt ID in both lists. Only its summary
// survives collapse. Unmount the body and cancel the read as soon as it closes.
export function WebhookReceiptRow({ receipt, surface, expanded, byOccurrence }: Props) {
  const [latest, setLatest] = useState<WebhookDelivery>()
  const remember = useCallback((next: WebhookDelivery) => setLatest(old => old && old.count > next.count ? old : next), [])
  const listed = receipt.delivery
  const delivery = latest && (!listed || latest.count > listed.count) ? latest : listed
  return html`
    ${delivery && html`<${DeliverySummary} delivery=${delivery} byOccurrence=${byOccurrence} showSource=${surface === 'logs'} />`}
    ${expanded && receipt.receiptId && html`<${ReceiptBody} receipt=${receipt} surface=${surface} onDelivery=${remember}
      key=${listed?.count} minimum=${delivery?.count} />`}
  `
}

function ReceiptBody({ receipt, surface, onDelivery, minimum }: Pick<Props, 'receipt' | 'surface'> & {
  readonly onDelivery: (value: WebhookDelivery) => void
  readonly minimum?: number
}) {
  const [result, setResult] = useState<WebhookReceiptEvidence | string | null>(null)
  const { receiptId, installation, label, ts } = receipt
  useEffect(() => {
    if (!receiptId) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
    void fetchWebhookReceipt(receiptId, controller.signal).then(data => {
      if (!current() || !data) return
      if (data.installationId !== installation || data.bindingId !== label || (data.delivery && data.delivery.firstAt !== ts)) {
        setResult('선택한 연결과 수신 기록이 일치하지 않습니다.')
        return
      }
      if (data.delivery) onDelivery(data.delivery)
      setResult(data)
    }, err => {
      if (current()) setResult(err instanceof Error ? err.message : '수신 원문을 불러오지 못했습니다.')
    })
    return () => controller.abort()
  }, [receiptId, installation, label, ts, onDelivery])

  const logs = surface === 'logs'
  const box = logs ? 'pb-log-receipt-box' : 'ct-receipt-body'
  if (result === null) return html`<div className=${box} role="status">Webhook 수신 원문을 불러오는 중…</div>`
  if (typeof result === 'string' || (result.delivery && result.delivery.count < (minimum ?? 1))) {
    return html`<div className=${logs ? 'ap-error' : 'ct-receipt-body ct-receipt-error'} role="alert">
      ${typeof result === 'string' ? result : '최신 수신 이력을 확인할 수 없습니다. 다시 열어 주세요.'}
    </div>`
  }
  return html`<div className=${box} data-testid=${logs ? 'pb-log-receipt-body-' + receipt.id : undefined}>
    <${WebhookOutput} evidence=${result} className=${logs ? 'pb-receipt-pre' : 'ct-receipt-json'} />
  </div>`
}
