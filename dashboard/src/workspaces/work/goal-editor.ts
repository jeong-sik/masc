import '../../styles/features/work-modals.css'
import { useEffect, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import { authSession, canWriteWorkspaceContent, isEpochCurrent } from '../../core/auth'
import {
  acknowledgeStoredGoal, checkCreation, discardGoalText, editorScope,
  pendingGoalCreation, rememberChanges, startCreation,
} from './goal-creation'
import { saveGoal, type GoalEventStatus } from './goal-save'
import { html } from '../../lib/html'
import { isImeComposing, preventRepeatedEnter } from '../../lib/keyboard'
import { useOneWrite } from '../../lib/use-request'
import {
  readWorkspacePrecondition, validateGoalInput, type GoalMeasure,
} from './types'
import {
  compareEdits, initialDraft, sameMeasure,
  type Draft, type EditableGoal, type GoalEditorTarget,
} from './goal-editor-fields'

interface Props {
  target: GoalEditorTarget
  latest: EditableGoal | null
  epoch: number
  onClose: () => void
  onSaved: (id: string, title: string, events: GoalEventStatus) => void
  onOpenStored: (id: string) => void
  onRefresh: () => void
}

// Validation trims labels. The store compares their exact text when deciding
// whether a saved proof still applies, so keep labels the editor did not change.
function editedMeasure(previous: GoalMeasure, draft: Draft, valid: GoalMeasure): GoalMeasure {
  switch (valid.kind) {
    case 'done_when':
      return previous.kind === 'done_when' && draft.condition === previous.condition ? previous : valid
    case 'count':
      return previous.kind === 'count' && draft.noun === previous.noun ? { ...valid, noun: previous.noun } : valid
    case 'quantity':
      return previous.kind === 'quantity' && draft.unit === previous.unit ? { ...valid, unit: previous.unit } : valid
  }
}

export function GoalEditor({ target, latest, epoch, onClose, onSaved, onOpenStored, onRefresh }: Props) {
  const [goal, setGoal] = useState(target.kind === 'edit' ? target.goal : null)
  const id = target.kind === 'edit' ? target.goal.id : target.id
  const [scope] = useState(editorScope)
  const pending = goal ? null : pendingGoalCreation()
  const attempt = pending?.id === id ? pending : null
  const blocked = pending !== null && attempt?.phase !== 'absent'
  const [draft, setDraft] = useState(() => attempt?.draft ?? initialDraft(goal))
  useEffect(() => {
    if (attempt?.phase === 'absent') rememberChanges(id, draft)
  }, [id, draft, attempt?.phase])
  const [error, setError] = useState<string | null>(null)
  const titleRef = useRef<HTMLInputElement>(null)
  const write = useOneWrite<'save' | 'check'>()
  const busy = write.running !== null || attempt?.phase === 'sending' || attempt?.phase === 'checking'
  const patch = (change: Partial<Draft>) => {
    setDraft(current => ({ ...current, ...change }))
    setError(null)
  }
  const field = (key: Exclude<keyof Draft, 'measureKind' | 'direction' | 'measureSource'>) => ({
    value: draft[key],
    onInput: (event: SyntheticEvent<HTMLInputElement | HTMLTextAreaElement>) =>
      patch({ [key]: event.currentTarget.value }),
  })
  const valid = validateGoalInput({ ...draft, priority: Number(draft.priority) })
  const measure = valid.ok && draft.measureSource
    ? editedMeasure(draft.measureSource, draft, valid.value.measure) : null
  const changes = valid.ok && goal ? {
    ...(draft.title !== goal.title && valid.value.title !== goal.title ? { title: valid.value.title } : {}),
    ...(draft.procedure !== goal.procedure && valid.value.procedure !== goal.procedure
      ? { procedure: valid.value.procedure } : {}),
    ...(measure && !sameMeasure(measure, goal.measure) ? { measure } : {}),
    ...(valid.value.priority !== goal.priority ? { priority: valid.value.priority } : {}),
    ...(draft.dueDate !== (goal.dueDate ?? '') ? { due_date: draft.dueDate || null } : {}),
  } : {}
  const criterionChanges = 'title' in changes || 'procedure' in changes || 'measure' in changes
  const canSave = () => isEpochCurrent(epoch) && editorScope() === scope && canWriteWorkspaceContent(authSession.peek())
  const close = () => { if (!write.inFlight()) onClose() }
  const current = latest?.id === id ? latest : null
  const review = goal && current ? compareEdits(goal, draft, current) : null
  const needsReview = goal !== null && (!current || review !== null)
  const accept = (next: Draft) => {
    if (!current || write.inFlight()) return
    setGoal(current)
    setDraft(next)
    setError(null)
  }

  const check = () => {
    if (!canSave() || write.inFlight()) return
    setError(null)
    void write.run('check', async wanted => {
      const unknown = '이 작업 공간에서 목표의 저장 여부를 확인하지 못했습니다. 잠시 후 다시 확인하세요.'
      try {
        const workspace = await readWorkspacePrecondition(undefined, { noStore: true })
        if (!wanted() || !canSave()) return
        if (!workspace.ok) return setError(workspace.error.message)
        const found = await checkCreation(id, workspace.value, () => wanted() && canSave())
        if (!wanted() || !canSave()) return
        if (!found) return setError(unknown)
        if (found.kind === 'stored' && found.matches) onSaved(id, found.title, 'unknown')
      } catch {
        if (wanted() && canSave()) setError(unknown)
      }
    })
  }

  const submit = (event: SyntheticEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!canSave() || needsReview || blocked || write.inFlight()) return
    if (!valid.ok) return setError(valid.error)
    if (goal && Object.keys(changes).length === 0) return setError('변경한 내용이 없습니다.')
    setError(null)
    void write.run('save', async wanted => {
      let finish: ReturnType<typeof startCreation> = null
      try {
        const workspace = await readWorkspacePrecondition()
        if (!wanted() || !canSave()) return
        if (!workspace.ok) return setError(workspace.error.message)
        const create = { ...valid.value, due_date: draft.dueDate || null }
        if (!goal) {
          finish = startCreation(id, workspace.value, draft, create)
          if (!finish) return setError('앞선 생성 요청과 작업 공간을 다시 확인하세요.')
        }
        const result = await saveGoal(goal ? { goal, changes } : { id, create }, workspace.value)
        if (!wanted() || !canSave()) return
        finish?.(result.ok ? 'saved' : 'failed')
        finish = null
        if (!result.ok) {
          setError(result.error.message)
          onRefresh()
          return
        }
        onSaved(id, result.value.title, result.value.events)
      } catch (cause) {
        if (wanted() && canSave()) setError(cause instanceof Error ? cause.message : String(cause))
      } finally {
        finish?.('unknown')
      }
    })
  }

  return html`
    <${DialogOverlay} labelledBy="goal-editor-title" initialFocusRef=${titleRef} onClose=${close}
      overlayClass="ap-modal-backdrop"
      panelClass="ap-modal-panel ap-modal-panel--xl">
      <form className="wk-form" onSubmit=${submit}>
        <h2 className="wk-heading" id="goal-editor-title">${goal ? '목표 수정' : '새 목표'}</h2>
        ${attempt && html`
          <div className="wk-notice wk-notice--warn" role="status">
            <p>생성 번호 <code>${id}</code></p>
            ${attempt.phase === 'waiting' && html`
              <p>저장 여부를 먼저 확인하세요. 확인 중에는 새 목표를 만들지 않습니다.</p>
              <button type="button" className="btn-ghost" onClick=${check} disabled=${busy}>저장 여부 확인</button>
            `}
            ${attempt.phase === 'checking' && '저장 여부 확인 중…'}
            ${attempt.phase === 'sending' && '저장 중…'}
            ${attempt.phase === 'absent' && html`
              <p>조회 시점에 이 번호의 목표가 없었습니다. 다시 저장할 때도 같은 번호를 씁니다.
                초안을 버리면 입력한 내용만 지우고, 늦게 저장된 목표가 있는지 다시 확인합니다.</p>
              <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => {
                if (!canSave() || write.inFlight()) return
                discardGoalText(id)
                onClose()
              }}>초안 버리기</button>
            `}
            ${attempt.phase === 'different' && html`
              <p>이 번호에는 “${attempt.storedTitle}” 목표가 있습니다. 이전 입력과 일치하는지 확인할 수 없습니다.</p>
              <button type="button" className="btn-ghost" onClick=${() => {
                if (!canSave() || write.inFlight()) return
                acknowledgeStoredGoal(id)
                onOpenStored(id)
              }}>저장된 목표 열기</button>
            `}
          </div>
        `}
        <fieldset disabled=${busy || blocked} className="wk-fieldset-stack">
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
        ${!busy && review && html`
          <div className="wk-notice wk-notice--warn">
            <div role="alert">
              <p>그사이 목표가 바뀌었습니다. 새로 저장된 값을 확인해 주세요.</p>
              <ul className="wk-review-list">
                ${review.changes.map(change => html`
                  <li key=${change.label}><strong>${change.label}${change.conflict ? ' (양쪽에서 수정)' : ''}</strong> · ${change.value}</li>
                `)}
              </ul>
            </div>
            <div className="wk-actions">
              <button type="button" className="btn-ghost" onClick=${() => accept(review.mine)}>
                ${review.overlaps ? '겹친 칸에 내 입력 유지' : '내 입력을 두고 새 값 반영'}
              </button>
              ${review.overlaps && html`
                <button type="button" className="btn-ghost" onClick=${() => accept(review.theirs)}>겹친 칸에 새 값 사용</button>
              `}
            </div>
          </div>
        `}
        ${!busy && !review && (error || needsReview) && html`
          <div className="wk-notice wk-notice--err">
            <span role="alert">${needsReview ? '현재 목표를 확인할 수 없습니다. 다시 읽어 주세요.' : error}</span>
            ${goal && html`<button type="button" className="btn-ghost" onClick=${onRefresh}>목표 다시 읽기</button>`}
          </div>
        `}
        <div className="wk-actions wk-actions--end">
          <button type="button" className="btn-ghost" disabled=${busy} onClick=${close}>${attempt ? '닫기' : '취소'}</button>
          <button type="submit" className="btn-primary" disabled=${busy || needsReview || blocked} onKeyDown=${preventRepeatedEnter}>
            ${write.running === 'save' ? '저장 중…' : '목표 저장'}
          </button>
        </div>
      </form>
    </${DialogOverlay}>
  `
}
