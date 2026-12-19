import { useMemo, useState } from 'react'
import { Table2 } from 'lucide-react'
import { html } from '../../lib/html'
import { asRecord } from '../../lib/json-coerce'
import { parseUniqueJson } from '../../lib/json-unique'
import { isSecretJsonValue, redactJsonValue } from '../../components/primitives/structured-payload'
import { hasError, isSheetCell, secretDescriptor, type Row, type SheetCell } from './connector-model'
import { projectionAudience, publicToolOutput } from './connector-mcp'
import { Clamped } from './connector-clamp'
import './connector-structured-preview.css'

// A result with no registered service schema can still show its literal
// fields. Don't infer people, status, actions, links or dates from a value.
const fields = [
  'title', 'name', 'label', 'subject', 'identifier', 'status', 'state', 'type',
  'description', 'summary', 'message', 'priority', 'category', 'count', 'total',
  'value', 'unit', 'size', 'duration', 'updated_at', 'updatedAt', 'created_at', 'createdAt',
] as const
const collections = ['results', 'items', 'records', 'rows', 'entries', 'data'] as const

function sensitive(row: Row) {
  return Object.entries(row).some(([field, value]) => secretDescriptor(field, value))
}

function publicRow(value: unknown) {
  const row = asRecord(value)
  if (!row || hasError(row) || projectionAudience(row) !== 'show' || sensitive(row)
    || 'content' in row || 'structuredContent' in row || '_blob' in row) return null
  return row
}

function displayable(value: unknown): value is SheetCell {
  if (typeof value === 'string') return value !== '[REDACTED]' && !isSecretJsonValue(value)
    && !/^\s*(?:https?:|data:|\[masc:blob|[\[{])/i.test(value)
  return isSheetCell(value)
}

export function structuredPreview(content: string) {
  // Only complete JSON documents qualify. A text log may contain multiple
  // projections, partial content, private attachments or an error preamble.
  let raw: unknown
  try { raw = parseUniqueJson(content) } catch { return null }
  const object = asRecord(raw)
  const result = object?.jsonrpc === '2.0' ? asRecord(object.result) : null
  if ((object && sensitive(object)) || (result && sensitive(result))) return null
  const blocks = (result ?? object)?.content
  if (Array.isArray(blocks) && blocks.some(value => {
    const block = asRecord(value)
    return block && projectionAudience(block) === 'show' && sensitive(block)
  })) return null
  const output = object ? publicToolOutput(object) : Array.isArray(raw) ? { value: raw } : null
  if (!output) return null
  let masked: unknown
  try { masked = redactJsonValue(output.value) } catch { return null }
  const envelope = publicRow(masked)
  if (!envelope && !Array.isArray(masked)) return null
  const keys = collections.filter(key => Array.isArray(envelope?.[key]))
  if (keys.length > 1) return null
  const collection = keys[0]
  const records: unknown = collection ? envelope?.[collection] : Array.isArray(masked) ? masked : [masked]
  if (!Array.isArray(records) || records.length === 0) return null
  const rows: Row[] = []
  for (const record of records) {
    const row = publicRow(record)
    if (!row) return null
    rows.push(row)
  }
  const columns = fields.filter(field => rows.every(row => Object.hasOwn(row, field) && displayable(row[field]))
    && rows.some(row => row[field] != null && row[field] !== '')).slice(0, 5)
  if (!columns.length) return null
  return { columns, rows, collection }
}

function cell(value: unknown) {
  if (value === null) return html`<i>null</i>`
  if (value === '') return html`<i>""</i>`
  return html`<${Clamped} className="ct-cell-text"><bdi>${String(value)}</bdi><//>`
}

export function StructuredPreview({ content }: { content: string }) {
  const preview = useMemo(() => structuredPreview(content), [content])
  const [expanded, setExpanded] = useState(false)
  if (!preview) return null
  const { rows, columns, collection } = preview
  const visible = expanded ? rows.slice(0, 25) : rows.slice(0, 3)
  return html`<section className="ct-structured" aria-label="구조화 결과 미리보기">
    <div>
      <${Table2} size=${15} aria-hidden="true" />
      ${collection && html`<code>${collection}</code>`}
      ${rows.length === 1 ? '주요 필드' : `받은 항목 ${rows.length.toLocaleString()}건 중 ${visible.length}건`}
      ${rows.length > 3 && html`<button type="button" aria-expanded=${expanded} onClick=${() => setExpanded(!expanded)}>
        ${expanded ? '접기' : Math.min(rows.length, 25) + '건 보기'}
      </button>`}
    </div>
    ${rows.length === 1 ? html`<dl>
      ${columns.map(key => html`<div key=${key}><dt>${key}</dt><dd>${cell(rows[0]![key])}</dd></div>`)}
    </dl>` : html`<div className="ct-table-scroll" tabIndex=${0} role="region" aria-label="결과 표">
      <table><thead><tr>${columns.map(key => html`<th key=${key} scope="col">${key}</th>`)}</tr></thead>
        <tbody>${visible.map((row, i) => html`<tr key=${i}>
          ${columns.map(key => html`<td key=${key}>${cell(row[key])}</td>`)}
        </tr>`)}</tbody>
      </table>
    </div>`}
  </section>`
}
