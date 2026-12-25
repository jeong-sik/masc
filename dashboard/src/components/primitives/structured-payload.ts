/**
 * Shared collapsible structured payload viewer for JSON and long text parameters/results.
 *
 * - Toggleable `Tree` (lazy expandable JSON tree with depth limit, array pagination,
 *   4KB head+tail string preview, per-node Copy Path / Copy Value, Expand/Collapse All,
 *   inline key/value search filter, and secret redaction toggle matching TUI `Json_tree`)
 *   vs `Raw` syntax-highlighted JSON / plain formatted view.
 * - `Wrap` toggle, `Copy` button, byte/line count badge.
 * - Default-collapsed when `defaultCollapsed` is true or payload exceeds thresholds
 *   (`> 8` lines or `> 600` chars), showing a compact 1-line preview.
 */

import { formatDisplayJson, parseDisplayJson } from '../../lib/display-json'
import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import type { CodeToken } from '../common/code-highlighter'
import { copyToClipboard } from '../common/copyable-code'
import '../common/rich-code-preview.css'

export const DEFAULT_COLLAPSE_LINES = 8
export const DEFAULT_COLLAPSE_CHARS = 600
export const DEFAULT_MAX_DEPTH = 6
export const DEFAULT_ARRAY_PAGE_SIZE = 50
export const DEFAULT_OBJECT_PAGE_SIZE = 30
export const DEFAULT_STRING_PREVIEW_CHARS = 4096

export interface ParsedStructuredPayload {
  readonly isJson: boolean
  readonly parsed: unknown
  readonly formatted: string
  readonly bytes: number
  readonly lines: number
}

export interface StructuredPayloadViewProps {
  readonly value: unknown
  readonly label?: string
  readonly defaultCollapsed?: boolean
  readonly defaultMode?: 'tree' | 'raw'
  readonly redactSecrets?: boolean
  readonly collapseThresholdLines?: number
  readonly collapseThresholdChars?: number
  readonly maxDepth?: number
  readonly arrayPageSize?: number
  readonly objectPageSize?: number
  readonly maxStringPreviewChars?: number
  readonly testId?: string
  readonly bodyTestId?: string
  readonly className?: string
  readonly emptyText?: string
}

const UTF8_ENCODER = new TextEncoder()
const IDENTIFIER_KEY_RE = /^[A-Za-z_$][A-Za-z0-9_$]*$/

const EXACT_NON_SECRET_KEYS = new Set([
  'tokens', 'token_usage', 'token_count', 'tokens_per_sec',
  'input_tokens', 'output_tokens', 'cache_read_tokens', 'cache_write_tokens',
  'max_tokens', 'total_tokens', 'prompt_tokens', 'completion_tokens',
  'context_tokens',
])

const SAFE_METADATA_SUFFIXES = [
  '_env', '-env', '_file', '-file', '_path', '-path', '_count', '-count',
  '_counts', '_limit', '-limit', '_budget', '_rate', '_per_sec', '_usage',
  '-usage', '_tokens', '-tokens', '_len', '_length', '_size', '_hash',
  '_sha256', '_id', '_ids', '_name', '_names', '_type', '_kind', '_mode',
  '_source', '_header', '_prefix', '_set', '_present', '_configured',
] as const

/** The names OCaml `Secret_patterns.is_sensitive_key` answers true for. */
const EXACT_SENSITIVE_KEYS = new Set([
  'access_key', 'access_key_id', 'access_token', 'api_key', 'api_secret',
  'api_token', 'apikey', 'auth_token', 'authorization', 'bearer_token',
  'client_secret', 'cookie', 'credential', 'credentials', 'id_token',
  'passphrase', 'password', 'passwd', 'private_key', 'proxy-authorization',
  'refresh_token', 'secret', 'secret_access_key', 'secret_key',
  'secretaccesskey', 'session_token', 'set-cookie', 'token',
  'x-api-key', 'x-auth-token', 'x-goog-api-key',
  'www-authenticate', 'proxy-authenticate', 'authentication-info',
  'proxy-authentication-info',
])

const SECRET_KEY_NEEDLES = [
  'secret', 'password', 'passwd', 'passphrase', 'credential',
  'api_key', 'api-key', 'apikey', 'access_key', 'access-key',
  'private_key', 'private-key', 'signing_key', 'signing-key',
  'encryption_key', 'encryption-key', 'authorization', 'bearer',
] as const

/**
 * Mirrors OCaml `Secret_patterns.has_secret_token_shape` + `Json_tree.is_secret_value`:
 * unanchored word-bounded token matchers so secrets embedded mid-string (e.g. inside
 * shell commands or auth headers) are redacted while ordinary IDs (`task-1234`, `ASIAN`,
 * `ASIA/SEOUL`) are preserved.
 */
