import { html } from '../../lib/html'
import type { ReactNode } from 'react'
import type { PromptSource } from '../../__generated__/PromptsTabPrompt_prompt.graphql'

export type ChipTone = 'neutral' | 'info' | 'ok' | 'warn' | 'bad' | 'brass'

function toneStyle(tone: ChipTone): Record<string, string> {
  switch (tone) {
    case 'neutral':
      return { background: 'var(--chip-bg)', borderColor: 'var(--line-quiet)', color: 'var(--fg-2)' }
    case 'info':
      return { background: 'var(--info-soft)', borderColor: 'var(--info-border)', color: 'var(--info-fg)' }
    case 'ok':
      return { background: 'var(--ok-soft)', borderColor: 'var(--ok-border)', color: 'var(--ok-fg)' }
    case 'warn':
      return { background: 'var(--warn-soft)', borderColor: 'var(--warn-border)', color: 'var(--warn-fg)' }
    case 'bad':
      return { background: 'var(--err-soft)', borderColor: 'var(--err-border)', color: 'var(--err-fg)' }
    case 'brass':
      return { background: 'var(--brass-soft)', borderColor: 'var(--brass-border)', color: 'var(--brass-fg)' }
  }
}

export function Chip(props: { readonly tone: ChipTone; readonly children: ReactNode; readonly title?: string }) {
  return html`
    <span
      title=${props.title}
      style=${{
        ...toneStyle(props.tone),
        display: 'inline-flex',
        alignItems: 'center',
        padding: '0 var(--sp-2)',
        border: '1px solid',
        borderRadius: 'var(--radius-pill)',
        fontSize: 'var(--fs-11)',
        whiteSpace: 'nowrap',
      }}
    >${props.children}</span>
  `
}

/** Where the text in force came from, in the words an operator reads. */
export function SourceChip(props: { readonly source: PromptSource }) {
  switch (props.source) {
    case 'OVERRIDE':
      return html`<${Chip} tone="brass" title="저장한 글이 기본 글 대신 쓰입니다">고친 글</${Chip}>`
    case 'FILE':
      return html`<${Chip} tone="neutral" title="config/prompts 파일의 글을 그대로 씁니다">기본 글</${Chip}>`
    case 'MISSING':
      return html`<${Chip} tone="bad" title="파일에도 저장한 것에도 글이 없습니다">글 없음</${Chip}>`
    default:
      return html`<${Chip} tone="warn" title="알 수 없는 값입니다. 페이지를 새로고침하세요.">${props.source}</${Chip}>`
  }
}
