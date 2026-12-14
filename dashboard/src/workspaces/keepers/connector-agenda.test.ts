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
