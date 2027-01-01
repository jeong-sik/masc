import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { ConnectorTimeline } from './connector-timeline'
import { connectorCalls, receiptRow, type TimelineCall, type TimelineRow, type TimelineSource } from './connector-timeline-model'
import { useTimelinePreferences } from './connector-timeline-preferences'
import type { KeeperToolCallEntry } from './types'

const source: TimelineSource = { name: 'digest', ownership: { kind: 'operator' },
  connections: [{ providerId: 'atlassian', providerLabel: 'Atlassian', state: { kind: 'on' } }] }
const clock = (hour: number, minute: number, second = 0) => new Date(2026, 11, 19, hour, minute, second).getTime() / 1000
const call = (ts: number, turn: number, outcome: KeeperToolCallEntry['outcome'] = 'succeeded'): KeeperToolCallEntry => ({
  ts, keeper: 'digest', tool: 'atlassian_searchJiraIssuesUsingJql', record_kind: 'tool_call', duration_ms: 20, outcome,
  execution_id: `exec-${ts}`, input: null, output: null, turn_ref: `trace#${turn}`,
})
const message = (ts: number, id: string) => receiptRow({
  id, ts, keeper: 'harbor', service: 'discord', kind: 'message', state: 'received', label: id, tenantId: null, http: null,
})

// 21:02 and 21:09 share a quarter with the turn at 21:14. 21:16 is past it, and
// 20:40 and 20:10 share only their hour.
const rows = [
  message(clock(21, 16), 'later'),
  ...connectorCalls(source, [call(clock(21, 14, 9), 8), call(clock(21, 14, 2), 8, 'failed')]),
  message(clock(21, 9), 'second'),
  message(clock(21, 2), 'first'),
  ...connectorCalls(source, [call(clock(20, 40), 7), call(clock(20, 10), 6)]),
]

const key = 'ct-windows-test'
const onFilter = vi.fn<(rows: readonly TimelineCall[]) => void>()
const Timeline = () => html`<${ConnectorTimeline} sources=${[source]} rows=${rows} sourcesReady onFilter=${onFilter}
  renderResult=${(row: TimelineCall) => html`<p>result of ${row.entry.execution_id}</p>`}
  preferences=${useTimelinePreferences(key)} />`

const Live = ({ rows: live }: { readonly rows: readonly TimelineRow[] }) => html`<${ConnectorTimeline} sources=${[source]} rows=${live}
  sourcesReady onFilter=${onFilter} renderResult=${() => null} preferences=${useTimelinePreferences(key)} />`