const SECRET_VALUE_TOKEN_RES: readonly RegExp[] = [
  /-----BEGIN [A-Z ]*PRIVATE KEY-----/i,
  /:\/\/[A-Za-z0-9\-._~%!$&'()*+,;=]*:[A-Za-z0-9\-._~%!$&'()*+,;=:@]+@/,
  /\bsk-[A-Za-z0-9-]+/,
  /\b(?:sk_live_|sk_test_|rk_live_)[A-Za-z0-9_]+/,
  /\bAKIA[A-Za-z0-9]{16}\b/,
  /\bASIA[A-Z0-9]{16}\b/,
  /\bxox[baprs]-[A-Za-z0-9-]+/,
  /\b(?:github_pat_|gh[pousr]_)[A-Za-z0-9_.-]+/,
  /\b(?:mpat_|msvc_|mplay_)[A-Za-z0-9_.-]+/,
  /\bBearer\s+[A-Za-z0-9][^\s]{5,}/i,
]

function formatPayloadBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B'
  if (bytes < 1024) return `${bytes} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`
}

/** Whether a key names a command, whose value is what runs. Mirrors OCaml `Command_secret_mask.names_command`. */
export function isCommandJsonKey(key: string): boolean {
  return /^arg[sv]$|(?:^|[_-])(?:command|cmd)$/.test(key.trim().toLowerCase())
}

/** Mirrors OCaml `Secret_key_name.is_secret`. */
export function isSecretJsonKey(key: string): boolean {
  const lower = key.trim().toLowerCase()
  if (!lower) return false
  if (EXACT_NON_SECRET_KEYS.has(lower)) return false
  if (SAFE_METADATA_SUFFIXES.some((suffix) => lower.endsWith(suffix))) return false
  if (EXACT_SENSITIVE_KEYS.has(lower)) return true
  if (SECRET_KEY_NEEDLES.some((needle) => lower.includes(needle))) return true
  const segs = lower.split(/[_\-.\s/:]+/).filter(Boolean)
  if (segs.includes('pat')) return true
  return lower === 'token' || lower.endsWith('_token') || lower.endsWith('-token')
}

/** Mirrors OCaml `Json_tree.is_secret_value` + `Secret_patterns.has_secret_token_shape`. */
export function isSecretJsonValue(raw: string): boolean {
  const s = raw.trim()
  if (s.length < 8) return false
  return SECRET_VALUE_TOKEN_RES.some((re) => re.test(s))
}

