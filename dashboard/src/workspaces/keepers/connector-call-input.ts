import { html } from '../../lib/html'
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

export function CallInput({ fields }: { readonly fields: readonly (readonly [string, unknown])[] }) {
  return html`<dl className="ct-call-input" aria-label="보낸 값">
    ${fields.map(([key, value]) => html`<div key=${key}><dt>${key}</dt><dd><bdi>${inputValue(value)}</bdi></dd></div>`)}
  </dl>`
}
