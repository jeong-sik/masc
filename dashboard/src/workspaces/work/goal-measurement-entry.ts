import { useRef, type ChangeEvent, type ClipboardEvent } from 'react'
import { decodeFailed } from '../../core/transport'
import { runOutboxMutation } from '../../core/mutation-outbox'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { err, ok, type Result } from '../../lib/result'
import type { ExpectedWorkspace } from './types'
import { confirmedGoalCall } from './goal-tool-write'

const sources = [
  { kind: 'note', label: '근거 메모' },
  { kind: 'board', label: 'Board 글 ID' },
  { kind: 'task', label: '근거로 쓸 할 일 ID' },
  { kind: 'artifact', label: '산출물 상대 경로' },
] as const

type Source = typeof sources[number]
interface Entry {
  readonly text: string
  readonly literal: boolean
}

// A tag with nothing after it can occur while the name is being edited.
function taggedPayload(source: Source, raw: string): string | null {
  if (source.kind === 'note') return null
  const text = raw.trim()
  const colon = text.indexOf(':')
  return colon >= 0 && text.slice(0, colon) === source.kind
    ? text.slice(colon + 1).trim()
    : null
}

type Mode = 'text' | 'value' | 'unavailable'
interface PeriodDraft {
  readonly start: string
  readonly end: string
  readonly source: string
  readonly scope: string
  readonly number: string
  readonly reason: string
}

const emptyPeriod: PeriodDraft = { start: '', end: '', source: '', scope: '', number: '', reason: '' }

export interface MeasurementDraft {
  readonly revision: string
  readonly value: string
  readonly mode: Mode
  readonly period: PeriodDraft
  readonly source: Source
  readonly evidence: Readonly<Partial<Record<Source['kind'], Entry>>>
}

type QuantityWindow = {
  readonly start_at: string
  readonly end_at: string
  readonly unit: string
  readonly source: string
  readonly scope: string
} & ({ readonly value: number } | { readonly unavailable_reason: string })

type Reading = { readonly observed_value: string } | { readonly window: QuantityWindow }

export type MeasurementRequest = Reading & {
  readonly action: 'measure'
  readonly criterion_revision: string
  readonly evidence: string
}

// datetime-local supplies a wall time. The measurement form labels it UTC,
// so a reader in a different timezone submits the same absolute boundaries.
function utcBoundary(input: string): string | null {
  if (!input) return null
  const instant = new Date(input + 'Z')
  if (!Number.isFinite(instant.getTime()) || instant.getUTCMilliseconds() !== 0) return null
  return instant.toISOString().slice(0, -5) + 'Z'
}

// A partially filled form is quiet. A complete but invalid interval has one
// diagnosis for the alert, the disabled button and the submit handler.
function readingFor(mode: Mode, value: string, period: PeriodDraft, unit: string | null): Result<Reading | null, string> {
  if (mode === 'text') return ok(value.trim() ? { observed_value: value.trim() } : null)
  if (!period.start || !period.end) return ok(null)
  const start_at = utcBoundary(period.start)
  const end_at = utcBoundary(period.end)
  if (!start_at || !end_at) return err('시작 시각과 종료 시각을 초 단위까지 입력하세요.')
  if (end_at <= start_at) return err('종료 시각을 시작 시각보다 뒤로 설정하세요.')
  const source = period.source.trim()
  const scope = period.scope.trim()
  if (!unit || !source || !scope) return ok(null)
  const common = { unit, start_at, end_at, source, scope }
  if (mode === 'unavailable') {
    const unavailable_reason = period.reason.trim()
    return ok(unavailable_reason ? { window: { ...common, unavailable_reason } } : null)
  }
  const n = Number(period.number)
  return ok(period.number.trim() && Number.isFinite(n) ? { window: { ...common, value: n } } : null)
}

function sameReading(row: Record<string, unknown>, sent: Reading) {
  if ('observed_value' in sent) return !('window' in row) && row.observed_value === sent.observed_value
  const actual = row.window
  const expected = Object.entries(sent.window)
  return !('observed_value' in row) && isRecord(actual) && Object.keys(actual).length === expected.length
    && expected.every(([key, value]) => actual[key] === value)
}

