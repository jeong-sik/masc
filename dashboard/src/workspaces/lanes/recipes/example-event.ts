/** A disk-only example evaluates predicates, never invents a server
 * decision, a Keeper, or a delivery receipt. The offline editor creates
 * only direct routes and the standard two-arm verdict Switch. */
import { useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import { gateLeaves } from '../../../patchbay/patchbay-gate'
import {
  DEFAULT_GOAL_PHASE, evaluateGateState, GOAL_PHASE_OPTIONS, parseFilterExpr, parseInJack, parseOutJack,
  verdictBranch, type PatchbayCable,
} from '../../../patchbay/patchbay-model'
import type { Ports } from './ports'
import { TrialRoute, verifierInput } from './trial-results'
import type { Composition } from './wiring'

type Change = ChangeEvent<HTMLSelectElement>
const labels = { open: '열림', closed: '닫힘', dynamic: '판정 보류', outside: '목표 범위 밖' }

export function ExampleEvent({ composition, ports, from, scope }: {
  readonly composition: Composition; readonly ports: Ports; readonly from: string; readonly scope: string
}) {
  const source = parseOutJack(from)!
  const input = composition.patch.cables.filter(c =>
    c.fromJack === from || (verifierInput(from, ports) && c.fromJack === ports.verdictSource)
    || (source.port.kind === 'verdict_stopped'
      && c.fromJack === outJack(moduleAddrKey(source.owner), 'verdict_rejected')))
  const parent = new Map<string, PatchbayCable>()
  for (const line of [...input]) {
    const next = parseInJack(line.toJack)?.target
    if (next?.kind !== 'utility') continue
    const branch = source.port.kind === 'verdict_approved' ? verdictBranch.approved : verdictBranch.rejected
    const output = outJack(moduleAddrKey(next), `branch:${branch}`)
    for (const cable of composition.patch.cables.filter(c => c.fromJack === output)) {
      parent.set(cable.id, line)
      input.push(cable)
    }
  }
  const gates = input.flatMap(c => gateLeaves(c.gate))
  const watch = [...new Set(gates.flatMap(g => g.kind === 'goal_phase' ? [g.goalId] : []))]
  const idle = gates.some(g => g.kind === 'group_has_idle')
  const [availability, setAvailability] = useState('current')
  const [phases, setPhases] = useState(() => new Map(watch.map(id => [id, DEFAULT_GOAL_PHASE] as [string, string])))
  const linked = input.some(c => parseFilterExpr(c.whenFilter).kind === 'goal')
  const [goal, setGoal] = useState(linked ? scope : '')
  const groups = availability === 'unknown' ? [] : availability === 'current' ? ports.groups
    : ports.groups.map(group => ({ ...group, members: group.members.map(m => ({ ...m, status: 'BUSY' as const })) }))
  const show = (cable: PatchbayCable, id: string) => {
    const filter = parseFilterExpr((parent.get(cable.id) ?? cable).whenFilter)
    const state = filter.kind === 'goal' && filter.value !== id ? 'outside'
      : filter.kind !== 'goal' && filter.kind !== 'any' ? 'dynamic'
      : evaluateGateState(cable.gate, { groups, goalPhases: phases, approvalClear: 'dynamic' })
    return html`
      <div className="pb-trial-decision">
        <small>${id ? `목표 ${id}` : linked ? '목표 연결 없음' : '선택한 출력'}</small>
        <b data-effect=${state} className=${state === 'open' ? 'pb-trial-next' : 'pb-recipe-warn'}>${labels[state]}</b>
      </div>
    `
  }
  return html`
    <div className="pb-recipe-controls">
      ${linked && html`<label>사건에 연결한 목표
        <select data-testid="recipe-trial-goal" value=${goal} onChange=${(e: Change) => setGoal(e.currentTarget.value)}>
          <option value="">목표 연결 없음</option>
          ${[...ports.goals].map(id => html`<option key=${id} value=${id}>${id}</option>`)}
        </select>
      </label>`}
      ${idle && html`<label>그룹 대기 인원
        <select data-testid="recipe-trial-idle" value=${availability}
          onChange=${(e: Change) => setAvailability(e.currentTarget.value)}>
          <option value="current">예시 명단 사용</option>
          <option value="busy">모두 작업 중</option>
          <option value="unknown">명단 확인 불가</option>
        </select>
      </label>`}
      ${watch.map(id => html`<label key=${id}>목표 ${id}의 상태
        <select value=${phases.get(id) ?? ''} onChange=${(e: Change) => {
          const next = new Map(phases)
          if (e.currentTarget.value) next.set(id, e.currentTarget.value)
          else next.delete(id)
          setPhases(next)
        }}>
          <option value="">상태 확인 불가</option>
          ${GOAL_PHASE_OPTIONS.map(p => html`<option key=${p.value} value=${p.value}>${p.label}</option>`)}
        </select>
      </label>`)}
    </div>
    <p>이 예시의 목표 범위, 판정 분기와 통과 조건만 계산합니다. 서버 판정과 수신자 배정은 포함하지 않습니다.</p>
    <section aria-live="polite" className="pb-trial-results" data-testid="recipe-conditions">
      ${input.map(cable => html`
        <div className="pb-trial-row" key=${cable.id} data-cable=${cable.id}>
          <${TrialRoute} cable=${cable} composition=${composition} ports=${ports} />
          <div className="pb-trial-pair">${show(cable, goal)}${goal && show(cable, '')}</div>
        </div>
      `)}
    </section>
  `
}
