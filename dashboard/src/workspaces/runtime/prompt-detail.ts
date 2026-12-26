/**
 * One prompt of the catalog: the text in force, which an admin edits in
 * place, and how it differs from the file.
 *
 * The draft and the request are kept per prompt outside this component
 * (`prompt-edits.ts`), because picking another prompt unmounts it. Coming
 * back keeps what was typed, keeps the editor read-only while that prompt's
 * request is in flight, and shows what the server answered. Saving sends the
 * draft as the override; once the server applies it and the catalog shows
 * the new text, the draft is gone. Clearing drops the override so the file
 * text is in force again; a draft the operator has not saved stays. The
 * server checks the template variables and answers with the text now in
 * force, or with the reason it refused.
 */

import { html } from '../../lib/html'
import { useState, type SyntheticEvent } from 'react'
import { createTwoFilesPatch } from 'diff'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { Chip, SourceChip } from './prompt-chip'
import { writeEndText, type PromptWrite } from './prompt-edits'
import type { NamedPrompt } from './prompt-names'
import type { PromptEntry, PromptOverrideRequest } from './prompts-wire'

type DetailView = 'text' | 'compare'

export interface PromptDetailProps {
  readonly prompt: NamedPrompt
  readonly canEdit: boolean
  /** What was typed for this key and not saved, `undefined` for nothing. */
  readonly draft: string | undefined
  readonly onDraft: (key: string, text: string | undefined) => void
  /** This prompt's request in flight or how the last one ended, `undefined` for neither. */
  readonly write: PromptWrite | undefined
  /** Sends the request; resolves to `true` once the server applied it and the catalog shows it. */
  readonly onSend: (request: PromptOverrideRequest) => Promise<boolean>
}

function overridePatch(entry: PromptEntry): string | null {
  if (entry.override_value === null) return null
  const patch = createTwoFilesPatch('', '', entry.file_value ?? '', entry.override_value, undefined, undefined, { context: 3 })
  // The view says which text is which, so the two file lines above the first change are left out.
  const firstChange = patch.indexOf('@@')
  return firstChange < 0 ? '' : patch.slice(firstChange)
}

export function PromptDetail({ prompt: { entry, name, about, usedFrom }, canEdit, draft, onDraft, write, onSend }: PromptDetailProps) {
  const [chosenView, setView] = useState<DetailView>('text')
  const busy = write?.kind === 'sending'
  const note = write === undefined || write.kind === 'sending' ? null : writeEndText(write)
  const patch = overridePatch(entry)
  // With the override gone there is nothing to compare.
  const view: DetailView = patch === null ? 'text' : chosenView
  const text = draft ?? entry.effective
  const dirty = draft !== undefined && draft !== entry.effective

  const views: readonly (readonly [DetailView, string])[] = [
    ['text', canEdit ? '고치기' : '지금 쓰는 글'],
    ['compare', '기본 글과 비교'],
  ]

  return html`
    <div className="pr-pane" data-testid="prompt-detail">
      <div>
        <h3 className=${name === undefined ? 'mono' : undefined}>${name ?? entry.key}</h3>
        <div style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>${about}</div>
      </div>
      <div className="pr-chips">
        ${entry.source !== 'file' && html`<${SourceChip} source=${entry.source} />`}
        ${entry.operator_surface === 'fragment' && html`<${Chip} tone="neutral" title="서버가 더 큰 글에 끼워 넣습니다">조각</${Chip}>`}
        ${entry.template_variables.map(variable => html`<${Chip} key=${variable} tone="info" title="서버가 채우는 자리">{{${variable}}}</${Chip}>`)}
      </div>
      ${entry.override_default_moved && html`
        <div role="status" className="wka-card" style=${{ borderColor: 'var(--warn-border)', background: 'var(--warn-soft)', color: 'var(--warn-fg)', fontSize: 'var(--fs-12)' }}>
          고친 뒤에 기본 글이나 서버가 채우는 자리가 바뀌었습니다. 지금은 고친 글을 씁니다. 「기본 글과 비교」에서 확인하세요.
        </div>
      `}
      ${entry.authoring_issues.map(issue => html`
        <div key=${`${issue.source_file}:${issue.value}`} role="alert" className="ap-error">
          ${issue.source_file} 의 ${issue.field} 값 「${issue.value}」을 읽지 못했습니다.
        </div>
      `)}

      ${patch !== null && html`
        <div className="ap-viewseg" role="group" aria-label="프롬프트 보기 선택" style=${{ alignSelf: 'flex-start', flexWrap: 'wrap' }}>
          ${views.map(([id, label]) => html`
            <button key=${id} type="button" data-view=${id} aria-pressed=${view === id} className=${`ap-viewbtn ${view === id ? 'on' : ''}`} onClick=${() => setView(id)}>
              ${label}
            </button>
          `)}
        </div>
      `}

      ${view === 'text' && !canEdit && html`<pre className="mono pr-text" data-testid="prompt-effective">${entry.effective}</pre>`}
      ${view === 'compare' && patch !== null && html`<${UnifiedDiffView} diffText=${patch} testId="prompt-override-diff" />`}
      ${view === 'text' && canEdit && html`
        <textarea
          aria-label=${`${name ?? entry.key} 고치기`}
          aria-busy=${busy}
          className="mono pr-text"
          value=${text}
          readOnly=${busy}
          spellCheck=${false}
          onInput=${(e: SyntheticEvent) => onDraft(entry.key, (e.currentTarget as HTMLTextAreaElement).value)}
        />
        ${note !== null && html`<div role="alert" className="ap-error" data-testid="prompt-refusal">${note}</div>`}
        <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}>${usedFrom}${entry.source !== 'override' && ' 고치면 「기본 글로 되돌리기」가 나옵니다.'}</div>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
          <button type="button" className="btn-primary" data-testid="prompt-save" disabled=${busy || !dirty} onClick=${() => void onSend({ action: 'set', key: entry.key, value: text })}>
            저장
          </button>
          <button type="button" className="btn-ghost" data-testid="prompt-discard" disabled=${busy || draft === undefined} onClick=${() => onDraft(entry.key, undefined)}>
            고친 것 버리기
          </button>
          ${entry.source === 'override' && html`
            <${ConfirmButton}
              label=${`${name ?? entry.key} 기본 글로 되돌리기`}
              question="저장한 글을 지우고 기본 글을 씁니다. 지운 글은 되찾을 수 없습니다."
              className="btn-ghost"
              testId="prompt-clear"
              isWaiting=${busy}
              onConfirm=${() => void onSend({ action: 'clear', key: entry.key })}
            >기본 글로 되돌리기<//>
          `}
        </div>
      `}
      <div className="mono pr-key">
        ${name !== undefined && html`<div>${entry.key}</div>`}
        ${entry.file_path !== null && html`<div>${entry.file_path}</div>`}
        <div>지금 쓰는 글 ${entry.char_count.toLocaleString()} bytes</div>
      </div>
    </div>
  `
}
