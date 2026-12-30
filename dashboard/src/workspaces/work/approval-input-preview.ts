import { html } from '../../lib/html'
import { useMemo, useRef, useState, type ReactElement, type ReactNode } from 'react'
import { findNodeAtLocation, getNodeValue, parseTree, visit, type ParseError } from 'jsonc-parser'
import {
  ApprovalPayloadView,
  LosslessJsonCode,
  drawnText,
  formatLosslessJson,
  isHugeText,
  parseApprovalPayload,
} from '../../components/common/approval-payload-view'
import { useCopyFeedback } from '../../components/common/use-copy-feedback'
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
  /** Optional display of the masked bytes. Defaults to `<ApprovalPayloadView />`; `null` forces lossless raw-only.
   *  Revealing always shows the original. */
  readonly formatMasked?: ((masked: string) => ReactElement | null) | null
  /** Optional drawing of the raw text, masked or revealed. Defaults to `drawnText`. */
  readonly drawRaw?: (text: string) => ReactNode
  /** The whole request, when `input` is a part of it. It opens under the part and is revealed with it. */
  readonly whole?: { readonly masked: string; readonly original: string | null } | null
  /** Compact density for tight cards such as Keeper Chat inline approvals. */
  readonly density?: 'default' | 'compact'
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

function InputPreview({
  masked,
  original,
  label,
  testId,
  formatMasked,
  drawRaw,
  whole,
  density = 'default',
}: InputView & {
  readonly masked: string
  readonly original: string | null
}) {
  const sectionRef = useRef<HTMLElement | null>(null)
  const payloadKey = `${masked}\0${original ?? ''}`

  const [revealedState, setRevealedState] = useState<{ readonly key: string; readonly value: boolean } | null>(null)
  const revealed = original !== null && revealedState?.key === payloadKey && revealedState.value

  const [modeState, setModeState] = useState<{ readonly key: string; readonly mode: 'pretty' | 'raw' } | null>(null)
  const mode: 'pretty' | 'raw' = modeState?.key === payloadKey ? modeState.mode : 'pretty'

  const [wrapState, setWrapState] = useState<{ readonly key: string; readonly wrap: boolean } | null>(null)
  const wrap = wrapState?.key === payloadKey ? wrapState.wrap : true

  const [rawExpandedState, setRawExpandedState] = useState<{ readonly key: string; readonly expanded: boolean } | null>(null)
  const rawExpanded = rawExpandedState?.key === payloadKey ? rawExpandedState.expanded : false

  const { feedback: copyFeedback, copy } = useCopyFeedback<string>({ durationMs: 1600, recordFailure: true })

  const formatted = useMemo(() => {
    if (formatMasked === null) return null
    if (typeof formatMasked === 'function') return formatMasked(masked)
    const parsed = parseApprovalPayload(masked)
    if (parsed.kind === 'unformattable') return null
    return html`<${ApprovalPayloadView} key=${masked} parsed=${parsed} />`
  }, [formatMasked, masked])

  const effectiveDrawRaw = drawRaw ?? drawnText
  const rawText = revealed ? original : masked
  const drawnWire = useMemo(() => effectiveDrawRaw(rawText), [effectiveDrawRaw, rawText])
  const rawIndented = useMemo(() => formatLosslessJson(rawText), [rawText])

  const showPretty = Boolean(formatted) && !revealed && mode === 'pretty'
  const showSyntaxRaw = Boolean(formatted) && !revealed && mode === 'raw' && rawIndented !== null
  const isRawWireOnly = !showPretty && !showSyntaxRaw

  const showRawExpand = showSyntaxRaw
    ? isHugeText(rawIndented)
    : isRawWireOnly && isHugeText(rawText)

  const copyKey = `${payloadKey}\0${revealed ? '1' : '0'}`
  const activeCopyFeedback = copyFeedback?.key === copyKey ? copyFeedback : null
  const copyLabel = activeCopyFeedback === null ? '복사' : activeCopyFeedback.ok ? '복사됨' : '복사 안 됨'

  const wholeText = whole ? (revealed && whole.original !== null ? whole.original : whole.masked) : null
  const drawnWhole = useMemo(
    () => (wholeText !== null ? effectiveDrawRaw(wholeText) : null),
    [effectiveDrawRaw, wholeText],
  )
  const parsedWhole = useMemo(
    () => (wholeText !== null && !revealed ? parseApprovalPayload(wholeText) : null),
    [wholeText, revealed],
  )

  const handleCopy = () => {
    const dialogHost = sectionRef.current?.closest('dialog') ?? undefined
    void copy(copyKey, rawText, dialogHost)
  }

  return html`
    <section
      ref=${sectionRef}
      className="aip-root"
      data-density=${density === 'compact' ? 'compact' : undefined}
      aria-label=${label}
      data-testid=${testId}
    >
      <div className="aip-bar">
        <span className="kp-block-sublabel">${label}</span>
        <div className="aip-actions">
          ${formatted && !revealed && html`
            <div className="ap-viewseg aip-mode-seg" role="group" aria-label="표시 형식">
              <button
                type="button"
                className=${`ap-viewbtn aip-seg-btn ${mode === 'pretty' ? 'on' : ''}`}
                aria-pressed=${mode === 'pretty'}
                onClick=${() => setModeState({ key: payloadKey, mode: 'pretty' })}
              >
                보기 좋게
              </button>
              <button
                type="button"
                className=${`ap-viewbtn aip-seg-btn ${mode === 'raw' ? 'on' : ''}`}
                aria-pressed=${mode === 'raw'}
                onClick=${() => setModeState({ key: payloadKey, mode: 'raw' })}
              >
                원문 JSON
              </button>
            </div>
          `}
          ${showSyntaxRaw && html`
            <button
              type="button"
              className="btn-ghost btn-compact aip-action-btn"
              aria-pressed=${wrap}
              onClick=${() => setWrapState({ key: payloadKey, wrap: !wrap })}
            >
              줄바꿈
            </button>
          `}
          ${showRawExpand && html`
            <button
              type="button"
              className="btn-ghost btn-compact aip-action-btn"
              aria-expanded=${rawExpanded}
              onClick=${() => setRawExpandedState({ key: payloadKey, expanded: !rawExpanded })}
            >
              ${rawExpanded ? '기본 높이' : '전체 높이'}
            </button>
          `}
          <button
            type="button"
            className="btn-ghost btn-compact aip-action-btn"
            aria-live="polite"
            onClick=${handleCopy}
          >
            ${copyLabel}
          </button>
          ${original !== null && html`
            <button
              type="button"
              className="btn-ghost btn-compact aip-action-btn"
              aria-pressed=${revealed}
              onClick=${() => setRevealedState({ key: payloadKey, value: !revealed })}
            >
              ${revealed ? '민감값 숨기기' : '민감값 표시'}
            </button>
          `}
        </div>
      </div>

      ${showPretty ? html`
        <div className="aip-body">
          ${formatted}
          <details className="aip-details">
            <summary>요청 원문</summary>
            <div className="aip-details-body">
              <pre className="wk-code-preview">${drawnWire}</pre>
            </div>
          </details>
        </div>
      ` : showSyntaxRaw ? html`
        <div className="aip-body">
          <${LosslessJsonCode} source=${rawIndented} wrap=${wrap} expanded=${rawExpanded} />
          ${rawIndented !== rawText && html`
            <details className="aip-details">
              <summary>요청 원문</summary>
              <div className="aip-details-body">
                <pre className="wk-code-preview">${drawnWire}</pre>
              </div>
            </details>
          `}
        </div>
      ` : html`
        <div className="aip-body">
          <pre
            className="wk-code-preview"
            data-expanded=${rawExpanded ? 'true' : undefined}
          >${drawnWire}</pre>
        </div>
      `}

      ${wholeText !== null && html`
        <details className="aip-details">
          <summary>요청 전체</summary>
          <div className="aip-details-body">
            ${!revealed && parsedWhole && parsedWhole.kind !== 'unformattable' ? html`
              <${ApprovalPayloadView} key=${wholeText} parsed=${parsedWhole} />
              <details className="aip-details aip-details--nested">
                <summary>전체 원문</summary>
                <div className="aip-details-body">
                  <pre className="wk-code-preview">${drawnWhole}</pre>
                </div>
              </details>
            ` : html`
              <pre className="wk-code-preview">${drawnWhole}</pre>
            `}
          </div>
        </details>
      `}
    </section>
  `
}
