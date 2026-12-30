import { html } from '../../lib/html'
import { Tag } from 'lucide-react'
import { asRecord } from '../../lib/json-coerce'
import { redactJsonValue } from '../../components/primitives/structured-payload'

// A call that changes something, such as labelling a mail thread, often
// answers a success with `{}`. Then what it sent is the only record of what
// it did. The row's input is the server's redacted preview, already bounded;
// it is masked here again by key and value, as every other input view is.
function inputValue(value: unknown): string {
  if (typeof value === 'string') return value
  if (Array.isArray(value) && value.every(item => item === null || typeof item !== 'object')) {
    return value.map(String).join(', ')
  }
  return typeof value === 'object' ? JSON.stringify(value) : String(value)
}

export function callInputFields(input: unknown): readonly (readonly [string, unknown])[] {
  return Object.entries(asRecord(redactJsonValue(input)) ?? {})
    .filter(([, value]) => value !== undefined && value !== null && value !== '')
}

export function CallInput({ fields, tool }: { readonly fields: readonly (readonly [string, unknown])[]; tool: string }) {
  const labels = tool === 'gmail_label_thread' || tool === 'gmail_unlabel_thread'
  return html`<div>
    ${labels && html`<p className="ct-label-request">
      <${Tag} size=${15} aria-hidden="true" />
      <strong>${tool === 'gmail_label_thread' ? '라벨 추가 요청' : '라벨 제거 요청'}</strong>
      변경 후 라벨 목록은 응답에 없습니다.
    </p>`}
    <dl className="ct-call-input" aria-label="보낸 값">
      ${fields.map(([key, value]) => html`<div key=${key}>
        <dt>${key}</dt>
        <dd>${labels && key === 'labelIds' && Array.isArray(value) && value.every(id => typeof id === 'string')
          ? value.map((id, i) => html`<span key=${i}>${i > 0 && ', '}<bdi className="ct-label-id">${id}</bdi></span>`)
          : html`<bdi>${inputValue(value)}</bdi>`}</dd>
      </div>`)}
    </dl>
  </div>`
}
