import { CheckSquare2, Square } from 'lucide-react'
import { html } from '../../lib/html'
import type { ProjectField } from './connector-model'
import './connector-properties.css'

export function ConnectorProperties({ fields }: { readonly fields: readonly ProjectField[] }) {
  return html`<dl className="ck-fields" aria-label="속성">
    ${fields.map(({ name, values, checked }, i) => html`<div key=${i}>
      <dt><bdi>${name}</bdi></dt>
      <dd>
        ${checked !== undefined && html`<${checked ? CheckSquare2 : Square} size=${15} aria-hidden="true" />`}
        ${values.map((value, j) => html`<bdi key=${j} data-tone=${value.color}>${value.text}</bdi>`)}
      </dd>
    </div>`)}
  </dl>`
}