describe('Timeline lines folded by the clock', () => {
  beforeEach(() => { window.localStorage.clear(); onFilter.mockClear() })
  afterEach(() => cleanup())
  const choose = (view: ReturnType<typeof render>, minutes: string) =>
    fireEvent.change(view.getByRole('combobox', { name: '시간 묶음' }), { target: { value: minutes } })
  const windows = (view: ReturnType<typeof render>) => view.queryAllByRole('button', { name: /–\d\d:\d\d/ })

  it('folds each stretch that holds several lines, opens it in place, and remembers the choice', () => {
    const view = render(html`<${Timeline} />`)
    expect(windows(view)).toHaveLength(0)
    view.getByText('#first')

    choose(view, '15')
    const [quarter, ...others] = windows(view)
    expect(others).toHaveLength(0)
    // The line counts the records of each service and names who acted.
    const line = within(quarter!)
    line.getByText('21:00–21:15')
    line.getByText('4건')
    line.getByText('실패 1')
    expect(line.getByText('Atlassian').parentElement!.textContent).toMatch(/2\s*$/)
    expect(line.getByText('Discord').parentElement!.textContent).toMatch(/2\s*$/)
    line.getByText(/digest.*harbor/)
    view.getByText('#later')
    expect(view.queryByText('#first')).toBeNull()

    // Opened, it says what each Keeper did before its own lines.
    expect(view.queryByRole('list', { name: 'Keeper별로 한 일' })).toBeNull()
    fireEvent.click(quarter!)
    const did = within(view.getByRole('list', { name: 'Keeper별로 한 일' }))
    expect(did.getByText('digest').closest('li')!.textContent).toMatch(/ 2$/)
    expect(did.getByText('harbor').closest('li')!.textContent).toMatch(/ 2$/)
    view.getByText('#first')
    view.getByText('#second')
    fireEvent.click(windows(view)[0]!)
    expect(view.queryByText('#first')).toBeNull()
    view.unmount()

    const again = render(html`<${Timeline} />`)
    again.getByText('21:00–21:15')
    choose(again, '60')
    within(windows(again)[0]!).getByText('5건')
    choose(again, '')
    expect(windows(again)).toHaveLength(0)
    again.getByText('#first')
  })

  it('keeps one service in one column down the list, and sums the services past the last column', () => {
    const providers = ['github', 'notion', 'linear', 'sentry', 'figma', 'stripe', 'airtable', 'asana']
    const many: TimelineSource = { ...source, connections: providers.map(providerId =>
      ({ providerId, providerLabel: providerId.toUpperCase(), state: { kind: 'on' } })) }
    const used = (providerId: string, ts: number, turn: number) => ({ ...call(ts, turn), tool: providerId + '_search' })
    const Many = () => html`<${ConnectorTimeline} sources=${[many]} sourcesReady renderResult=${() => null}
      preferences=${useTimelinePreferences(key)} rows=${connectorCalls(many, [
        // 21:00 uses every service once and the first one twice more. 20:00 uses the last two only.
        ...providers.map((id, i) => used(id, clock(21, 50 - i), 40 - i)),
        used('github', clock(21, 20), 20), used('github', clock(21, 10), 19),
        ...['stripe', 'asana'].map((id, i) => used(id, clock(20, 30 - i), 10 - i)),
      ])} />`
    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', window: 60, filters: {} }))
    const view = render(html`<${Many} />`)
    const counts = (line: HTMLElement) =>
      Array.from(line.querySelectorAll('.ct-window-count'), cell => cell.querySelector('b')?.textContent ?? '')
    const [later, earlier] = windows(view)
    // GitHub leads, Stripe and Asana follow with two each, and two services share the last column.
    expect(counts(later!)).toEqual(['3', '1', '1', '1', '1', '1', '2'])
    expect(counts(earlier!).filter(Boolean)).toEqual(['1', '1'])
    const column = (line: HTMLElement, service: string) =>
      Array.from(line.querySelectorAll('.ct-window-count')).findIndex(cell => cell.getAttribute('title') === service)
    expect(column(earlier!, 'STRIPE')).toBe(column(later!, 'STRIPE'))
    expect(column(earlier!, 'ASANA')).toBe(column(later!, 'ASANA'))
  })

  it('shows the first line of a stretch opened at the end of a page', () => {
    // One message an hour, and two in the hour that ends the first page of 40 lines.
    const hourly = Array.from({ length: 42 }, (_, i) => message(clock(21 - i, 30), 'hour-' + i))
    const page = [...hourly.slice(0, 40), message(clock(21 - 39, 10), 'early')]
    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', window: 60, filters: {} }))
    // The list can also end right there.
    const view = render(html`<${Live} rows=${page} />`)
    expect(windows(view)).toHaveLength(1)
    view.getByText('#hour-0')
    view.rerender(html`<${Live} rows=${[...page, ...hourly.slice(40)]} />`)
    const [last] = windows(view)
    expect(Array.from(view.container.querySelectorAll('[data-ct-nav-index]')).at(-1)!.contains(last!)).toBe(true)
    fireEvent.click(last!)
    view.getByText('#hour-39')
  })

  it('reads no result for a call behind a closed stretch and reads it once it is on the list', () => {
    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', window: 15, filters: {} }))
    const view = render(html`<${Timeline} />`)
    const asked = () => onFilter.mock.lastCall![0].map(row => row.entry.turn_ref)
    expect(asked()).toEqual(['trace#7', 'trace#6'])
    fireEvent.click(windows(view)[0]!)
    expect(asked()).toEqual(['trace#7', 'trace#6'])
    fireEvent.click(view.getByRole('button', { name: /턴 #8/ }))
    expect(asked()).toEqual(['trace#8', 'trace#8', 'trace#7', 'trace#6'])
    // Closing the stretch closes the turn read in it.
    fireEvent.click(windows(view)[0]!)
    expect(asked()).toEqual(['trace#7', 'trace#6'])
    choose(view, '60')
    expect(asked()).toEqual([])
    choose(view, '')
    expect(asked()).toEqual(['trace#7', 'trace#6'])
  })

  it('keeps a line being read in sight when a new record folds its stretch', () => {
    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', window: 60, filters: {} }))
    const turn = connectorCalls(source, [call(clock(21, 14, 9), 8), call(clock(21, 14, 2), 8)])
    const view = render(html`<${Live} rows=${turn} />`)
    fireEvent.click(view.getByRole('button', { name: /턴 #8/ }))
    view.rerender(html`<${Live} rows=${[message(clock(21, 16), 'later'), ...turn]} />`)
    expect(windows(view)[0]!.getAttribute('aria-expanded')).toBe('true')
    expect(view.getByRole('button', { name: /턴 #8/ }).getAttribute('aria-expanded')).toBe('true')
    fireEvent.click(windows(view)[0]!)
    expect(windows(view)[0]!.getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('button', { name: /턴 #8/ })).toBeNull()
  })

  it('walks the keyboard cursor into an open stretch and back to its line when it closes', () => {
    window.localStorage.setItem(key, JSON.stringify({ compact: true, webhooks: 'all', window: 15, filters: {} }))
    const view = render(html`<${Timeline} />`)
    const cursor = () => view.container.querySelector('[data-kbd-cursor="true"]')!
    const press = (code: string, name = code) => fireEvent.keyDown(window, { code, key: name })
    press('KeyJ', 'j')
    press('KeyJ', 'j')
    expect(cursor().contains(windows(view)[0]!)).toBe(true)
    press('Enter')
    press('KeyJ', 'j')
    press('KeyJ', 'j')
    within(cursor() as HTMLElement).getByText('#second')
    fireEvent.click(windows(view)[0]!)
    expect(cursor().contains(windows(view)[0]!)).toBe(true)
  })

  it('opens the stretch of the record the result panel moves to', () => {
    window.localStorage.setItem(key, JSON.stringify({ compact: true, webhooks: 'all', window: 15, filters: {} }))
    const view = render(html`<${Timeline} />`)
    fireEvent.click(view.getByRole('button', { name: '결과 패널' }))
    expect(windows(view)[0]!.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(view.getByRole('button', { name: '다음 기록' }))
    expect(windows(view)[0]!.getAttribute('aria-expanded')).toBe('true')
    expect(view.container.querySelector('.ct-output-line [aria-current]')!.textContent).toContain('턴 #8')
  })
})
