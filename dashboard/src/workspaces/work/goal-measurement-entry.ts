import { useRef, type ChangeEvent, type ClipboardEvent } from 'react'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { ok } from '../../lib/result'
import { callMcpToolViaCore, type ExpectedWorkspace } from './types'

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

export interface MeasurementDraft {
  readonly revision: string
  readonly value: string
  readonly source: Source
  readonly evidence: Readonly<Partial<Record<Source['kind'], Entry>>>
}

export interface MeasurementRequest {
  readonly action: 'measure'
  readonly criterion_revision: string
  readonly observed_value: string
  readonly evidence: string
}

export async function recordMeasurement(goalId: string, input: MeasurementRequest, workspace: ExpectedWorkspace) {
  const result = await callMcpToolViaCore('masc_goal_measure', {
    goal_id: goalId,
    criterion_revision: input.criterion_revision,
    observed_value: input.observed_value,
    evidence: input.evidence,
    expected_workspace: workspace,
  })
  return result.ok ? ok(result.value.parsed) : result
}

// The record and the Goal come from the same transaction. Its phase may have
// changed after the page was read, without changing the success criterion.
export function measured(raw: unknown, goalId: string, sent: MeasurementRequest): boolean {
  if (!isRecord(raw) || raw.status !== 'ok' || raw.measurement_status !== 'reported_only'
      || raw.completion_effect !== 'unchanged') return false
  const goal = raw.goal_at_recording
  const row = raw.measurement
  return isRecord(goal) && goal.id === goalId && goal.criterion_revision === sent.criterion_revision
    && isRecord(row) && row.goal_id === goalId && row.criterion_revision === sent.criterion_revision
    && row.observed_value === sent.observed_value && row.evidence === sent.evidence
    && [row.id, row.actor, row.recorded_at].every(s => typeof s === 'string' && s.trim().length > 0)
}

interface Props {
  readonly revision: string | null
  readonly draft: MeasurementDraft | null
  readonly setDraft: (draft: MeasurementDraft | null) => void
  readonly current: boolean
  readonly busy: boolean
  readonly request: (input: MeasurementRequest) => void
}

export function GoalMeasurementEntry({ revision, draft, setDraft, current, busy, request }: Props) {
  const changed = draft !== null && draft.revision !== revision
  const disabled = busy || !current || !revision?.trim() || changed
  const value = draft?.value ?? ''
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
    if (!disabled && revision) setDraft({ revision, value, source, evidence: entries, ...fields })
  }
  const changeEntry = (next: Entry) => edit({ evidence: { ...entries, [source.kind]: next } })
  const submit = () => {
    if (disabled || !revision || !value.trim() || !reference) return
    request({
      action: 'measure', criterion_revision: revision, observed_value: value.trim(),
      evidence: reference,
    })
  }

  return html`
    <details className="wk-form">
      <summary>측정값 기록</summary>
      <p className="wk-muted-sm">최근 측정에 값과 근거를 남깁니다. 목표 단계는 그대로입니다.</p>
      ${changed && html`<p role="alert">목표의 성공 기준이 바뀌었습니다. 이전 입력을 지우고 새 기준으로 다시 측정하세요.</p>`}
      <div className="wk-form-grid">
        <label className="wk-field">측정값
          <input className="wk-input" value=${value} disabled=${disabled}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => edit({ value: e.currentTarget.value })} />
        </label>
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
          disabled=${disabled || !value.trim() || !reference}>측정값 저장</button>
        ${draft && html`<button type="button" className="btn-ghost" disabled=${busy}
          onClick=${() => setDraft(null)}>측정 입력 지우기</button>`}
      </div>
    </details>
  `
}
