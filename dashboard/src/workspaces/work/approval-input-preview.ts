import { html } from '../../lib/html'
import { useMemo, useState, type ReactElement, type ReactNode } from 'react'
import { findNodeAtLocation, getNodeValue, parseTree, visit, type ParseError } from 'jsonc-parser'
import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'

/** Capture the raw input token before the ordinary row decoder reads numbers. */
export function readGatePayload(text: unknown): unknown {
  if (typeof text !== 'string') throw new Error('승인 응답 원문을 읽을 수 없습니다.')
  const errors: ParseError[] = []
  const root = parseTree(text, errors, { disallowComments: true })
  if (!root || errors.length) throw new Error('승인 응답 JSON을 읽을 수 없습니다.')
  const raw: unknown = getNodeValue(root)
  const rows = findNodeAtLocation(root, ['approval_queue'])
  if (raw && typeof raw === 'object' && rows?.type === 'array') {
    const values = (raw as Record<string, unknown>).approval_queue
    if (Array.isArray(values)) {
      rows.children?.forEach((row, i) => {
        const item = values[i]
        const input = findNodeAtLocation(row, ['input'])
        if (!input || !item || typeof item !== 'object') return
        item.input_preview = text.slice(input.offset, input.offset + input.length)
      })
    }
  }
  return raw
}

type TextSpan = { readonly start: number; readonly end: number }
const REDACTED = '[REDACTED]'

// Keep these names aligned with Secret_patterns.sensitive_header_re. These
// values are sensitive even when they lack a recognizable credential format.
const SENSITIVE_HEADER_RE =
  /\b(?:proxy-authorization|authorization|set-cookie|cookie|x-api-key|x-goog-api-key|x-auth-token)[ \t]*:[ \t]*/gi

function quotedHeaderEnd(text: string, start: number, quote: string): number {
  for (let i = start; i < text.length; i++) {
    const ch = text[i]
    if (quote === '"') {
      if (ch === '\\') {
        i++
        continue
      }
      // Nested shell expressions can have their own quotes. Their boundaries
      // are unknown here, so keep the rest of the value hidden.
      if (ch === '`' || (ch === '$' && (text[i + 1] === '(' || text[i + 1] === '{'))) {
        return text.length
      }
    }
    if (ch === quote) {
      // An adjacent word can extend the same shell argument. Keep masking
      // if there is no definite boundary for the credential.
      return i + 1 === text.length || /[\s;|&<>()]/.test(text[i + 1] ?? '')
        ? i : text.length
    }
  }
  return text.length
}

function headerValueSpans(text: string): TextSpan[] {
  const headers = new RegExp(SENSITIVE_HEADER_RE)
  const spans: TextSpan[] = []
  for (let match = headers.exec(text); match; match = headers.exec(text)) {
    const start = headers.lastIndex
    let before = match.index - 1
    while (before >= 0 && (text[before] === ' ' || text[before] === '\t')) before--
    const quote = text[before]
    const quoted = quote === '"' || quote === "'"
    // A quote immediately after whitespace or an assignment starts a shell
    // argument. With an ambiguous quote, mask through the end of the value.
    const knownOpening = before === 0 || /[\s=]/.test(text[before - 1] ?? '')
    let end = text.length
    if (quoted && knownOpening) {
      end = quotedHeaderEnd(text, start, quote)
    } else if (!quoted) {
      const lineEnd = text.slice(start).search(/[\r\n]/)
      if (lineEnd >= 0) end = start + lineEnd
    }
    if (end > start) spans.push({ start, end })
    headers.lastIndex = end
  }
  return spans
}

type HeaderSpans = (text: string) => TextSpan[]
const noHeaderSpans: HeaderSpans = () => []

function maskSpans(text: string, spans: readonly TextSpan[]): string {
  if (spans.length === 0) return text
  let offset = 0
  const parts: string[] = []
  for (const { start, end } of spans) {
    parts.push(text.slice(offset, start), REDACTED)
    offset = end
  }
  return parts.join('') + text.slice(offset)
}

// Each advance corresponds to one decoded UTF-16 unit, including a JSON
// escape. Mapping offsets lets us keep the original spelling elsewhere.
function encodedStringOffsets(token: string): number[] {
  const offsets = [1]
  for (let i = 1; i < token.length - 1;) {
    i += token[i] === '\\' ? (token[i + 1] === 'u' ? 6 : 2) : 1
    offsets.push(i)
  }
  return offsets
}

function maskedLiteral(value: string, token: string, headerSpans: HeaderSpans): string {
  const spans = headerSpans(value)
  if (isSecretJsonValue(maskSpans(value, spans))) return JSON.stringify(REDACTED)
  if (spans.length === 0) return token
  const offsets = encodedStringOffsets(token)
  return maskSpans(token, spans.map(({ start, end }) => ({
    start: offsets[start]!,
    end: offsets[end]!,
  })))
}

