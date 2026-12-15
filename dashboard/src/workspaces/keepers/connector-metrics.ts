import { asRecord, asString } from '../../lib/json-coerce'
import {
  hasError, isSheetCell, operations, type Measurement, type MetricsResult, type MetricSeries,
  type Registration, type Row, type SheetCell, type SheetResult,
} from './connector-model'

function quantity(raw: unknown): raw is number | null {
  return raw === null || (typeof raw === 'number' && isSheetCell(raw))
}

function timestamp(raw: unknown): string | null {
  if (typeof raw !== 'number' || !Number.isSafeInteger(raw)) return null
  const time = new Date(raw)
  return Number.isFinite(time.getTime()) ? time.toISOString() : null
}

function datadog(_: unknown, envelope: Row | null): MetricsResult | null {
  if (envelope?.status === 'error') return null
  const data = asRecord(envelope?.data)
  const attrs = asRecord(data?.attributes) ?? envelope
  if (hasError(data) || hasError(attrs) || !Array.isArray(attrs?.series) || !attrs.series.length) return null
  const series: MetricSeries[] = []
  for (const raw of attrs.series) {
    const row = asRecord(raw)
    if (!row || hasError(row)) return null
    const metric = asString(row.metric) ?? asString(row.expression) ?? asString(row.name)
      ?? asString(row.alias) ?? asString(row.default_label)
    const scope = asString(row.scope)
    const name = metric && scope ? `${metric} · ${scope}` : metric ?? `계열 ${series.length + 1}`
    const points: Measurement[] = []
    if (Array.isArray(row.pointlist)) {
      for (const pair of row.pointlist) {
        if (!Array.isArray(pair) || pair.length !== 2) return null
        const time = timestamp(pair[0])
        if (!time || !quantity(pair[1])) return null
        points.push([time, pair[1]])
      }
    } else {
      if (!Array.isArray(attrs.values)) return null
      const values = attrs.values[series.length]
      if (!Array.isArray(attrs.times) || !Array.isArray(values)
        || values.length !== attrs.times.length || attrs.values.length !== attrs.series.length) return null
      for (const value of values) {
        const time = timestamp(attrs.times[points.length])
        if (!time || !quantity(value)) return null
        points.push([time, value])
      }
    }
    if (!points.length) return null
    series.push({ name, points })
  }
  return { kind: 'metrics', series }
}

// A Datadog aggregate is either a time series or a grouped scalar widget.
// Only project returned values. Definitions include queries and display
// context which never identify a measurement.
function aggregate(_: unknown, envelope: Row | null): MetricsResult | SheetResult | null {
  const response = asRecord(envelope?.widget_response)
  const data = response?.data
  if (!Array.isArray(data) || data.length !== 1 || hasError(response)) return null
  const widget = asRecord(data[0])
  const attrs = asRecord(widget?.attributes)
  if (!attrs || hasError(widget) || hasError(attrs)) return null
  if (Array.isArray(attrs.series)) return datadog(null, attrs)
  if (!Array.isArray(attrs.inputs) || !attrs.inputs.length) return null
  const rows: SheetCell[][] = []
  for (const raw of attrs.inputs) {
    const entry = asRecord(raw)
    if (!entry || hasError(entry) || !quantity(entry.value) || !Array.isArray(entry.children) || entry.children.length) return null
    const name = asString(entry.defaultLabel)
    if (!name || name === '[REDACTED]') return null
    rows.push([name, entry.value])
  }
  const title = asString(asRecord(envelope?.widget_definition)?.title)
  return { kind: 'sheet', range: title ?? '그룹별 집계', columns: ['그룹', '값'], rows }
}

function amplitude(_: unknown, envelope: Row | null): MetricsResult | null {
  const data = asRecord(envelope?.data) ?? envelope
  if (hasError(data) || !Array.isArray(data?.series) || !data.series.length
    || !Array.isArray(data.xValues) || !data.xValues.length) return null
  const labels = data.seriesLabels
  if (labels != null && (!Array.isArray(labels) || labels.length !== data.series.length)) return null
  const series: MetricSeries[] = []
  for (const values of data.series) {
    if (!Array.isArray(values) || values.length !== data.xValues.length) return null
    const label = Array.isArray(labels) ? labels[series.length] : undefined
    const name = asString(label) ?? `계열 ${series.length + 1}`
    const points: Measurement[] = []
    for (const value of values) {
      const x = asString(data.xValues[points.length])
      if (!x || !quantity(value)) return null
      points.push([x, value])
    }
    series.push({ name, points })
  }
  return { kind: 'metrics', series }
}

// Preserve source column order and require the same keys on every row.
// Never expand an arbitrary union of sparse keys into a dense matrix.
function query(value: unknown, envelope: Row | null): SheetResult | null {
  const records = Array.isArray(value) ? value : envelope?.rows ?? envelope?.data
  if (!Array.isArray(records)) return null
  const columns = Object.keys(asRecord(records[0]) ?? {})
  if (records.length && !columns.length) return null
  const rows: SheetCell[][] = []
  for (const raw of records) {
    const row = asRecord(raw)
    if (!row || hasError(row) || Object.keys(row).length !== columns.length) return null
    const cells: SheetCell[] = []
    for (const key of columns) {
      const cell = row[key]
      if (!Object.hasOwn(row, key) || !isSheetCell(cell)) return null
      cells.push(cell)
    }
    rows.push(cells)
  }
  return { kind: 'sheet', range: 'SQL 조회 결과', rows, columns }
}

export const metricTemplates: Registration[] = [
  ...operations('datadog', ['get_datadog_metric', 'query_metrics', 'query_timeseries'], '시계열', datadog),
  ...operations('datadog', ['aggregate_rum_events'], '사용자 경험 집계', aggregate),
  ...operations('datadog', ['aggregate_events', 'aggregate_logs'], '이벤트 집계', aggregate),
  ...operations('amplitude', ['query_amplitude_data', 'get_chart', 'get_chart_data', 'query_chart'], '분석', amplitude),
  ...operations('supabase', ['execute_sql'], '데이터 조회', query),
]