// A name and what is given to it: `NAME=value`, `Name: value`, `--name=value`, `--name value`, and a JSON field
// however its quotes are written. A value the server has already masked is not one. The value is only looked at, not
// taken: it can be the next name, as in `Header: Authorization: ...`.
const NAMED_VALUE_RE = /(?<![\w-])-*(\w[\w-]*)[\\"'`*]*\s*[:=]\s*(?!\[REDACTED\]|\s|$)/g
const FLAG_VALUE_RE = /(?<![\w-])--(\w[\w-]*)\s+(?!\[REDACTED\]|\s|$)/g

/** Whether prose holds a secret, by its shape or by the name it is given to. It says nothing of where the secret
 *  ends: a pattern that stops one character early would leave the rest of a key in the open. */
export function proseHoldsSecret(text: string): boolean {
  return isSecretJsonValue(text) || [NAMED_VALUE_RE, FLAG_VALUE_RE].some((re) => (
    [...text.matchAll(re)].some(([, name]) => isSecretJsonKey(name!))
  ))
}

export function formatJsonPath(parentPath: string, key: string | number): string {
  if (typeof key === 'number') return `${parentPath}[${key}]`
  if (IDENTIFIER_KEY_RE.test(key)) return `${parentPath}.${key}`
  return `${parentPath}[${JSON.stringify(key)}]`
}

export function redactJsonValue(
  value: unknown,
  inSecret = false,
  seen: WeakSet<object> = new WeakSet(),
): unknown {
  if (value === null || typeof value !== 'object') {
    if (inSecret || (typeof value === 'string' && isSecretJsonValue(value))) {
      return '[REDACTED]'
    }
    return value
  }
  if (seen.has(value)) return '[CIRCULAR]'
  seen.add(value)
  try {
    if (Array.isArray(value)) {
      return value.map((item) => redactJsonValue(item, inSecret, seen))
    }
    // Preserve arbitrary JSON keys as data, even when a caller reads
    // the masked object before serializing it.
    return Object.fromEntries(Object.entries(value).map(([key, child]) =>
      [key, redactJsonValue(child, inSecret || isSecretJsonKey(key), seen)]))
  } finally {
    seen.delete(value)
  }
}

function serializeCopyValue(
  value: unknown,
  redacted: boolean,
  redactSecrets: boolean,
): string {
  if (value === null || typeof value !== 'object') {
    if (redacted) return '[REDACTED]'
    if (typeof value === 'string') return value
    if (value === null) return 'null'
    return String(value)
  }
  const safeValue = redactSecrets ? redactJsonValue(value, redacted) : value
  try {
    return formatDisplayJson(safeValue) ?? String(safeValue)
  } catch {
    return String(safeValue)
  }
}

function valueMatchesQuery(
  name: string | undefined,
  value: unknown,
  queryLower: string,
  depth: number,
  maxDepth: number,
  redact: boolean,
  inSecret: boolean,
): boolean {
  if (!queryLower) return true
  if (name !== undefined && name.toLowerCase().includes(queryLower)) return true
  const keySecret = redact && name !== undefined && isSecretJsonKey(name)
  const effectiveSecret = inSecret || keySecret
  if (value === null || typeof value !== 'object') {
    if (effectiveSecret || (redact && typeof value === 'string' && isSecretJsonValue(value))) {
      return '[redacted]'.includes(queryLower)
    }
    return String(value).toLowerCase().includes(queryLower)
  }
  if (depth >= maxDepth) return false
  if (Array.isArray(value)) {
    return value.some((item, idx) =>
      valueMatchesQuery(String(idx), item, queryLower, depth + 1, maxDepth, redact, effectiveSecret),
    )
  }
  return Object.entries(value as Record<string, unknown>).some(([k, v]) =>
    valueMatchesQuery(k, v, queryLower, depth + 1, maxDepth, redact, effectiveSecret),
  )
}

export function parseStructuredPayload(value: unknown): ParsedStructuredPayload {
  if (value === undefined || value === null) {
    return { isJson: false, parsed: value, formatted: '', bytes: 0, lines: 0 }
  }
  if (typeof value === 'string') {
    const trimmed = value.trim()
    if (
      (trimmed.startsWith('{') && trimmed.endsWith('}'))
      || (trimmed.startsWith('[') && trimmed.endsWith(']'))
    ) {
      try {
        const parsed = parseDisplayJson(trimmed)
        const formatted = formatDisplayJson(parsed)
        return {
          isJson: true,
          parsed,
          formatted,
          bytes: UTF8_ENCODER.encode(formatted).length,
          lines: formatted === '' ? 0 : formatted.split('\n').length,
        }
      } catch {
        // Fall through to plain text formatting.
      }
    }
    return {
      isJson: false,
      parsed: value,
      formatted: value,
      bytes: UTF8_ENCODER.encode(value).length,
      lines: value === '' ? 0 : value.split('\n').length,
    }
  }
  try {
    const formatted = JSON.stringify(value, null, 2) ?? String(value)
    const isJson = typeof value === 'object'
    return {
      isJson,
      parsed: value,
      formatted,
      bytes: UTF8_ENCODER.encode(formatted).length,
      lines: formatted === '' ? 0 : formatted.split('\n').length,
    }
  } catch {
    const formatted = String(value)
    return {
      isJson: false,
      parsed: value,
      formatted,
      bytes: UTF8_ENCODER.encode(formatted).length,
      lines: formatted === '' ? 0 : formatted.split('\n').length,
    }
  }
}

export function shouldDefaultCollapse(
  formatted: string,
  maxLines = DEFAULT_COLLAPSE_LINES,
  maxChars = DEFAULT_COLLAPSE_CHARS,
): boolean {
  if (!formatted) return false
  if (formatted.length > maxChars) return true
  let lines = 1
  for (let i = 0; i < formatted.length; i += 1) {
    if (formatted.charCodeAt(i) === 10) {
      lines += 1
      if (lines > maxLines) return true
    }
  }
  return false
}

export function summarizePayload(parsed: unknown, formatted: string, maxChars = 120): string {
  if (Array.isArray(parsed)) {
    return `[${parsed.length} items]`
  }
  if (parsed !== null && typeof parsed === 'object') {
    const keys = Object.keys(parsed as Record<string, unknown>)
    if (keys.length === 0) return '{}'
    const shown = keys.slice(0, 5).join(', ')
    const more = keys.length > 5 ? `, +${keys.length - 5}` : ''
    const summary = `{ ${shown}${more} }`
    return summary.length > maxChars ? `${summary.slice(0, maxChars - 1)}…` : summary
  }
  const firstLine = formatted.split('\n').find((line) => line.trim().length > 0)?.trim() ?? formatted.trim()
  if (firstLine.length <= maxChars) return firstLine
  return `${firstLine.slice(0, maxChars - 1)}…`
}

export function splitHeadTailPreview(
  text: string,
  maxChars = DEFAULT_STRING_PREVIEW_CHARS,
): { readonly truncated: boolean; readonly head: string; readonly tail: string; readonly omittedChars: number } {
  if (text.length <= maxChars) {
    return { truncated: false, head: text, tail: '', omittedChars: 0 }
  }
  const half = Math.max(16, Math.floor(maxChars / 2))
  const head = text.slice(0, half)
  const tail = text.slice(text.length - half)
  return {
    truncated: true,
    head,
    tail,
    omittedChars: Math.max(0, text.length - head.length - tail.length),
  }
}

type BulkExpandCommand = { readonly kind: 'expand' | 'collapse'; readonly seq: number } | null

interface JsonTreeNodeProps {
  readonly name?: string
  readonly path: string
  readonly value: unknown
  readonly depth: number
  readonly maxDepth: number
  readonly arrayPageSize: number
  readonly objectPageSize: number
  readonly maxStringPreviewChars: number
  readonly redactSecrets: boolean
  readonly inSecretContainer: boolean
  readonly searchQuery: string
  readonly bulkCommand: BulkExpandCommand
  readonly onCopyNode: (kind: 'path' | 'value', text: string, nodePath: string) => void
  readonly copiedTag: string | null
}

function JsonStringLeaf({
  text,
  maxStringPreviewChars,
}: {
  readonly text: string
  readonly maxStringPreviewChars: number
}) {
  const [expanded, setExpanded] = useState(false)
  const preview = useMemo(
    () => splitHeadTailPreview(text, maxStringPreviewChars),
    [text, maxStringPreviewChars],
  )
  if (!preview.truncated || expanded) {
    return html`
      <span className="spv-str">"${text}"</span>
      ${preview.truncated && html`
        <button
          type="button"
          className="btn-ghost btn-compact spv-inline-btn"
          onClick=${() => setExpanded(false)}
        >
          문자열 접기
        </button>
      `}
    `
  }
  return html`
    <span className="spv-str" data-testid="spv-truncated-string">
      "${preview.head}
      <span className="spv-omitted"> … [${preview.omittedChars.toLocaleString()}자 생략] … </span>
      ${preview.tail}"
    </span>
    <button
      type="button"
      className="btn-ghost btn-compact spv-inline-btn"
      data-testid="spv-expand-string"
      onClick=${() => setExpanded(true)}
    >
      전체 보기 (${text.length.toLocaleString()}자)
    </button>
  `
}

function NodeCopyActions({
  path,
  value,
  redacted,
  redactSecrets,
  copiedTag,
  onCopyNode,
}: {
  readonly path: string
  readonly value: unknown
  readonly redacted: boolean
  readonly redactSecrets: boolean
  readonly copiedTag: string | null
  readonly onCopyNode: (kind: 'path' | 'value', text: string, nodePath: string) => void
}) {
  const pathCopied = copiedTag === `path:${path}`
  const valueCopied = copiedTag === `value:${path}`
  return html`
    <span className="spv-node-actions">
      <button
        type="button"
        className="spv-node-action-btn"
        data-testid="spv-copy-path"
        data-json-path=${path}
        title=${`경로 복사: ${path}`}
        onClick=${(e: SyntheticEvent) => {
          e.stopPropagation()
          onCopyNode('path', path, path)
        }}
      >
        ${pathCopied ? '경로됨' : '경로'}
      </button>
      <button
        type="button"
        className="spv-node-action-btn"
        data-testid="spv-copy-value"
        data-json-path=${path}
        title="값 복사"
        onClick=${(e: SyntheticEvent) => {
          e.stopPropagation()
          onCopyNode('value', serializeCopyValue(value, redacted, redactSecrets), path)
        }}
      >
        ${valueCopied ? '값됨' : '값'}
      </button>
    </span>
  `
}

function JsonTreeNode({
  name,
  path,
  value,
  depth,
  maxDepth,
  arrayPageSize,
  objectPageSize,
  maxStringPreviewChars,
  redactSecrets,
  inSecretContainer,
  searchQuery,
  bulkCommand,
  onCopyNode,
  copiedTag,
}: JsonTreeNodeProps) {
  const isArray = Array.isArray(value)
  const isObject = value !== null && typeof value === 'object' && !isArray
  const [open, setOpen] = useState(depth < 2)
  const [visibleCount, setVisibleCount] = useState(arrayPageSize)
  const [visibleKeys, setVisibleKeys] = useState(objectPageSize)

  useEffect(() => {
    if (!bulkCommand) return
    if (bulkCommand.kind === 'expand') setOpen(true)
    else setOpen(depth === 0)
  }, [bulkCommand, depth])

  const keyIsSecret = redactSecrets && name !== undefined && isSecretJsonKey(name)
  const nextSecretContainer = inSecretContainer || keyIsSecret
  const queryLower = searchQuery.trim().toLowerCase()

  useEffect(() => {
    setVisibleCount(arrayPageSize)
    setVisibleKeys(objectPageSize)
  }, [queryLower, arrayPageSize, objectPageSize])

  if (queryLower && !valueMatchesQuery(name, value, queryLower, depth, maxDepth, redactSecrets, inSecretContainer)) {
    return null
  }

  const effectiveOpen = queryLower ? true : open
  const keyPrefix = name !== undefined
    ? html`<span className="spv-key">"${name}"</span><span className="spv-punct">: </span>`
    : null

  if (!isArray && !isObject) {
    const isRedacted =
      redactSecrets
      && (nextSecretContainer || (typeof value === 'string' && isSecretJsonValue(value)))
    if (isRedacted) {
      return html`
        <div className="spv-leaf" data-json-path=${path}>
          ${keyPrefix}<span className="spv-secret-mask" data-testid="spv-redacted-secret">[REDACTED]</span>
          <${NodeCopyActions} path=${path} value=${value} redacted=${true} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
        </div>
      `
    }
    if (typeof value === 'string') {
      return html`
        <div className="spv-leaf" data-json-path=${path}>
          ${keyPrefix}<${JsonStringLeaf} text=${value} maxStringPreviewChars=${maxStringPreviewChars} />
          <${NodeCopyActions} path=${path} value=${value} redacted=${false} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
        </div>
      `
    }
    if (typeof value === 'number' || typeof value === 'bigint') {
      return html`
        <div className="spv-leaf" data-json-path=${path}>
          ${keyPrefix}<span className="spv-num">${String(value)}</span>
          <${NodeCopyActions} path=${path} value=${value} redacted=${false} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
        </div>
      `
    }
    if (typeof value === 'boolean') {
      return html`
        <div className="spv-leaf" data-json-path=${path}>
          ${keyPrefix}<span className="spv-bool">${String(value)}</span>
          <${NodeCopyActions} path=${path} value=${value} redacted=${false} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
        </div>
      `
    }
    return html`
      <div className="spv-leaf" data-json-path=${path}>
        ${keyPrefix}<span className="spv-null">null</span>
        <${NodeCopyActions} path=${path} value=${null} redacted=${false} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
      </div>
    `
  }

  if (depth >= maxDepth) {
    const summary = isArray ? `[${value.length} items]` : `{${Object.keys(value as Record<string, unknown>).length} keys}`
    return html`
      <div className="spv-leaf" data-testid="spv-depth-limit" data-json-path=${path}>
        ${keyPrefix}<span className="spv-punct">${summary} (깊이 제한)</span>
        <${NodeCopyActions} path=${path} value=${value} redacted=${nextSecretContainer} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
      </div>
    `
  }

  if (isArray) {
    const len = value.length
    if (len === 0) {
      return html`
        <div className="spv-leaf" data-json-path=${path}>
          ${keyPrefix}<span className="spv-punct">[]</span>
          <${NodeCopyActions} path=${path} value=${value} redacted=${nextSecretContainer} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
        </div>
      `
    }
    const shownEntries: Array<{ readonly item: unknown; readonly origIdx: number }> = []
    let remaining = 0
    if (effectiveOpen) {
      if (!queryLower) {
        const limit = Math.min(len, visibleCount)
        for (let i = 0; i < limit; i += 1) {
          shownEntries.push({ item: value[i], origIdx: i })
        }
        remaining = len - limit
      } else {
        for (let i = 0; i < len; i += 1) {
          const item = value[i]
          if (
            valueMatchesQuery(
              String(i),
              item,
              queryLower,
              depth + 1,
              maxDepth,
              redactSecrets,
              nextSecretContainer,
            )
          ) {
            if (shownEntries.length < visibleCount) {
              shownEntries.push({ item, origIdx: i })
            } else {
              remaining += 1
            }
          }
        }
      }
    }
    return html`
      <div className="spv-branch" data-json-path=${path}>
        <div className="spv-branch-head">
          <button
            type="button"
            className="spv-toggle"
            aria-expanded=${effectiveOpen ? 'true' : 'false'}
            onClick=${() => setOpen((v) => !v)}
          >
            <span className="spv-caret" aria-hidden="true">${effectiveOpen ? '▾' : '▸'}</span>
            ${keyPrefix}
            <span className="spv-punct">[${len} items]</span>
          </button>
          <${NodeCopyActions} path=${path} value=${value} redacted=${nextSecretContainer} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
        </div>
        ${effectiveOpen && html`
          <div className="spv-children">
            ${shownEntries.map(({ item, origIdx }) => html`
              <${JsonTreeNode}
                key=${origIdx}
                name=${String(origIdx)}
                path=${formatJsonPath(path, origIdx)}
                value=${item}
                depth=${depth + 1}
                maxDepth=${maxDepth}
                arrayPageSize=${arrayPageSize}
                objectPageSize=${objectPageSize}
                maxStringPreviewChars=${maxStringPreviewChars}
                redactSecrets=${redactSecrets}
                inSecretContainer=${nextSecretContainer}
                searchQuery=${searchQuery}
                bulkCommand=${bulkCommand}
                onCopyNode=${onCopyNode}
                copiedTag=${copiedTag}
              />
            `)}
            ${remaining > 0 && html`
              <button
                type="button"
                className="btn-ghost btn-compact spv-more-btn"
                data-testid="spv-array-more"
                onClick=${() => setVisibleCount((c) => c + arrayPageSize)}
              >
                더 보기 (+${Math.min(arrayPageSize, remaining)} / 남은 ${remaining}개)
              </button>
            `}
          </div>
        `}
      </div>
    `
  }

  const entries = Object.entries(value as Record<string, unknown>)
  if (entries.length === 0) {
    return html`
      <div className="spv-leaf" data-json-path=${path}>
        ${keyPrefix}<span className="spv-punct">{}</span>
        <${NodeCopyActions} path=${path} value=${value} redacted=${nextSecretContainer} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
      </div>
    `
  }

  const matchingEntries = queryLower
    ? entries.filter(([key, entry]) =>
      valueMatchesQuery(key, entry, queryLower, depth + 1, maxDepth, redactSecrets, nextSecretContainer))
    : entries
  const shownEntries = effectiveOpen ? matchingEntries.slice(0, visibleKeys) : []
  const remainingKeys = matchingEntries.length - shownEntries.length

  return html`
    <div className="spv-branch" data-json-path=${path}>
      <div className="spv-branch-head">
        <button
          type="button"
          className="spv-toggle"
          aria-expanded=${effectiveOpen ? 'true' : 'false'}
          onClick=${() => setOpen((v) => !v)}
        >
          <span className="spv-caret" aria-hidden="true">${effectiveOpen ? '▾' : '▸'}</span>
          ${keyPrefix}
          <span className="spv-punct">{${entries.length} keys}</span>
        </button>
        <${NodeCopyActions} path=${path} value=${value} redacted=${nextSecretContainer} redactSecrets=${redactSecrets} copiedTag=${copiedTag} onCopyNode=${onCopyNode} />
      </div>
      ${effectiveOpen && html`
        <div className="spv-children">
          ${shownEntries.map(([k, v]) => html`
            <${JsonTreeNode}
              key=${k}
              name=${k}
              path=${formatJsonPath(path, k)}
              value=${v}
              depth=${depth + 1}
              maxDepth=${maxDepth}
              arrayPageSize=${arrayPageSize}
              objectPageSize=${objectPageSize}
              maxStringPreviewChars=${maxStringPreviewChars}
              redactSecrets=${redactSecrets}
              inSecretContainer=${nextSecretContainer}
              searchQuery=${searchQuery}
              bulkCommand=${bulkCommand}
              onCopyNode=${onCopyNode}
              copiedTag=${copiedTag}
            />
          `)}
          ${remainingKeys > 0 && html`
            <button
              type="button"
              className="btn-ghost btn-compact spv-more-btn"
              data-testid="spv-object-more"
              onClick=${() => setVisibleKeys((c) => c + objectPageSize)}
            >
              키 더 보기 (+${Math.min(objectPageSize, remainingKeys)} / 남은 ${remainingKeys}개)
            </button>
          `}
        </div>
      `}
    </div>
  `
}

export function StructuredPayloadView(props: StructuredPayloadViewProps) {
  const {
    value,
    label,
    defaultCollapsed,
    defaultMode,
    redactSecrets: initialRedactSecrets = true,
    collapseThresholdLines = DEFAULT_COLLAPSE_LINES,
    collapseThresholdChars = DEFAULT_COLLAPSE_CHARS,
    maxDepth = DEFAULT_MAX_DEPTH,
    arrayPageSize = DEFAULT_ARRAY_PAGE_SIZE,
    objectPageSize = DEFAULT_OBJECT_PAGE_SIZE,
    maxStringPreviewChars = DEFAULT_STRING_PREVIEW_CHARS,
    testId,
    bodyTestId,
    className,
    emptyText = '데이터 없음',
  } = props

  const parsedPayload = useMemo(() => parseStructuredPayload(value), [value])
  const autoCollapse = useMemo(
    () => defaultCollapsed ?? shouldDefaultCollapse(parsedPayload.formatted, collapseThresholdLines, collapseThresholdChars),
    [defaultCollapsed, parsedPayload.formatted, collapseThresholdLines, collapseThresholdChars],
  )

  const [collapsed, setCollapsed] = useState(autoCollapse)
  const [mode, setMode] = useState<'tree' | 'raw'>(() =>
    defaultMode ?? (parsedPayload.isJson ? 'tree' : 'raw'),
  )
  const [wrap, setWrap] = useState(true)
  const [redactSecrets, setRedactSecrets] = useState(initialRedactSecrets)
  const [searchQuery, setSearchQuery] = useState('')
  const [bulkCommand, setBulkCommand] = useState<BulkExpandCommand>(null)
  const [copied, setCopied] = useState(false)
  const [copiedNodeTag, setCopiedNodeTag] = useState<string | null>(null)
  const [rawTokenRows, setRawTokenRows] = useState<readonly (readonly CodeToken[])[] | null>(null)
  const [rawTokenClass, setRawTokenClass] = useState<((kind: CodeToken['kind']) => string | null) | null>(null)

  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const nodeCopyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current) clearTimeout(copyTimerRef.current)
      if (nodeCopyTimerRef.current) clearTimeout(nodeCopyTimerRef.current)
    }
  }, [])

  useEffect(() => {
    setCollapsed(autoCollapse)
    setMode(defaultMode ?? (parsedPayload.isJson ? 'tree' : 'raw'))
    setCopied(false)
    setSearchQuery('')
  }, [parsedPayload.formatted, autoCollapse, defaultMode, parsedPayload.isJson])

  const effectiveMode = parsedPayload.isJson ? mode : 'raw'

  const displayedFormatted = useMemo(() => {
    if (!parsedPayload.formatted) return ''
    if (!redactSecrets) return parsedPayload.formatted
    if (parsedPayload.isJson) {
      try {
        return formatDisplayJson(redactJsonValue(parsedPayload.parsed)) ?? parsedPayload.formatted
      } catch {
        return parsedPayload.formatted
      }
    }
    return isSecretJsonValue(parsedPayload.formatted) ? '[REDACTED]' : parsedPayload.formatted
  }, [parsedPayload, redactSecrets])

  // Lazily syntax-highlight Raw JSON when visible.
  useEffect(() => {
    if (collapsed || effectiveMode !== 'raw' || !parsedPayload.isJson || !displayedFormatted) {
      setRawTokenRows(null)
      return undefined
    }
    let active = true
    void import('../common/code-highlighter').then((mod) => {
      if (!active) return
      setRawTokenRows(mod.tokenizeCodeLines(displayedFormatted, { kind: 'base', lang: 'json' }))
      setRawTokenClass(() => mod.tokenClassName)
    })
    return () => {
      active = false
    }
  }, [collapsed, effectiveMode, displayedFormatted, parsedPayload.isJson])

  const handleCopy = useCallback(async () => {
    if (!displayedFormatted) return
    const ok = await copyToClipboard(displayedFormatted)
    if (!ok || !mountedRef.current) return
    setCopied(true)
    if (copyTimerRef.current) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => {
      copyTimerRef.current = null
      if (mountedRef.current) setCopied(false)
    }, 1500)
  }, [displayedFormatted])

  const handleCopyNode = useCallback((kind: 'path' | 'value', text: string, nodePath: string) => {
    void copyToClipboard(text).then((ok) => {
      if (!ok || !mountedRef.current) return
      const tag = `${kind}:${nodePath}`
      setCopiedNodeTag(tag)
      if (nodeCopyTimerRef.current) clearTimeout(nodeCopyTimerRef.current)
      nodeCopyTimerRef.current = setTimeout(() => {
        nodeCopyTimerRef.current = null
        if (mountedRef.current) setCopiedNodeTag(null)
      }, 1500)
    })
  }, [])

  const summary = useMemo(
    () => (displayedFormatted ? summarizePayload(parsedPayload.parsed, displayedFormatted) : ''),
    [parsedPayload.parsed, displayedFormatted],
  )

  if (!parsedPayload.formatted) {
    return html`<div className="kp-block-status">${emptyText}</div>`
  }

  const badgeText = `${formatPayloadBytes(parsedPayload.bytes)} · ${parsedPayload.lines}줄`

  return html`
    <div
      className=${`spv-root ${className ?? ''}`.trim()}
      data-testid=${testId ?? 'structured-payload'}
      data-collapsed=${collapsed ? 'true' : 'false'}
    >
      <div className="spv-bar">
        <div className="spv-bar-left">
          ${label && html`<span className="kp-block-sublabel">${label}</span>`}
          <span className="kp-pill tnum" data-testid="spv-meta-badge">${badgeText}</span>
        </div>
        <div className="spv-bar-actions">
          ${!collapsed && parsedPayload.isJson && html`
            <div className="ap-viewseg spv-mode-seg" role="group" aria-label="표시 형식">
              <button
                type="button"
                className=${`ap-viewbtn spv-seg-btn ${effectiveMode === 'tree' ? 'on' : ''}`}
                aria-pressed=${effectiveMode === 'tree' ? 'true' : 'false'}
                data-testid="spv-mode-tree"
                onClick=${() => setMode('tree')}
              >
                Tree
              </button>
              <button
                type="button"
                className=${`ap-viewbtn spv-seg-btn ${effectiveMode === 'raw' ? 'on' : ''}`}
                aria-pressed=${effectiveMode === 'raw' ? 'true' : 'false'}
                data-testid="spv-mode-raw"
                onClick=${() => setMode('raw')}
              >
                Raw
              </button>
            </div>
          `}
          ${!collapsed && effectiveMode === 'tree' && html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              data-testid="spv-expand-all"
              onClick=${() => setBulkCommand((cur) => ({ kind: 'expand', seq: (cur?.seq ?? 0) + 1 }))}
            >
              모두 펼치기
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              data-testid="spv-collapse-all"
              onClick=${() => setBulkCommand((cur) => ({ kind: 'collapse', seq: (cur?.seq ?? 0) + 1 }))}
            >
              모두 접기
            </button>
          `}
          ${!collapsed && (parsedPayload.isJson || isSecretJsonValue(parsedPayload.formatted)) && html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-pressed=${redactSecrets ? 'true' : 'false'}
              data-testid="spv-redact-toggle"
              onClick=${() => setRedactSecrets((r) => !r)}
            >
              ${redactSecrets ? '민감값 숨김' : '민감값 표시'}
            </button>
          `}
          ${!collapsed && effectiveMode === 'raw' && html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              aria-pressed=${wrap ? 'true' : 'false'}
              data-testid="spv-wrap-toggle"
              onClick=${() => setWrap((w) => !w)}
            >
              줄바꿈
            </button>
          `}
          <button
            type="button"
            className="btn-ghost btn-compact"
            data-testid="spv-copy-btn"
            onClick=${() => void handleCopy()}
          >
            ${copied ? '복사됨' : '복사'}
          </button>
          <button
            type="button"
            className="btn-ghost btn-compact"
            aria-expanded=${!collapsed ? 'true' : 'false'}
            data-testid="spv-collapse-toggle"
            onClick=${() => setCollapsed((c) => !c)}
          >
            ${collapsed ? '펼치기' : '접기'}
          </button>
        </div>
      </div>

      ${!collapsed && effectiveMode === 'tree' && html`
        <div className="spv-tree-controls">
          <input
            type="search"
            className="spv-search-input mono"
            data-testid="spv-search-input"
            value=${searchQuery}
            placeholder="키 또는 값 필터링…"
            aria-label="JSON 키 또는 값 검색"
            onInput=${(e: SyntheticEvent) => setSearchQuery((e.currentTarget as HTMLInputElement).value)}
          />
          ${searchQuery && html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              onClick=${() => setSearchQuery('')}
            >
              지우기
            </button>
          `}
        </div>
      `}

      ${collapsed
        ? html`
            <button
              type="button"
              className="spv-collapsed-preview mono"
              data-testid=${bodyTestId ? `${bodyTestId}-preview` : 'spv-collapsed-preview'}
              onClick=${() => setCollapsed(false)}
              title="클릭하여 전체 내용 펼치기"
            >
              <span className="spv-preview-text">${summary}</span>
              <span className="spv-preview-hint">펼치기 ▾</span>
            </button>
          `
        : effectiveMode === 'tree'
          ? html`
              <div
                className="spv-tree mono"
                data-testid=${bodyTestId ?? 'spv-tree'}
              >
                <${JsonTreeNode}
                  path="$"
                  value=${parsedPayload.parsed}
                  depth=${0}
                  maxDepth=${maxDepth}
                  arrayPageSize=${arrayPageSize}
                  objectPageSize=${objectPageSize}
                  maxStringPreviewChars=${maxStringPreviewChars}
                  redactSecrets=${redactSecrets}
                  inSecretContainer=${false}
                  searchQuery=${searchQuery}
                  bulkCommand=${bulkCommand}
                  onCopyNode=${handleCopyNode}
                  copiedTag=${copiedNodeTag}
                />
              </div>
            `
          : html`
              <pre
                className=${`kp-block-pre spv-pre ${wrap ? 'spv-pre--wrap' : 'spv-pre--nowrap'}`}
                data-testid=${bodyTestId ?? 'spv-raw'}
              >${rawTokenRows && rawTokenClass
                ? rawTokenRows.map((row, idx) => html`<span key=${idx} className="spv-raw-line">${row.map((tok, ti) => {
                    const cls = rawTokenClass(tok.kind)
                    return cls ? html`<span key=${ti} className=${cls}>${tok.text}</span>` : tok.text
                  })}${idx < rawTokenRows.length - 1 ? '\n' : ''}</span>`)
                : displayedFormatted}</pre>
            `}
    </div>
  `
}
