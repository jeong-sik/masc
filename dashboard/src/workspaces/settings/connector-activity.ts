import { useEffect, useState } from 'react'
import { ArrowDownLeft, ArrowUpRight, ExternalLink, CircleAlert, Eye } from 'lucide-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { isEpochCurrent } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import {
  activityPath, decodeLatest, providers, receiptActions, receiptDelivery, type Receipt,
} from '../keepers/external-activity'

type Activity =
  | { readonly kind: 'loading' | 'error' }
  | { readonly kind: 'ready'; readonly entries: readonly Receipt[] }

// One scoped read for all services, independent of the timeline's saved
// filters, current page and delivery volume. Never persist private receipts.
export function useLatestActivity(enabled: boolean, personal: boolean, epoch: number, revision: number): Activity {
  // A new read keeps the records of the last one on the page, but never those another session or scope was given.
  const scope = `${epoch}/${personal}`
  const [result, setResult] = useState<{ readonly scope: string; readonly activity: Activity } | null>(null)
  useEffect(() => {
    if (!enabled) return
    const controller = new AbortController()
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
    void apiGet(activityPath(personal) + '/latest', {
      signal: controller.signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      cache: 'no-store',
      decode: decodeLatest,
    }).then(response => {
      if (current()) setResult({ scope, activity: response.ok ? { kind: 'ready', entries: response.value } : { kind: 'error' } })
    }).catch(() => {
      if (current()) setResult({ scope, activity: { kind: 'error' } })
    })
    return () => controller.abort()
  }, [enabled, personal, epoch, scope, revision])
  return enabled && result?.scope === scope ? result.activity : { kind: 'loading' }
}

const stamp = new Intl.DateTimeFormat('ko-KR', {
  month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
})
const fullStamp = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'long' })

export function ActivityTime({ date }: { date: Date }) {
  return html`<time dateTime=${date.toISOString()} title=${fullStamp.format(date)}>
    ${date.getFullYear() !== new Date().getFullYear() ? date.getFullYear() + '년 ' : ''}${stamp.format(date)}
  </time>`
}

type MessengerReceipt = Exclude<Receipt, { readonly service: 'webhook' }>
type Service = MessengerReceipt['service']

function detail(row: MessengerReceipt): string {
  const { hasFileIssues, headline } = receiptDelivery(row)
  const action = row.state === 'confirmed' && !hasFileIssues ? receiptActions[row.kind] : headline
  return [row.state === 'received' ? '' : action, row.keeper, row.tenantId].filter(Boolean).join(' · ')
}

function lastTraffic(entries: readonly Receipt[], id: Service) {
  const receipts = entries.filter((item): item is MessengerReceipt => item.service === id)
  // A passive observation is not a message that addressed a Keeper. An
  // unconfirmed attempt cannot stand in for a confirmed delivery, either.
  return {
    inbound: receipts.find(item => item.kind === 'message'),
    ambient: receipts.find(item => item.kind === 'ambient'),
    outbound: receipts.find(item => item.state === 'confirmed'),
    // The same row can confirm an answer and report a missing attachment.
    issue: receipts.find(item => receiptDelivery(item).outcome !== 'succeeded'),
  }
}

const slots = {
  inbound: { title: '최근 수신', Icon: ArrowDownLeft },
  ambient: { title: receiptActions.ambient, Icon: Eye },
  outbound: { title: '최근 발신 확인', Icon: ArrowUpRight },
  issue: { title: '최근 문제', Icon: CircleAlert },
} as const

function RecordSlot({ slot, row, personal }: {
  slot: keyof typeof slots; row?: MessengerReceipt; personal: boolean
}) {
  const { title, Icon } = slots[slot]
  const line = row ? detail(row) : ''
  return html`<div className="conn-record" data-slot=${slot} data-empty=${!row}
    data-file-issue=${row && receiptDelivery(row).hasFileIssues || undefined}>
    <dt><${Icon} size=${15} aria-hidden="true" />${title}</dt>
    <dd>${row
      ? html`<a href=${'#' + connectorTimelinePath({ kind: 'receipt', id: row.id }, personal)} title=${line} aria-label=${`${title} · ${line} · ${fullStamp.format(new Date(row.ts * 1000))} 활동 보기`}>
          <${ActivityTime} date=${new Date(row.ts * 1000)} />
          <bdi>${line}</bdi>
        </a>`
      : html`<span>기록 없음</span>`}
    </dd>
  </div>`
}

/** What this messenger last carried, once it carried something. Until then the page is about connecting it. */
export function ConnectorActivity({ id, activity, personal }: {
  id: Service; activity: Activity; personal: boolean
}) {
  if (activity.kind === 'loading') return null
  const recent = activity.kind === 'ready' ? lastTraffic(activity.entries, id) : null
  if (recent && !Object.values(recent).some(Boolean)) return null
  const title = `${providers[id]}에서 주고받은 글`
  return html`<section className="conn-activity" aria-label=${title} data-service=${id}>
    <div className="conn-activity-heading">
      <h3>${title}</h3><span>${personal ? '개인 Keeper' : '내가 볼 수 있는 Keeper 모두'}</span>
      <a href=${'#' + connectorTimelinePath({ kind: 'service', service: id }, personal)}
        aria-label=${`${title} 타임라인`}>타임라인 <${ExternalLink} size=${13} aria-hidden="true" /></a>
    </div>
    ${recent ? html`<dl className="conn-records">
        ${(Object.keys(slots) as (keyof typeof slots)[]).map(slot => slot === 'ambient' && !recent.ambient ? null
          : html`<${RecordSlot} key=${slot} slot=${slot} row=${recent[slot]} personal=${personal} />`)}
      </dl>`
      : html`<p className="conn-activity-pending" role="status">기록을 불러오지 못했습니다. 새로고침해 주세요.</p>`}
  </section>`
}
