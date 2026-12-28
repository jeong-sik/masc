/**
 * One shared prompt: the text in force, which an admin edits in place, and how
 * it differs from the default.
 *
 * The draft and the request are kept per prompt outside this component
 * (`prompt-edits.ts`), because picking another prompt unmounts it. Coming
 * back keeps what was typed, keeps the editor read-only while that prompt's
 * request is in flight, and shows how the last one ended.
 *
 * What is replaced is the text on the screen (`prompt-writes.ts`). When it is
 * no longer the one the draft was typed over, the two are shown beside each
 * other, so the operator saves over a text they have seen. Dropping the saved
 * text puts the default back in force and leaves a draft where it is. The
 * question before it is about one text, and goes away when another one comes.
 */

import { graphql, useFragment } from 'react-relay'
import { useState, type SyntheticEvent } from 'react'
import { createTwoFilesPatch } from 'diff'
import type { PromptDetail_prompt$key } from '../../__generated__/PromptDetail_prompt.graphql'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { currentUiLang } from '../../lib/copy'
import { html } from '../../lib/html'
import { useSettled } from '../../lib/settled-press'
import { pushShellToast } from '../../shell/shell-state'
import { Chip, SourceChip } from './prompt-chip'
import { writeEndText, type PromptDraft, type PromptWrite } from './prompt-edits'
import { promptWords } from './prompt-names'
import { dropSavedPrompt, savePrompt } from './prompt-writes'

const promptFragment = graphql`
  fragment PromptDetail_prompt on PromptItem {
    id
    key
    description
    operatorSurface
    source
    effective
    fileValue
    filePath
    revision
    templateVariables
    authoringIssues {
      field
      value
      sourceFile
    }
    override {
      id
      key
      defaultMoved
      revision
    }
  }
`

type DetailView = 'text' | 'compare'

export interface PromptDetailProps {
  readonly prompt: PromptDetail_prompt$key
  readonly canEdit: boolean
  /** What was typed for this prompt and not saved, `undefined` for nothing. */
  readonly draft: PromptDraft | undefined
  readonly onDraft: (draft: PromptDraft | undefined) => void
  /** This prompt's request in flight or how the last one ended, `undefined` for neither. */
  readonly write: PromptWrite | undefined
}

/** The changes from one text to the other. The view says which is which, so the two file lines above the first change are left out. */
function changesBetween(from: string, to: string): string {
  const patch = createTwoFilesPatch('', '', from, to, undefined, undefined, { context: 3 })
  const firstChange = patch.indexOf('@@')
  return firstChange < 0 ? '' : patch.slice(firstChange)
}

const utf8 = new TextEncoder()

const warnStyle = { borderColor: 'var(--warn-border)', background: 'var(--warn-soft)', color: 'var(--warn-fg)', fontSize: 'var(--fs-12)' } as const

