import type { SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { newWhenEdit, type WhenEdit } from '../work/schedule-when'

const formats = [
  { mode: 'mixed', name: '섞어 풀기', hint: '새 자료와 아직 헷갈리는 내용을 선택형과 서술형으로 풉니다.' },
  { mode: 'quick', name: '한 가지 고르기', hint: '선택지 하나를 고릅니다. 제출하면 바로 채점합니다.' },
  { mode: 'explain', name: '직접 설명하기', hint: '왜 바뀌었는지 내 말로 씁니다. 채점 모델의 판정을 기다립니다.' },
  { mode: 'review', name: '오답 다시 풀기', hint: '틀리거나 건너뛴 문제 중 정리 노트가 있는 문항을 당시 노트와 함께 다시 풉니다.' },
] as const
export type StudyMode = typeof formats[number]['mode']

export interface StudyPlan {
  readonly mode: StudyMode
  readonly questions: string
  readonly windowHours: string
}

export const starterPlan: StudyPlan = { mode: 'mixed', questions: '3', windowHours: '24' }

export function studyTime(now: number, zone: string): WhenEdit {
  const initial = newWhenEdit(now)
  // The server checks the region. Missing browser rules only prevent a preview.
  const weekly = { ...initial.draft.weekly, zone }
  return { ...initial, draft: { ...initial.draft, kind: 'weekly', weekly } }
}

const positive = (n: unknown): n is number => typeof n === 'number' && Number.isSafeInteger(n) && n > 0

/** Stay in the general action editor when we could not round-trip every field. */
export function storedPlan(raw: unknown): StudyPlan | null {
  if (!isRecord(raw) || raw.kind !== 'compose' || !positive(raw.questions)) return null
  if (Object.keys(raw).some((key) => !['kind', 'questions', 'mode', 'initial_window_hours'].includes(key))) return null
  const mode = raw.mode === undefined ? 'mixed' : formats.find((entry) => entry.mode === raw.mode)?.mode
  const hours = raw.initial_window_hours
  if (!mode || (hours !== undefined && (mode === 'review' || !positive(hours)))) return null
  return { mode, questions: String(raw.questions), windowHours: hours === undefined ? '' : String(hours) }
}

export function studyAction(plan: StudyPlan): Result<Record<string, unknown>, string> {
  const questions = Number(plan.questions)
  if (!positive(questions)) return err('문제 수는 1 이상의 정수로 적어 주세요.')
  const action = { kind: 'compose', mode: plan.mode, questions }
  if (plan.mode === 'review' || plan.windowHours.trim() === '') return ok(action)
  const hours = Number(plan.windowHours)
  if (!positive(hours)) return err('처음 읽을 시간은 1 이상의 정수로 적어 주세요.')
  return ok({ ...action, initial_window_hours: hours })
}

export function describePlan(plan: StudyPlan) {
  const heading = formats.find((entry) => entry.mode === plan.mode)?.name
  return `${heading} · 최대 ${plan.questions}문제${plan.mode !== 'review' && plan.windowHours ? ` · 첫 ${plan.windowHours}시간` : ''}`
}

export function StudyPlanFields({ plan, disabled, onChange, scheduled = false }: {
  scheduled?: boolean
  plan: StudyPlan
  disabled: boolean
  onChange: (plan: StudyPlan) => void
}) {
  return html`
    <fieldset className="study-setup" disabled=${disabled}>
      <legend>${scheduled ? '예약할 문제' : '출제 방식'}</legend>
      <div className="study-switch study-modes">
        ${formats.map(({ mode, name }) => html`
          <button key=${mode} type="button" aria-pressed=${plan.mode === mode}
            onClick=${() => onChange({ ...plan, mode })}>${name}</button>
        `)}
      </div>
      <small>${formats.find((entry) => entry.mode === plan.mode)?.hint}</small>
      ${plan.mode !== 'review' && html`<small>허용한 자료를 주제별 노트로 정리한 뒤 그 범위에서만 출제합니다. 풀이 중에도 노트를 열 수 있습니다.</small>`}
      <div className="study-switch">
        <label>문제 수
          <input type="number" min="1" step="1" inputMode="numeric" value=${plan.questions}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => onChange({ ...plan, questions: e.currentTarget.value })} />
        </label>
        ${plan.mode !== 'review' && html`
          <label>처음 읽을 기간 (시간)
            <input type="number" min="1" step="1" inputMode="numeric" value=${plan.windowHours}
              placeholder="시작 시점부터"
              onInput=${(e: SyntheticEvent<HTMLInputElement>) => onChange({ ...plan, windowHours: e.currentTarget.value })} />
          </label>
        `}
      </div>
      ${plan.mode !== 'review' && html`<small>처음에만 지정한 시간만큼 거슬러 읽습니다. 이후에는 자료별로 지난번에 읽은 곳부터 이어갑니다.</small>`}
    </fieldset>
  `
}
