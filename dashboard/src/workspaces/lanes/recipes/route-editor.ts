import { useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { DEFAULT_GOAL_PHASE, GOAL_PHASE_OPTIONS, parseOutJack, skipsActorAtFirst, WAKE_OPTIONS } from '../../../patchbay/patchbay-model'
import type { KeeperNowIndex } from '../patchbay-keeper-card'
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

export function deliveryLabel(row: Route) {
  const delivery = deliveries.find(d => d.key === row.delivery)?.name
  return row.delivery === 'quorum' && Number.isSafeInteger(Number(row.count)) && Number(row.count) > 0
    ? `${Number(row.count)}명에게 배정` : delivery
}

export function Endpoint({ label, id, choices, value, onPick, empty }: {
  readonly label: string
  readonly empty?: string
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
        <select value=${value} name=${id} data-testid=${id} disabled=${!choices.length && !empty}
          aria-invalid=${lost} onChange=${(e: Change) => { onPick(e.currentTarget.value); setQuery('') }}>
          <option value="">${empty ?? (choices.length ? '선택하세요' : '사용 가능한 항목 없음')}</option>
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
      <input type="checkbox" checked=${row.idleOnly} onChange=${(e: Input) => change({
        idleOnly: e.currentTarget.checked, otherwise: e.currentTarget.checked || row.guard ? row.otherwise : null,
      })} />
      쉬는 멤버가 있을 때만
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

function SourceNote({ row, ports }: { readonly row: Route; readonly ports: Ports }) {
  const owner = parseOutJack(row.source)?.owner
  if (!owner) return null
  if (row.signal === 'turn') return html`<p>턴이 끝날 때마다 받습니다. 수신자가 새 턴을 시작해 같은 경로가 반복되지 않는지 확인하세요.</p>`
  if (row.signal === 'reviews') return html`<p>review_state는 출력 이름입니다. 해당 설치가 이 업무의 원장을 읽는 합의 대조인지 확인하세요.</p>`
  if (!['checked', 'failed', 'stopped', 'invalid'].includes(row.signal)) return null
  if (owner.kind === 'keeper') return html`<p>검사를 시작한 Keeper의 출력입니다. 경로 시험에는 해당 검사를 실행한 그룹의 출력이 필요합니다.</p>`
  if (owner.kind !== 'group') return null
  const checks = ports.groups.find(g => g.id === owner.id)?.checks ?? []
  const incomplete = checks.filter(c => c.runner === null || c.harnessSha256 === null || c.timeoutSec === null)
  return html`
    <p>이 그룹의 모든 검사에서 위 판정을 받습니다. 등록된 검사 · ${checks.map(c => c.name).join(', ')}</p>
    ${!!incomplete.length && html`<p className="pb-recipe-warn">
      실행 설정 미완료 · ${incomplete.map(c => c.name).join(', ')}. 랙의 그룹 카드에서 검사 상자, 하네스와 시간 한도를 확인하세요.
    </p>`}
  `
}

type Audience = 'any' | 'available' | 'goal' | 'keeper' | 'group' | 'quiet'

interface Guidance {
  readonly scope: string
  readonly now?: KeeperNowIndex | null
}

function audiences(recipients: readonly Target[], { scope, now }: Guidance) {
  const kinds: { key: Audience; name: string; items: readonly Target[] }[] = [
    { key: 'any', name: '전체', items: recipients },
    { key: 'group', name: '그룹', items: recipients.filter(r => r.group) },
    { key: 'available', name: '대기 인원 있는 그룹',
      items: recipients.filter(r => r.group?.members.some(m => m.status === 'IDLE')) },
    { key: 'keeper', name: 'Keeper', items: recipients.filter(r => !r.group) },
    // Only a completed read with no activity card qualifies. Unknown is not idle.
    { key: 'quiet', name: '진행 중인 일 없는 Keeper', items: recipients.filter(r => !r.group && now?.get(r.name) === null) },
  ]
  if (scope) kinds.push({ key: 'goal', name: '이 목표의 그룹', items: recipients.filter(r => r.group?.goals.includes(scope)) })
  return kinds
}

export function RouteEditor({ row, ports, recipients, change, fillMissing, panel, setup, isAdmin, guidance }: {
  readonly row: Route
  readonly ports: Ports
  readonly recipients: readonly Target[]
  readonly change: (fields: Partial<Route>) => void
  readonly fillMissing: (() => void) | null
  readonly panel: boolean
  readonly setup: string | null
  readonly isAdmin: boolean
  /** Present only for a guided step. The filter never changes the draft. */
  readonly guidance?: Guidance
}) {
  const [filter, narrow] = useState<Audience>('any')
  const options = guidance ? audiences(recipients, guidance) : []
  const visible = options.find(option => option.key === filter) ?? options[0]
  // Preserve an active filter across reads, even if its last member just became busy.
  const filters = options.filter(option => option === visible || option.key === 'any'
    || (option.items.length > 0 && option.items.length < recipients.length))
  const matches = visible?.items ?? recipients
  const picked = recipients.find(option => option.value === row.target)
  const keep = picked && !matches.includes(picked)
  const target = ports.targets.get(row.target)
  const guard = row.guard
  const gated = guard !== null || row.idleOnly
  const to = destination(row, ports)
  const excludeActor = row.excludeActor ?? (to !== null && skipsActorAtFirst(to))
  const sources = ports.from.get(row.signal) ?? []
  return html`
    <section className="pb-recipe-route" aria-label=${row.role} data-included=${row.included}>
      ${!guidance ? html`<label className="pb-recipe-check">
        <input type="checkbox" checked=${row.included} name=${`recipe-include-${row.key}`} data-testid=${`recipe-include-${row.key}`}
          onChange=${(e: Input) => change({ included: e.currentTarget.checked })} />
        <strong>${row.role}</strong>
        <span>${events[row.signal]}${panel ? ' → Fusion' : ''}</span>
      </label>` : html`
        ${filters.length > 1 && html`<div className="pb-setup-filters" role="group" aria-label="받는 곳 좁히기">
          ${filters.map(option => html`<button type="button" key=${option.key} className="pb-btn"
            aria-pressed=${visible === option}
            data-testid=${`setup-filter-${option.key}`} onClick=${() => narrow(option.key)}>
            ${option.name} ${option.items.length}
          </button>`)}
        </div>`}
        ${visible?.key === 'quiet' && html`<p>최근 확인한 턴과 작업이 없는 Keeper입니다. 지금 신호를 받을 수 있는지는 별도로 확인하세요.</p>`}
        ${visible?.key === 'available' && html`<p>
          이 목록은 지금 대기 중인 그룹을 보여 줍니다. 전달할 때도 확인하려면 ‘전달 설정’에서 ‘쉬는 멤버가 있을 때만’을 켜세요.
        </p>`}
        ${keep && html`<p>현재 선택은 필터 밖에 있어도 유지합니다.</p>`}
        ${!matches.length && !!recipients.length && html`<p role="status">조건에 맞는 받는 곳이 없습니다. 전체에서 다시 고르세요.</p>`}
      `}
      ${row.included && html`
        <div className="pb-recipe-controls">
          <${Endpoint} key=${visible?.key} label="받는 곳" id=${`recipe-to-${row.key}`} choices=${keep ? [picked, ...matches] : matches}
            value=${row.target} onPick=${(value: string) => change({
              target: value, idleOnly: false, delivery: 'dispatch_one',
              otherwise: guard && row.otherwise !== value ? row.otherwise : null,
            })} />
          <label>보낼 사건
            <select value=${row.signal} data-testid=${`recipe-event-${row.key}`}
              name=${guidance ? `recipe-include-${row.key}` : undefined}
              onChange=${(e: Change) => {
                const signal = signals.find(key => key === e.currentTarget.value)
                if (signal) {
                  const choices = ports.from.get(signal)
                  change({ signal, source: choices?.length === 1 ? choices[0]!.value : '' })
                }
              }}>
              ${signals.map(key => html`<option key=${key} value=${key}>
                ${events[key]}${ports.from.has(key) ? '' : ' · 출력 없음'}
              </option>`)}
            </select>
          </label>
          <${Endpoint} key=${row.signal} label="출력" id=${`recipe-from-${row.key}`} choices=${sources}
            value=${row.source} onPick=${(source: string) => change({ source })} />
          ${fillMissing && html`<button type="button" className="pb-btn" onClick=${fillMissing}>
            같은 사건의 비어 있는 출력 채우기
          </button>`}
        </div>
        ${sources.some(option => option.value === row.source) && html`<${SourceNote} row=${row} ports=${ports} />`}
        ${!sources.length && html`
          <p className="pb-recipe-warn" role="status">
            ${row.signal === 'reviews'
              ? '합의 대조 출력이 없습니다. 운영자가 review-join에 원장을 연결하고 켜야 합니다. 다른 사건을 선택하거나 이 알림을 제외하세요.'
              : '이 사건을 내보내는 출력이 보이지 않습니다. 설정과 권한을 확인하거나 다른 사건을 선택하세요.'}
          </p>
          ${row.signal === 'reviews' && setup && html`
            <a className="pb-btn" href=${setup} target="_blank" rel="noopener">Add-on 설정 열기 ↗</a>
          `}
        `}
        <details>
          <summary>전달 설정 · ${WAKE_OPTIONS.find(opt => opt.mode === row.wake)?.label}
            ${target?.group && ` · ${deliveryLabel(row)}`}
            ${excludeActor && ' · 작성자 제외'}${row.idleOnly && ' · 유휴 조건'}
            ${guard?.kind === 'goal_phase' && ' · 목표 단계'}${guard?.kind === 'approval_clear' && ' · 승인 대기 없음'}
            ${row.otherwise && ' · 대체 경로'}</summary>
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
            <label>추가 통과 조건
              <select value=${guard?.kind ?? ''} name=${`recipe-guard-${row.key}`} data-testid=${`recipe-guard-${row.key}`}
                onChange=${(e: Change) => {
                  switch (e.currentTarget.value) {
                    case '': change({ guard: null, otherwise: row.idleOnly ? row.otherwise : null }); break
                    case 'goal_phase': change({ guard: { kind: 'goal_phase', goalId: '', phase: DEFAULT_GOAL_PHASE } }); break
                    case 'approval_clear': change({ guard: { kind: 'approval_clear' } }); break
                  }
                }}>
                <option value="">없음</option>
                <option value="goal_phase" disabled=${!ports.goals.size}>특정 목표가 지정한 단계일 때</option>
                ${(isAdmin || guard?.kind === 'approval_clear') && html`
                  <option value="approval_clear" disabled=${!isAdmin}>작업 공간에 대기 중인 도구 승인이 없을 때</option>
                `}
              </select>
            </label>
            ${guard?.kind === 'goal_phase' && html`
              <${Endpoint} label="상태를 볼 목표" id=${`recipe-watch-${row.key}`}
                choices=${[...ports.goals].map(value => ({ label: value, value }))} value=${guard.goalId}
                onPick=${(goalId: string) => change({ guard: { ...guard, goalId } })} />
              <label>통과할 단계
                <select value=${guard.phase} data-testid=${`recipe-phase-${row.key}`}
                  onChange=${(e: Change) => change({ guard: { ...guard, phase: e.currentTarget.value } })}>
                  ${GOAL_PHASE_OPTIONS.map(p => html`<option key=${p.value} value=${p.value}>${p.label}</option>`)}
                </select>
              </label>
              <p className="pb-recipe-full">이 조건은 사건이 올 때 목표의 상태를 읽습니다. 이 목표에 속한 작업만 받으려면 위에서 목표 범위도 정하세요.</p>
            `}
            ${guard?.kind === 'approval_clear' && html`<p>전체 대기열이 비었는지만 봅니다. 개별 요청에 권한을 부여하지 않습니다.</p>`}
            ${gated && html`
              <${Endpoint} label="조건이 닫혔을 때" id=${`recipe-otherwise-${row.key}`} empty="전달하지 않음"
                choices=${recipients.filter(option => option.value !== row.target)} value=${row.otherwise ?? ''}
                onPick=${(value: string) => change({ otherwise: value || null })} />
              <p className="pb-recipe-full">
                ${row.idleOnly && guard && '두 조건을 모두 만족해야 통과합니다. '}
                ${panel && '심의 요청 전에 조건을 확인합니다. '}
                ${row.otherwise && '조건이 닫히면 대체 수신자 한 명에게만 보냅니다. 전달 실패에 대한 재시도는 없습니다. '}
                조건을 판정할 수 없으면 전달을 보류합니다.
              </p>
            `}
          </div>
        </details>
      `}
    </section>
  `
}
