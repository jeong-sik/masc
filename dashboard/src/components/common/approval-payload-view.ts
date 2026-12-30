/**
 * Security-honest structured viewer for Gate and Tool Approval payloads.
 *
 * Never mutates, truncates, or collapses duplicate keys; preserves exact 64-bit
 * integer digits, flags hidden bidi/zero-width characters and long whitespace
 * gaps, and explicitly badges unwrapped double-encoded JSON strings.
 */

import { Fragment, useMemo, useState, type ReactNode } from 'react'
import { parseTree, type Node, type ParseError } from 'jsonc-parser'
import { html } from '../../lib/html'
import { tokenClassName, tokenizeCodeLines } from './code-highlighter'
import { ShortId } from './short-id'
import './rich-code-preview.css'
import './approval-payload-view.css'

export const argumentLabels: ReadonlyMap<string, string> = new Map([
  ['channel', '채널'],
  ['channel_id', '채널 ID'],
  ['text', '내용'],
  ['content', '내용'],
  ['thread_ts', '스레드'],
  ['owner', '소유자'],
  ['repo', '저장소'],
  ['branch', '브랜치'],
  ['path', '경로'],
  ['file_path', '파일 경로'],
  ['title', '제목'],
  ['subject', '제목'],
  ['body', '본문'],
  ['message', '메시지'],
  ['to', '받는 사람'],
  ['cc', '참조'],
  ['bcc', '숨은 참조'],
  ['query', '쿼리'],
  ['secret', '민감값'],
  ['tool', '도구'],
  ['effect', '하려는 일'],
  ['sources', '출처'],
  ['command', '명령'],
  ['cmd', '명령'],
  ['sql', 'SQL'],
  ['url', 'URL'],
  ['surface', '채널'],
  ['arguments', '인자'],
  ['payload', '페이로드'],
])

const ENVELOPE_LABELS: ReadonlyMap<string, string> = new Map([
  ['fingerprint', '요청 지문'],
  ['scope', '승인 범위'],
])

const STRICT_JSON_OPTIONS = {
  disallowComments: true,
  allowTrailingComma: false,
  allowEmptyContent: false,
} as const

