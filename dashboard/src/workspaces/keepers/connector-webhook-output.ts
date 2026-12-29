import { redactJsonValue } from '../../components/primitives/structured-payload'
import { useMemo } from 'react'
import { Copy } from 'lucide-react'
import { useCopyFeedback } from '../../components/common/use-copy-feedback'
import { isCloudEventProtocol, WEBHOOK_PROTOCOL_INFO, type WebhookProtocol } from '../runtime/webhook-protocols'
import { cloudEventResult } from './connector-cloudevents'
import { githubWebhookResult } from './connector-github-webhook'
import { DeliveryHistory } from './connector-webhook-delivery'
import { formatDisplayJson } from '../../lib/display-json'
import { html } from '../../lib/html'
import { asRecord, asString } from '../../lib/json-coerce'
import { meta, type ConnectorItem, type ConnectorResult, type Row } from './connector-model'
import { ConnectorOutput } from './connector-result-cards'
import { slackMessage } from './connector-workspace'
import type { WebhookReceiptEvidence, WebhookReceiptSource } from './external-activity'

const MAX_PREVIEW_CHARS = 32_768

// Cards, JSON and the clipboard must all use the same masked values.
// A callback address or a signed CloudEvents source can itself grant access.
function maskCallbacks(value: unknown) {
  if (Array.isArray(value)) {
    value.forEach(maskCallbacks)
    return
  }
  const obj = asRecord(value)
  if (!obj) return
  if (obj.specversion === '1.0') {
    for (const key of ['source', 'dataschema', 'subject', 'id', 'type']) {
      const attr = obj[key]
      if (typeof attr === 'string' && /[?#]|\/\/[^/]*@/.test(attr)) obj[key] = '[REDACTED]'
    }
  }
  for (const [key, child] of Object.entries(obj)) {
    if (/^(?:response_?urls?|trigger_?id)$/i.test(key)) obj[key] = '[REDACTED]'
    else maskCallbacks(child)
  }
}

function maskedPayload(payload: unknown): unknown {
  try {
    const safe = redactJsonValue(payload)
    maskCallbacks(safe)
    return safe
  } catch { return '[REDACTED]' }
}

export function formatPayloadPreview(payload: unknown) {
  const value = maskedPayload(payload)
  let full: string
  try {
    full = formatDisplayJson(value) ?? String(value)
  } catch {
    full = '[REDACTED]'
  }
  const preview = full.length > MAX_PREVIEW_CHARS
    ? `${full.slice(0, MAX_PREVIEW_CHARS)}\n… (표시 길이 제한으로 생략됨 — 전체 내용은 복사 버튼을 이용하세요)`
    : full
  return { preview, full, value }
}

type Delivery = Pick<WebhookReceiptEvidence, 'protocol' | 'payload' | 'delivery' | 'attempts' | 'githubEvent'>

function identity(name: unknown, id: unknown) {
  const label = asString(name)
  const key = asString(id)
  return label && key && label !== key ? `${label} · ${key}` : label ?? key
}

function actionValues(action: Row) {
  const values: string[] = []
  let cleared = false
  const append = (value: unknown) => {
    const text = asString(value) ?? asString(asRecord(value)?.value)
    if (text) values.push(text)
  }
  for (const key of ['value', 'selected_option', 'selected_channel', 'selected_conversation',
    'selected_user', 'selected_date', 'selected_time']) {
    if (key !== 'value' && action[key] === null) cleared = true
    append(action[key])
  }
  for (const key of ['selected_options', 'selected_users', 'selected_channels', 'selected_conversations']) {
    const multi = action[key]
    if (multi === null || (Array.isArray(multi) && !multi.length)) cleared = true
    if (Array.isArray(multi)) multi.forEach(append)
  }
  return values.length ? values.join(' · ') : cleared ? '선택 해제' : undefined
}

function slackReceipt(data: Row): ConnectorResult | null {
  const team = asRecord(data.team)
  const workspace = identity(data.team_domain ?? team?.domain, data.team_id ?? team?.id)
  if (data.type === 'event_callback') {
    const event = asRecord(data.event)
    const item = event && slackMessage(event, data)
    if (!item) return null
    return {
      service: 'slack', operation: asString(event.type) ?? '이벤트', kind: 'list',
      items: [{ ...item, metadata: meta({ ...item.metadata, space: workspace }) }],
    }
  }

  // Only use explicit team and channel fields. The actor of a shared
  // channel action can belong to an entirely different workspace.
  const user = asRecord(data.user)
  const channel = asRecord(data.channel)
  const actor = identity(data.user_name ?? user?.name, data.user_id ?? user?.id)
  const room = identity(data.channel_name ?? channel?.name,
    data.channel_id ?? channel?.id ?? asRecord(data.container)?.channel_id)
  const item = (title: string, excerpt?: string, block?: string): ConnectorItem => ({
    title, kind: 'event', href: null, excerpt,
    metadata: meta({ space: workspace, channel: room, actor, source: block }),
  })
  const result = (operation: string, items: ConnectorItem[]): ConnectorResult =>
    ({ service: 'slack', operation, kind: 'list', items })

  switch (data.type) {
    case 'slash_command': {
      const command = asString(data.command)
      return command?.startsWith('/') ? result('슬래시 명령', [item(command, asString(data.text))]) : null
    }
    case 'shortcut':
    case 'message_action': {
      const name = asString(data.callback_id)
      return name ? result('바로가기', [item(name)]) : null
    }
    case 'block_actions':
    case 'interactive_message': {
      if (!Array.isArray(data.actions) || !data.actions.length) return null
      const items: ConnectorItem[] = []
      for (const raw of data.actions) {
        const action = asRecord(raw)
        const name = asString(data.type === 'block_actions' ? action?.action_id : action?.name)
        if (!action || !name) return null
        items.push(item(name, actionValues(action), asString(action.block_id)))
      }
      return result('상호작용', items)
    }
    default: return null
  }
}

// The resolved binding is authoritative. A body that looks like Slack
// received on another protocol cannot nominate a service or workspace.
export function webhookResult(evidence: Delivery): ConnectorResult | null {
  return presentation(evidence, maskedPayload(evidence.payload))
}

function presentation({ protocol, delivery, githubEvent }: Delivery, value: unknown) {
  const data = asRecord(value)
  if (!data) return null
  if (isCloudEventProtocol(protocol)) return cloudEventResult(data, delivery)
  if (protocol === 'github_v1') return githubEvent ? githubWebhookResult(githubEvent, data) : null
  return protocol === 'slack_v1' ? slackReceipt(data) : null
}

function deliveryName(source: WebhookReceiptSource) {
  switch (source.kind) {
    case 'sender': return redactJsonValue(source.deliveryId)
    case 'unnamed': return '없음 (보낸 쪽이 주지 않음)'
    case 'test_signal': return '없음 (테스트 신호)'
  }
}

function ReceiptHeader({ evidence, full }: { readonly evidence: WebhookReceiptEvidence; readonly full: string }) {
  const { feedback, copy } = useCopyFeedback({ recordFailure: true })
  const message = feedback === null ? '' : feedback.ok ? '복사됨' : '복사 실패 · 직접 선택해 주세요'
  const { protocol, outputId, source, bodySha256 } = evidence
  const name = Object.hasOwn(WEBHOOK_PROTOCOL_INFO, protocol)
    ? WEBHOOK_PROTOCOL_INFO[protocol as WebhookProtocol].shortLabel : protocol
  return html`<div className="wh-receipt-head">
    <details>
      <summary>${name} · 수신 정보</summary>
      <dl>
        <div><dt>프로토콜</dt><dd>${protocol}</dd></div>
        <div><dt>출력 포트</dt><dd>out.${outputId}</dd></div>
        <div><dt>전달 ID</dt><dd>${deliveryName(source)}</dd></div>
        <div><dt>본문 SHA-256</dt><dd>${bodySha256}</dd></div>
      </dl>
    </details>
    <button type="button" onClick=${(e: { currentTarget: HTMLButtonElement }) => {
      void copy('default', full, e.currentTarget.closest('dialog') ?? undefined)
    }}>
      <${Copy} size=${13} aria-hidden="true" /> <span aria-live="polite">${message || 'JSON 복사'}</span>
    </button>
  </div>`
}

export function WebhookOutput({ evidence, className }: {
  readonly evidence: WebhookReceiptEvidence
  readonly className: string
}) {
  const { preview, full, value } = useMemo(() => formatPayloadPreview(evidence.payload), [evidence.payload])
  const result = useMemo(() => presentation(evidence, value), [evidence, value])
  const original = html`<pre className=${className} tabIndex=${0} aria-label="수신 JSON"><code>${preview}</code></pre>`
  return html`
    <${ReceiptHeader} key=${evidence.eventId} evidence=${evidence} full=${full} />
    <${DeliveryHistory} evidence=${evidence} />
    ${result ? html`<${ConnectorOutput} result=${result} originalLabel="수신 JSON">${original}<//>` : original}
  `
}
