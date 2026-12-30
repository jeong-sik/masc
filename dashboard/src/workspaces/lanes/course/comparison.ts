import { useMemo, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import type { Availability } from '../recipes/example-paths'
import { ports, signalNote, type Activity } from './activity'
import { PatchDiagram, verdictMeta } from './diagram'
import { signalLabel, traceEvent, type PathState } from './trace'

type Change = ChangeEvent<HTMLSelectElement>

function explanation(trace: Activity, state: PathState) {
  switch (state) {
    case 'open': return '이 신호를 받고 모든 조건을 통과합니다. 실제 수신 여부는 따로 확인해야 합니다.'
    case 'closed': return '그룹의 대기 인원 조건이 맞지 않습니다.'
    case 'other': return '선택한 신호가 이 선으로 들어오지 않습니다.'
    case 'outside': return trace.goal ? '연결된 목표가 이 선의 범위와 다릅니다.' : '이 사건에 연결된 목표가 없습니다.'
    case 'dynamic': return trace.goal === null && trace.linked
      ? '목표 연결을 읽지 못해 통과 조건을 검사하기 전에 멈춥니다.'
      : '명단을 읽지 못하면 대기 인원이 있는지 알 수 없습니다. 반대 조건도 보류합니다.'
    case 'upstream': return '판정 분기 입구에서 신호가 멈춰 이 갈래에는 도달하지 않습니다.'
  }
}

// Compare by cable identity, including the Switch input, without treating
// a click on a preview as an answer to the original question.
function decisions(trace: Activity) {
  const entry = trace.switchInput
  return entry ? [{ ...entry, role: '판정 분기 입구' }, ...trace.rows] : trace.rows
}

function summary(trace: Activity) {
  if (!trace.incoming.size) return '이 신호를 받는 선이 없습니다. 같은 모듈에서 나온 신호라도 연결된 출력이 다릅니다.'
  if (trace.linked && trace.goal === null) return '목표 연결을 읽지 못했습니다. 연결이 없다고 단정할 수 없어 범위 판정을 보류합니다.'
  if (trace.linked && trace.goal !== trace.selections.scope) return trace.goal
    ? '다른 목표에 연결된 사건입니다. 이 목표 범위를 지정한 선은 건너뜁니다.'
    : '목표 연결이 없는 사건입니다. 목표를 지정한 선은 건너뜁니다.'
  if (trace.availability === 'unknown' && trace.rows.some(row => row.state === 'dynamic')) {
    return '명단을 읽지 못한 그룹은 대기 조건과 반대 조건을 모두 보류합니다. 다른 선은 따로 판단합니다.'
  }
  return signalNote(trace.signal)
}

export function Comparison({ task, back }: { readonly task: Activity; readonly back: () => void }) {
  const initial = task.events.get(task.from)!
  const [event, setEvent] = useState(initial)
  const [availability, setAvailability] = useState(task.availability)
  const [goal, setGoal] = useState(task.goal)
  const [pin, inspect] = useState<string | null>(null)
  const [hover, point] = useState<string | null>(null)
  const preview = useMemo(() => ({
    ...task, ...traceEvent(task.built, ports, event, goal, availability),
  }), [task, event, goal, availability])
  const baseline = new Map(decisions(task).map(row => [row.cable.id, row.state]))
  const before = (id: string) => baseline.get(id)!
  const rows = decisions(preview)
  const focused = rows.find(row => row.cable.id === pin)
  const reason = focused && explanation(preview, focused.state)
  const active = new Set(pin ? [pin] : [])
  const toggle = (id: string) => inspect(current => current === id ? null : id)
  const reset = () => {
    setEvent(initial)
    setGoal(task.goal)
    setAvailability(task.availability)
    inspect(null)
    point(null)
  }
  const groups = [...task.idleGroups].map(id => ports.names.get(id) ?? id).join(' · ')
  const rosters: Record<Availability, string> = {
    current: '대기 인원 있음', busy: '모두 작업 중', unknown: `${groups} 명단 확인 불가`,
  }
  const opened = preview.rows.filter(row => row.state === 'open').map(row => row.role)
  return html`
    <section className="pc-compare pc-stack" aria-label="조건 비교" tabIndex=${-1} data-part="compare">
      <div className="pc-box pc-stack">
        <div className="pc-actions">
          <h3>조건 비교</h3>
          <button className="pb-btn" type="button" onClick=${reset}>문제 조건 복원</button>
          <button className="pb-btn" type="button" onClick=${back}>내 답으로 돌아가기 ↓</button>
        </div>
        <p>같은 배선에 다른 사건을 넣어 보세요. 각 선의 결과는 <b>문제 조건 → 지금 조건</b> 순서입니다. 내 답과 진도는 그대로 유지됩니다.</p>
        <div className="pc-controls">
          <label>신호
            <select data-testid="course-event" value=${event.from} onChange=${(e: Change) => {
              const choice = task.events.get(e.currentTarget.value)
              if (choice) setEvent(choice)
            }}>
              ${[...task.events.values()].map(choice => html`
                <option key=${choice.from} value=${choice.from}>${signalLabel(choice, ports)}</option>
              `)}
            </select>
          </label>
          ${preview.linked && html`<label>사건에 연결한 목표
            <select data-testid="course-goal" value=${goal ?? 'unread'} onChange=${(e: Change) => {
              const value = e.currentTarget.value
              if (value === 'unread') setGoal(null)
              else if (value === '' || value === 'elsewhere' || value === task.selections.scope) setGoal(value)
            }}>
              <option value=${task.selections.scope}>${task.selections.scope}</option>
              <option value="">목표 연결 없음</option>
              <option value="elsewhere">다른 목표</option>
              <option value="unread">목표 연결 확인 불가</option>
            </select>
          </label>`}
          ${groups && html`<label>그룹 대기 인원
            <select data-testid="course-roster" value=${availability} onChange=${(e: Change) => {
              const value = e.currentTarget.value
              if (value === 'unknown' || value === 'current' || value === 'busy') setAvailability(value)
            }}>
              ${Object.entries(rosters).map(([id, label]) => html`<option key=${id} value=${id}>${label}</option>`)}
            </select>
          </label>`}
        </div>
        <div aria-live="polite" aria-atomic="true" className="pc-changes">
          <strong>열리는 경로 · ${opened.join(' · ') || '없음'}</strong>
          <p>${summary(preview)}</p>
        </div>
        <div className="pc-deltas" aria-label="문제에서 지금 조건으로" role="group">
          ${rows.map(({ cable, role, state }) => html`
            <button key=${cable.id} className="pc-delta" type="button" data-cable-id=${cable.id}
              data-before=${before(cable.id)} data-after=${state} aria-pressed=${pin === cable.id}
              data-highlighted=${hover === cable.id || undefined}
              onClick=${() => toggle(cable.id)}
              onMouseEnter=${() => point(cable.id)} onMouseLeave=${() => point(null)}
              onFocus=${() => point(cable.id)} onBlur=${() => point(null)}>
              <strong>${role}</strong>
              <span>
                ${before(cable.id) !== state && html`<span>${verdictMeta[before(cable.id)].label} → </span>`}
                <b>${verdictMeta[state].label}</b>${before(cable.id) === state && ' 유지'}
              </span>
            </button>
          `)}
        </div>
        <p aria-live="polite">${focused
          ? html`<b>${focused.role}</b> · ${reason}`
          : '위의 결과나 배선도에서 선을 선택하면 판정 이유를 볼 수 있습니다.'}</p>
      </div>
      <${PatchDiagram} task=${preview} checked=${true} selected=${active} selectionNote=${reason}
        hoveredCableId=${hover ?? pin} onToggleCable=${toggle} onHoverCable=${point} />
      <button className="pb-btn" type="button" onClick=${back}>비교 마치고 내 답 보기 ↓</button>
    </section>
  `
}
