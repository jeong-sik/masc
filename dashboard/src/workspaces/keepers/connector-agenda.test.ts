// @vitest-environment jsdom
import { afterEach, expect, it } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { connectorResult } from './connector-results'
import { ConnectorOutput } from './connector-result-cards'

afterEach(cleanup)

it('orders actual instants from different offsets while preserving the received dates', () => {
  const items = [
    { id: 'west', summary: 'West', start: { dateTime: '2026-06-01T08:00:00-07:00' } },
    { id: 'east', summary: 'East', start: { dateTime: '2026-06-01T10:00:00+09:00' } },
  ]
  const result = connectorResult('googlecalendar_list_events', JSON.stringify({ items }))
  const view = render(html`<${ConnectorOutput} result=${result}>Original<//>`)
  fireEvent.click(view.getByRole('radio', { name: '표' }))
  const table = within(view.getByRole('table'))
  const start = table.getByRole('columnheader', { name: /시작/ })
  const sort = within(start).getByRole('button')
  fireEvent.click(sort)
  if (start.getAttribute('aria-sort') === 'descending') fireEvent.click(sort)
  expect(start.getAttribute('aria-sort')).toBe('ascending')
  const first = within(table.getAllByRole('row')[1]!)
  expect(first.getByText('East')).toBeTruthy()
  expect(first.getByText('2026-06-01T10:00:00+09:00')).toBeTruthy()
})

function agendaTable(items: unknown[]) {
  const result = connectorResult('googlecalendar_list_events', JSON.stringify({ items }))
  const view = render(html`<${ConnectorOutput} result=${result}>Original<//>`)
  fireEvent.click(view.getByRole('radio', { name: '표' }))
  const table = within(view.getByRole('table'))
  return (name: RegExp) => {
    const header = table.getByRole('columnheader', { name })
    const sort = within(header).getByRole('button')
    fireEvent.click(sort)
    if (header.getAttribute('aria-sort') === 'descending') fireEvent.click(sort)
    expect(header.getAttribute('aria-sort')).toBe('ascending')
    return table.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[0]!.textContent)
  }
}

it('compares offset timestamps in the column’s one named wall zone, including an inherited end zone', () => {
  const sort = agendaTable([
    { id: 'late', summary: 'Eleven', start: { dateTime: '2026-06-01T11:00:00+09:00' }, end: { dateTime: '2026-06-01T03:00:00Z' } },
    { id: 'early', summary: 'Ten', start: { dateTime: '2026-06-01T10:00:00', timeZone: 'Asia/Seoul' }, end: { dateTime: '2026-06-01T11:00' } },
    { id: 'middle', summary: 'Half', start: { dateTime: '2026-06-01T01:30:00Z' }, end: { dateTime: '2026-06-01T02:30:00Z' } },
    { id: 'day', summary: 'Day', start: { date: '2026-06-01' } },
  ])
  expect(sort(/시작/)).toEqual(['Day', 'Ten', 'Half', 'Eleven'])
  expect(sort(/종료/)).toEqual(['Day', 'Ten', 'Half', 'Eleven'])
})

it('names a wall-time sort when multiple source zones make a common clock unavailable', () => {
  const sort = agendaTable([
    { id: 'explicit', summary: 'Two', start: { dateTime: '2026-11-01T02:00:00+09:00' } },
    { id: 'fold', summary: 'One', start: { dateTime: '2026-11-01T01:30:00', timeZone: 'America/New_York' } },
    { id: 'other', summary: 'Three', start: { dateTime: '2026-11-01T03:00:00', timeZone: 'Asia/Seoul' } },
  ])
  expect(sort(/시작.*현지 시각순/)).toEqual(['One', 'Two', 'Three'])
})
