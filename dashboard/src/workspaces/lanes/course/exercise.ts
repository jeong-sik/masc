import { useId, useLayoutEffect, useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { html } from '../../../lib/html'
import { shortJackLabel } from '../../../patchbay/patchbay-model'
import { events, type Signal } from '../recipes/catalog'
import { ExampleEvent } from '../recipes/example-event'
import { TrialRoute } from '../recipes/trial-results'
import { grade, ports, signalNote, type Activity } from './activity'

const reason = {
  open: '열림 · 신호와 조건이 맞습니다.',
  closed: '닫힘 · 대기 인원 조건에 맞지 않습니다.',
  dynamic: '보류 · 조건을 확인할 수 없습니다.',
  outside: '제외 · 이 사건에는 지정한 목표가 없습니다.',
  other: '제외 · 이 선이 받는 신호가 다릅니다.',
}

function signalLabel(from: string, signal: Signal) {
  const label = shortJackLabel(from, ports.names)
  return signal === 'reviews' || signal === 'output' || signal === 'acted' ? `${events[signal]} · ${label}` : label
}

function Compare({ task }: { readonly task: Activity }) {
  const [source, setSource] = useState(task.from)
  const signals = new Map(task.selections.routes.map(row => [row.source, row.signal]))
  return html`
    <section className="pc-box pc-stack pc-compare" aria-label="조건 비교">
      <h3>같은 배선에 다른 사건을 넣어 보세요</h3>
      <p>조건을 바꿔도 위 문제의 답과 진도는 바뀌지 않습니다.</p>
      <label>신호
        <select value=${source} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setSource(e.currentTarget.value)}>
          ${[...signals].map(([id, signal]) => html`<option key=${id} value=${id}>${signalLabel(id, signal)}</option>`)}
        </select>
      </label>
      <${ExampleEvent} key=${source} composition=${task.built} ports=${ports} from=${source}
        scope=${source === task.from ? task.goal : task.selections.scope} initialAvailability=${task.availability} />
    </section>
  `
}

export function Exercise({
  task,
  selected,
  none,
  checked,
  hoveredCableId,
  onToggleCable,
  onToggleNone,
  onHoverCable,
  onCheckedChange,
  complete,
}: {
  readonly task: Activity
  readonly selected: ReadonlySet<string>
  readonly none: boolean
  readonly checked: boolean
  readonly hoveredCableId: string | null
  readonly onToggleCable: (cableId: string) => void
  readonly onToggleNone: () => void
  readonly onHoverCable: (cableId: string | null) => void
  readonly onCheckedChange: (checked: boolean) => void
  readonly complete: () => void
}) {
  const { lesson } = task
  const prefix = useId()
  const [answer, setAnswer] = useState<number | null>(null)
  const report = useRef<HTMLDivElement>(null)
  const ready = (none || !!selected.size) && (!lesson || answer !== null)
  const result = grade(task, selected, none, answer)
  const submit = (event: FormEvent) => {
    event.preventDefault()
    if (!ready) return
    onCheckedChange(true)
    if (result.passed) complete()
  }
  useLayoutEffect(() => {
    if (checked) report.current?.focus()
  }, [checked])

  return html`
    <form className="pc-box pc-stack" aria-label="경로 예측" data-part="question" tabIndex=${-1}
      onSubmit=${submit} onChange=${() => onCheckedChange(false)}>
      <div className="pc-signal">
        <span>들어온 신호</span>
        <strong>${signalLabel(task.from, task.signal)}</strong>
        ${task.linked && html`<small>${task.goal ? '연결된 목표 · ' + task.goal : '목표 연결 없음'}</small>`}
        ${task.availability === 'busy' && html`<small>모든 그룹 구성원이 작업 중</small>`}
      </div>
      <fieldset>
        <legend>열리는 알림 경로를 모두 고르세요</legend>
        ${task.selections.split && html`<p>판정 분기 입구에도 rollout 목표 필터가 있습니다.</p>`}
        ${task.rows.map(({ cable, role, state }) => html`
          <label
            className="pc-choice"
            key=${cable.id}
            data-cable-id=${cable.id}
            data-highlighted=${hoveredCableId === cable.id ? 'true' : undefined}
            onMouseEnter=${() => onHoverCable(cable.id)}
            onMouseLeave=${() => onHoverCable(null)}
            onFocus=${() => onHoverCable(cable.id)}
            onBlur=${() => onHoverCable(null)}
          >
            <input type="checkbox" checked=${selected.has(cable.id)} aria-label=${role} aria-describedby=${prefix + cable.id}
              onChange=${() => onToggleCable(cable.id)} />
            <span id=${prefix + cable.id}>
              <${TrialRoute} cable=${cable} composition=${task.built} ports=${ports} />
              ${checked && html`<small data-effect=${state}>${reason[state]}</small>`}
            </span>
          </label>
        `)}
        <label className="pc-choice">
          <input type="checkbox" checked=${none} onChange=${onToggleNone} />
          열리는 경로 없음
        </label>
      </fieldset>
      ${lesson && html`<fieldset>
        <legend>${lesson.question}</legend>
        ${lesson.options.map((option, i) => html`
          <label className="pc-choice" key=${i}>
            <input type="radio" name="judgment" checked=${answer === i} onChange=${() => setAnswer(i)} />
            ${option}
          </label>
        `)}
      </fieldset>`}
      <button type="submit" className="pb-btn pb-btn--primary" disabled=${!ready || checked}>정답과 해설 확인</button>
      ${!ready && html`<small>${lesson ? '경로와 판단을 모두 선택하세요.' : '열리는 선이 없을 때도 선택해 주세요.'}</small>`}
      ${checked && html`
        <div ref=${report} className="pc-answer pc-stack" role="status" tabIndex=${-1} data-passed=${result.passed}>
          <strong>${result.passed ? '정답입니다.' : '아래 해설을 읽고 선택을 바꿔 다시 풀어 보세요.'}</strong>
          <p><b>${result.match ? '경로 정답' : '경로 다시 보기'}</b> ·
            ${task.rows.filter(r => r.state === 'open').map(row => row.role).join(' · ') || '열리는 경로 없음'}
          </p>
          <p>${signalNote(task.signal)}</p>
          ${lesson && html`<p><b>${result.judgment ? '판단 정답' : '판단 다시 보기'}</b> · ${lesson.why}</p>`}
        </div>
      `}
    </form>
    ${checked && html`<${Compare} task=${task} />`}
  `
}