export async function recordMeasurement(goalId: string, input: MeasurementRequest, workspace: ExpectedWorkspace) {
  const payload = {
    goal_id: goalId,
    criterion_revision: input.criterion_revision,
    ...('window' in input ? { window: input.window } : { observed_value: input.observed_value }),
    evidence: input.evidence,
    expected_workspace: workspace,
  }
  return runOutboxMutation<{ action: 'measure' }>(
    {
      domain: 'goal',
      actionKind: 'goal_measure',
      targetId: goalId,
      expectedRevision: input.criterion_revision,
      payload,
    },
    async () => {
      const result = await confirmedGoalCall('masc_goal_measure', payload)
      if (!result.ok) return result
      return measured(result.value.data, goalId, input)
        ? ok({ action: 'measure' as const })
        : err(decodeFailed('저장 결과를 확인하지 못했습니다. 다시 보내기 전에 최근 측정을 확인하세요.'))
    },
  )
}

// The record and the Goal come from the same transaction. Its phase may have
// changed after the page was read, without changing the success criterion.
function measured(raw: unknown, goalId: string, sent: MeasurementRequest): boolean {
  if (!isRecord(raw) || raw.status !== 'ok' || raw.measurement_status !== 'reported_only'
    || 'error' in raw || 'error_code' in raw
    || ('ok' in raw && raw.ok !== true) || ('success' in raw && raw.success !== true)
      || raw.completion_effect !== 'unchanged') return false
  const goal = raw.goal_at_recording
  const row = raw.measurement
  return isRecord(goal) && goal.id === goalId && goal.criterion_revision === sent.criterion_revision
    && isRecord(row) && row.goal_id === goalId && row.criterion_revision === sent.criterion_revision
    && sameReading(row, sent) && row.evidence === sent.evidence
    && [row.id, row.actor, row.recorded_at].every(s => typeof s === 'string' && s.trim().length > 0)
}

interface Props {
  readonly unit: string | null
  readonly revision: string | null
  readonly draft: MeasurementDraft | null
  readonly setDraft: (draft: MeasurementDraft | null) => void
  readonly current: boolean
  readonly busy: boolean
  readonly request: (input: MeasurementRequest) => void
}