const PLAIN_KEY = /^[a-zA-Z_][\w.-]*$/u
const SHORT_ID_KEY = /^(?:fingerprint|scope|.+_hash|.+_sha256|.+_sha512|.+_digest|hash|sha256)$/u
const HASH_OR_UUID_VALUE = /^(?:[0-9a-f]{24,64}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/iu

const MONOSPACE_KEYS: ReadonlySet<string> = new Set([
  'command',
  'cmd',
  'sql',
  'file_path',
  'path',
  'url',
  'uri',
  'href',
  'channel_id',
  'thread_ts',
  'branch',
  'repo',
  'owner',
  'tool',
  'cwd',
  'workdir',
])

const HUGE_LINE_LIMIT = 12
const HUGE_CHAR_LIMIT = 1200
const LONG_SCALAR_CHARS = 80
const DEFAULT_MAX_DEPTH = 3

/** The object's fields. Null for a duplicate key, so that a request being reviewed never loses one. */
export function argumentFields(node?: Node): ReadonlyMap<string, Node> | null {
  if (node?.type !== 'object') return null
  const result = new Map<string, Node>()
  for (const property of node.children ?? []) {
    const [key, value] = property.children ?? []
    if (typeof key?.value !== 'string' || !value || result.has(key.value)) return null
    result.set(key.value, value)
  }
  return result
}

/** True when any object anywhere in the JSON AST contains duplicate or malformed keys. */
export function hasDuplicateKeys(node?: Node): boolean {
  if (!node) return false
  if (node.type === 'object') {
    const seen = new Set<string>()
    for (const property of node.children ?? []) {
      const [key, value] = property.children ?? []
      if (typeof key?.value !== 'string' || !value) return true
      if (seen.has(key.value)) return true
      seen.add(key.value)
      if (hasDuplicateKeys(value)) return true
    }
    return false
  }
  if (node.type === 'array') {
    for (const child of node.children ?? []) {
      if (hasDuplicateKeys(child)) return true
    }
    return false
  }
  return false
}

/** Whether every key can stand as a label. */
export const hasPlainKeys = (args: ReadonlyMap<string, Node>): boolean =>
  args.size > 0 && [...args.keys()].every((key) => PLAIN_KEY.test(key))

/** A string a person could take for another value: padded, empty, or spelled like a JSON scalar or container. */
const looksLikeAnother = (value: string): boolean =>
  value === '' || value !== value.trim() || /^(?:null|true|false|-?\d|\[|\{)/u.test(value)

/** The value as sent: a string without its quotes when it has no escape, anything else as its JSON bytes. */
export function argumentToken(source: string, node: Node): string {
  const raw = source.slice(node.offset, node.offset + node.length)
  return node.type === 'string' && !looksLikeAnother(node.value) && raw.slice(1, -1) === node.value ? node.value : raw
}

const PICTURE = String.raw`(?:\p{Extended_Pictographic}|\p{Regional_Indicator}{2})[\ufe0e\ufe0f\u{1f3fb}-\u{1f3ff}]?`
const EMOJI = String.raw`${PICTURE}(?:\u200d${PICTURE})*|[0-9#*]\ufe0f\u20e3`
// A character that takes no ink or turns the text around. The line breaks and tabs of a message are not among them.
const UNSEEN = String.raw`[^\P{C}\n\t]|[\p{Default_Ignorable_Code_Point}\u2028\u2029\u2800]`
// The joiners and selectors inside one emoji are part of its picture, so an emoji is matched whole and first.
const EMOJI_OR_UNSEEN = new RegExp(`(${EMOJI})|(?:${UNSEEN})`, 'gu')

/** The text with each unseen character written as its code. JSON lets most of them stand unescaped. */
export const withCodes = (text: string): string =>
  text.replace(EMOJI_OR_UNSEEN, (char, emoji?: string) => emoji ?? `\\u{${char.codePointAt(0)!.toString(16)}}`)

// Blank enough to push what follows it out of the card: three blank lines, or forty spaces. The indentation of the
// line after a gap is not part of it.
const LONG_GAP = /((?:[^\S\n]*\n){4,}|[^\S\n]{40,})/

/** A gap's length. What follows blank lines still starts a line: after `# comment` it would read as part of it. */
function gapNote(gap: string, key: number): ReactNode {
  const lineBreaks = gap.split('\n').length - 1
  return lineBreaks === 0
    ? html`<em key=${key} className="kp-call-gap">빈칸 ${gap.length}자</em>`
    : html`<em key=${key} className="kp-call-gap">${'\n'}빈 줄 ${lineBreaks - 1}개${'\n'}</em>`
}

/** Text of a request as a person can check it: nothing in it is unseen, and a long gap says how long it is. */
export function drawnText(text: string): ReactNode {
  const parts = withCodes(text).split(LONG_GAP)
  if (parts.length === 1) return parts[0]
  // `split` puts what the group matched at the odd places.
  return parts.map((part, i) => (i % 2 === 0 ? part : gapNote(part, i)))
}

/** Whether a string, drawn without its quotes, could be taken for another value: padded, empty, quoted, or JSON. */
export function readsAsAnother(text: string): boolean {
  if (text === '' || text !== text.trim() || /^".*"$/su.test(text)) return true
  try {
    JSON.parse(text)
    return true
  } catch {
    return false
  }
}

export function isHugeText(text: string): boolean {
  if (text.length > HUGE_CHAR_LIMIT) return true
  let lines = 1
  for (let i = 0; i < text.length; i += 1) {
    if (text.charCodeAt(i) === 10) {
      lines += 1
      if (lines > HUGE_LINE_LIMIT) return true
    }
  }
  return false
}

/**
 * Lossless JSON pretty-printer backed by `jsonc-parser` `parseTree`.
 * Slices every leaf token directly from `source` so 64-bit integers, duplicate
 * keys, and exact escape sequences survive indentation with zero byte loss.
 */
export function formatLosslessJson(source: string): string | null {
  const errors: ParseError[] = []
  const root = parseTree(source, errors, STRICT_JSON_OPTIONS)
  if (!root || errors.length > 0) return null

  const print = (node: Node, depth: number): string => {
    if (node.type === 'object') {
      const props = node.children ?? []
      if (props.length === 0) return '{}'
      const innerIndent = '  '.repeat(depth + 1)
      const closeIndent = '  '.repeat(depth)
      const lines: string[] = []
      for (const prop of props) {
        const [keyNode, valNode] = prop.children ?? []
        if (!keyNode || !valNode) return source.slice(node.offset, node.offset + node.length)
        const rawKey = source.slice(keyNode.offset, keyNode.offset + keyNode.length)
        lines.push(`${innerIndent}${rawKey}: ${print(valNode, depth + 1)}`)
      }
      return `{\n${lines.join(',\n')}\n${closeIndent}}`
    }
    if (node.type === 'array') {
      const items = node.children ?? []
      if (items.length === 0) return '[]'
      const innerIndent = '  '.repeat(depth + 1)
      const closeIndent = '  '.repeat(depth)
      const lines = items.map((child) => `${innerIndent}${print(child, depth + 1)}`)
      return `[\n${lines.join(',\n')}\n${closeIndent}]`
    }
    return source.slice(node.offset, node.offset + node.length)
  }

  return print(root, 0)
}

// ── Closed sum types for structured payload inspection ───────────────────

export type ScalarValueKind = 'string' | 'number' | 'boolean' | 'null' | 'redacted' | 'empty'

export interface ScalarPillItem {
  readonly valueKind: ScalarValueKind
  readonly display: string
}

export type RawJsonFallbackReason = 'max_depth' | 'unstructured'

export type ApprovalArrayItem =
  | { readonly kind: 'object'; readonly entries: readonly ApprovalFieldEntry[] }
  | { readonly kind: 'scalar'; readonly valueKind: ScalarValueKind; readonly display: string }
  | { readonly kind: 'raw_json'; readonly raw: string; readonly wire: string; readonly reason: RawJsonFallbackReason }

export type ApprovalFieldKind =
  | { readonly kind: 'text'; readonly value: string; readonly trailingNewlines: number; readonly monospace: boolean }
  | { readonly kind: 'scalar'; readonly valueKind: ScalarValueKind; readonly display: string; readonly monospace: boolean }
  | { readonly kind: 'short_id'; readonly value: string }
  | { readonly kind: 'pills'; readonly items: readonly ScalarPillItem[] }
  | {
      readonly kind: 'nested_object'
      readonly entries: readonly ApprovalFieldEntry[]
      readonly fromJsonString: boolean
      readonly rawStringToken?: string
    }
  | {
      readonly kind: 'nested_array'
      readonly items: readonly ApprovalArrayItem[]
      readonly fromJsonString: boolean
      readonly rawStringToken?: string
    }
  | { readonly kind: 'raw_json'; readonly raw: string; readonly wire: string; readonly reason: RawJsonFallbackReason }

export interface ApprovalFieldEntry {
  readonly key: string
  readonly label: string | null
  readonly field: ApprovalFieldKind
}

export type UnformattableReason = 'not_json' | 'duplicate_key' | 'non_plain_key' | 'non_object'

export type ParsedApprovalPayload =
  | { readonly kind: 'empty_object' }
  | { readonly kind: 'fields'; readonly entries: readonly ApprovalFieldEntry[] }
  | { readonly kind: 'unformattable'; readonly reason: UnformattableReason }

function classifyScalarNode(source: string, node: Node): ScalarPillItem {
  const raw = source.slice(node.offset, node.offset + node.length)
  if (node.type === 'number') return { valueKind: 'number', display: raw }
  if (node.type === 'boolean') return { valueKind: 'boolean', display: raw }
  if (node.type === 'null') return { valueKind: 'null', display: 'null' }
  const decoded = String(node.value ?? '')
  if (decoded === '[REDACTED]' && raw === '"[REDACTED]"') {
    return { valueKind: 'redacted', display: '[REDACTED]' }
  }
  if (!readsAsAnother(decoded) && withCodes(decoded) === decoded) {
    return { valueKind: 'string', display: decoded }
  }
  return { valueKind: 'string', display: raw }
}

function isScalarNode(node: Node): boolean {
  return node.type === 'string' || node.type === 'number' || node.type === 'boolean' || node.type === 'null'
}

function tryUnwrapJsonString(
  rawToken: string,
  decoded: string,
  depth: number,
  maxDepth: number,
): ApprovalFieldKind | null {
  if (depth > maxDepth) return null
  if (decoded.length < 2 || decoded !== decoded.trim()) return null
  if (withCodes(decoded) !== decoded || withCodes(rawToken) !== rawToken) return null

  const startsObj = decoded.startsWith('{') && decoded.endsWith('}')
  const startsArr = decoded.startsWith('[') && decoded.endsWith(']')
  if (!startsObj && !startsArr) return null

  const innerErrors: ParseError[] = []
  const innerRoot = parseTree(decoded, innerErrors, STRICT_JSON_OPTIONS)
  if (!innerRoot || innerErrors.length > 0 || hasDuplicateKeys(innerRoot)) return null

  if (startsObj && innerRoot.type === 'object') {
    const innerFields = argumentFields(innerRoot)
    if (!innerFields || innerFields.size === 0 || !hasPlainKeys(innerFields)) return null
    return {
      kind: 'nested_object',
      entries: classifyEntries(decoded, innerFields, depth + 1, maxDepth),
      fromJsonString: true,
      rawStringToken: rawToken,
    }
  }

  if (startsArr && innerRoot.type === 'array') {
    const children = innerRoot.children ?? []
    if (children.length === 0 || !children.every((child) => child.type === 'object')) return null
    const items = children.map((child) => classifyArrayItem(decoded, child, depth + 1, maxDepth))
    return {
      kind: 'nested_array',
      items,
      fromJsonString: true,
      rawStringToken: rawToken,
    }
  }

  return null
}

function classifyArrayItem(source: string, child: Node, depth: number, maxDepth: number): ApprovalArrayItem {
  if (isScalarNode(child)) {
    const scalar = classifyScalarNode(source, child)
    return { kind: 'scalar', valueKind: scalar.valueKind, display: scalar.display }
  }
  const wire = source.slice(child.offset, child.offset + child.length)
  if (child.type === 'object' && depth <= maxDepth) {
    const fields = argumentFields(child)
    if (fields && fields.size === 0) {
      return { kind: 'scalar', valueKind: 'empty', display: '{}' }
    }
    if (fields && hasPlainKeys(fields)) {
      return { kind: 'object', entries: classifyEntries(source, fields, depth + 1, maxDepth) }
    }
  }
  const reason: RawJsonFallbackReason = depth > maxDepth ? 'max_depth' : 'unstructured'
  return { kind: 'raw_json', raw: formatLosslessJson(wire) ?? wire, wire, reason }
}

function classifyField(
  source: string,
  key: string,
  node: Node,
  depth: number,
  maxDepth: number,
): ApprovalFieldKind {
  const wire = source.slice(node.offset, node.offset + node.length)
  const mono = MONOSPACE_KEYS.has(key)

  if (node.type === 'string') {
    const decoded = node.value as string
    if (SHORT_ID_KEY.test(key) && HASH_OR_UUID_VALUE.test(decoded) && wire.slice(1, -1) === decoded) {
      return { kind: 'short_id', value: decoded }
    }
    if (decoded === '[REDACTED]' && wire === '"[REDACTED]"') {
      return { kind: 'scalar', valueKind: 'redacted', display: '[REDACTED]', monospace: true }
    }
    const unwrapped = tryUnwrapJsonString(wire, decoded, depth, maxDepth)
    if (unwrapped !== null) return unwrapped

    const safeUnquoted = !readsAsAnother(decoded) && withCodes(decoded) === decoded
    if (safeUnquoted) {
      if (decoded.includes('\n') || decoded.length >= LONG_SCALAR_CHARS) {
        return { kind: 'text', value: decoded, trailingNewlines: 0, monospace: mono }
      }
      return { kind: 'scalar', valueKind: 'string', display: decoded, monospace: mono }
    }

    const trailingMatch = /(\n+)$/.exec(decoded)
    if (trailingMatch) {
      const trailingNewlines = trailingMatch[1]!.length
      const body = decoded.slice(0, -trailingNewlines)
      if (body.includes('\n') && !readsAsAnother(body) && withCodes(body) === body) {
        return { kind: 'text', value: body, trailingNewlines, monospace: mono }
      }
    }

    if (wire.length >= LONG_SCALAR_CHARS) {
      return { kind: 'text', value: wire, trailingNewlines: 0, monospace: true }
    }
    return { kind: 'scalar', valueKind: 'string', display: wire, monospace: true }
  }

  if (node.type === 'number') {
    return { kind: 'scalar', valueKind: 'number', display: wire, monospace: true }
  }
  if (node.type === 'boolean') {
    return { kind: 'scalar', valueKind: 'boolean', display: wire, monospace: true }
  }
  if (node.type === 'null') {
    return { kind: 'scalar', valueKind: 'null', display: 'null', monospace: true }
  }

  if (node.type === 'array') {
    const children = node.children ?? []
    if (children.length === 0) {
      return { kind: 'scalar', valueKind: 'empty', display: '[]', monospace: true }
    }
    const allShortScalars = children.every((child) => {
      if (!isScalarNode(child)) return false
      const item = classifyScalarNode(source, child)
      return !item.display.includes('\n') && item.display.length < LONG_SCALAR_CHARS
    })
    if (allShortScalars) {
      return { kind: 'pills', items: children.map((child) => classifyScalarNode(source, child)) }
    }
    if (depth > maxDepth) {
      return { kind: 'raw_json', raw: formatLosslessJson(wire) ?? wire, wire, reason: 'max_depth' }
    }
    return {
      kind: 'nested_array',
      items: children.map((child) => classifyArrayItem(source, child, depth + 1, maxDepth)),
      fromJsonString: false,
    }
  }

  if (node.type === 'object') {
    const fields = argumentFields(node)
    if (fields && fields.size === 0) {
      return { kind: 'scalar', valueKind: 'empty', display: '{}', monospace: true }
    }
    if (depth > maxDepth || !fields || !hasPlainKeys(fields)) {
      const reason: RawJsonFallbackReason = depth > maxDepth ? 'max_depth' : 'unstructured'
      return { kind: 'raw_json', raw: formatLosslessJson(wire) ?? wire, wire, reason }
    }
    return {
      kind: 'nested_object',
      entries: classifyEntries(source, fields, depth + 1, maxDepth),
      fromJsonString: false,
    }
  }

  return { kind: 'raw_json', raw: formatLosslessJson(wire) ?? wire, wire, reason: 'unstructured' }
}

function classifyEntries(
  source: string,
  fields: ReadonlyMap<string, Node>,
  depth: number,
  maxDepth: number,
  isGateEnvelope = false,
): readonly ApprovalFieldEntry[] {
  const entries: ApprovalFieldEntry[] = []
  for (const [key, node] of fields) {
    const field = classifyField(source, key, node, depth, maxDepth)
    const envelopeLabel = isGateEnvelope ? ENVELOPE_LABELS.get(key) : undefined
    entries.push({
      key,
      label: argumentLabels.get(key) ?? envelopeLabel ?? null,
      field,
    })
  }
  return entries
}

export function parseApprovalPayload(
  source: string,
  opts?: { readonly maxDepth?: number },
): ParsedApprovalPayload {
  const errors: ParseError[] = []
  const root = parseTree(source, errors, STRICT_JSON_OPTIONS)
  if (!root || errors.length > 0) {
    return { kind: 'unformattable', reason: 'not_json' }
  }
  if (root.type !== 'object') {
    return { kind: 'unformattable', reason: 'non_object' }
  }
  if (hasDuplicateKeys(root)) {
    return { kind: 'unformattable', reason: 'duplicate_key' }
  }
  const fields = argumentFields(root)
  if (!fields) {
    return { kind: 'unformattable', reason: 'duplicate_key' }
  }
  if (fields.size === 0) {
    return { kind: 'empty_object' }
  }
  if (!hasPlainKeys(fields)) {
    return { kind: 'unformattable', reason: 'non_plain_key' }
  }
  const maxDepth = opts?.maxDepth ?? DEFAULT_MAX_DEPTH
  const isGateEnvelope = fields.has('tool') && fields.has('effect')
  return { kind: 'fields', entries: classifyEntries(source, fields, 1, maxDepth, isGateEnvelope) }
}

// ── Syntax-highlighted lossless JSON code block ──────────────────────────

export function LosslessJsonCode({
  source,
  wrap,
  expanded,
}: {
  readonly source: string
  readonly wrap: boolean
  readonly expanded: boolean
}) {
  const lines = useMemo(
    () => tokenizeCodeLines(source, { kind: 'base', lang: 'json' }),
    [source],
  )
  return html`
    <pre
      className="wk-code-preview aip-raw-code"
      data-wrap=${wrap ? 'true' : 'false'}
      data-expanded=${expanded ? 'true' : undefined}
    ><code>${lines.map((tokens, lineIdx) => html`<${Fragment} key=${lineIdx}>${lineIdx > 0 ? '\n' : ''}${tokens.map((tok, tokIdx) => {
      const cls = tokenClassName(tok.kind)
      const content = drawnText(tok.text)
      return cls
        ? html`<span key=${tokIdx} className=${cls}>${content}</span>`
        : html`<${Fragment} key=${tokIdx}>${content}<//>`
    })}<//>`)}</code></pre>
  `
}

// ── Structured Payload View Components ───────────────────────────────────

function ExpandableTextBlock({
  text,
  monospace,
  rawFallback = false,
  trailingNewlines = 0,
}: {
  readonly text: string
  readonly monospace: boolean
  readonly rawFallback?: boolean
  readonly trailingNewlines?: number
}) {
  const huge = isHugeText(trailingNewlines > 0 ? `${text}${'\n'.repeat(trailingNewlines)}` : text)
  const [expanded, setExpanded] = useState(false)
  const drawn = useMemo(() => drawnText(text), [text])
  return html`
    <div className="aip-text-wrap">
      <div
        className="aip-text-block"
        data-mono=${monospace ? 'true' : undefined}
        data-raw-fallback=${rawFallback ? 'true' : undefined}
        data-scrollable=${huge ? 'true' : undefined}
        data-expanded=${huge && expanded ? 'true' : undefined}
      >
        <bdi>${drawn}</bdi>${trailingNewlines > 0 && html`<em className="kp-call-gap" data-trailing-newlines=${trailingNewlines}>${'\n'}끝 줄바꿈 ${trailingNewlines}개</em>`}
      </div>
      ${huge && html`
        <button
          type="button"
          className="btn-ghost btn-compact aip-inline-btn aip-expand-btn"
          aria-expanded=${expanded}
          onClick=${() => setExpanded((prev) => !prev)}
        >
          ${expanded ? '기본 높이' : '전체 높이'}
        </button>
      `}
    </div>
  `
}

function ScalarValue({
  valueKind,
  display,
  monospace,
}: {
  readonly valueKind: ScalarValueKind
  readonly display: string
  readonly monospace: boolean
}) {
  if (valueKind === 'redacted') {
    return html`<span className="aip-badge aip-badge--redacted">[REDACTED]</span>`
  }
  return html`
    <span
      className="aip-scalar"
      data-value-kind=${valueKind}
      data-mono=${monospace ? 'true' : undefined}
    ><bdi>${drawnText(display)}</bdi></span>
  `
}

function FieldRow({ entry }: { readonly entry: ApprovalFieldEntry }) {
  const { key, label, field } = entry
  const [showRawString, setShowRawString] = useState(false)
  const fromJsonString = (field.kind === 'nested_object' || field.kind === 'nested_array') && field.fromJsonString
  const rawStringToken = (field.kind === 'nested_object' || field.kind === 'nested_array')
    ? field.rawStringToken
    : undefined
  const isBlock = field.kind === 'text'
    || field.kind === 'nested_object'
    || field.kind === 'nested_array'
    || field.kind === 'raw_json'

  let body: ReactNode
  if (fromJsonString && showRawString && rawStringToken !== undefined) {
    body = html`<${ExpandableTextBlock} text=${rawStringToken} monospace=${true} />`
  } else {
    switch (field.kind) {
      case 'text':
        body = html`<${ExpandableTextBlock} text=${field.value} monospace=${field.monospace} trailingNewlines=${field.trailingNewlines} />`
        break
      case 'scalar':
        body = html`<${ScalarValue} valueKind=${field.valueKind} display=${field.display} monospace=${field.monospace} />`
        break
      case 'short_id':
        body = html`<${ShortId} value=${field.value} what=${label ?? key} />`
        break
      case 'pills':
        body = html`
          <ul className="aip-pills">
            ${field.items.map((item, idx) => html`
              <li key=${idx} className="aip-pill" data-value-kind=${item.valueKind}>
                <bdi>${drawnText(item.display)}</bdi>
              </li>
            `)}
          </ul>
        `
        break
      case 'nested_object':
        body = html`
          <div className="aip-nested-card" data-from-json-string=${field.fromJsonString ? 'true' : undefined}>
            <${FieldList} entries=${field.entries} />
          </div>
        `
        break
      case 'nested_array':
        body = html`
          <div className="aip-nested-card" data-from-json-string=${field.fromJsonString ? 'true' : undefined}>
            <ol className="aip-array-list">
              ${field.items.map((item, idx) => html`
                <li key=${idx} className="aip-array-item">
                  <span className="aip-array-head">
                    <span className="aip-array-index">#${idx + 1}</span>
                    ${item.kind === 'raw_json' && html`
                      <span className="aip-badge aip-badge--raw" data-raw-reason=${item.reason}>
                        ${item.reason === 'max_depth' ? '원문 JSON · 깊이 제한' : '원문 JSON'}
                      </span>
                    `}
                  </span>
                  ${item.kind === 'object'
                    ? html`<${FieldList} entries=${item.entries} />`
                    : item.kind === 'scalar'
                      ? html`<${ScalarValue} valueKind=${item.valueKind} display=${item.display} monospace=${item.valueKind !== 'string'} />`
                      : html`<${ExpandableTextBlock} text=${item.raw} monospace=${true} rawFallback=${true} />`}
                </li>
              `)}
            </ol>
          </div>
        `
        break
      case 'raw_json':
        body = html`<${ExpandableTextBlock} text=${field.raw} monospace=${true} rawFallback=${true} />`
        break
    }
  }

  return html`
    <div className="aip-row" data-field=${key} data-layout=${isBlock ? 'block' : undefined}>
      <dt className="aip-dt">
        <span className="aip-dt-label">
          ${label && html`<span className="aip-label">${label}</span>`}
          <code className="aip-key">${key}</code>
        </span>
        ${fromJsonString && rawStringToken !== undefined && html`
          <span className="aip-dt-meta">
            <span className="aip-badge aip-badge--info">JSON 문자열</span>
            <button
              type="button"
              className="btn-ghost btn-compact aip-inline-btn"
              aria-pressed=${showRawString}
              onClick=${() => setShowRawString((prev) => !prev)}
            >
              ${showRawString ? '구조 보기' : '문자열 원문'}
            </button>
          </span>
        `}
        ${field.kind === 'raw_json' && html`
          <span className="aip-dt-meta">
            <span className="aip-badge aip-badge--raw" data-raw-reason=${field.reason}>
              ${field.reason === 'max_depth' ? '원문 JSON · 깊이 제한' : '원문 JSON'}
            </span>
          </span>
        `}
      </dt>
      <dd className="aip-dd">${body}</dd>
    </div>
  `
}

function FieldList({ entries }: { readonly entries: readonly ApprovalFieldEntry[] }) {
  return html`
    <dl className="aip-dl">
      ${entries.map((entry) => html`<${FieldRow} key=${entry.key} entry=${entry} />`)}
    </dl>
  `
}

export interface ApprovalPayloadViewProps {
  readonly source?: string
  readonly parsed?: ParsedApprovalPayload
  readonly maxDepth?: number
}

/**
 * Renders a security-honest structured view of a Gate or Tool Approval JSON object.
 * Returns null when the payload is unformattable so callers fall back to lossless raw bytes.
 */
export function ApprovalPayloadView({ source, parsed, maxDepth }: ApprovalPayloadViewProps) {
  const result = useMemo(
    () => parsed ?? (source !== undefined ? parseApprovalPayload(source, { maxDepth }) : null),
    [parsed, source, maxDepth],
  )
  if (!result || result.kind === 'unformattable') return null
  if (result.kind === 'empty_object') {
    return html`<p className="kp-call-none aip-empty">함께 보내는 값이 없습니다.</p>`
  }
  return html`<${FieldList} entries=${result.entries} />`
}
