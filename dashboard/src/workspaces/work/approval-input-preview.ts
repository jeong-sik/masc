import { html } from '../../lib/html'
import { useMemo, useState, type ReactElement, type ReactNode } from 'react'
import { findNodeAtLocation, getNodeValue, parseTree, visit, type ParseError } from 'jsonc-parser'
import { isCommandJsonKey, isSecretJsonKey } from '../../components/primitives/structured-payload'

/** Capture the raw input tokens before the ordinary row decoder reads numbers. */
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
        const original = findNodeAtLocation(row, ['original_input'])
        item.original_input = original && original.type !== 'null' && item.input_masked === true
          ? text.slice(original.offset, original.offset + original.length) : null
      })
    }
  }
  return raw
}

const REDACTED = '[REDACTED]'

/** For the arguments of a held tool call only. The server masks the secrets in
 * them before it sends them, each held to its value. A text rule here would take
 * more and hide what the call runs. Only the value of a key with a secret name is
 * masked here too, because the server masks fewer names in these arguments. Number tokens, duplicate keys, escaping
 * and whitespace stay as received, and so does a text that is no JSON. */
function maskedSecretKeys(source: string): string {
  const first = source.trimStart()[0]
  if (first !== '{' && first !== '[') return source
  const parts: string[] = []
  let start = 0
  let malformed = false
  visit(source, {
    onLiteralValue: (value, offset, length, _line, _column, path) => {
      const keys = path()
      // Only a text, alone or in a list, is what a command runs. Mirrors OCaml `Secret_key_name.mask_json`.
      const last = keys.length - 1
      const holder = typeof keys[last] === 'number' ? keys[last - 1] : keys[last]
      if (typeof value === 'string' && typeof holder === 'string' && isCommandJsonKey(holder)) return
      if (!keys.some((key) => typeof key === 'string' && isSecretJsonKey(key))) return
      parts.push(source.slice(start, offset), JSON.stringify(REDACTED))
      start = offset + length
    },
    onError: () => { malformed = true },
  }, { disallowComments: true })
  return malformed ? source : parts.join('') + source.slice(start)
}

interface InputView {
  readonly label: string
  readonly testId: string
  /** Optional display of the masked bytes. Revealing always shows the original. */
  readonly formatMasked?: (masked: string) => ReactElement | null
  /** Optional drawing of the raw text, masked or revealed. Without it the characters stand as they are. */
  readonly drawRaw?: (text: string) => ReactNode
  /** The whole request, when `input` is a part of it. It opens under the part and is revealed with it. */
  readonly whole?: { readonly masked: string; readonly original: string | null } | null
}

/** The arguments of a held tool call, as the server masked them. They come with no original. */
export function ApprovalInputPreview({ source, ...view }: InputView & { readonly source: string }) {
  const masked = useMemo(() => maskedSecretKeys(source), [source])
  return html`<${InputPreview} ...${view} masked=${masked} original=${masked === source ? null : source} />`
}

/** The input of a Gate request, as the server masked it. Nothing is masked here. */
export function GateInputPreview({ input, inputMasked, original, ...view }: InputView & {
  readonly input: string
  readonly inputMasked: boolean
  /** Null when nothing is masked, and for a reader that may not decide. */
  readonly original: string | null
}) {
  return html`
    ${inputMasked && html`
      <p className="wk-input-masked" role="note">
        서버가 민감값을 [REDACTED]로 가렸습니다.
        ${original === null ? ' 원문은 승인을 결정할 수 있는 사람만 볼 수 있습니다.' : ' 「민감값 표시」를 누르면 원문을 봅니다.'}
      </p>
    `}
    <${InputPreview} ...${view} masked=${input} original=${original} />
  `
}

function InputPreview({ masked, original, label, testId, formatMasked, drawRaw, whole }: InputView & {
  readonly masked: string
  readonly original: string | null
}) {
  const [revealedSource, setRevealedSource] = useState<string | null>(null)
  const revealed = original !== null && revealedSource === original
  const formatted = useMemo(() => formatMasked?.(masked), [formatMasked, masked])
  const rawText = revealed ? original : masked
  const drawn = useMemo(() => (drawRaw ? drawRaw(rawText) : rawText), [drawRaw, rawText])
  const raw = html`<pre className="wk-code-preview">${drawn}</pre>`
  const wholeText = whole ? (revealed && whole.original !== null ? whole.original : whole.masked) : null
  return html`
    <section aria-label=${label} data-testid=${testId}>
      <span className="kp-block-sublabel">${label}</span>
      ${original !== null && html`
        <button type="button" className="btn-ghost btn-compact" aria-pressed=${revealed}
          onClick=${() => setRevealedSource(revealed ? null : original)}>
          ${revealed ? '민감값 숨기기' : '민감값 표시'}
        </button>
      `}
      ${formatted && !revealed ? html`
        ${formatted}
        <details><summary>요청 원문</summary>${raw}</details>
      ` : raw}
      ${wholeText !== null && html`
        <details>
          <summary>요청 전체</summary>
          <pre className="wk-code-preview">${drawRaw ? drawRaw(wholeText) : wholeText}</pre>
        </details>
      `}
    </section>
  `
}
