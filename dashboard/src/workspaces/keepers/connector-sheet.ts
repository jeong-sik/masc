import { useMemo, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { StructuredChartView } from '../../components/common/structured-chart'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { chartChoice, tableChoice } from './connector-item-views'
import type { SheetCell, SheetResult } from './connector-model'

type Cells = readonly SheetCell[]

// Keep each SVG readable at chat width. Navigation covers the full series.
const CHART_PAGE = 12
// DataTable virtualizes rows. Bound columns too, including the axis menus,
// so a single wide row cannot turn a ragged range into a dense DOM.
const COLUMN_PAGE = 8
type Field = { readonly label: string; readonly index: number }

function numeric(cell: SheetCell | undefined): number | null {
  // Sheets may send formatted text. Only unambiguous decimal numbers can
  // share an axis. Never parse a prefix, a date, a unit, or a blank as zero.
  const value = typeof cell === 'string' && /^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?$/.test(cell)
    ? Number(cell) : cell
  if (value === 0 && typeof cell === 'string' && /[1-9]/.test(cell.split(/[Ee]/)[0]!)) return null
  return typeof value === 'number' && Number.isFinite(value) && Math.abs(value) <= Number.MAX_SAFE_INTEGER
    ? value : null
}

function columnPage(start: number, width: number, headings: Cells | undefined): Field[] {
  const visible = Array.from({ length: Math.min(width - start, COLUMN_PAGE) }, (_, i) => {
    const index = start + i
    const value = headings?.[index]
    return { index, label: value == null || value === '' ? `열 ${index + 1}` : String(value) }
  })
  return visible.map(field => visible.some(other => other !== field && other.label === field.label)
    ? { ...field, label: `${field.label} (${field.index + 1}열)` } : field)
}

function pagePicker(label: string, start: number, width: number, change: (value: number) => void) {
  return html`
    <label>${label}
      <select value=${String(start)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => change(Number(e.currentTarget.value))}>
        ${Array.from({ length: Math.ceil(width / COLUMN_PAGE) }, (_, i) => {
          const from = i * COLUMN_PAGE
          return html`<option key=${i} value=${String(from)}>${from + 1}–${Math.min(width, from + COLUMN_PAGE)}열</option>`
        })}
      </select>
    </label>
  `
}

function timeTicks(labels: readonly string[]) {
  if (labels.length && labels.every(label => /^\d{4}-\d{2}-\d{2}$/.test(label) && label.slice(0, 4) === labels[0]!.slice(0, 4))) {
    return labels.map(label => label.slice(5))
  }
  if (!labels.length || !labels.every(label => /^\d{4}-\d{2}-\d{2}T\d\d:\d\d:\d\d\.\d{3}Z$/.test(label))) return undefined
  const allMatch = (end: number) => labels.every(label => label.slice(0, end) === labels[0]!.slice(0, end))
  if (allMatch(19)) return labels.map(label => label.slice(17, 23))
  if (allMatch(16)) return labels.map(label => label.slice(14, 23))
  if (allMatch(10)) return labels.map(label => label.slice(11, 19))
  if (allMatch(4)) return labels.map(label => label.slice(5, 16).replace('-', '').replace('T', ' '))
  return labels.map(label => label.slice(0, 10))
}

function SheetChart({ rows, fields, width, headings, metric, chartType, setChartType }: {
  readonly rows: readonly Cells[]
  readonly fields: readonly Field[]
  readonly width: number
  readonly headings?: Cells
  readonly metric: boolean
  readonly chartType: 'line' | 'bar'
  readonly setChartType: (type: 'line' | 'bar') => void
}) {
  const [series, setSeries] = useState<number | null>(null)
  const [category, setCategory] = useState<number | null>(null)
  const [start, setStart] = useState(0)
  const measures = useMemo(() => fields.filter(({ index }) =>
    metric ? index === 1 : rows.every(row => numeric(row[index]) !== null)), [rows, fields, metric])
  const selected = measures.find(field => field.index === series) ?? measures[0]
  if (!selected) return html`
    <p className="connector-note">표에 보이는 열 중 모든 행에 숫자가 있는 열이 필요합니다. 첫 행이 제목이면 ‘첫 행을 열 이름으로’를 선택하세요.</p>
  `
  const { index: y, label: title } = selected
  const x = category !== null && category < width ? category : (y === 0 ? -1 : 0)
  const offset = Math.floor(Math.max(0, x) / COLUMN_PAGE) * COLUMN_PAGE
  const categories = columnPage(offset, width, headings)
  const from = start >= rows.length ? 0 : start
  const visible = rows.slice(from, from + CHART_PAGE)
  const block = {
    t: 'chart', title, chartType,
    labels: visible.map((row, i) => x < 0 ? String(from + i + 1) : String(row[x] ?? '—')),
    series: [{ label: title, values: visible.map(row => numeric(row[y])) }],
  }
  const ticks = metric ? timeTicks(block.labels) : undefined
  return html`
    ${(!metric || ticks) && html`<div className="connector-controls">
      ${ticks && html`<span>${block.labels[0]!.slice(0, 19).replace('T', ' ')} 시작${block.labels[0]!.endsWith('Z') ? ' · UTC' : ''}</span>`}
      ${!metric && html`<div className="connector-axes">
        ${width > COLUMN_PAGE && pagePicker('항목 범위', offset, width, setCategory)}
        <label>항목
          <select value=${String(x)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setCategory(Number(e.currentTarget.value))}>
            <option value="-1">행 번호</option>
            ${categories.map(({ label, index: i }) => html`<option key=${i} value=${String(i)}>${label}</option>`)}
          </select>
        </label>
        <label>값
          <select value=${String(y)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setSeries(Number(e.currentTarget.value))}>
            ${measures.map(({ label, index: i }) => html`<option key=${i} value=${String(i)}>${label}</option>`)}
          </select>
        </label>
      </div>`}
      ${!metric && html`<${SegmentedControl} ariaLabel="차트 종류" value=${chartType} onChange=${setChartType}
        options=${chartChoices} />`}
    </div>`}
    <${StructuredChartView} key=${JSON.stringify([x, y, chartType, from])} block=${block} tickLabels=${ticks} />
    ${rows.length > CHART_PAGE && html`
      <div className="connector-controls">
        <button type="button" className="btn-ghost" disabled=${from === 0}
          onClick=${() => setStart(from - CHART_PAGE)}>이전 행</button>
        <span className="tnum" role="status">${from + 1}–${from + visible.length} / ${rows.length}행</span>
        <button type="button" className="btn-ghost" disabled=${from + visible.length >= rows.length}
          onClick=${() => setStart(from + CHART_PAGE)}>다음 행</button>
      </div>
    `}
  `
}

const chartChoices = [{ value: 'bar', label: '막대' }, { value: 'line', label: '선' }]
export function ConnectorSheet({ sheet, metric = false }: { readonly sheet: SheetResult; readonly metric?: boolean }) {
  const [chartType, setChartType] = useState<'line' | 'bar'>(metric ? 'line' : 'bar')
  const [header, setHeader] = useState(false)
  const [mode, setMode] = useState<'chart' | 'table'>(metric ? 'chart' : 'table')
  const rows = useMemo(() => header ? sheet.rows.slice(1) : sheet.rows, [sheet.rows, header])
  const [offset, setOffset] = useState(0)
  const width = useMemo(() => sheet.rows.reduce((max, row) => Math.max(max, row.length), 0), [sheet.rows])
  const start = offset >= width ? 0 : offset
  const end = Math.min(width, start + COLUMN_PAGE)
  const headings = sheet.columns ?? (header ? sheet.rows[0] : undefined)
  const fields = useMemo(() => columnPage(start, width, headings), [start, width, headings])
  const columns = useMemo((): DataTableColumn<Cells>[] => fields.map(({ label, index }) => ({
    id: String(index), header: label, width: '8rem',
    accessor: row => row[index], cell: row => row[index] == null ? '—' : String(row[index]),
  })), [fields])
  if (!width) return html`<p>${sheet.range}에 데이터가 없습니다.</p>`
  return html`
    <div className="connector-controls">
      <strong dir="auto">${sheet.range}</strong>
      ${metric
        ? html`<${SegmentedControl} ariaLabel="결과 보기" value=${mode === 'table' ? mode : chartType}
            options=${[tableChoice, ...chartChoices]}
            onChange=${(kind: 'table' | 'line' | 'bar') => {
              if (kind !== 'table') setChartType(kind)
              setMode(kind === 'table' ? 'table' : 'chart')
            }} />`
        : html`<${SegmentedControl} ariaLabel="결과 보기" value=${mode} onChange=${setMode} options=${[tableChoice, chartChoice]} />`}
    </div>
    ${!metric && html`<div className="connector-controls">
      <span className="tnum">${rows.length}행 · ${width}열</span>
      ${!sheet.columns && sheet.rows.length > 1 && html`
        <label><input type="checkbox" checked=${header}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => setHeader(e.currentTarget.checked)} />첫 행을 열 이름으로</label>
      `}
    </div>`}
    ${width > COLUMN_PAGE && html`
      <div className="connector-controls">
        <button type="button" className="btn-ghost" disabled=${start === 0}
          onClick=${() => setOffset(start - COLUMN_PAGE)}>이전 열</button>
        ${pagePicker(mode === 'table' ? '표시할 열' : '값 범위', start, width, setOffset)}
        <button type="button" className="btn-ghost" disabled=${end === width}
          onClick=${() => setOffset(end)}>다음 열</button>
      </div>
    `}
    ${mode === 'table'
      ? html`<${DataTable} caption=${sheet.range} className="connector-grid" data=${rows} columns=${columns} maxHeight="min(45dvh, 25rem)" />`
      : html`<${SheetChart} key=${String(header)} rows=${rows} fields=${fields} width=${width} headings=${headings}
          metric=${metric} chartType=${chartType} setChartType=${setChartType} />`}
  `
}
