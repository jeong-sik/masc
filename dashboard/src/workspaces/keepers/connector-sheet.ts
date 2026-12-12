import { useMemo, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { StructuredChartView } from '../../components/common/structured-chart'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { chartChoice, tableChoice } from './connector-item-views'
import type { SheetCell, SheetResult } from './connector-results'

type Cells = readonly SheetCell[]

// Keep each SVG readable at chat width. Navigation covers the full series.
const CHART_PAGE = 12

function numeric(cell: SheetCell | undefined): number | null {
  // Sheets may send formatted text. Only unambiguous decimal numbers can
  // share an axis. Never parse a prefix, a date, a unit, or a blank as zero.
  const value = typeof cell === 'string' && /^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?$/.test(cell)
    ? Number(cell) : cell
  return typeof value === 'number' && Number.isFinite(value) && Math.abs(value) <= Number.MAX_SAFE_INTEGER
    ? value : null
}

function SheetChart({ rows, labels }: { readonly rows: readonly Cells[]; readonly labels: readonly string[] }) {
  const [series, setSeries] = useState<number | null>(null)
  const [category, setCategory] = useState<number | null>(null)
  const [chartType, setChartType] = useState<'line' | 'bar'>('bar')
  const [start, setStart] = useState(0)
  const measures = useMemo(() => labels.flatMap((_, i) =>
    rows.every(row => numeric(row[i]) !== null) ? [i] : []), [rows, labels])
  const y = series !== null && measures.includes(series) ? series : measures[0]
  if (y === undefined) return html`
    <p className="connector-note">모든 행에 숫자가 있는 열이 필요합니다. 첫 행이 제목이면 ‘첫 행을 열 이름으로’를 선택하세요.</p>
  `
  const x = category ?? (y === 0 ? -1 : 0)
  const from = start >= rows.length ? 0 : start
  const visible = rows.slice(from, from + CHART_PAGE)
  const title = labels[y]!
  const block = {
    t: 'chart', title, chartType,
    labels: visible.map((row, i) => x < 0 ? String(from + i + 1) : String(row[x] ?? '—')),
    series: [{ label: title, values: visible.map(row => numeric(row[y])!) }],
  }
  return html`
    <div className="connector-controls">
      <label>항목
        <select value=${String(x)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setCategory(Number(e.currentTarget.value))}>
          <option value="-1">행 번호</option>
          ${labels.map((label, i) => html`<option key=${i} value=${String(i)}>${label}</option>`)}
        </select>
      </label>
      <label>값
        <select value=${String(y)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setSeries(Number(e.currentTarget.value))}>
          ${measures.map(i => html`<option key=${i} value=${String(i)}>${labels[i]}</option>`)}
        </select>
      </label>
      <${SegmentedControl} ariaLabel="차트 종류" value=${chartType} onChange=${setChartType}
        options=${[{ value: 'bar', label: '막대' }, { value: 'line', label: '선' }]} />
    </div>
    <${StructuredChartView} key=${JSON.stringify([x, y, chartType, from])} block=${block} />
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

export function ConnectorSheet({ sheet }: { readonly sheet: SheetResult }) {
  const [header, setHeader] = useState(false)
  const [mode, setMode] = useState<'chart' | 'table'>('table')
  const rows = useMemo(() => header ? sheet.rows.slice(1) : sheet.rows, [sheet.rows, header])
  const labels = useMemo(() => {
    const width = sheet.rows.reduce((max, row) => Math.max(max, row.length), 0)
    return Array.from({ length: width }, (_, index) => {
      const value = header ? sheet.rows[0]?.[index] : null
      return value == null || value === '' ? `열 ${index + 1}` : String(value)
    })
  }, [header, sheet.rows])
  const columns = useMemo((): DataTableColumn<Cells>[] => labels.map((label, index) => ({
    id: String(index), header: label, width: '8rem',
    accessor: row => row[index], cell: row => row[index] == null ? '—' : String(row[index]),
  })), [labels])
  if (!labels.length) return html`<p>${sheet.range}에 데이터가 없습니다.</p>`
  return html`
    <div className="connector-controls">
      <strong dir="auto">${sheet.range}</strong>
      <${SegmentedControl} ariaLabel="결과 보기" value=${mode} onChange=${setMode} options=${[tableChoice, chartChoice]} />
    </div>
    <div className="connector-controls">
      <span className="tnum">${rows.length}행 · ${labels.length}열</span>
      ${sheet.rows.length > 1 && html`
        <label><input type="checkbox" checked=${header}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => setHeader(e.currentTarget.checked)} />첫 행을 열 이름으로</label>
      `}
    </div>
    ${mode === 'table'
      ? html`<${DataTable} caption=${sheet.range} className="connector-grid" data=${rows} columns=${columns} maxHeight="min(45dvh, 25rem)" />`
      : html`<${SheetChart} key=${String(header)} rows=${rows} labels=${labels} />`}
  `
}
