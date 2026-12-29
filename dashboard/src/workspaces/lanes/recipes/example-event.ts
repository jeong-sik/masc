import { useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { DEFAULT_GOAL_PHASE, GOAL_PHASE_OPTIONS, type PatchbayCable } from '../../../patchbay/patchbay-model'
import { examplePaths, type Availability } from './example-paths'
import type { Ports } from './ports'
import { TrialRoute } from './trial-results'
import type { Composition } from './wiring'

type Change = ChangeEvent<HTMLSelectElement>
const labels = { open: '열림', closed: '닫힘', dynamic: '판정 보류', outside: '목표 범위 밖' }

export function ExampleEvent({ composition, ports, from, scope, initialAvailability = 'current' }: {
  readonly composition: Composition; readonly ports: Ports; readonly from: string; readonly scope: string
  readonly initialAvailability?: Availability
}) {
  const { input, watch, idle, linked, decide } = examplePaths(composition, ports, from)
  const [availability, setAvailability] = useState(initialAvailability)
  const [phases, setPhases] = useState(() => new Map(watch.map(id => [id, DEFAULT_GOAL_PHASE] as [string, string])))
  const [goal, setGoal] = useState(linked ? scope : '')
  const decision = decide(availability, phases)
  const show = (cable: PatchbayCable, id: string) => {
    const state = decision(cable, id)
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
          onChange=${(e: Change) => {
            const value = e.currentTarget.value
            if (value === 'unknown' || value === 'current' || value === 'busy') setAvailability(value)
          }}>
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
    ${idle && availability === 'unknown' && html`
      <p>대기 인원을 확인할 수 없습니다. 조건을 알 수 없으면 대체 경로도 열리지 않습니다. 서버에서는 수신 후보가 있을 때만 보류 기록이 생깁니다.</p>
    `}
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
