import type { ReactNode } from 'react'
import { useDiffLayout } from './unified-diff'
import { html } from '../../lib/html'
import { HighlightedCodeBlock } from './rich-code-preview'
import {
  editBody,
  languageTagOfPath,
  sourceBody,
  sourceLines,
  type DecodedSourcePayload,
} from './source-payload'
import { codeLineContent, useCodeTokens, type CodeTokenRows } from './use-code-tokens'
import './rich-code-preview.css'
import './source-payload-view.css'

type EditSide = 'del' | 'add'

const EDIT_MARKER: Readonly<Record<EditSide, string>> = { del: '-', add: '+' }

function fieldValue(value: unknown): string {
  return typeof value === 'string' ? value : JSON.stringify(value)
}

function editRows(side: EditSide, body: string, tokens: CodeTokenRows | null) {
  return sourceLines(body).map((line, index) => html`
    <span key=${`${side}:${index}`} className="udiff-row source-edit-row" data-kind=${side}>
      <span className="udiff-gutter" aria-hidden="true">${EDIT_MARKER[side]}</span>
      <span className="udiff-code">${codeLineContent(tokens, index, line)}</span>
    </span>
  `)
}

/**
 * An edit as removed rows, then added rows. Each side is lexed whole, so a
 * string or comment that spans lines keeps its colour. An Edit input does
 * not say where in the file it applies, so the rows carry no line numbers.
 */
function EditDiffBlock(props: {
  readonly oldText: string
  readonly newText: string
  readonly rawLang: string | null
}) {
  const oldBody = editBody(props.oldText)
  const newBody = editBody(props.newText)
  const oldTokens = useCodeTokens(oldBody, props.rawLang)
  const newTokens = useCodeTokens(newBody, props.rawLang)
  const { split, setSplit, wrapped, setWrapped } = useDiffLayout()
  const removed = editRows('del', oldBody, oldTokens)
  const added = editRows('add', newBody, newTokens)
  return html`
    <div className=${`udiff-shell source-edit${wrapped ? ' is-wrapped' : ''}`}>
      <div className="udiff-toolbar">
        <span className="udiff-stat-badge">편집 입력</span>
        <div className="udiff-actions">
          <button type="button" className="rich-code-btn" aria-pressed=${split}
            onClick=${() => setSplit(!split)}>나란히 보기</button>
          <button type="button" className="rich-code-btn" aria-pressed=${wrapped}
            onClick=${() => setWrapped(!wrapped)}>줄바꿈</button>
        </div>
      </div>
      <pre className="udiff-pre mono" data-testid="source-edit-diff">${split
        ? html`<span className="udiff-pairing">
            <span className="udiff-pair udiff-pair-label"><span>변경 전</span><span>변경 후</span></span>
            <span className="udiff-pair">
              <span>${removed.length ? removed : html`<span className="source-edit-empty">빈 문자열</span>`}</span>
              <span>${added.length ? added : html`<span className="source-edit-empty">빈 문자열</span>`}</span>
            </span>
          </span>`
        : html`${removed}${added}`}</pre>
    </div>
  `
}

/**
 * A tool payload that carries a file's text: its other fields, then the
 * text as code in the file's language. A Read result numbers its rows from
 * the line it starts at.
 */
export function SourcePayloadView(props: {
  readonly payload: DecodedSourcePayload
  readonly formatted?: ReactNode
  /** A file line to show and mark in a file's text; an edit has no lines. */
  readonly highlightLine?: number | null
}) {
  const { source, rest } = props.payload
  const rawLang = languageTagOfPath(source.path)
  return html`
    <div className="source-payload" data-testid="source-payload">
      ${rest.length > 0 && html`
        <div className="source-payload-fields">
          ${rest.map(([key, value]) => html`
            <span key=${key} className="source-payload-field mono">${key}: ${fieldValue(value)}</span>
          `)}
        </div>
      `}
      ${source.kind === 'file_text'
        ? props.formatted ?? html`<${HighlightedCodeBlock}
            source=${sourceBody(source.text)}
            rawLang=${rawLang ?? ''}
            firstLine=${source.firstLine}
            highlightLine=${props.highlightLine ?? null}
          />`
        : html`<${EditDiffBlock} oldText=${source.oldText} newText=${source.newText} rawLang=${rawLang} />`}
    </div>
  `
}
