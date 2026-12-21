/**
 * A Keeper file's outline beside its text in a tool card.
 *
 * - GET /api/v1/lsp/question?keeper=<k>&question=symbols&path=<p>  (CanAdmin,
 *   `{ ok, data }`): the Keeper's language server, run in its sandbox, names
 *   the file's symbols with their kinds and lines.
 *
 * Asked only when the reader opens the outline, here or with the Files tab's
 * button: each question starts a language server in the Keeper's sandbox
 * and holds its endpoint while it runs.
 */

import { html } from '../../lib/html'
import { useState } from 'react'
import { SourcePayloadView } from '../../components/common/source-payload-view'
import { ConnectorProse } from './connector-prose'
import { languageTagOfPath, type DecodedSourcePayload } from '../../components/common/source-payload'
import {
  apiRequest,
  authSession,
  canAccessAdmin,
  resourceCache,
  type ApiError,
  type Observed,
} from '../../core'
import {
  describeWireType,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import './keeper-code-outline.css'

/** The LSP symbol kinds, 1 to 26, as the route names them. */
export const OUTLINE_KINDS = [
  'file', 'module', 'namespace', 'package', 'class', 'method', 'property', 'field',
  'constructor', 'enum', 'interface', 'function', 'variable', 'constant', 'string',
  'number', 'boolean', 'array', 'object', 'key', 'null', 'enum_member', 'struct',
  'event', 'operator', 'type_parameter',
] as const

/** `other` is a kind newer than the list; its LSP number is kept beside it. */
export type OutlineKind = (typeof OUTLINE_KINDS)[number] | 'other'

export interface OutlineSymbol {
  readonly name: string
  readonly kind: OutlineKind
  readonly kindCode: number
  readonly detail: string | null
  /** 1-based, the name's line: where a pick goes. */
  readonly line: number
  readonly character: number
  readonly endLine: number
  readonly children: readonly OutlineSymbol[]
}

const CONTEXT = 'GET /api/v1/lsp/question?question=symbols'

function isOutlineKind(value: string): value is OutlineKind {
  return value === 'other' || (OUTLINE_KINDS as readonly string[]).includes(value)
}

function decodeSymbol(raw: unknown): OutlineSymbol {
  const rec = expectWireRecord(raw, CONTEXT)
  const kind = expectRequiredStringField(rec, 'kind', CONTEXT)
  if (!isOutlineKind(kind)) {
    throw new Error(`${CONTEXT}: "kind" 필드의 종류를 모릅니다 (${kind}).`)
  }
  const detail = rec['detail']
  if (detail !== null && detail !== undefined && typeof detail !== 'string') {
    throw new Error(`${CONTEXT}: "detail" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(detail)} 수신).`)
  }
  const children = rec['children']
  if (!Array.isArray(children)) {
    throw new Error(`${CONTEXT}: "children" 필드는 목록이어야 합니다 (${describeWireType(children)} 수신).`)
  }
  return {
    name: expectRequiredStringField(rec, 'name', CONTEXT),
    kind,
    kindCode: expectRequiredNumberField(rec, 'kind_code', CONTEXT),
    detail: typeof detail === 'string' ? detail : null,
    line: expectRequiredNumberField(rec, 'line', CONTEXT),
    character: expectRequiredNumberField(rec, 'character', CONTEXT),
    endLine: expectRequiredNumberField(rec, 'end_line', CONTEXT),
    children: children.map(decodeSymbol),
  }
}

/** The route's `data`. One unreadable symbol fails the outline rather than
 *  leaving a hole in it. */
export function decodeOutlineData(raw: unknown): readonly OutlineSymbol[] {
  const rec = expectWireRecord(raw, CONTEXT)
  const question = expectRequiredStringField(rec, 'question', CONTEXT)
  if (question !== 'symbols') {
    throw new Error(`${CONTEXT}: 개요가 아닌 답입니다 (question=${question}).`)
  }
  const symbols = rec['symbols']
  if (!Array.isArray(symbols)) {
    throw new Error(`${CONTEXT}: "symbols" 필드는 목록이어야 합니다 (${describeWireType(symbols)} 수신).`)
  }
  return symbols.map(decodeSymbol)
}

/** One mark per family, the TUI's: what a reader scans an outline for is
 *  where the functions, the types and the modules are. */
export function outlineMark(kind: OutlineKind): string {
  switch (kind) {
    case 'function': case 'method': case 'constructor': case 'operator':
      return 'ƒ'
    case 'class': case 'interface': case 'struct': case 'enum': case 'type_parameter':
      return 'τ'
    case 'module': case 'namespace': case 'package': case 'file':
      return 'M'
    case 'variable': case 'field': case 'property': case 'constant': case 'enum_member':
    case 'key': case 'event':
      return 'v'
    case 'string': case 'number': case 'boolean': case 'array': case 'object': case 'null':
      return '·'
    case 'other':
      return '?'
  }
}

export interface OutlineRow {
  readonly symbol: OutlineSymbol
  readonly depth: number
}

/** The tree in reading order, each row with its nesting depth. */
export function outlineRows(symbols: readonly OutlineSymbol[], depth = 0): readonly OutlineRow[] {
  return symbols.flatMap((symbol) => [{ symbol, depth }, ...outlineRows(symbol.children, depth + 1)])
}

export const outlineKey = (keeper: string, path: string): string =>
  `keepers:code-outline:${keeper}:${path}`

const OUTLINE_TTL_MS = 30_000

export function loadOutline(
  keeper: string,
  path: string,
  reason: 'mount' | 'manual',
): Promise<Observed<readonly OutlineSymbol[]>> {
  const query =
    `keeper=${encodeURIComponent(keeper)}&question=symbols&path=${encodeURIComponent(path)}`
  return resourceCache.fetch<readonly OutlineSymbol[]>(
    outlineKey(keeper, path),
    (signal) => apiRequest<readonly OutlineSymbol[]>({
      method: 'GET',
      path: `/api/v1/lsp/question?${query}`,
      envelope: 'ok_data',
      decode: decodeOutlineData,
      signal,
    }),
    { ttlMs: OUTLINE_TTL_MS, reason },
  )
}

/** What a failed outline says. The route is the operator's: another session
 *  is told so instead of reading a bare 403. */
export function outlineFailureText(error: ApiError): string {
  if (error.kind === 'forbidden') return '개요는 운영자 세션에서만 볼 수 있습니다.'
  return error.message
}

export function OutlinePanel(props: {
  readonly observed: Observed<readonly OutlineSymbol[]>
  readonly picked: number | null
  readonly canJump: boolean
  readonly onPick: (line: number) => void
  readonly onRetry: () => void
}) {
  const { observed } = props
  switch (observed.kind) {
    case 'loading':
      return html`<p className="kp-outline-note" role="status">언어 서버에 묻는 중…</p>`
    case 'absent':
    case 'unreported':
      return html`<p className="kp-outline-note">${observed.reason ?? '개요가 없습니다.'}</p>`
    case 'failed':
      return html`
        <div className="kp-outline-note" role="alert" data-testid="code-outline-failed">
          <span>${outlineFailureText(observed.error)}</span>
          <button type="button" className="rich-code-btn" onClick=${props.onRetry}>다시</button>
        </div>
      `
    case 'value': {
      const rows = outlineRows(observed.data)
      if (rows.length === 0) {
        return html`<p className="kp-outline-note" data-testid="code-outline-empty">심볼이 없습니다.</p>`
      }
      return html`
        <ol className="kp-outline-list mono" data-testid="code-outline-list">
          ${rows.map(({ symbol, depth }, index) => html`
            <li key=${index}>
              <button
                type="button"
                className=${`kp-outline-row${symbol.line === props.picked ? ' is-picked' : ''}`}
                style=${{ '--outline-depth': depth }}
                data-kind=${symbol.kind}
                disabled=${!props.canJump}
                title=${symbol.detail ?? symbol.kind}
                onClick=${() => props.onPick(symbol.line)}
              >
                <span className="kp-outline-mark" aria-hidden="true">${outlineMark(symbol.kind)}</span>
                <span className="kp-outline-name">${symbol.name}</span>
                <span className="kp-outline-line">${symbol.line}</span>
              </button>
            </li>
          `)}
        </ol>
      `
    }
  }
}

/**
 * A Keeper's file text with its outline. The outline is offered for a Read
 * result's text, to a session the route admits; a Write input, an edit or
 * another session sees the text as before. The outline is the file as it is
 * now, which a preview read earlier may not be: the panel says so. A pick
 * marks the line in the text when the preview numbers its rows.
 */
interface KeeperSourceProps {
  readonly keeper: string
  readonly payload: DecodedSourcePayload
  /** A tool result's text; a tool's input (Write) carries text that was
   *  not read from the file. */
  readonly offerOutline: boolean
}

// The outline query is addressed by Keeper and path. Do not carry an open
// panel or a picked line into another file, tool input or access context.
export function KeeperSourcePayload(props: KeeperSourceProps) {
  const { source } = props.payload
  const offered = props.offerOutline && source.kind === 'file_text' && canAccessAdmin(authSession.value)
  const key = JSON.stringify([props.keeper, source.kind, source.path, props.offerOutline, offered])
  return html`<${FileView} key=${key} ...${props} offered=${offered} />`
}

function FileView(props: KeeperSourceProps & { readonly offered: boolean }) {
  const { source } = props.payload
  const { offered } = props
  const [open, setOpen] = useState(false)
  const [picked, setPicked] = useState<number | null>(null)
  const [formatted, setFormatted] = useState(false)
  const lang = languageTagOfPath(source.path)
  const markdown = source.kind === 'file_text' && !!source.text.trim() && (lang === 'md' || lang === 'markdown')
  const toggle = () => {
    if (!open) {
      setFormatted(false)
      void loadOutline(props.keeper, source.path, 'mount')
    }
    setOpen(!open)
  }
  const view = html`<${SourcePayloadView} payload=${props.payload} highlightLine=${picked}
    formatted=${markdown && formatted && source.kind === 'file_text'
      ? html`<div className="cp-paper" tabIndex=${0}><${ConnectorProse} source=${source.text} /></div>`
      : undefined} />`
  if (!offered && !markdown) return view
  const canJump = source.kind === 'file_text' && source.firstLine !== null
  return html`
    <div className=${`kp-source-outline${offered && open ? ' is-open' : ''}`} data-testid="keeper-source-outline">
      <div className="kp-source-outline-bar">
        ${markdown && html`<button type="button" className="rich-code-btn" aria-pressed=${formatted}
          onClick=${() => { setOpen(false); setFormatted(!formatted) }}>
          ${formatted ? '소스 보기' : '서식 보기'}
        </button>`}
        ${offered && html`<button
          type="button"
          className=${`rich-code-btn${open ? ' is-active' : ''}`}
          aria-expanded=${open ? 'true' : 'false'}
          data-testid="code-outline-toggle"
          onClick=${toggle}
        >
          개요
        </button>`}
        ${offered && open && !canJump && html`
          <span className="kp-outline-note">이 미리보기는 줄 번호가 없어서 개요에서 줄로 갈 수 없습니다.</span>
        `}
      </div>
      <div className="kp-source-outline-body">
        ${view}
        ${offered && open && html`
          <section className="kp-outline" aria-label="파일 개요">
            <p className="kp-outline-note" data-testid="code-outline-now">지금 파일의 개요입니다. 미리보기는 그때 읽은 내용이라 줄이 다를 수 있습니다.</p>
            <${OutlinePanel}
              observed=${resourceCache.observe<readonly OutlineSymbol[]>(outlineKey(props.keeper, source.path)).value}
              picked=${picked}
              canJump=${canJump}
              onPick=${setPicked}
              onRetry=${() => void loadOutline(props.keeper, source.path, 'manual')}
            />
          </section>
        `}
      </div>
    </div>
  `
}
