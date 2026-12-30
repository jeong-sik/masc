import { useId, useLayoutEffect, useRef, useState, type FormEvent } from 'react'
import { html } from '../../../lib/html'
import { TrialRoute } from '../recipes/trial-results'
import { grade, ports, signalNote, type Activity } from './activity'
import { signalLabel } from './trace'

const reason = {
  open: '열림 · 신호와 조건이 맞습니다.',
  closed: '닫힘 · 대기 인원 조건에 맞지 않습니다.',
  dynamic: '보류 · 조건을 확인할 수 없습니다.',
  'links-unread': '보류 · 목표 연결을 읽지 못했습니다.',
  outside: '제외 · 이 사건에는 지정한 목표가 없습니다.',
  other: '제외 · 이 선이 받는 신호가 다릅니다.',
  upstream: '분기 입구에서 멈춰 이 선까지 오지 않았습니다.',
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
  compare,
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
  readonly compare: () => void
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
        <strong>${signalLabel(task, ports)}</strong>
        ${task.linked && html`<small>${task.goal ? '연결된 목표 · ' + task.goal : '목표 연결 없음'}</small>`}
        ${task.availability === 'busy' && html`<small>모든 그룹 구성원이 작업 중</small>`}
        ${task.availability === 'unknown' && html`<small>그룹 명단 확인 불가</small>`}
      </div>
      <fieldset>
        <legend>열리는 알림 경로를 모두 고르세요</legend>
        ${task.switchInput && task.selections.scope && html`<p>판정 분기 입구에도 ${task.selections.scope} 목표 필터가 있습니다.</p>`}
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
        <div ref=${report} className="pc-answer pc-stack" role="status" tabIndex=${-1} data-part="result" data-passed=${result.passed}>
          <strong>${result.passed ? '정답입니다.' : '아래 해설을 읽고 선택을 바꿔 다시 풀어 보세요.'}</strong>
          <p><b>${result.match ? '경로 정답' : '경로 다시 보기'}</b> ·
            ${task.rows.filter(r => r.state === 'open').map(row => row.role).join(' · ') || '열리는 경로 없음'}
          </p>
          <p>${signalNote(task.signal)}</p>
          ${lesson && html`<p><b>${result.judgment ? '판단 정답' : '판단 다시 보기'}</b> · ${lesson.why}</p>`}
        </div>
      `}
      ${checked && html`<div className="pc-actions">
        <button type="button" className="pb-btn" onClick=${compare}>배선도에서 조건 비교 ↑</button>
        <small>비교해도 내 답과 진도는 그대로입니다.</small>
      </div>`}
    </form>
  `
}
