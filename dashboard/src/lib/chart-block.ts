/**
 * Reads a chart from JSON: the source of a ```` ```chart ```` fence, or a chart
 * block of a stored message.
 *
 * It takes what the server takes (`chart_block_of_fields` in
 * `lib/keeper/keeper_chat_blocks.ml`), so a chart drawn here is a chart on Slack
 * and Discord too. A value that is not a number refuses the whole chart. Leaving
 * it out would move the later values under other labels.
 */

import type { ChatChartBlock, ChatChartSeries } from '../types/core'
import { isRecord } from './type-guards'

function firstString(record: Record<string, unknown>, ...keys: string[]): string | undefined {
  return keys.map(key => record[key]).find(value => typeof value === 'string')
}

function chartType(raw: string): ChatChartBlock['chartType'] | null {
  const name = raw.trim().toLowerCase()
  return name === 'line' || name === 'bar' || name === 'area' || name === 'pie' ? name : null
}

/** The names under the points. A year or a temperature is often written as a number. */
function parseLabels(value: unknown): string[] | null {
  if (!Array.isArray(value)) return null
  const labels: string[] = []
  for (const item of value) {
    if (typeof item !== 'string' && !isFiniteNumber(item)) return null
    labels.push(String(item))
  }
  return labels
}

const isFiniteNumber = (value: unknown): value is number => typeof value === 'number' && Number.isFinite(value)

function parseSeries(value: unknown): ChatChartSeries | null {
  if (!isRecord(value) || typeof value.label !== 'string' || !Array.isArray(value.values)
    || !value.values.length || !value.values.every(isFiniteNumber)) return null
  return {
    label: value.label, values: value.values,
    ...(typeof value.color === 'string' && value.color.trim() && { color: value.color }),
  }
}

export function parseChart(value: unknown): ChatChartBlock | null {
  if (!isRecord(value) || typeof value.title !== 'string' || !Array.isArray(value.series) || !value.series.length) return null
  const kind = chartType(firstString(value, 'chart_type', 'chartType', 'type', 'kind') ?? 'line')
  const labels = value.labels === undefined ? undefined : parseLabels(value.labels)
  const yMax = value.yMax !== undefined ? value.yMax : value.y_max
  if (!kind || labels === null || (yMax !== undefined && !isFiniteNumber(yMax))) return null
  const series: ChatChartSeries[] = []
  for (const item of value.series) {
    const line = parseSeries(item)
    if (!line) return null
    series.push(line)
  }
  const xLabel = firstString(value, 'xLabel', 'x_label')
  const yLabel = firstString(value, 'yLabel', 'y_label')
  return {
    t: 'chart', chartType: kind, title: value.title, series,
    ...(labels && { labels }),
    ...(xLabel !== undefined && { xLabel }),
    ...(yLabel !== undefined && { yLabel }),
    ...(yMax !== undefined && { yMax }),
  }
}

/** The chart in a fence, or `null` when its source is not one. */
export function parseChartFenceJson(source: string): ChatChartBlock | null {
  let parsed: unknown
  try {
    parsed = JSON.parse(source)
  } catch {
    return null
  }
  return parseChart(parsed)
}
