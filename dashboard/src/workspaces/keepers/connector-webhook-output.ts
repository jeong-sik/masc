import { html } from '../../lib/html'
import { asRecord, asString } from '../../lib/json-coerce'
import { meta, type ConnectorItem, type ConnectorResult, type Row } from './connector-model'
import { ConnectorOutput } from './connector-result-cards'
import { slackMessage } from './connector-workspace'
import type { WebhookReceiptEvidence } from './external-activity'

const MAX_PREVIEW_CHARS = 32_768

export function formatPayloadPreview(payload: unknown): { readonly preview: string; readonly full: string } {
  let full: string
  try {
    full = JSON.stringify(payload, null, 2) ?? String(payload)
  } catch {
    full = String(payload)
  }
  const preview = full.length > MAX_PREVIEW_CHARS
    ? `${full.slice(0, MAX_PREVIEW_CHARS)}\n… (표시 길이 제한으로 생략됨 — 전체 내용은 복사 버튼을 이용하세요)`
    : full
  return { preview, full }
}

type Delivery = Pick<WebhookReceiptEvidence, 'protocol' | 'payload'>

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
export function webhookResult({ protocol, payload }: Delivery): ConnectorResult | null {
  const data = asRecord(payload)
  return protocol === 'slack_v1' && data ? slackReceipt(data) : null
}

export function WebhookOutput({ evidence, preview, className }: {
  readonly evidence: Delivery
  readonly preview: string
  readonly className: string
}) {
  const result = webhookResult(evidence)
  const original = html`<pre className=${className}><code>${preview}</code></pre>`
  return result ? html`<${ConnectorOutput} result=${result} originalLabel="수신 JSON">${original}<//>` : original
}
