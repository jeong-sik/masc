import { html } from 'htm/preact'
import { findNodeAtLocation, getNodeValue, parseTree, visit, type ParseError } from 'jsonc-parser'
import { useMemo, useState } from 'preact/hooks'
import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'

/** Capture the raw input token before the ordinary row decoder reads numbers. */
export function readApprovalPayloads(text: unknown, source: 'tool_approval' | 'channel_gate'): unknown {
  if (typeof text !== 'string') throw new Error('승인 응답 원문을 읽을 수 없습니다.')
  const errors: ParseError[] = []
  const root = parseTree(text, errors, { disallowComments: true })
  if (!root || errors.length) throw new Error('승인 응답 JSON을 읽을 수 없습니다.')
  const raw: unknown = getNodeValue(root)
  const group = source === 'tool_approval' ? 'pending' : 'approval_queue'
  const field = source === 'tool_approval' ? 'args' : 'input'
  const rows = findNodeAtLocation(root, [group])
  if (raw && typeof raw === 'object' && rows?.type === 'array') {
    const values = (raw as Record<string, unknown>)[group]
    if (Array.isArray(values)) {
      rows.children?.forEach((row, i) => {
        const item = values[i]
        const input = findNodeAtLocation(row, [field])
        if (!input || !item || typeof item !== 'object') return
        // Tool approval args may already carry the original source as a string.
        if (source === 'tool_approval' && input.type === 'string') return
        item[source === 'tool_approval' ? 'args' : 'input_preview'] =
          text.slice(input.offset, input.offset + input.length)
      })
    }
  }
  return raw
}

/** Mask secret literals in place so an approval displays the submitted number
 * tokens, duplicate keys, escaping, and whitespace exactly as received. */
function maskedApprovalInput(source: string): string {
  const first = source.trimStart()[0]
  if (first !== '{' && first !== '[') return isSecretJsonValue(source) ? '[REDACTED]' : source
  const parts: string[] = []
  let start = 0
  let malformed = false
  let sensitiveKey = false
  visit(source, {
    onObjectProperty: (name) => { if (isSecretJsonKey(name)) sensitiveKey = true },
    onLiteralValue: (value, offset, length, _line, _column, path) => {
      if (path().some((key) => typeof key === 'string' && isSecretJsonKey(key))
        || (typeof value === 'string' && isSecretJsonValue(value))) {
        parts.push(source.slice(start, offset), '"[REDACTED]"')
        start = offset + length
      }
    },
    onError: () => { malformed = true },
  }, { disallowComments: true })
  if (malformed && (sensitiveKey || parts.length || isSecretJsonValue(source))) return '[REDACTED]'
  return parts.length ? parts.join('') + source.slice(start) : source
}

export function ApprovalInputPreview({ source, label, testId }: {
  readonly source: string
  readonly label: string
  readonly testId: string
}) {
  const masked = useMemo(() => maskedApprovalInput(source), [source])
  const [revealedSource, setRevealedSource] = useState<string | null>(null)
  const revealed = revealedSource === source
  return html`
    <section aria-label=${label} data-testid=${testId}>
      <span class="kp-block-sublabel">${label}</span>
      ${masked !== source && html`
        <button type="button" class="btn-ghost btn-compact" aria-pressed=${revealed}
          onClick=${() => setRevealedSource(revealed ? null : source)}>
          ${revealed ? '민감값 숨기기' : '민감값 표시'}
        </button>
      `}
      <pre class="wk-code-preview">${revealed ? source : masked}</pre>
    </section>
  `
}
