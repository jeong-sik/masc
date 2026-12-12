import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function preview(name: string, output: unknown) {
  const result = connectorResult(name, JSON.stringify(output))
  if (!result) throw new Error('Missing projection for ' + name)
  return render(html`<${ConnectorOutput} result=${result} />`)
}

describe('Service data and operations', () => {
  afterEach(cleanup)

  it('keeps gaps in Datadog lines, preserves UTC times and leaves actual zeroes in the table', () => {
    const view = preview('datadog_get_datadog_metric', { series: [
      { metric: 'rate', pointlist: [[0, 0], [5000, 3], [10000, null], [15000, 2], [20000, 1]] },
    ] })
    const chart = view.getByRole('img', { name: 'rate' })
    expect(chart.querySelectorAll('circle')).toHaveLength(4)
    expect(chart.querySelectorAll('polyline')).toHaveLength(2)
    expect(chart.textContent).toContain('1970-01-01T00:00:05.000Z')
    expect(view.getByText('4 / 5')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '막대' }))
    expect(view.getByRole('img').querySelectorAll('rect')).toHaveLength(4)
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText('0')).toBeTruthy()
    expect(table.getByText('—')).toBeTruthy()
    expect(table.getByText('1970-01-01T00:00:10.000Z')).toBeTruthy()
  })

  it('pairs Datadog v2 series with their matching rows and last observation', () => {
    const view = preview('datadog_query_timeseries', { data: { attributes: {
      times: [0, 10], series: [{ name: 'A' }, { name: 'B' }], values: [[0, 1], [2, null]],
    } } })
    fireEvent.change(view.getByRole('combobox', { name: '계열' }), { target: { value: '1' } })
    expect(view.getByRole('img', { name: 'B' }).textContent).toContain('): 2')
    expect(view.getByText('마지막 값').nextElementSibling?.textContent).toBe('—')
  })

  it('switches Amplitude cohorts and pages the entire range', () => {
    const xValues = Array.from({ length: 14 }, (_, i) => 'Day ' + i)
    const view = preview('amplitude_query_amplitude_data', { data: {
      seriesLabels: ['Mobile', 'Web'], xValues, series: [xValues.map(() => 0), xValues.map((_, i) => i + 100)],
    } })
    fireEvent.change(view.getByRole('combobox', { name: '계열' }), { target: { value: '1' } })
    fireEvent.click(view.getByRole('button', { name: '다음 행' }))
    expect(view.getByRole('img', { name: 'Web' }).textContent).toContain('Web (Day 13): 113')
    expect(view.getByText('최솟값').nextElementSibling?.textContent).toBe('100')
  })

  it('matches SQL fields by key even across differently ordered records', () => {
    const view = preview('supabase_execute_sql', [{ zone: 'West', delta: 0, ok: true }, { ok: true, delta: -2, zone: 'East' }])
    expect(view.getByRole('columnheader', { name: 'zone' })).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    const chart = view.getByRole('img', { name: 'delta' })
    expect(chart.textContent).toContain('delta (East): -2')
    expect(chart.textContent).toContain('delta (West): 0')
  })

  it('declines rounded integer identifiers while preserving exact text in both tables', () => {
    for (const [tool, wrap] of [
      ['supabase_execute_sql', (value: string) => '[{"id":' + value + '}]'],
      ['googlesheets_get_values', (value: string) => '{"range":"IDs","values":[[' + value + ']]}'],
    ] as const) {
      for (const number of ['9007199254740993', '-9007199254740993']) {
        expect(connectorResult(tool, wrap(number))).toBeNull()
        expect(connectorResult(tool, wrap(JSON.stringify(number)))).toMatchObject({ rows: [[number]] })
      }
      expect(connectorResult(tool, wrap('9007199254740991'))).toMatchObject({ rows: [[Number.MAX_SAFE_INTEGER]] })
    }
  })

  it('distinguishes event and user counts on cards without changing the table data', () => {
    const view = preview('sentry_search_issues', { issues: [
      { shortId: 'APP-1', title: 'Timeout', count: '32', userCount: 0 },
      { shortId: 'APP-2', title: 'Disconnected', count: '3' },
    ] })
    expect(view.getByText('건수 32')).toBeTruthy()
    expect(view.getByText('사용자 수 0')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText('건수')).toBeTruthy()
    expect(table.getByText('사용자 수')).toBeTruthy()
    expect(table.getByText('32')).toBeTruthy()
    expect(table.getByText('0')).toBeTruthy()
  })

  it('keeps distinct log messages from the same service visible in the table', () => {
    const view = preview('datadog_search_logs', { data: ['timeout', 'retry'].map(message =>
      ({ attributes: { service: 'api', status: 'error', message } })) })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '“api” 2건 표로 보기' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText('timeout')).toBeTruthy()
    expect(table.getByText('retry')).toBeTruthy()
  })

  const examples: Array<[string, unknown, string]> = [
    ['railway_list-deployments', { data: { deployments: { edges: [{ node: {
      id: 'a', service: { name: 'api' }, status: 'SUCCESS', meta: { commitMessage: 'Ship home page' },
    } }] } } }, 'Ship home page'],
    ['github_list_workflow_runs', { workflow_runs: [{ id: 4, name: 'build', status: 'completed', conclusion: 'failure' }] }, 'failure'],
    ['runpod_list_pods', [{ id: 'pod', name: 'Jobs', desiredStatus: 'RUNNING', costPerHr: 0 }], '목표 RUNNING'],
    ['cloudflare_workers_list', { success: true, result: [{ id: 'worker', modified_on: '2026-01-01T00:00:00Z' }] }, '2026-01-01'],
    ['aws_ec2_describe_instances', { Reservations: [{ Instances: [{ InstanceId: 'i-a', State: { Name: 'stopped' } }] }] }, 'stopped'],
    ['aws_list_buckets', { Buckets: [{ Name: 'photos' }] }, 'photos'],
    ['sentry_search_issues', { issues: [{ shortId: 'APP-37', title: 'Timeout', count: '0', userCount: 8 }] }, 'APP-37 · Timeout'],
    ['supabase_list_tables', [{ name: 'sessions', schema: 'public', rls_enabled: false }], 'RLS 꺼짐'],
    ['datadog_search_datadog_logs', { data: [{ attributes: { message: 'ready', status: 'info', service: 'api' } }] }, 'ready'],
  ]
  it.each(examples)('presents the operational fields from %s', (tool, output, text) => {
    expect(preview(tool, output).getByText(text)).toBeTruthy()
  })

  it('never quietly aligns mismatched metrics, malformed rows or partial responses', () => {
    for (const [name, output] of [
      ['datadog_query_metrics', { series: [{ pointlist: [[1e16, 2]] }] }],
      ['datadog_query_metrics', { status: 'error', series: [{ pointlist: [[0, 1]] }] }],
      ['datadog_query_timeseries', { data: { attributes: { times: [0, 10], series: [{}], values: [[10]] } } }],
      ['amplitude_get_chart', { data: { seriesLabels: ['A'], xValues: ['Jan'], series: [[2, null]] } }],
      ['supabase_execute_sql', { rows: [{ a: 2, b: 4 }, { b: 4, c: 7 }] }],
      ['supabase_execute_sql', [{ name: 'abc', data: {} }]],
      ['cloudflare_list_workers', { success: false, result: [] }],
      ['railway_list_deployments', { data: { deployments: { edges: [{ node: { status: 'OK' } }] } } }],
      ['aws_describe_instances', { Reservations: [{ Instances: [{ InstanceId: 'foo' }] }, {}] }],
    ] as const) expect(connectorResult(name, JSON.stringify(output))).toBeNull()
  })
})
