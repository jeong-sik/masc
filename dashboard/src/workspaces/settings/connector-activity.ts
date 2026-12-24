import { useEffect, useState } from 'react'
import { ArrowDownLeft, ArrowUpRight, ChevronRight, ExternalLink, CircleAlert, Eye, Webhook } from 'lucide-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { isEpochCurrent } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import { connectorTimelinePath, patchbayTriggersPath } from '../../routes/paths'
import {
  ACTIVITY_DETAIL_LABELS, activityPath, decodeLatest, providers, receiptActions, receiptDelivery, receiptStatus, type Receipt,
} from '../keepers/external-activity'

type Activity =
  | { readonly kind: 'loading' | 'error' }
  | { readonly kind: 'ready'; readonly entries: readonly Receipt[] }

// One scoped read for all services, independent of the timeline's saved
// filters, current page and delivery volume. Never persist private receipts.
export function useLatestActivity(enabled: boolean, personal: boolean, epoch: number, revision: number): Activity {
  const [result, setResult] = useState<Activity>({ kind: 'loading' })
  useEffect(() => {
    if (!enabled) return
    const controller = new AbortController()
    setResult({ kind: 'loading' })
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
    void apiGet(activityPath(personal) + '/latest', {
      signal: controller.signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      cache: 'no-store',
      decode: decodeLatest,
    }).then(response => {
      if (current()) setResult(response.ok ? { kind: 'ready', entries: response.value } : { kind: 'error' })
    }).catch(() => {
      if (current()) setResult({ kind: 'error' })
    })
    return () => controller.abort()
  }, [enabled, personal, epoch, revision])
  return result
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

function detail(row: Receipt): string {
  if (row.service === 'webhook') {
    const reason = row.detail && ACTIVITY_DETAIL_LABELS[row.detail]
    return [reason || (row.state === 'received' || row.state === 'confirmed' ? '' : receiptStatus[row.state]),
      row.http !== null && 'HTTP ' + row.http, row.label].filter(Boolean).join(' · ')
  }
  const { hasFileIssues, headline } = receiptDelivery(row)
  const action = row.state === 'confirmed' && !hasFileIssues ? receiptActions[row.kind] : headline
  return [row.state === 'received' ? '' : action, row.keeper, row.tenantId].filter(Boolean).join(' · ')
}

export function lastTraffic(entries: readonly Receipt[], id: Receipt['service']) {
  const receipts = entries.filter(item => item.service === id)
  // A passive observation is not a message that addressed a Keeper. An
  // unconfirmed attempt cannot stand in for a confirmed delivery, either.
  return {
    inbound: receipts.find(item => item.kind === 'message' || item.kind === 'webhook_in'),
    ambient: receipts.find(item => item.kind === 'ambient'),
    outbound: receipts.find(item => item.state === 'confirmed'),
    // The same row can confirm an answer and report a missing attachment.
    issue: receipts.find(item => receiptDelivery(item).outcome !== 'succeeded'),
  }
}

type Service = Receipt['service']

const slots = {
  inbound: { title: '최근 수신', Icon: ArrowDownLeft },
  ambient: { title: receiptActions.ambient, Icon: Eye },
  outbound: { title: '최근 발신 확인', Icon: ArrowUpRight },
  issue: { title: '최근 문제', Icon: CircleAlert },
} as const

function RecordSlot({ slot, row, personal }: {
  slot: keyof typeof slots; row?: Receipt; personal: boolean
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

export function WebhookActivity({ activity, personal, canManage }: {
  activity: Activity; personal: boolean; canManage: boolean
}) {
  const latest = activity.kind === 'ready' ? lastTraffic(activity.entries, 'webhook') : null
  return html`<details className="conn-webhook">
    <summary>
      <${ChevronRight} size=${14} aria-hidden="true" />
      <${Webhook} size=${16} aria-hidden="true" /><strong>Webhook</strong>
      ${latest ? html`
        ${latest.inbound && html`<span>수신 <${ActivityTime} date=${new Date(latest.inbound.ts * 1000)} /></span>`}
        ${latest.issue && html`<span data-tone="warn" title=${detail(latest.issue)}>
          최근 문제 · ${detail(latest.issue)} · <${ActivityTime} date=${new Date(latest.issue.ts * 1000)} />
        </span>`}
        ${!latest.inbound && !latest.issue && html`<span>${latest.outbound ? '발신 기록 있음' : '기록 없음'}</span>`}
      ` : html`<span>${activity.kind === 'loading' ? '조회 중…' : '조회 실패'}</span>`}
    </summary>
    <${ConnectorActivity} id="webhook" activity=${activity} personal=${personal} canManage=${canManage} />
  </details>`
}

export function ConnectorActivity({ id, activity, personal, canManage }: {
  id: Service; activity: Activity; personal: boolean; canManage?: boolean
}) {
  const webhook = id === 'webhook'
  const recent = activity.kind === 'ready' ? lastTraffic(activity.entries, id) : null
  const scope = personal ? '내 Keeper' : webhook ? '내가 볼 수 있는 설치와 Keeper' : '내가 볼 수 있는 Keeper 모두'
  const title = webhook ? 'Webhook 수발신' : `${providers[id]}에서 주고받은 글`
  return html`<section className="conn-activity" aria-label=${title} data-service=${id}>
    <div className="conn-activity-heading">
      ${webhook && html`<${Webhook} size=${17} aria-hidden="true" />`}
      <h3>${title}</h3><span>${scope}</span>
      <a href=${'#' + connectorTimelinePath({ kind: 'service', service: id }, personal)}
        aria-label=${`${title} 타임라인`}>타임라인 <${ExternalLink} size=${13} aria-hidden="true" /></a>
      ${webhook && canManage && html`<a href=${'#' + patchbayTriggersPath()}>Webhook 추가</a>`}
    </div>
    ${recent && !Object.values(recent).some(Boolean) ? html`<p className="conn-activity-pending">아직 기록이 없습니다.</p>`
      : recent ? html`<dl className="conn-records">
        ${(Object.keys(slots) as (keyof typeof slots)[]).map(slot => slot === 'ambient' && !recent.ambient ? null
          : html`<${RecordSlot} key=${slot} slot=${slot} row=${recent[slot]} personal=${personal} />`)}
      </dl>`
      : html`<p className="conn-activity-pending" role="status">
        ${activity.kind === 'loading' ? '기록을 불러오는 중…' : '기록을 불러오지 못했습니다. 새로고침해 주세요.'}
      </p>`}
  </section>`
}