export function PromptDetail({ prompt: promptKey, canEdit, draft, onDraft, write }: PromptDetailProps) {
  const prompt = useFragment(promptFragment, promptKey)
  const { name, about, usedFrom } = promptWords(prompt, currentUiLang())
  const [chosenView, setView] = useState<DetailView>('text')
  const settled = useSettled(`${prompt.id} ${prompt.revision}`)
  const busy = write?.kind === 'sending'
  const note = write === undefined || write.kind === 'sending' ? null : writeEndText(write)
  const saved = prompt.source === 'OVERRIDE' ? prompt.override : null
  // Without a saved text in force there is nothing to compare.
  const view: DetailView = saved == null ? 'text' : chosenView
  const text = draft?.text ?? prompt.effective
  const dirty = text !== prompt.effective
  const isOverAnotherText = draft !== undefined && dirty && draft.revision !== prompt.revision
  const save = () => {
    if (settled()) void savePrompt(prompt, text)
    // Another text has only just come, and the press was aimed at the one before it.
    else pushShellToast('글이 방금 바뀌어 누른 것을 받지 않았습니다. 확인하고 다시 누르세요.', 'warning')
  }

  const views: readonly (readonly [DetailView, string])[] = [
    ['text', canEdit ? '고치기' : '지금 쓰는 글'],
    ['compare', '기본 글과 비교'],
  ]

  return html`
    <div className="pr-pane" data-testid="prompt-detail">
      <div>
        <h3 className=${name === undefined ? 'mono' : undefined}>${name ?? prompt.key}</h3>
        <div style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>${about}</div>
      </div>
      <div className="pr-chips">
        ${prompt.source !== 'FILE' && html`<${SourceChip} source=${prompt.source} />`}
        ${prompt.operatorSurface === 'FRAGMENT' && html`<${Chip} tone="neutral" title="서버가 더 큰 글에 끼워 넣습니다">조각</${Chip}>`}
        ${prompt.templateVariables.map(variable => html`<${Chip} key=${variable} tone="info" title="서버가 채우는 자리">{{${variable}}}</${Chip}>`)}
      </div>
      ${saved?.defaultMoved === true && html`
        <div role="status" className="wka-card" style=${warnStyle}>
          고친 뒤에 기본 글이나 서버가 채우는 자리가 바뀌었습니다. 지금은 고친 글을 씁니다. 「기본 글과 비교」에서 확인하세요.
        </div>
      `}
      ${prompt.authoringIssues.map(issue => html`
        <div key=${`${issue.sourceFile}:${issue.value}`} role="alert" className="ap-error">
          ${issue.sourceFile}의 ${issue.field} 값 「${issue.value}」을 읽지 못했습니다.
        </div>
      `)}

      ${saved != null && html`
        <div className="ap-viewseg" role="group" aria-label="프롬프트 보기 선택" style=${{ alignSelf: 'flex-start', flexWrap: 'wrap' }}>
          ${views.map(([id, label]) => html`
            <button key=${id} type="button" data-view=${id} aria-pressed=${view === id} className=${`ap-viewbtn ${view === id ? 'on' : ''}`} onClick=${() => setView(id)}>
              ${label}
            </button>
          `)}
        </div>
      `}

      ${view === 'text' && !canEdit && html`<pre className="mono pr-text" data-testid="prompt-effective">${prompt.effective}</pre>`}
      ${view === 'compare' && html`<${UnifiedDiffView} diffText=${changesBetween(prompt.fileValue ?? '', prompt.effective)} testId="prompt-override-diff" />`}
      ${view === 'text' && canEdit && html`
        <textarea
          aria-label=${`${name ?? prompt.key} 고치기`}
          aria-busy=${busy}
          className="mono pr-text"
          value=${text}
          readOnly=${busy}
          spellCheck=${false}
          onInput=${(e: SyntheticEvent) => onDraft({ text: (e.currentTarget as HTMLTextAreaElement).value, revision: draft?.revision ?? prompt.revision })}
        />
        ${isOverAnotherText && html`
          <div role="status" className="wka-card" data-testid="prompt-changed" style=${warnStyle}>
            고치기 시작한 뒤에 이 글이나 기본 글이 바뀌었습니다. 저장하면 지금 글(−) 대신 고치던 글(+)을 씁니다.
          </div>
          <${UnifiedDiffView} diffText=${changesBetween(prompt.effective, text)} testId="prompt-changed-diff" />
        `}
        ${note !== null && html`<div role="alert" className="ap-error" data-testid="prompt-refusal">${note}</div>`}
        <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}>${usedFrom}${prompt.source !== 'OVERRIDE' && ' 고치면 「기본 글로 되돌리기」가 나옵니다.'}</div>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
          <button type="button" className="btn-primary" data-testid="prompt-save" disabled=${busy || !dirty} onClick=${save}>
            저장
          </button>
          <button type="button" className="btn-ghost" data-testid="prompt-discard" disabled=${busy || draft === undefined} onClick=${() => onDraft(undefined)}>
            고친 것 버리기
          </button>
          ${saved != null && html`
            <${ConfirmButton}
              key=${saved.revision}
              label=${`${name ?? prompt.key} 기본 글로 되돌리기`}
              question="저장한 글을 지우고 기본 글을 씁니다. 지운 글은 되찾을 수 없습니다."
              className="btn-ghost"
              testId="prompt-clear"
              isWaiting=${busy}
              onConfirm=${() => void dropSavedPrompt(saved)}
            >기본 글로 되돌리기<//>
          `}
        </div>
      `}
      <div className="mono pr-key">
        ${name !== undefined && html`<div>${prompt.key}</div>`}
        ${prompt.filePath != null && html`<div>${prompt.filePath}</div>`}
        <div>지금 쓰는 글 ${utf8.encode(prompt.effective).length.toLocaleString()} bytes</div>
      </div>
    </div>
  `
}
