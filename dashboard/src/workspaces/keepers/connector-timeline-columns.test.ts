import { act, cleanup, fireEvent, render } from '@testing-library/react'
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
    duration_ms: 1, wire_outcome: 'ok', input: null, output: null,
  }])[0]!
}

function columns(all: readonly TimelineRow[], selection: object, limit = all.length, scale: TimeScale = 'minute') {
  return html`<${TimelineColumns} rows=${all.slice(0, limit)} all=${all} selection=${selection}
    mode="service" scale=${scale} mark=${() => null} more=${null} revealThrough=${vi.fn()} onKeeper=${vi.fn()} onProvider=${vi.fn()}
    render=${(row: TimelineRow) => html`<span key=${row.id}>${row.id}</span>`} />`
}

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.restoreAllMocks()
})

describe('connector comparison columns', () => {
  it('steps through dated work without replaying actions and releases the controls when the selection changes', () => {
    vi.useFakeTimers()
    const send = vi.fn()
    const late = event('github', 131)
    const early = event('slack', 130)
    const other = event('notion', 135)
    const selection = {}
    const compare = (rows: TimelineRow[], workKey: string) => html`
      <${TimelineColumns} rows=${rows} all=${rows} selection=${selection} workKey=${workKey}
        mode="service" scale="minute" mark=${() => null} more=${null}
        revealThrough=${vi.fn()} onKeeper=${vi.fn()} onProvider=${vi.fn()}
        render=${(row: TimelineRow, current: boolean) => html`
          <article key=${row.id} className="ct-row" aria-current=${current ? 'step' : undefined}>
            <button type="button" onClick=${send}>${row.connection.providerLabel}</button>
          </article>`} />`
    const view = render(compare([late, early], 'first'))
    const button = (name: string) => view.getByRole('button', { name })
    const cursor = () => view.container.querySelector('article[aria-current="step"]')
    fireEvent.click(button('기록 재생'))
    expect(cursor()?.textContent).toBe('slack')
    expect(cursor()?.closest('[inert]')).toBeTruthy()
    fireEvent.click(button('일시정지'))
    view.rerender(compare([other, late, early], 'first'))
    act(() => vi.runOnlyPendingTimers())
    expect(cursor()?.textContent).toBe('slack')
    fireEvent.click(button('다음 기록'))
    expect(cursor()?.textContent).toBe('github')
    fireEvent.click(button('이전 기록'))
    fireEvent.click(button('계속 재생'))
    act(() => vi.advanceTimersToNextTimer())
    expect(cursor()?.textContent).toBe('github')
    view.rerender(compare([other, late], 'second'))
    act(() => vi.runOnlyPendingTimers())
    expect(cursor()).toBeNull()
    expect(button('github').closest('[inert]')).toBeNull()
    expect(send).not.toHaveBeenCalled()
    fireEvent.click(button('기록 재생'))
    view.rerender(compare([other], 'second'))
    expect(cursor()).toBeNull()
    expect(button('notion').closest('[inert]')).toBeNull()
  })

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