function maskedTruncatedHeader(value: string, token: string, headerSpans: HeaderSpans): string | undefined {
  const lastHeader = headerSpans(value).at(-1)
  if (!lastHeader || lastHeader.end !== value.length ||
    value.slice(lastHeader.start, lastHeader.end) !== REDACTED) return undefined
  // Tool approval redaction can remove the rest of the serialized JSON after
  // a header name. Validate the string prefix before using its decoded offsets.
  const completed = token + '"'
  try {
    if (JSON.parse(completed) !== value) return undefined
  } catch {
    return undefined
  }
  return maskedLiteral(value, completed, headerSpans).slice(0, -1)
}

/** Mask secret values in place so an approval displays the submitted number
 * tokens, duplicate keys, escaping, and whitespace exactly as received. */
function maskedApprovalInput(source: string, headerSpans: HeaderSpans): string {
  const first = source.trimStart()[0]
  if (first !== '{' && first !== '[' && first !== '"') {
    const masked = maskSpans(source, headerSpans(source))
    return isSecretJsonValue(masked) ? REDACTED : masked
  }
  const parts: string[] = []
  let start = 0
  let malformed = false
  let trailingErrorOffset: number | undefined
  let recoveredHeader = false
  visit(source, {
    onLiteralValue: (value, offset, length, _line, _column, path) => {
      if (malformed) return
      const token = source.slice(offset, offset + length)
      const secretKey = path().some((key) => typeof key === 'string' && isSecretJsonKey(key))
      let masked: string
      if (offset === trailingErrorOffset && offset + length === source.length) {
        const recovered = typeof value === 'string' ? maskedTruncatedHeader(value, token, headerSpans) : undefined
        if (recovered === undefined) {
          malformed = true
          return
        }
        masked = secretKey ? JSON.stringify(REDACTED).slice(0, -1) : recovered
        recoveredHeader = true
      } else {
        masked = secretKey ? JSON.stringify(REDACTED)
          : (typeof value === 'string' ? maskedLiteral(value, token, headerSpans) : token)
      }
      if (masked !== token) {
        parts.push(source.slice(start, offset), masked)
        start = offset + length
      }
    },
    onError: (_error, offset, length) => {
      // After the repaired string token, the parser also reports the missing
      // object or array terminators at EOF. No source bytes remain by then.
      if (recoveredHeader && offset === source.length && length === 0) return
      if (trailingErrorOffset === undefined && length > 0 && offset + length === source.length) {
        trailingErrorOffset = offset
        return
      }
      malformed = true
    },
  }, { disallowComments: true })
  if (malformed || (trailingErrorOffset !== undefined && !recoveredHeader)) return REDACTED
  return parts.length ? parts.join('') + source.slice(start) : source
}

export function ApprovalInputPreview({ source, headersMasked = false, label, testId, formatMasked, drawRaw }: {
  readonly source: string
  /** The server has masked the header values in `source`, and nothing behind them (`Approval_text_mask`). The rule
   *  here does not know where such a value ends, and would hide the command that follows it. */
  readonly headersMasked?: boolean
  readonly label: string
  readonly testId: string
  /** Optional display of the masked bytes. Revealing always shows the original. */
  readonly formatMasked?: (masked: string) => ReactElement | null
  /** Optional drawing of the raw text, masked or revealed. Without it the characters stand as they are. */
  readonly drawRaw?: (text: string) => ReactNode
}) {
  const masked = useMemo(
    () => maskedApprovalInput(source, headersMasked ? noHeaderSpans : headerValueSpans), [source, headersMasked],
  )
  const [revealedSource, setRevealedSource] = useState<string | null>(null)
  const revealed = revealedSource === source
  const formatted = useMemo(() => formatMasked?.(masked), [formatMasked, masked])
  const rawText = revealed ? source : masked
  const drawn = useMemo(() => (drawRaw ? drawRaw(rawText) : rawText), [drawRaw, rawText])
  const raw = html`<pre className="wk-code-preview">${drawn}</pre>`
  return html`
    <section aria-label=${label} data-testid=${testId}>
      <span className="kp-block-sublabel">${label}</span>
      ${masked !== source && html`
        <button type="button" className="btn-ghost btn-compact" aria-pressed=${revealed}
          onClick=${() => setRevealedSource(revealed ? null : source)}>
          ${revealed ? '민감값 숨기기' : '민감값 표시'}
        </button>
      `}
      ${formatted && !revealed ? html`
        ${formatted}
        <details><summary>요청 원문</summary>${raw}</details>
      ` : raw}
    </section>
  `
}
