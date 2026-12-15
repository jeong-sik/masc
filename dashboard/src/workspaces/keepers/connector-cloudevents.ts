import { formatDisplayJson } from '../../lib/display-json'
import { asRecord, asString } from '../../lib/json-coerce'
import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'
import { recordedChanges } from './connector-changes'
import { isSheetCell, markdownBody, meta, type ConnectorItem, type ConnectorResult, type Row } from './connector-model'
import type { WebhookDelivery } from './external-activity'

type Content = Partial<Pick<ConnectorItem, 'properties' | 'preview' | 'bodyFormat' | 'bodyText' | 'changes' | 'excerpt'>>

function content(event: Row, mime: string): Content {
  if ('data_base64' in event) {
    const raw = event.data_base64
    if (typeof raw !== 'string' || raw.length % 4 || /[^A-Za-z0-9+/=]/.test(raw)) return {}
    const bytes = raw.length / 4 * 3 - (raw.endsWith('==') ? 2 : raw.endsWith('=') ? 1 : 0)
    return { excerpt: `바이너리 · ${bytes.toLocaleString()} B` }
  }
  if (!Object.hasOwn(event, 'data')) return {}
  const data = event.data
  if (typeof data === 'string' && data.length <= 32_768) {
    if (mime === 'text/markdown' && markdownBody(data)) return { bodyFormat: 'markdown', bodyText: data }
    if (mime === 'text/x-diff' || mime === 'text/x-patch' || mime === 'text/diff') {
      const changes = recordedChanges({ diff: data })
      if (changes) return { changes }
    }
  }
  // A small, flat object makes a useful property list. Never treat arbitrary
  // schema, subject, extension or data URLs as navigation or media sources.
  const obj = asRecord(data)
  if (obj) {
    const fields = Object.entries(obj).filter(([key]) => !isSecretJsonKey(key) && !isSecretJsonValue(key))
    if (fields.length && fields.length <= 16 && fields.every(([key, v]) =>
      key.trim() && key.length <= 128 && (isSheetCell(v) || typeof v === 'bigint') && String(v).length <= 256)) {
      return { properties: fields.map(([name, value]) => ({
        name, values: [{ text: value === '' ? '""' : String(value) }],
      })) }
    }
  }
  const source = typeof data === 'string' ? data : formatDisplayJson(data)
  return source && source.length <= 8_192
    ? { preview: { kind: 'code', source } }
    : { excerpt: '데이터는 수신 JSON에서 확인하세요.' }
}

export function cloudEventResult(data: Row, delivery?: WebhookDelivery): ConnectorResult | null {
  const type = asString(data.type)
  const source = asString(data.source)
  const event = asString(data.id)
  if (data.specversion !== '1.0' || !type || !source || !event || ('data' in data && 'data_base64' in data)) return null
  const context = delivery?.cloudEvent
  const encoding = asString(data.datacontenttype)
  const mime = encoding?.split(';', 1)[0]?.trim().toLowerCase() ?? ''
  return {
    service: 'cloudevents', kind: 'list',
    operation: context ? (context.mode === 'binary' ? '바이너리 모드' : 'JSON 모드') : '이벤트',
    items: [{
      kind: 'event', href: null, title: asString(data.subject) ?? type,
      timestamp: context?.occurredAt != null ? new Date(context.occurredAt * 1000).toISOString() : undefined,
      metadata: meta({ type: asString(data.subject) ? type : undefined, source, event, mediaType: encoding }),
      ...content(data, mime),
    }],
  }
}
