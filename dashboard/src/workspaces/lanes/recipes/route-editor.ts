import { useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { skipsActorAtFirst, WAKE_OPTIONS } from '../../../patchbay/patchbay-model'
import { events, type Signal } from './catalog'
import type { Choice, Ports, Target } from './ports'
import { destination, type Route } from './wiring'

type Change = ChangeEvent<HTMLSelectElement>
type Input = ChangeEvent<HTMLInputElement>
const signals = Object.keys(events) as Signal[]
const deliveries: readonly { key: Route['delivery']; name: string }[] = [
  { key: 'dispatch_one', name: '한 명에게' },
  { key: 'route_owner', name: '담당자 우선' },
  { key: 'broadcast', name: '전원에게' },
  { key: 'quorum', name: '지정한 인원에게' },
]

function Endpoint({ label, id, choices, value, onPick }: {
  readonly label: string
  readonly id: string
  readonly choices: readonly Choice[]
  readonly value: string
  readonly onPick: (value: string) => void
}) {
  const [query, setQuery] = useState('')
  const term = query.trim().normalize().toLowerCase()
  const visible = !term ? choices : choices.filter(item => item.value === value
    || [item.label, item.value].some(text => text.normalize().toLowerCase().includes(term)))
  const lost = !!value && !choices.some(option => option.value === value)
  return html`
    <div className="pb-recipe-field">
      <label>
        <span>${label}</span>
        <select value=${value} name=${id} data-testid=${id} disabled=${!choices.length}
          aria-invalid=${lost} onChange=${(e: Change) => { onPick(e.currentTarget.value); setQuery('') }}>
          <option value="">${choices.length ? '선택하세요' : '사용 가능한 항목 없음'}</option>
          ${lost && html`<option value=${value} disabled>목록에서 사라짐 · 다시 선택</option>`}
          ${visible.map(item => html`<option key=${item.value} value=${item.value}>${item.label}</option>`)}
        </select>
      </label>
      ${(choices.length > 8 || query !== '') && html`
        <input type="search" aria-label=${`${label} 목록 좁히기`} placeholder="이름이나 ID로 목록 좁히기"
          value=${query} onChange=${(e: Input) => setQuery(e.currentTarget.value)} />
        ${term && !visible.some(item => item.value !== value) && html`<small role="status">다른 일치 항목 없음</small>`}
      `}
    </div>
  `
}

function groupSettings(row: Route, target: Target, change: (fields: Partial<Route>) => void) {
  const group = target.group
  if (!group) return null
  const required = row.delivery === 'quorum' ? Number(row.count) : 1
  const idle = group.members.filter(m => m.status === 'IDLE').length
  return html`
    <label>수신 방식
      <select value=${row.delivery} onChange=${(e: Change) => {
        const match = deliveries.find(item => item.key === e.currentTarget.value)
        if (match) change({ delivery: match.key })
      }}>
        ${deliveries.map(item => html`<option key=${item.key} value=${item.key}>${item.name}</option>`)}
      </select>
    </label>
    ${row.delivery === 'quorum' && html`
      <label>받을 인원
        <input type="number" min="1" step="1" name=${`recipe-count-${row.key}`} value=${row.count}
          onChange=${(e: Input) => change({ count: e.currentTarget.value })} />
      </label>
    `}
    <label className="pb-recipe-check">
      <input type="checkbox" checked=${row.idleOnly} onChange=${(e: Input) => change({ idleOnly: e.currentTarget.checked })} />
      쉬는 멤버가 없으면 건너뛰기
    </label>
    <p className="pb-recipe-full">
      ${`현재 ${group.members.length}명 중 ${idle}명 대기 중.`}
      ${group.members.length < required && html`<strong> 인원이 부족해 지금은 전달할 수 없습니다.</strong>`}
      ${row.delivery === 'quorum' && ' 지정한 수만큼 배정합니다. 응답이나 동의를 세지 않습니다.'}
      ${row.delivery === 'route_owner' && ' 담당자를 선택할 수 없으면 다른 한 명에게 갈 수 있습니다.'}
      ${row.idleOnly && ' 조건이 나중에 열려도 건너뛴 신호는 다시 전달되지 않습니다.'}
    </p>
  `
}

export function RouteEditor({ row, ports, recipients, change, panel, setup }: {
  readonly row: Route
  readonly ports: Ports
  readonly recipients: readonly Target[]
  readonly change: (fields: Partial<Route>) => void
  readonly panel: boolean
  readonly setup: string | null
}) {
  const target = ports.targets.get(row.target)
  const to = destination(row, ports)
  const excludeActor = row.excludeActor ?? (to !== null && skipsActorAtFirst(to))
  const sources = ports.from.get(row.signal) ?? []
  return html`
    <section className="pb-recipe-route" aria-label=${row.role} data-included=${row.included}>
      <label className="pb-recipe-check">
        <input type="checkbox" checked=${row.included} name=${`recipe-include-${row.key}`} data-testid=${`recipe-include-${row.key}`}
          onChange=${(e: Input) => change({ included: e.currentTarget.checked })} />
        <strong>${row.role}</strong>
        <span>${events[row.signal]}${panel ? ' → Fusion' : ''}</span>
      </label>
      ${row.included && html`
        <div className="pb-recipe-controls">
          <${Endpoint} label="받는 곳" id=${`recipe-to-${row.key}`} choices=${recipients}
            value=${row.target} onPick=${(value: string) => change({ target: value, idleOnly: false, delivery: 'dispatch_one' })} />
          <label>보낼 사건
            <select value=${row.signal} data-testid=${`recipe-event-${row.key}`}
              onChange=${(e: Change) => {
                const signal = signals.find(key => key === e.currentTarget.value)
                if (signal) change({ signal, source: '' })
              }}>
              ${signals.map(key => html`<option key=${key} value=${key}>
                ${events[key]}${ports.from.has(key) ? '' : ' · 출력 없음'}
              </option>`)}
            </select>
          </label>
          <${Endpoint} key=${row.signal} label="출력" id=${`recipe-from-${row.key}`} choices=${sources}
            value=${row.source} onPick=${(source: string) => change({ source })} />
        </div>
        ${!sources.length && html`
          <p className="pb-recipe-warn" role="status">
            ${row.signal === 'reviews'
              ? '합의 대조 출력이 없습니다. 운영자가 review-join에 원장을 연결하고 켜야 합니다. 지금은 이 알림만 제외할 수 있습니다.'
              : '이 사건을 내보내는 출력이 보이지 않습니다. 설정과 권한을 확인하거나 다른 사건을 선택하세요.'}
          </p>
          ${row.signal === 'reviews' && setup && html`
            <a className="pb-btn" href=${setup} target="_blank" rel="noopener">Add-on 설정 열기 ↗</a>
          `}
        `}
        <details>
          <summary>전달 설정 · ${WAKE_OPTIONS.find(opt => opt.mode === row.wake)?.label}
            ${target?.group && ` · ${deliveries.find(d => d.key === row.delivery)?.name}`}
            ${excludeActor && ' · 작성자 제외'}${row.idleOnly && ' · 유휴 조건'}</summary>
          <div className="pb-recipe-controls">
            <label>전달 시점
              <select value=${row.wake} onChange=${(e: Change) => {
                const option = WAKE_OPTIONS.find(item => item.mode === e.currentTarget.value)
                if (option) change({ wake: option.mode })
              }}>
                ${WAKE_OPTIONS.filter(item => item.mode !== 'STEER').map(opt =>
                  html`<option key=${opt.mode} value=${opt.mode}>${opt.label}</option>`)}
              </select>
            </label>
            <label className="pb-recipe-check">
              <input type="checkbox" checked=${excludeActor} onChange=${(e: Input) => change({ excludeActor: e.currentTarget.checked })} />
              사건 작성자 제외
            </label>
            ${row.excludeActor !== null && html`
              <button type="button" className="pb-btn" onClick=${() => change({ excludeActor: null })}>작성자 제외 기본값 복원</button>
            `}
            ${target && groupSettings(row, target, change)}
          </div>
        </details>
      `}
    </section>
  `
}
