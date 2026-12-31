import '../../styles/features/work-modals.css'
import { useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { useLatestRead } from '../../lib/use-request'
import { evidenceReferences, expectedVerification, previousReferences, taskReference, type ProofRequest } from './goal-proof-request'
import { callMcpToolViaCore, type GoalItem } from './types'

interface Props {
  readonly goal: GoalItem
  readonly busy: boolean
  readonly current: boolean
  readonly draft: ProofDraft | null
  readonly setDraft: (value: ProofDraft | null) => void
  readonly request: (body: ProofRequest) => void
}

export type ProofDraft = {
  readonly observed: ProofRequest['expected_verification']
  readonly posts: string
  readonly tasks: string
  readonly clear: boolean
}

type PreviousRead = { readonly references: readonly string[] } | { readonly error: string }

function PreviousSources({ goalId, expected }: {
  readonly goalId: string
  readonly expected: ProofRequest['expected_verification']
}) {
  const read = useLatestRead()
  const [answer, setAnswer] = useState<PreviousRead | null>(null)
  const load = () => void read.run(async (signal, wanted) => {
    setAnswer(null)
    const result = await callMcpToolViaCore('masc_goal_list', { goal_id: goalId }, signal)
    if (!wanted()) return
    if (!result.ok) return setAnswer({ error: result.error.message })
    const references = previousReferences(result.value.parsed, goalId, expected)
    setAnswer(references ? { references } : { error: '이전 요청의 근거를 확인할 수 없습니다. 목표를 다시 읽어 주세요.' })
  })
  return html`
    <div>
      <button type="button" className="btn-ghost" disabled=${read.loading} onClick=${load}>이전 근거 확인</button>
      ${answer && ('error' in answer ? html`<p role="alert">${answer.error}</p>`
        : answer.references.length === 0 ? html`<p role="status">이전 요청에 보관한 근거가 없습니다.</p>`
          : html`<ul aria-label="이전 요청에 보관한 근거" className="wk-wrap-list">
              ${answer.references.map(reference => html`<li key=${reference}>${reference}</li>`)}
            </ul>`)}
    </div>
  `
}

export function GoalProofSources({ goal, busy, current, draft, setDraft, request }: Props) {
  const expected = expectedVerification(goal)
  if (!expected) return html`<p role="status" className="wk-notice wk-notice--warn">
    목표 기준이나 이전 검증 기록을 읽지 못했습니다. 목표를 다시 읽어 주세요.
  </p>`
  const { posts, tasks, clear, observed } = draft ?? { posts: '', tasks: '', clear: false, observed: expected }
  const refs = evidenceReferences(posts, tasks)
  const changed = observed.criterion_revision !== expected.criterion_revision || observed.request_id !== expected.request_id
  const repeats = expected.request_id !== undefined && goal.verification?.state === 'current'
  const disabled = busy || !current || changed
  const set = (part: Partial<Pick<ProofDraft, 'posts' | 'tasks' | 'clear'>>) =>
    setDraft({ observed, posts, tasks, clear, ...part })
  const submit = () => {
    if (disabled) return
    // Omission keeps a previous snapshot on the same criterion. [] asks
    // the server to start this review without those sources.
    request({
      action: 'request_complete', expected_verification: observed,
      ...(refs.length > 0 || clear ? { evidence_refs: refs } : {}),
    })
  }
  return html`
    <div className="wk-form">
      <details>
        <summary>검증 근거 선택${refs.length ? ` · ${refs.length}건` : ' (선택)'}</summary>
        <p className="wk-muted-sm">ID를 한 줄에 하나씩 적으세요. 요청할 때 선택한 글과 댓글, 할 일의 현재 기록을 보관합니다. Direct 글은 선택할 수 없습니다.</p>
        <div className="wk-form-grid">
          <label className="wk-field">Board 글 ID (Direct 제외)
            <textarea className="wk-textarea" value=${posts} disabled=${disabled || clear}
              onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => set({ posts: e.currentTarget.value })} />
          </label>
          <label className="wk-field">할 일 ID
            <textarea className="wk-textarea" value=${tasks} disabled=${disabled || clear}
              onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => set({ tasks: e.currentTarget.value })} />
          </label>
        </div>
        ${goal.linkedTasks.length > 0 && html`
          <div className="wk-actions" role="group" aria-label="연결된 할 일 추가">
            ${goal.linkedTasks.map(task => html`
              <button type="button" className="btn-ghost" key=${task.id}
                disabled=${disabled || clear || refs.includes(taskReference(task.id))}
                onClick=${() => set({ tasks: [tasks.trim(), task.id].filter(Boolean).join('\n') })}>
                + ${task.title} (${task.id})
              </button>
            `)}
          </div>
        `}
        ${repeats && current && !changed && html`
          <${PreviousSources} key=${JSON.stringify([goal.id, expected.criterion_revision, expected.request_id])}
            goalId=${goal.id} expected=${expected} />
        `}
        ${repeats && html`
          <label><input type="checkbox" disabled=${disabled || refs.length > 0} checked=${clear}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => set({ clear: e.currentTarget.checked })} />
            이번에는 이전 근거 제외</label>
        `}
      </details>
      ${changed ? html`
        <div className="wk-notice wk-notice--warn">
          <span role="alert">기준이나 검증 요청이 바뀌었습니다. 새 기준을 확인하고 근거를 다시 선택해 주세요.</span>
          <button type="button" className="btn-ghost" onClick=${() => setDraft(null)}>선택 초기화</button>
        </div>
      ` : html`
        ${refs.length > 0 && html`
          <ul className="wk-wrap-list" aria-label="제출할 근거">
            ${refs.map(ref => html`<li key=${ref}>${ref}</li>`)}
          </ul>
        `}
        ${repeats && html`<p className="wk-muted-sm">${clear ? '이번 요청에서 이전 근거를 제외합니다.'
          : refs.length ? '새로 고른 근거만 제출합니다.' : '이전 요청에 보관한 근거가 있으면 그대로 사용합니다.'}</p>`}
      `}
      <div className="wk-actions">
        <button type="button" className="btn-primary" disabled=${disabled} onClick=${submit}>완료 검증 요청</button>
      </div>
    </div>
  `
}