export function GoalMeasurementEntry({ revision, unit, draft, setDraft, current, busy, request }: Props) {
  const changed = draft !== null && draft.revision !== revision
  const disabled = busy || !current || !revision?.trim() || changed
  const value = draft?.value ?? ''
  const mode = draft?.mode ?? 'text'
  const period = draft?.period ?? emptyPeriod
  const candidate = readingFor(mode, value, period, unit)
  const reading = candidate.ok ? candidate.value : null
  const source = draft?.source ?? sources[0]
  const entries: MeasurementDraft['evidence'] = draft?.evidence ?? {}
  const entry = entries[source.kind] ?? { text: '', literal: false }
  // The paste event has the old selection. Only the subsequent input
  // confirms a replacement. Leave the clipboard and undo stack to the browser.
  const replacing = useRef<Entry | null>(null)
  const tagged = taggedPayload(source, entry.text)
  const payload = tagged !== null && !entry.literal ? tagged : entry.text.trim()
  const reference = payload ? `${source.kind}:${payload}` : null
  const edit = (fields: Partial<Omit<MeasurementDraft, 'revision'>>) => {
    if (!disabled && revision) setDraft({ revision, value, mode, period, source, evidence: entries, ...fields })
  }
  const editPeriod = (key: keyof PeriodDraft) => (e: ChangeEvent<HTMLInputElement>) =>
    edit({ period: { ...period, [key]: e.currentTarget.value } })
  const changeEntry = (next: Entry) => edit({ evidence: { ...entries, [source.kind]: next } })
  const submit = () => {
    if (disabled || !revision || !reading || !reference) return
    request({
      action: 'measure', criterion_revision: revision, ...reading,
      evidence: reference,
    })
  }

  return html`
    <details className="wk-form">
      <summary>측정값 기록</summary>
      <p className="wk-muted-sm">최근 측정에 값과 근거를 남깁니다. 목표 단계는 그대로입니다.</p>
      ${changed && html`<p role="alert">목표의 성공 기준이 바뀌었습니다. 이전 입력을 지우고 새 기준으로 다시 측정하세요.</p>`}
      ${unit && html`
        <label className="wk-field">기록 방식
          <select className="wk-select" value=${mode} disabled=${disabled}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              const next = e.currentTarget.value
              if (next === 'text' || next === 'value' || next === 'unavailable') edit({ mode: next })
            }}>
            <option value="text">직접 기록</option>
            <option value="value">기간별 수치 · ${unit}</option>
            <option value="unavailable">기간별 미측정 사유</option>
          </select>
        </label>
      `}
      ${mode !== 'text' && html`
        <p className="wk-muted-sm">목표 단위는 ${unit}입니다. 이미 끝난 기간을 UTC로 입력하세요. 출처·집계 범위·길이가 같고 연속된 기간끼리 비교합니다.</p>
        <div className="wk-form-grid">
          <label className="wk-field">시작 시각 (UTC, 포함)
            <input type="datetime-local" step="1" className="wk-input" disabled=${disabled} value=${period.start}
              onChange=${editPeriod('start')} />
          </label>
          <label className="wk-field">종료 시각 (UTC, 제외)
            <input type="datetime-local" step="1" className="wk-input" disabled=${disabled} value=${period.end}
              onChange=${editPeriod('end')} />
          </label>
          <label className="wk-field">데이터 출처
            <input className="wk-input" placeholder="분석 도구와 보고서 이름" disabled=${disabled}
              value=${period.source} onChange=${editPeriod('source')} />
          </label>
          <label className="wk-field">집계 범위
            <input className="wk-input" placeholder="대상, 제외 조건, 집계 방식" disabled=${disabled}
              value=${period.scope} onChange=${editPeriod('scope')} />
          </label>
        </div>
        ${!candidate.ok && html`<p role="alert">${candidate.error}</p>`}
      `}
      <div className="wk-form-grid">
        ${mode === 'text' ? html`
          <label className="wk-field">측정값
            <input className="wk-input" value=${value} disabled=${disabled}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => edit({ value: e.currentTarget.value })} />
          </label>
        ` : mode === 'value' ? html`
          <label className="wk-field">측정값 (${unit})
            <input type="number" step="any" className="wk-input" value=${period.number} disabled=${disabled}
              onChange=${editPeriod('number')} />
          </label>
        ` : html`
          <label className="wk-field">미측정 사유
            <input className="wk-input" value=${period.reason} disabled=${disabled} onChange=${editPeriod('reason')} />
          </label>
        `}
        <label className="wk-field">근거 유형
          <select className="wk-select" value=${source.kind} disabled=${disabled}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              const next = sources.find(s => s.kind === e.currentTarget.value)
              if (next) edit({ source: next })
            }}>
            ${sources.map(s => html`<option key=${s.kind} value=${s.kind}>${s.label}</option>`)}
          </select>
        </label>
      </div>
      <label className="wk-field">${source.label}
        <textarea className="wk-textarea" rows="2" value=${entry.text} disabled=${disabled}
          onPaste=${(e: ClipboardEvent<HTMLTextAreaElement>) => {
            const { selectionStart, selectionEnd, value } = e.currentTarget
            replacing.current = selectionStart === 0 && selectionEnd === value.length ? entry : null
          }}
          onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => {
            const text = e.currentTarget.value
            const newReference = replacing.current === entry && e.nativeEvent instanceof InputEvent
              && e.nativeEvent.inputType === 'insertFromPaste'
            replacing.current = null
            changeEntry({ text, literal: entry.literal && !newReference && taggedPayload(source, text) !== null })
          }} />
      </label>
      ${tagged !== null && html`
        <div className="wk-muted-sm">
          ${source.kind !== 'board' && html`
            <label>
              <input type="checkbox" checked=${entry.literal} disabled=${disabled}
                onChange=${(e: ChangeEvent<HTMLInputElement>) =>
                  changeEntry({ ...entry, literal: e.currentTarget.checked })} />
              ${source.kind === 'task' ? 'task:까지 ID에 포함' : 'artifact:까지 경로에 포함'}
            </label>
          `}
          <div>${reference ? `기록할 근거 · ${reference}` : '참조할 ID나 경로를 적으세요.'}</div>
        </div>
      `}
      <div className="wk-actions">
        <button type="button" className="btn-primary" onClick=${submit}
          disabled=${disabled || !reading || !reference}>측정값 저장</button>
        ${draft && html`<button type="button" className="btn-ghost" disabled=${busy}
          onClick=${() => setDraft(null)}>측정 입력 지우기</button>`}
      </div>
    </details>
  `
}
