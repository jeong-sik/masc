import type { KeyboardEvent, SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import type { WorkspaceMediaComposerController } from '../../lib/use-workspace-media-composer'

export interface TaskDraft {
  readonly title: string
  readonly description: string
  readonly priority: number
  readonly goalId: string
  readonly completion: string
  readonly evidence: string
}

export const blankTask: TaskDraft = {
  title: '', description: '', priority: 2, goalId: '', completion: '', evidence: '',
}

function lines(text: string): string[] {
  return text.split(/\r\n?|\n/).map(line => line.trim()).filter(line => line.length > 0)
}

/** A missing contract means the author supplied no criteria. Do not create
 *  one from the title, description or an empty set of inputs. */
export function taskArguments(draft: TaskDraft) {
  const completion = lines(draft.completion)
  const evidence = lines(draft.evidence)
  const goal = draft.goalId.trim()
  return {
    title: draft.title.trim(),
    description: draft.description.trim(),
    priority: draft.priority,
    ...(goal !== '' && { goal_id: goal }),
    ...((completion.length > 0 || evidence.length > 0) && {
      contract: {
        ...(completion.length > 0 && { completion_contract: completion }),
        ...(evidence.length > 0 && { required_evidence: evidence }),
      },
    }),
  }
}

interface FieldProps {
  readonly draft: TaskDraft
  readonly change: (patch: Partial<TaskDraft>) => void
  readonly media: WorkspaceMediaComposerController
  readonly busy: boolean
  readonly submit: (event: SyntheticEvent) => Promise<void>
}

export function TaskTextFields({ draft, change, media, busy, submit }: FieldProps) {
  const completionCount = lines(draft.completion).length
  const evidenceCount = lines(draft.evidence).length
  const field = (key: 'title' | 'completion' | 'evidence') => ({
    value: draft[key],
    onInput: (e: SyntheticEvent<HTMLInputElement | HTMLTextAreaElement>) => change({ [key]: e.currentTarget.value }),
  })
  return html`
    <div className="wk-field">
      <label htmlFor="new-task-title">제목</label>
      <input id="new-task-title" className="wk-input" required disabled=${busy} ...${field('title')} />
    </div>
    <div className="wk-field">
      <label htmlFor="new-task-desc">설명</label>
      <div
        className="kn-editor-dropzone"
        data-testid="task-desc-dropzone"
        data-drag-active=${media.dragActive ? 'true' : 'false'}
        onDragEnter=${media.handleDragEnter}
        onDragOver=${media.handleDragOver}
        onDragLeave=${media.handleDragLeave}
        onDrop=${media.handleDrop}
      >
        <textarea
          id="new-task-desc"
          ref=${media.textareaRef}
          className="wk-textarea"
          value=${draft.description}
          disabled=${busy}
          onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => {
            media.syncSelection()
            change({ description: e.currentTarget.value })
          }}
          onPaste=${media.handlePaste}
          onSelect=${media.syncSelection}
          onKeyUp=${media.syncSelection}
          onClick=${media.syncSelection}
          onKeyDown=${(e: KeyboardEvent) => {
            if (isImeComposing(e)) return
            if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !busy && !media.uploading) {
              e.preventDefault()
              void submit(e)
            }
          }}
        />
        ${media.dragActive && html`
          <div className="kn-editor-drop-overlay">이미지를 놓아 업로드 (PNG, JPEG, GIF, WebP)</div>
        `}
      </div>
      ${media.uploadProgress && html`
        <div className="kn-notice kn-notice--info kn-section-head" role="status" aria-live="polite" data-testid="task-desc-upload-status">
          <span>이미지 업로드 중… (${media.uploadProgress.current}/${media.uploadProgress.total})</span>
          <button type="button" className="btn-ghost kn-btn-compact" onClick=${media.cancelUpload}>업로드 취소</button>
        </div>
      `}
      ${media.uploadError && html`
        <div className="kn-notice kn-notice--err" role="alert" data-testid="task-desc-upload-error">${media.uploadError}</div>
      `}
    </div>
    <details>
      <summary>${completionCount || evidenceCount
        ? `완료 조건 ${completionCount}개 · 필요한 증거 ${evidenceCount}개`
        : '완료 조건과 필요한 증거 (선택)'}</summary>
      <p id="task-criteria-help" className="wk-muted-sm">한 줄에 하나씩 적으세요. Task를 만든 뒤에는 바꿀 수 없습니다.</p>
      <div className="wk-field">
        <label htmlFor="new-task-completion">완료 조건</label>
        <textarea id="new-task-completion" className="wk-textarea" rows="2"
          aria-describedby="task-criteria-help" placeholder="예) 창을 다시 열어도 저장한 계획이 보인다"
          disabled=${busy} ...${field('completion')} />
      </div>
      <div className="wk-field">
        <label htmlFor="new-task-evidence">필요한 증거</label>
        <textarea id="new-task-evidence" className="wk-textarea" rows="2"
          aria-describedby="task-criteria-help" placeholder="예) 저장 전과 다시 연 뒤의 계획을 비교한 시험 결과"
          disabled=${busy} ...${field('evidence')} />
      </div>
    </details>
  `
}
