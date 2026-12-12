import { useCallback, useEffect, useState } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import { sanitizeConnectorLabel } from './keepers-api'

export const providers = {
  slack: 'Slack', discord: 'Discord', telegram: 'Telegram', imessage: 'iMessage', webhook: 'Webhook',
} as const

export const providerAliases = {
  slack: '슬랙', discord: '디스코드', telegram: '텔레그램', imessage: '아이메시지', webhook: '웹훅',
} satisfies Record<keyof typeof providers, string>

type Channel = Exclude<keyof typeof providers, 'webhook'>
type Inbound = { readonly kind: 'message' | 'ambient' | 'webhook_in'; readonly state: 'received' }
type Outbound = { readonly kind: 'post' | 'reply' | 'webhook_out'; readonly state: 'confirmed' | 'not_sent' | 'unconfirmed' }

interface Common {
  readonly id: string
  readonly ts: number
  readonly label: string | null
}

export type Receipt = Common & (
  | { readonly service: 'webhook'; readonly installation: string; readonly keeper: string | null
      readonly http: number | null }
    & ((Inbound & { kind: 'webhook_in' }) | (Outbound & { kind: 'webhook_out' }))
  | { readonly service: Channel; readonly keeper: string; readonly http: null }
    & ((Inbound & { kind: 'message' | 'ambient' }) | (Outbound & { kind: 'post' | 'reply' }))
)

function invalid(): never { throw new Error('수발신 기록의 형식을 확인할 수 없습니다.') }

function id(value: unknown): string {
  return typeof value === 'string' && /^[0-9a-f]{64}$/.test(value) ? value : invalid()
}

function label(value: unknown): string | null {
  if (typeof value !== 'string') return invalid()
  return sanitizeConnectorLabel(value)
}

function decodeReceipt(value: unknown): Receipt {
  if (!isRecord(value)) return invalid()
  const { ts, service, kind, keeper, state, installation, http_status: http } = value
  if (typeof ts !== 'number' || ts <= 0 || !Number.isFinite(new Date(ts * 1000).getTime())) return invalid()
  if (keeper !== null && (typeof keeper !== 'string' || !keeper.trim())) return invalid()
  const base = { id: id(value.id), ts, label: value.label === null ? null : label(value.label) }
  if (service === 'webhook') {
    if (!base.label) return invalid()
    const port = { ...base, service, keeper, installation: label(installation) ?? invalid() } as const
    if (kind === 'webhook_in' && state === 'received' && http === null) return { ...port, kind, state, http }
    if (kind !== 'webhook_out') return invalid()
    if (http !== null && (typeof http !== 'number' || !Number.isInteger(http) || http < 100 || http > 599)) return invalid()
    const ok = http !== null && http >= 200 && http < 300
    if ((state === 'confirmed' && ok) || (state === 'unconfirmed' && !ok) || (state === 'not_sent' && http === null)) {
      return { ...port, kind, state, http }
    }
    return invalid()
  }
  if (service !== 'slack' && service !== 'discord' && service !== 'telegram' && service !== 'imessage') return invalid()
  if (keeper === null || installation !== null || http !== null) return invalid()
  if ((kind === 'message' || kind === 'ambient') && state === 'received') return { ...base, keeper, service, kind, state, http }
  if ((kind === 'post' || kind === 'reply') && (state === 'confirmed' || state === 'not_sent' || state === 'unconfirmed')) {
    return { ...base, keeper, service, kind, state, http }
  }
  return invalid()
}

interface Page {
  readonly entries: readonly Receipt[]
  readonly next: string | null
}

export function decodeActivity(raw: unknown): Page {
  if (!isRecord(raw) || raw.schema !== 'masc.external_activity.v1' || !Array.isArray(raw.entries)
    || raw.entries.length > 100) return invalid()
  const entries = raw.entries.map(decodeReceipt)
  const next = raw.next === null ? null : id(raw.next)
  if (next !== null && next !== entries.at(-1)?.id) return invalid()
  if (new Set(entries.map(row => row.id)).size !== entries.length
    || entries.some((row, i) => i > 0 && row.ts > entries[i - 1]!.ts)) return invalid()
  return { entries, next }
}

interface Request {
  readonly before: string | null
}
interface History extends Page {
  readonly pending: Request | null
  readonly failed: Request | null
}

const first: Request = { before: null }
const empty: History = { entries: [], next: null, pending: first, failed: null }

// Mounted under the account, observer and roster ownership key. The external
// reader is independent of all per-Keeper tool queues and result pages.
export function useExternalActivity() {
  const [history, setHistory] = useState<History>(empty)
  const pending = history.pending
  useEffect(() => {
    if (!pending) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const current = () => !controller.signal.aborted && currentSessionEpoch() === epoch
    const path = '/api/v1/external-activity' + (pending.before ? '?before=' + encodeURIComponent(pending.before) : '')
    const failed = () => {
      if (current()) setHistory(old => old.pending !== pending ? old : { ...old, pending: null, failed: pending })
    }
    void apiGet(path, { signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode: decodeActivity })
      .then(result => {
        if (!current()) return
        if (!result.ok) return failed()
        setHistory(old => {
          if (old.pending !== pending) return old
          const page = result.value
          if (pending.before === null) return { ...page, pending: null, failed: null }
          const seen = new Set(old.entries.map(e => e.id))
          const last = old.entries.at(-1)
          if (!last || page.entries.some(entry => entry.ts > last.ts || seen.has(entry.id))) {
            return { ...old, pending: null, failed: pending }
          }
          return { entries: [...old.entries, ...page.entries], next: page.next, pending: null, failed: null }
        })
      }, failed)
    return () => controller.abort()
  }, [pending])

  const refresh = useCallback(() => setHistory({ ...empty, pending: { before: null } }), [])
  const requestMore = useCallback(() => setHistory(old => {
    if (old.pending || (!old.failed && !old.next)) return old
    return { ...old, pending: old.failed ?? { before: old.next }, failed: null }
  }), [])
  return { ...history, requestMore, refresh }
}
