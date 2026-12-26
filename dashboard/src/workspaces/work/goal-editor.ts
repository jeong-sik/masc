import { useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import { authSession, canWriteWorkspaceContent, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { isImeComposing, preventRepeatedEnter } from '../../lib/keyboard'
import { isRecord } from '../../lib/type-guards'
import { useOneWrite } from '../../lib/use-request'
import {
  callMcpToolViaCore, readWorkspacePrecondition, toExpectedWorkspaceBody, validateGoalInput,
  type GoalFormFields, type GoalItem, type GoalMeasure,
} from './types'

type EditableGoal = Pick<GoalItem, 'id' | 'title' | 'procedure' | 'priority' | 'dueDate' | 'phase' | 'resumePhase'>
  & { readonly measure: GoalMeasure; readonly criterionRevision: string }

export function canEditGoal(goal: GoalItem): goal is GoalItem & EditableGoal {
  return goal.measure !== null && goal.criterionRevision !== null && goal.criterionRevision.trim() !== ''
}

export type GoalEditorTarget =
  | { kind: 'create'; id: string }
  | { kind: 'edit'; goal: EditableGoal }

interface Props {
  target: GoalEditorTarget
  epoch: number
  onClose: () => void
  onSaved: (id: string, title: string) => void
  onRefresh: () => void
}

type Draft = Omit<GoalFormFields, 'priority'> & { priority: string; dueDate: string }

function initialDraft(goal: EditableGoal | null): Draft {
  const measure = goal?.measure
  return {
    title: goal?.title ?? '',
    procedure: goal?.procedure ?? '',
    priority: String(goal?.priority ?? 2),
    dueDate: goal?.dueDate ?? '',
    measureKind: measure?.kind ?? 'done_when',
    condition: measure?.kind === 'done_when' ? measure.condition : '',
    noun: measure?.kind === 'count' ? measure.noun : '',
    total: measure?.kind === 'count' ? String(measure.total) : '1',
    direction: measure?.kind === 'quantity' ? measure.direction : 'at_least',
    target: measure?.kind === 'quantity' ? String(measure.target) : '1',
    unit: measure?.kind === 'quantity' ? measure.unit : '',
  }
}

function sameMeasure(left: GoalMeasure, right: GoalMeasure): boolean {
  switch (left.kind) {
    case 'done_when': return right.kind === 'done_when' && left.condition === right.condition
    case 'count': return right.kind === 'count' && left.noun === right.noun && left.total === right.total
    case 'quantity': return right.kind === 'quantity' && left.unit === right.unit
      && left.direction === right.direction && left.target === right.target
  }
}

// A phase change can make an edit invalidate proof. Keep the values the
// person opened even if the list receives a fresh answer in the meantime.
function expectedGoal(goal: EditableGoal) {
  return {
    criterion_revision: goal.criterionRevision,
    priority: goal.priority,
    due_date: goal.dueDate,
    phase: goal.phase.toLowerCase(),
    ...(goal.resumePhase === null ? {} : { resume_phase: goal.resumePhase.toLowerCase() }),
  }
}

export function GoalEditor({ target, epoch, onClose, onSaved, onRefresh }: Props) {
  const goal = target.kind === 'edit' ? target.goal : null
  const id = target.kind === 'edit' ? target.goal.id : target.id
  const [draft, setDraft] = useState(() => initialDraft(goal))
  const [error, setError] = useState<string | null>(null)
  const titleRef = useRef<HTMLInputElement>(null)
  const write = useOneWrite<'save'>()
  const busy = write.running !== null
  const patch = (change: Partial<Draft>) => {
    setDraft(current => ({ ...current, ...change }))
    setError(null)
  }
  const field = (key: Exclude<keyof Draft, 'measureKind' | 'direction'>) => ({
    value: draft[key],
    onInput: (event: SyntheticEvent<HTMLInputElement | HTMLTextAreaElement>) =>
      patch({ [key]: event.currentTarget.value }),
  })
  const valid = validateGoalInput({ ...draft, priority: Number(draft.priority) })
  const changes = valid.ok && goal ? {
    ...(draft.title !== goal.title && valid.value.title !== goal.title ? { title: valid.value.title } : {}),
    ...(draft.procedure !== goal.procedure && valid.value.procedure !== goal.procedure
      ? { procedure: valid.value.procedure } : {}),
    ...(!sameMeasure(valid.value.measure, goal.measure) ? { measure: valid.value.measure } : {}),
    ...(valid.value.priority !== goal.priority ? { priority: valid.value.priority } : {}),
    ...(draft.dueDate !== (goal.dueDate ?? '') ? { due_date: draft.dueDate || null } : {}),
  } : {}
  const criterionChanges = 'title' in changes || 'procedure' in changes || 'measure' in changes
  const canSave = () => isEpochCurrent(epoch) && canWriteWorkspaceContent(authSession.peek())
  const close = () => { if (!write.inFlight()) onClose() }

  const submit = (event: SyntheticEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!canSave() || write.inFlight()) return
    if (!valid.ok) return setError(valid.error)
    if (goal && Object.keys(changes).length === 0) return setError('변경한 내용이 없습니다.')
    setError(null)
    void write.run('save', async wanted => {
      try {
        const workspace = await readWorkspacePrecondition()
        if (!wanted() || !canSave()) return
        if (!workspace.ok) return setError(workspace.error.message)
        const result = await callMcpToolViaCore('masc_goal_upsert', {
          id,
          expected_workspace: toExpectedWorkspaceBody(workspace.value),
          ...(goal ? { expected_goal: expectedGoal(goal), ...changes } : {
            if_absent: true, ...valid.value, ...(draft.dueDate ? { due_date: draft.dueDate } : {}),
          }),
        })
        if (!wanted() || !canSave()) return
        if (!result.ok) {
          setError(result.error.message)
          onRefresh()
          return
        }
        const receipt = result.value.parsed
        if (!isRecord(receipt) || receipt.status !== 'ok' || receipt.goal_id !== id
          || receipt.action !== (goal ? 'updated' : 'created')
          || !isRecord(receipt.goal) || receipt.goal.id !== id || typeof receipt.goal.title !== 'string') {
          setError('저장 결과를 확인할 수 없습니다. 목표 목록에서 변경 내용을 확인해 주세요.')
          onRefresh()
          return
        }
        onSaved(id, receipt.goal.title)
      } catch (cause) {
        if (wanted()) setError(cause instanceof Error ? cause.message : String(cause))
      }
    })
  }

  return html`
    <${DialogOverlay} labelledBy="goal-editor-title" initialFocusRef=${titleRef} onClose=${close}
      overlayClass="fixed inset-0 z-[var(--z-modal)] grid place-items-center bg-black/60 p-4"
      panelClass="max-h-[90dvh] min-w-0 w-full max-w-xl overflow-auto rounded-[var(--r-2)] bg-[var(--dialog-panel-bg)] shadow-[var(--shadow-3)]">
      <form className="wk-form" onSubmit=${submit}>
        <h2 className="wk-heading" id="goal-editor-title">${goal ? '목표 수정' : '새 목표'}</h2>
        <fieldset disabled=${busy} className="flex min-w-0 flex-col gap-3">
          <div className="wk-field">
            <label htmlFor="goal-title">제목</label>
            <input ref=${titleRef} id="goal-title" className="wk-input" required ...${field('title')} />
          </div>
          <div className="wk-form-grid">
            <div className="wk-field">
              <label htmlFor="goal-priority">우선순위 (1이 가장 높음)</label>
              <input id="goal-priority" type="number" min="1" max="5" required className="wk-input tnum" ...${field('priority')} />
            </div>
            <div className="wk-field">
              <label htmlFor="goal-due-date">마감일 (선택, UTC 기준)</label>
              <input id="goal-due-date" type="date" max="9999-12-31" className="wk-input tnum" ...${field('dueDate')} />
            </div>
          </div>
          <div className="wk-field">
            <label htmlFor="goal-measure-kind">성공 조건 유형</label>
            <select id="goal-measure-kind" className="wk-select" value=${draft.measureKind}
              onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
                const kind = e.currentTarget.value
                if (kind === 'done_when' || kind === 'count' || kind === 'quantity') patch({ measureKind: kind })
              }}>
              <option value="done_when">완료 조건</option>
              <option value="count">개수 달성</option>
              <option value="quantity">수량 기준</option>
            </select>
          </div>
          ${draft.measureKind === 'done_when' && html`
            <div className="wk-field">
              <label htmlFor="goal-measure-cond">완료 조건</label>
              <input id="goal-measure-cond" className="wk-input" required ...${field('condition')} />
            </div>
          `}
          ${draft.measureKind === 'count' && html`
            <div className="wk-form-grid">
              <div className="wk-field">
                <label htmlFor="goal-measure-noun">셀 항목</label>
                <input id="goal-measure-noun" className="wk-input" required ...${field('noun')} placeholder="매장" />
              </div>
              <div className="wk-field">
                <label htmlFor="goal-measure-total">목표 개수</label>
                <input id="goal-measure-total" type="number" min="1" className="wk-input tnum" required ...${field('total')} />
              </div>
            </div>
          `}
          ${draft.measureKind === 'quantity' && html`
            <div className="wk-form-grid">
              <div className="wk-field">
                <label htmlFor="goal-measure-dir">방향</label>
                <select id="goal-measure-dir" className="wk-select" value=${draft.direction}
                  onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
                    const direction = e.currentTarget.value
                    if (direction === 'at_least' || direction === 'at_most') patch({ direction })
                  }}>
                  <option value="at_least">이상 (≥)</option>
                  <option value="at_most">이하 (≤)</option>
                </select>
              </div>
              <div className="wk-field">
                <label htmlFor="goal-measure-target">목표 수치</label>
                <input id="goal-measure-target" type="number" step="any" className="wk-input tnum" required ...${field('target')} />
              </div>
              <div className="wk-field">
                <label htmlFor="goal-measure-unit">단위</label>
                <input id="goal-measure-unit" className="wk-input" required ...${field('unit')} placeholder="ms, KB" />
              </div>
            </div>
          `}
          <div className="wk-field">
            <label htmlFor="goal-procedure">측정 방법</label>
            <textarea id="goal-procedure" className="wk-textarea" required ...${field('procedure')}
              onKeyDown=${(e: KeyboardEvent<HTMLTextAreaElement>) => {
                if (!isImeComposing(e) && (e.metaKey || e.ctrlKey) && e.key === 'Enter') {
                  e.preventDefault()
                  e.currentTarget.form?.requestSubmit()
                }
              }} placeholder="어디에서 무엇을 확인하면 되는지 적어 주세요." />
          </div>
        </fieldset>
        ${criterionChanges && html`<p className="wk-notice wk-notice--warn" role="status">
          제목이나 성공 조건, 측정 방법을 바꾸면 기준을 다시 심사합니다. 기존 완료 증명은 새 기준에 적용되지 않습니다.
        </p>`}
        ${error && html`<div className="wk-notice wk-notice--err" role="alert">${error}</div>`}
        <div className="wk-actions justify-end">
          <button type="button" className="btn-ghost" disabled=${busy} onClick=${close}>취소</button>
          <button type="submit" className="btn-primary" disabled=${busy} onKeyDown=${preventRepeatedEnter}>
            ${busy ? '저장 중…' : '목표 저장'}
          </button>
        </div>
      </form>
    </${DialogOverlay}>
  `
}
