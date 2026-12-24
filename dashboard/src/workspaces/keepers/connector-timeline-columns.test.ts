import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { TimelineColumns, type TimeScale } from './connector-timeline-columns'
import { connectorCalls, type TimelineRow } from './connector-timeline-model'

function event(provider: string, ts: number): TimelineRow {
  return connectorCalls({
    name: 'studio', ownership: { kind: 'operator' },
    connections: [{ providerId: provider, providerLabel: provider, state: { kind: 'on' } }],
  }, [{
    keeper: 'studio', ts, tool: provider + '_inspect', record_kind: 'tool_call',
    duration_ms: 1, outcome: 'succeeded', input: null, output: null,
  }])[0]!
}

function columns(all: readonly TimelineRow[], selection: object, limit = all.length, scale: TimeScale = 'minute') {
  return html`<${TimelineColumns} rows=${all.slice(0, limit)} all=${all} selection=${selection}
    mode="service" scale=${scale} mark=${() => null} more=${null} revealThrough=${vi.fn()} onKeeper=${vi.fn()} onProvider=${vi.fn()}
    render=${(row: TimelineRow) => html`<span key=${row.id}>${row.id}</span>`} />`
}

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

describe('connector comparison columns', () => {
  it('keeps existing services in place as events arrive, until the match disappears or the selection changes', () => {
    const choice = {}
    const slack = event('slack', 131)
    const notion = event('notion', 130)
    const github = event('github', 132)
    const view = render(columns([slack, notion], choice))
    const headers = () => Array.from(view.container.querySelectorAll('.ct-column-head'), node => node.getAttribute('data-provider'))
    const before = view.container.querySelector('[data-provider="notion"]')
    const all = [github, slack, notion]
    view.rerender(columns(all, choice, 2))
    expect(headers()).toEqual(['slack', 'notion', 'github'])
    expect(view.container.querySelector('[data-provider="notion"]')).toBe(before)
    expect(before?.querySelector('small')?.textContent).toBe('0/1')
    expect(view.getByRole('group', { name: 'github' }).style.gridColumn).toBe('4')
    expect(view.getByText('일부 표시')).toBeTruthy()
    view.rerender(columns(all, choice, 2, 'second'))
    expect(view.queryByText('일부 표시')).toBeNull()
    expect(headers()).toEqual(['slack', 'notion', 'github'])
    view.rerender(columns(all, choice))
    expect(view.queryByText('일부 표시')).toBeNull()
    expect(view.getByRole('group', { name: 'notion' }).style.gridColumn).toBe('3')
    view.rerender(columns([github, notion], choice))
    expect(headers()).toEqual(['notion', 'github'])
    view.rerender(columns([github, notion], {}))
    expect(headers()).toEqual(['github', 'notion'])
  })

  it('labels a partial local hour and separates the two occurrences of a repeated hour', () => {
    // Australia/Lord_Howe moves its clock by half an hour. Supply its offsets
    // directly so the same instants are covered in every test runner zone.
    function local(iso: string, offset: number) {
      const row = event('slack', Date.parse(iso) / 1000)
      vi.spyOn(row.instant!, 'getTimezoneOffset').mockReturnValue(offset)
      return row
    }
    const view = render(columns([
      local('2026-10-04T02:45:00+11:00', -660),
      local('2026-04-05T01:45:00+10:30', -630),
      local('2026-04-05T01:45:00+11:00', -660),
    ], {}, 3, 'hour'))
    const axes = Array.from(view.container.querySelectorAll('.ct-grid-events .ct-axis'))
    expect(axes.map(axis => axis.firstChild?.textContent)).toEqual(['02:00', '01:00', '01:00'])
    expect(axes.map(axis => axis.querySelector('small')?.textContent)).toEqual(['+11:00', '+10:30', '+11:00'])
  })
})
