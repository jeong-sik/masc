import { useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import {
  formatRelativeTimeKo,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbayPendingDelivery,
} from './patchbay-model'

type Delivery = PatchbayPendingDelivery
export type DeliverySelection = Pick<Delivery, 'deliveryId' | 'eventId' | 'patchId' | 'cableId' | 'fromJack' | 'toJack'>

export const isSelectedDelivery = (row: Delivery, selected: DeliverySelection) =>
  row.deliveryId === selected.deliveryId && row.eventId === selected.eventId
  && row.patchId === selected.patchId && row.cableId === selected.cableId
  && row.fromJack === selected.fromJack && row.toJack === selected.toJack

const statusInfo = {
  READY: { label: '전달 준비', attention: false },
  RECEIVER_REFUSED: { label: '수신 거절', attention: true },
  AWAITING_RECEIPT: { label: '접수 확인 중', attention: false },
  OUTCOME_UNKNOWN: { label: '결과 미확인', attention: true },
  AUTHORITY_UNVERIFIED: { label: '권한 기록 없음', attention: true },
  AUTHORITY_UNAVAILABLE: { label: '권한 확인 대기', attention: true },
  AUTHORITY_CHANGED: { label: '연결 변경 보류', attention: true },
  WORKER_NOT_READY: { label: '워커 준비 중', attention: false },
  REQUEST_TARGET_CONFLICT: { label: '요청 충돌', attention: true },
} satisfies Record<Delivery['status'], { label: string; attention: boolean }>

const needsAttention = (row: Delivery) => statusInfo[row.status].attention

/** A group can select a Keeper after the cable fired. Compare the original
 *  jacks, never the current group roster or the resolved recipient. */
export function sameDeliveryCable(row: DeliverySelection, patchId: string, cable: PatchbayCable): boolean {
  return row.patchId === patchId && row.cableId === cable.id
    && row.fromJack === cable.fromJack && row.toJack === cable.toJack
}

function unavailableReason(row: Delivery, patch: PatchbayPatch | undefined): string | null {
  if (patch === undefined) return '저장된 패치 없음'
  const cable = patch.cables.find((c) => c.id === row.cableId)
  if (cable === undefined) return '저장된 연결 없음'
  if (row.fromJack === null || row.toJack === null) return '당시 잭 기록 없음'
  return sameDeliveryCable(row, patch.id, cable) ? null : '현재 배선이 달라짐'
}

/** Receipt state is separate from the cable's last signal time. */
export function CableDeliveryStatus({ rows, selection }: {
  readonly rows: readonly Delivery[]
  readonly selection: DeliverySelection | null
}) {
  const chosen = selection ? rows.find((row) => isSelectedDelivery(row, selection))
    : rows.length === 1 ? rows[0] : undefined
  if (chosen) {
    return html`
      <div className="pb-delivery-note" role="status" data-attention=${needsAttention(chosen)}>
        <strong>전달 #${chosen.deliveryId} · ${statusInfo[chosen.status].label}</strong>
        <span className="mono">${chosen.target}</span>
        ${chosen.detail && html`<span>${chosen.detail}</span>`}
      </div>
    `
  }
  const attention = rows.filter(needsAttention).length
  return html`
    <div className="pb-delivery-note" role="status" data-attention=${attention > 0}>
      ${selection && html`<span>선택한 전달은 대기 목록에서 사라졌습니다.</span>`}
      <strong>이 연결의 전달 대기 ${rows.length}건</strong>
      ${attention > 0 && html`<span>확인 필요 ${attention}건</span>`}
    </div>
  `
}

type Scope = 'all' | 'attention' | 'patch'

interface PendingProps {
  readonly rows: readonly Delivery[]
  readonly patches: readonly PatchbayPatch[]
  readonly patchId: string | null
  readonly nowSec: number
  readonly selection: DeliverySelection | null
  readonly saving: boolean
  readonly onInspect: (row: Delivery) => void
}

/** Workspace-wide queue. Nothing in this panel replays a delivery. */
export function PendingDeliveries({ rows, patches, patchId, nowSec, saving, onInspect, selection }: PendingProps) {
  const panel = useRef<HTMLDetailsElement>(null)
  useEffect(() => {
    if (selection && panel.current) panel.current.open = false
  }, [selection])
  const [open, setOpen] = useState(false)
  const [scope, setScope] = useState<Scope>('all')
  const attention = useMemo(() => rows.filter(needsAttention), [rows])
  const here = useMemo(() => rows.filter((row) => row.patchId === patchId), [rows, patchId])
  const scoped = scope === 'attention' ? attention : scope === 'patch' ? here : rows
  const active = scoped.length === 0 ? 'all' : scope
  const shown = active === 'all' ? rows : scoped
  const patchesById = useMemo(() => new Map(patches.map((patch) => [patch.id, patch])), [patches])
  const ordered = useMemo(() => open ? [...shown].sort((a, b) =>
    Number(needsAttention(b)) - Number(needsAttention(a)) || a.plannedAt - b.plannedAt) : [], [open, shown])
  const filter = (value: Scope, text: string, count: number) => html`
    <button type="button" className="pb-seg-item" aria-pressed=${active === value}
      disabled=${count === 0} onClick=${() => setScope(value)}>${text} ${count}</button>
  `
  return html`
    <details
      ref=${panel}
      className="pb-deliveries"
      data-attention=${attention.length > 0}
      onToggle=${(event: SyntheticEvent<HTMLDetailsElement>) => setOpen(event.currentTarget.open)}
    >
      <summary>
        <span className="pb-delivery-count">전체 전달 대기 <b className="tnum">${rows.length}건</b></span>
        <span className="pb-delivery-summary" aria-live="polite" aria-atomic="true">
          ${attention.length > 0 && html`<strong>확인 필요 ${attention.length}건</strong>`}
          ${rows.length > attention.length && html`<span>처리 중 ${rows.length - attention.length}건</span>`}
        </span>
      </summary>
      ${open && html`
        <div className="pb-delivery-filter">
          <div role="group" className="pb-seg-group" aria-label="전달 대기 범위">
            ${filter('all', '전체', rows.length)}
            ${filter('attention', '확인 필요', attention.length)}
            ${patchId !== null && filter('patch', '이 패치', here.length)}
          </div>
          <span>수신이 확인되면 목록에서 사라집니다.</span>
        </div>
        <ul aria-label="전달 대기 목록">
          ${ordered.map((row) => {
            const patch = patchesById.get(row.patchId)
            const reason = unavailableReason(row, patch)
            return html`
              <li key=${row.deliveryId} data-attention=${needsAttention(row)}
                aria-current=${selection && isSelectedDelivery(row, selection) ? 'true' : undefined}>
                <div className="pb-delivery-state">
                  <strong data-status=${row.status}>${statusInfo[row.status].label}</strong>
                  <span className="tnum" title="엔진이 전달 계획에 사용한 시각입니다. 보류된 신호는 처음 관측한 시각일 수 있습니다.">
                    기준 ${formatRelativeTimeKo(row.plannedAt, nowSec)}
                  </span>
                </div>
                <div className="pb-delivery-body">
                  <div className="pb-delivery-path">
                    <b>${patch?.name || row.patchId}</b>
                    <span className="mono">${row.cableId} → ${row.target}</span>
                  </div>
                  ${row.detail && html`<div>${row.detail}</div>`}
                  <div className="pb-delivery-ids">
                    <span>${row.patchId} · 전달 #${row.deliveryId}</span>
                    <span>이벤트 <span className="mono">${row.eventId}</span></span>
                  </div>
                  ${reason !== null && row.fromJack !== null && row.toJack !== null && html`
                    <div className="pb-delivery-original">당시 배선 <span className="mono">${row.fromJack} → ${row.toJack}</span></div>
                  `}
                </div>
                ${reason === null ? html`
                  <button type="button" className="pb-btn pb-btn--sm" disabled=${saving}
                    aria-label=${`${row.patchId} · ${row.cableId} 연결 보기 · 전달 #${row.deliveryId}`}
                    onClick=${() => onInspect(row)}>
                    연결 보기 <span aria-hidden="true">↗</span>
                  </button>
                ` : html`<span className="pb-delivery-unavailable">${reason}</span>`}
              </li>
            `
          })}
        </ul>
      `}
    </details>
  `
}
