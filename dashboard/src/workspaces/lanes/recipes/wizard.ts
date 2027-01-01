import type { ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { gateText } from '../../../patchbay/patchbay-gate'
import { humanGateLabel, WAKE_OPTIONS } from '../../../patchbay/patchbay-model'
import type { KeeperNowIndex } from '../patchbay-keeper-card'
import { events, panelPart } from './catalog'
import type { Ports, Target } from './ports'
import { deliveryLabel } from './route-editor'
import type { PanelChoice } from './panels'
import { branchOf, type Field, type Route } from './wiring'
import './wizard.css'

/** A numeric step is the stable key of one selected route, never its position. */
export type WizardStep = 'plan' | number | 'review'

export function stepForField(field: Field, active: readonly Route[]): WizardStep {
  if (field === 'goal') return 'plan'
  if (field === 'id' || field === 'panel' || field === 'panel-route' || field === 'failure' || field === 'split') return 'review'
  for (const { key } of active) {
    const fields: Field[] = [`to-${key}`, `otherwise-${key}`, `count-${key}`, `watch-${key}`,
      `guard-${key}`, `from-${key}`, `include-${key}`]
    if (fields.includes(field)) return key
  }
  return 'plan'
}

export function receiverStatus(target: Target, now?: KeeperNowIndex | null): string {
  const group = target.group
  if (group) {
    if (!group.members.length) return '구성원 없음'
    const waiting = group.members.filter(member => member.status === 'IDLE').length
    const stopped = group.members.filter(member => member.status === 'STOPPED').length
    return `${group.members.length}명 중 ${waiting}명 대기${stopped ? ` · ${stopped}명 멈춤` : ''}`
  }
  const card = now?.get(target.name)
  if (card === undefined) return '상태 미확인'
  return card === null ? '진행 중인 턴·작업 없음' : card.statusLabel
}

export function resourceNote(ports: Ports) {
  if (ports.refusedGroups.length) {
    return `Keeper ${ports.keepers.length}명 · 읽은 그룹 ${ports.groups.length}개 · 그룹 설정 오류 ${ports.refusedGroups.length}건`
  }
  if (!ports.groups.length) return `Keeper ${ports.keepers.length}명 · 그룹 없음`
  const waiting = ports.groups.filter(group => group.members.some(m => m.status === 'IDLE'))
  return `Keeper ${ports.keepers.length}명 · 그룹 ${ports.groups.length}개 중 ${waiting.length}개에 대기 인원 있음`
}

export function WizardSteps({ step, active, go }: {
  readonly step: WizardStep
  readonly active: readonly Route[]
  readonly go: (step: WizardStep) => void
}) {
  const index = active.findIndex(row => row.key === step)
  const stages = [
    { target: 'plan', name: '알림 선택', current: step === 'plan' },
    { target: active[0]?.key, name: index < 0 ? '배선' : `배선 ${index + 1}/${active.length}`, current: index >= 0 },
    { target: 'review', name: '검토·시험', current: step === 'review' },
  ] as const
  return html`
    <nav className="pb-setup-steps" aria-label="설정 마법사 단계">
      ${stages.map(({ target, name, current }, i) => html`
        <button key=${i} type="button" disabled=${!active.length && target !== 'plan'}
          aria-current=${current ? 'step' : undefined} data-testid=${`setup-step-${i + 1}`}
          onClick=${() => { if (!current && target !== undefined) go(target) }}>
          <span>${i + 1}</span>${name}
        </button>
      `)}
    </nav>
  `
}

interface RowList {
  readonly routes: readonly Route[]
  readonly ports: Ports
  readonly go: (step: WizardStep) => void
}

export function ChooseAlerts({ routes, ports, include, go }: RowList & {
  readonly include: (key: number, enabled: boolean) => void
}) {
  const missing = routes.filter(row => row.included && !ports.from.has(row.signal))
  return html`
    <div className="pb-setup-plan">
      <h4>어떤 알림을 연결할까요?</h4>
      <p>${resourceNote(ports)}</p>
      ${!ports.targets.size && html`<p className="pb-recipe-warn">받을 대상이 없습니다. Keeper를 등록하거나 그룹을 만든 뒤 목록을 다시 읽으세요.</p>`}
      ${!ports.from.size && html`<p className="pb-recipe-warn">현재 쓸 수 있는 출력이 없습니다. 출력 설정과 읽기 권한을 확인하세요.</p>`}
      <div className="pb-setup-choices">
        ${routes.map(row => {
          const count = ports.from.get(row.signal)?.length ?? 0
          const target = ports.targets.get(row.target)
          return html`
            <div key=${row.key} data-chosen=${row.included}>
              <label>
                <input type="checkbox" data-testid=${`recipe-include-${row.key}`} name=${`recipe-include-${row.key}`}
                  checked=${row.included} onChange=${(e: ChangeEvent<HTMLInputElement>) => include(row.key, e.currentTarget.checked)}/>
                <span><b>${row.role}</b><small>${events[row.signal]} · ${!row.included ? '제외됨'
                  : count ? `출력 후보 ${count}개` : html`<strong className="pb-recipe-warn">출력 없음</strong>`}</small></span>
              </label>
              ${row.included && html`<button type="button" className="pb-btn" onClick=${() => go(row.key)}
                aria-label=${`${row.role} 배선 열기`}>${!count ? '사건 변경' : target?.label ?? (row.target ? '다시 선택' : '배선')} →</button>`}
            </div>
          `
        })}
      </div>
      ${!!missing.length && html`<p className="pb-recipe-warn" role="status">
        ${missing.map(row => row.role).join(', ')} · 출력이 없는 알림은 체크를 빼거나 사건을 변경하세요.
      </p>`}
      ${!routes.some(row => row.included) && html`<p role="status">연결할 알림을 하나 이상 고르세요.</p>`}
    </div>
  `
}

/** Show exactly what the reader picked. A missing endpoint never inherits the first available option. */
export function SignalPath({ row, ports, now, go, panel, split }: {
  readonly panel: PanelChoice | null
  readonly split: boolean
  readonly row: Route
  readonly ports: Ports
  readonly now?: KeeperNowIndex | null
  readonly go?: (step: WizardStep) => void
}) {
  const source = ports.from.get(row.signal)?.find(option => option.value === row.source)
  const recipient = ports.targets.get(row.target)
  const fallback = row.otherwise ? ports.targets.get(row.otherwise) : null
  const group = recipient?.group
  const guard = row.guard?.kind === 'goal_phase' && !row.guard.goalId ? '목표 선택 필요'
    : row.guard && humanGateLabel(gateText(row.guard))
  const via = [
    split && branchOf(row) ? '판정 분기' : null,
    guard,
    row.idleOnly ? '대기 인원 있을 때만' : null,
    panel?.route === row.key ? panelPart : null,
  ].filter(Boolean)
  const short = group && group.members.length < (row.delivery === 'quorum' ? Number(row.count) : 1)
  const noIdle = group && row.idleOnly && !group.members.some(member => member.status === 'IDLE')
  const wake = WAKE_OPTIONS.find(option => option.mode === row.wake)?.label
  return html`
    <section className="pb-setup-path" data-testid=${`setup-path-${row.key}`} aria-label=${`${row.role} 연결 요약`}>
      <div className="pb-setup-lead">
        <h4>${row.role}</h4>
        ${!!via.length && html`<small>경유 · ${via.join(' → ')}</small>`}
        ${go && html`<button className="pb-btn" type="button" aria-label=${`${row.role} 수정`}
          onClick=${() => go(row.key)}>수정</button>`}
      </div>
      <div className="pb-setup-wire">
        <div data-missing=${!source}>
          <small>내보냄 · ${events[row.signal]}</small>
          <b>${!ports.from.has(row.signal) ? '이 사건의 출력 없음' : source?.label ?? (row.source ? '출력 다시 선택' : '출력 선택')}</b>
        </div>
        <span aria-hidden="true"></span>
        <div data-missing=${!recipient}>
          <small>받는 곳 · ${wake}${group && ` · ${deliveryLabel(row)}`}</small>
          <b>${!ports.targets.size ? '받을 대상 없음' : recipient?.label ?? (row.target ? '받는 곳 다시 선택' : '받는 곳 선택')}</b>
          ${recipient && html`<small>${receiverStatus(recipient, now)}</small>`}
        </div>
      </div>
      ${panel?.route === row.key && panel.failureTarget && html`<p>심의 실패 → ${ports.targets.get(panel.failureTarget)?.label ?? '다시 선택'}</p>`}
      ${row.otherwise && html`<p>조건이 닫히면 → ${fallback ? `${fallback.label} · ${receiverStatus(fallback, now)}` : '대체 수신자 다시 선택'}</p>`}
      ${short && html`<p className="pb-recipe-warn">지금은 그룹 인원이 부족합니다. 인원이나 받는 곳을 확인하세요.</p>`}
      ${noIdle && html`<p className="pb-recipe-warn">현재 대기 인원이 없어 이 그룹의 유휴 조건이 닫혀 있습니다.</p>`}
    </section>
  `
}
