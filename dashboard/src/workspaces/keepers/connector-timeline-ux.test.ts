// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { viewportWidth } from '../../shell/shell-state'
import { ConnectorTimeline } from './connector-timeline'
import type { ReceiptDocument } from './connector-message-data'
import { connectorCalls, receiptRow, type TimelineCall, type TimelineRow, type TimelineSource } from './connector-timeline-model'
import { useTimelinePreferences } from './connector-timeline-preferences'
import type { KeeperToolCallEntry } from './types'

const source: TimelineSource = {
  name: 'alpha',
  ownership: { kind: 'operator' },
  connections: [{ providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }],
}

function makeCall(i: number, ts: number): KeeperToolCallEntry {
  return {
    ts,
    keeper: 'alpha',
    tool: 'github_get_pr_info',
    record_kind: 'tool_call',
    execution_id: `exec-${i}`,
    duration_ms: 15,
    outcome: 'succeeded',
    input: { number: i },
    output: { ok: true },
  }
}

function message(service: 'slack' | 'discord', id: string, ts: number, context?: ReceiptDocument['context']) {
  return receiptRow({
    id, ts, service, kind: 'message', state: 'received', keeper: source.name,
    tenantId: 'team', label: null, http: null,
    message: {
      status: 'shown', author: null, authorId: null, writer: 'sender', text: id, truncated: false,
      context,
      blocks: [{ t: 'table', head: [{ value: 'ID', numeric: false }], rows: [[{ value: id, numeric: false }]] }],
    },
  })
}

function keyboardTimeline(initial: TimelineRow[], columns: 'stream' | 'service') {
  const key = 'ct-keyboard'
  window.localStorage.setItem(key, JSON.stringify({ compact: true, columns, webhooks: 'all', filters: {} }))
  const inspect = (row: TimelineCall) => html`<output data-testid="execution">${row.entry.execution_id}</output>`
  const Wrapped = ({ rows }: { rows: TimelineRow[] }) => html`
    <${ConnectorTimeline} sources=${[source]} rows=${rows}
      renderResult=${inspect} preferences=${useTimelinePreferences(key)} />
  `
  const content = (rows: TimelineRow[]) => html`<${Wrapped} rows=${rows} />`
  const view = render(content(initial))
  const update = (rows: TimelineRow[]) => view.rerender(content(rows))
  const press = (key: string) => fireEvent.keyDown(window, { key, code: key })
  // The stream wraps events in navigation items. Columns render their
  // articles directly, so count the actual events in either layout.
  const size = () => view.container.querySelectorAll('article[data-flow]').length
  return { view, update, press, size }
}

// jsdom has no layout. Record the actual target of a scroll request,
// including when a new conversation header replaces its DOM node.
function recordScrolls(run: (scrolls: HTMLElement[]) => void) {
  const prototype = HTMLElement.prototype
  const original = Object.getOwnPropertyDescriptor(prototype, 'scrollIntoView')
  const scrolls: HTMLElement[] = []
  Object.defineProperty(prototype, 'scrollIntoView', {
    configurable: true,
    value(this: HTMLElement) { scrolls.push(this) },
  })
  try {
    run(scrolls)
  } finally {
    if (original) Object.defineProperty(prototype, 'scrollIntoView', original)
    else Reflect.deleteProperty(prototype, 'scrollIntoView')
  }
}

describe('ConnectorTimeline spatial & keyboard UX', () => {
  const prevWidth = viewportWidth.value

  beforeEach(() => {
    window.localStorage.clear()
    viewportWidth.value = 1280
  })

  afterEach(() => {
    cleanup()
    window.localStorage.clear()
    viewportWidth.value = prevWidth
  })

  it.each(['stream', 'service'] as const)('opens the selected Slack table after a Discord receipt arrives in %s', columns => {
    const selected = message('slack', 'slack-receipt', 120)
    const arriving = message('discord', 'discord-receipt', 180)
    const { view, update, press } = keyboardTimeline([selected], columns)
    press('Home')
    update([arriving, selected])
    press('Enter')
    const cell = view.getByRole('cell')
    expect(cell.textContent).toBe(selected.receipt.id)
    expect(view.container.querySelector('[data-kbd-cursor="true"]')?.contains(cell)).toBe(true)
    press('Enter')
    update([arriving])
    press('Enter')
    expect(view.queryByRole('table')).toBeNull()
    update([arriving, selected])
    press('Enter')
    expect(view.queryByRole('table')).toBeNull()
    press('Home')
    press('Enter')
    expect(view.getByRole('cell').textContent).toBe(arriving.receipt.id)
  })

  it.each(['stream', 'service'] as const)('keeps the selected receipt across a full page boundary in %s', columns => {
    const calls = connectorCalls(source, Array.from({ length: 50 }, (_, i) => makeCall(i, 300 + i)))
    const { view, update, press, size } = keyboardTimeline(calls, columns)
    const page = size()
    expect(page).toBeGreaterThan(1)
    expect(page).toBeLessThan(calls.length)
    const tail = message('slack', 'tail', 120)
    const initial = [...calls.slice(0, page - 1), tail]
    // End must have nothing to prefetch yet.
    update(initial)
    press('End')
    const cursor = () => view.container.querySelector('[data-kbd-cursor="true"]')
    expect(size()).toBe(page)
    expect(cursor()?.contains(view.container.querySelector('article[data-flow="in"]'))).toBe(true)
    const newer = [message('discord', 'newest', 601), message('slack', 'newer', 600)]
    recordScrolls(scrolls => {
      update([newer[1]!, ...initial])
      update([...newer, ...initial])
      expect(scrolls).toEqual([])
      press('Enter')
      expect(cursor()?.contains(view.getByRole('cell'))).toBe(true)
      expect(view.getByRole('cell').textContent).toBe(tail.receipt.id)
      press('ArrowUp')
      press('ArrowDown')
      expect(cursor()?.contains(view.getByRole('cell'))).toBe(true)
      update([...newer, ...initial.slice(0, -1)])
      expect(cursor()).toBeNull()
      expect(size()).toBe(page)
      update([...newer, ...initial])
      press('Enter')
      expect(cursor()).toBeNull()
      expect(view.queryByRole('table')).toBeNull()
      press('End')
      expect(view.queryByRole('table')).toBeNull()
    })
  })

  it.each(['stream', 'service'] as const)('drops only temporary rows on Home in %s', columns => {
    const calls = connectorCalls(source, Array.from({ length: 50 }, (_, i) => makeCall(i, 300 + i)))
    const { update, press, size } = keyboardTimeline(calls, columns)
    const page = size()
    let rows: TimelineRow[] = calls.slice(0, page)
    update(rows)
    press('End')
    for (const arrival of ['one', 'two', 'three']) {
      rows = [message('slack', arrival, 600 + rows.length), ...rows]
      update(rows)
      expect(size()).toBe(rows.length)
    }
    press('Home')
    expect(size()).toBe(page)
    press('End')
    press('Home')
    expect(size()).toBe(rows.length)
  })

  it('restores a table that left the page while the reader was on another receipt', () => {
    const calls = connectorCalls(source, Array.from({ length: 50 }, (_, i) => makeCall(i, 300 + i)))
    const { view, update, press, size } = keyboardTimeline(calls, 'stream')
    const page = size()
    const selected = message('slack', 'kept-open', 120)
    const rows = [...calls.slice(0, page - 1), selected]
    update(rows)
    press('End')
    press('Enter')
    press('Home')
    const arrival = message('discord', 'front', 600)
    update([arrival, ...rows])
    press('End')
    expect(view.getByRole('cell').textContent).toBe(selected.receipt.id)
    press('Home')
    update([arrival, ...rows.slice(0, -1)])
    update([arrival, ...rows])
    expect(view.queryByRole('table')).toBeNull()
  })

  it('keeps a thread apart from a newly arrived thread with the same name on another service', () => {
    const thread = { kind: 'thread', id: 'same' } as const
    const selected = [message('slack', 's2', 120, thread), message('slack', 's1', 110, thread)]
    const other = [message('discord', 'd2', 180, thread), message('discord', 'd1', 170, thread)]
    const { view, update, press } = keyboardTimeline(selected, 'stream')
    press('Home')
    update([...other, ...selected])
    press('Enter')
    expect(view.getByText('s1')).toBeTruthy()
    expect(view.queryByText('d1')).toBeNull()
  })

  it('keeps the chosen conversation open across new messages and follows its row when it splits', () => {
    const channel = { kind: 'conversation', id: 'room' } as const
    const initial = [message('slack', 's2', 120, channel), message('slack', 's1', 110, channel)]
    const third = message('slack', 's3', 150, channel)
    const incoming = [message('slack', 's4', 170, channel), third]
    const { view, update, press } = keyboardTimeline(initial, 'stream')
    press('Home')
    update([third, ...initial])
    press('Enter')
    expect(view.getByText('s1')).toBeTruthy()
    update([...incoming, ...initial])
    expect(view.getByText('s1')).toBeTruthy()
    press('Enter')
    expect(view.queryByText('s1')).toBeNull()
    update([...incoming, message('discord', 'between', 130), ...initial])
    press('Enter')
    expect(view.getByText('s1')).toBeTruthy()
    expect(view.queryByText('s3')).toBeNull()
    update(incoming)
    press('Enter')
    expect(view.queryByText('s3')).toBeNull()
  })

  it('reveals the selected row on navigation or layout changes and never on live updates alone', () => {
    const channel = { kind: 'conversation', id: 'room' } as const
    const selected = [message('slack', 's2', 120, channel), message('slack', 's1', 110, channel)]
    const expanded = [message('slack', 's3', 130, channel), ...selected]
    const { view, update, press } = keyboardTimeline(selected, 'stream')
    recordScrolls(scrolls => {
      press('Home')
      expect(scrolls.pop()?.contains(view.getByText('s2'))).toBe(true)
      update(expanded)
      update([message('discord', 'd1', 150), ...expanded])
      expect(scrolls).toEqual([])
      // The cursor still points to the group containing s2. Show that
      // row when the group splits into columns, even though s3 is newer.
      fireEvent.change(view.getByLabelText('열 나누기'), { target: { value: 'service' } })
      expect(scrolls.pop()?.contains(view.getByText('s2'))).toBe(true)
      fireEvent.change(view.getByLabelText('시간축 단위'), { target: { value: 'second' } })
      expect(scrolls.pop()?.contains(view.getByText('s2'))).toBe(true)
      fireEvent.change(view.getByLabelText('열 나누기'), { target: { value: 'stream' } })
      expect(scrolls.pop()?.contains(view.getByText('s3'))).toBe(true)
      // A repeated boundary key can bring a manually scrolled view back
      // to the same selection without picking the new leading row.
      press('End')
      expect(scrolls.pop()?.contains(view.getByText('s3'))).toBe(true)
      fireEvent.change(view.getByLabelText('열 나누기'), { target: { value: 'service' } })
      expect(scrolls.pop()?.contains(view.getByText('s2'))).toBe(true)
      press('Home')
      expect(scrolls.pop()?.contains(view.getByText('d1'))).toBe(true)
      press('ArrowUp')
      expect(scrolls.pop()?.contains(view.getByText('d1'))).toBe(true)
      update([message('slack', 's5', 160, channel), ...expanded])
      fireEvent.change(view.getByLabelText('시간축 단위'), { target: { value: 'minute' } })
      expect(scrolls).toEqual([])
    })
  })

  it.each(['thread', 'conversation'] as const)('opens the complete %s selected at the page boundary', kind => {
    const calls = connectorCalls(source, Array.from({ length: 50 }, (_, i) => makeCall(i, 300 + i)))
    const { view, update, press, size } = keyboardTimeline(calls, 'stream')
    // Place the split at the end of the rendered page, whatever its size.
    const page = size()
    const context = { kind, id: 'room' }
    const selected = message('discord', 'selected', 120, context)
    const older = message('discord', 'older', 110, context)
    update([...calls.slice(0, page - 1), selected, older, message('slack', 'unrelated', 100)])
    expect(view.getByText('selected')).toBeTruthy()
    expect(view.queryByText('older')).toBeNull()
    press('End')
    press('Enter')
    const history = view.getByText('older')
    expect(view.container.querySelector('[data-kbd-cursor="true"]')?.contains(history)).toBe(true)
  })

  it('opens both results of the selected turn even when a busy turn pushed one past the raw page', () => {
    const selected = { ...makeCall(1, 120), turn_ref: 'trace#7' }
    const other = { ...makeCall(2, 180), turn_ref: 'trace#8' }
    const concurrent = Array.from({ length: 38 }, (_, i) => ({ ...makeCall(4 + i, 150 - i), turn_ref: 'trace#8' }))
    const related = { ...makeCall(3, 110), turn_ref: 'trace#7' }
    const { view, update, press } = keyboardTimeline(connectorCalls(source, [selected]), 'stream')
    press('Home')
    update(connectorCalls(source, [other, selected, ...concurrent, related]))
    press('Enter')
    const chosen = view.container.querySelector<HTMLElement>('[data-kbd-cursor="true"]')!
    for (const article of within(chosen).getAllByRole('article')) {
      fireEvent.click(within(article).getByRole('button', { name: '결과 보기' }))
    }
    expect(view.getAllByTestId('execution').map(node => node.textContent))
      .toEqual([selected.execution_id, related.execution_id])
  })

  it('opens the intended execution when a refreshed tool page inserts a newer call', () => {
    const selected = makeCall(1, 120)
    const { view, update, press } = keyboardTimeline(connectorCalls(source, [selected]), 'stream')
    press('Home')
    update(connectorCalls(source, [makeCall(2, 180), { ...selected }]))
    press('Enter')
    expect(view.getByTestId('execution').textContent).toBe(selected.execution_id)
    press('Enter')
    update(connectorCalls(source, [{ ...selected, turn_ref: 'different-lifetime#7' }]))
    press('Enter')
    expect(view.queryByTestId('execution')).toBeNull()
  })

  it('defaults to focused 1-line header on desktop, toggles with KeyF, persists preference, and marks search input', () => {
    const key = 'ct-ux-test'
    const Wrapped = () => html`
      <${ConnectorTimeline}
        sources=${[source]}
        rows=${connectorCalls(source, [makeCall(1, 1_700_000_100)])}
        renderResult=${() => null}
        preferences=${useTimelinePreferences(key)}
      />
    `
    const view = render(html`<${Wrapped} />`)
    const root = view.container.querySelector('.ct-view')!
    expect(root.getAttribute('data-focused')).toBe('true')
    expect(view.container.querySelector('.ct-search input')?.getAttribute('data-shortcut-search')).toBe('true')

    // Pressing KeyF (even with Korean IME character as event.key) toggles focused bar.
    fireEvent.keyDown(window, { key: 'ㄹ', code: 'KeyF' })
    expect(root.getAttribute('data-focused')).toBe('false')
    expect(JSON.parse(window.localStorage.getItem(key)!).focused).toBe(false)

    // Editable input ignores KeyF.
    const search = view.container.querySelector<HTMLInputElement>('.ct-search input')!
    search.focus()
    fireEvent.keyDown(search, { key: 'f', code: 'KeyF' })
    expect(root.getAttribute('data-focused')).toBe('false')
    search.blur()

    // IME composing ignores KeyF.
    fireEvent.keyDown(window, { key: 'f', code: 'KeyF', isComposing: true })
    expect(root.getAttribute('data-focused')).toBe('false')

    // Plain KeyF folds again and persists true.
    fireEvent.keyDown(window, { key: 'f', code: 'KeyF' })
    expect(root.getAttribute('data-focused')).toBe('true')
    expect(JSON.parse(window.localStorage.getItem(key)!).focused).toBe(true)
  })

  it('raises initial batch to 40, navigates with KeyJ/KeyK/Home/End, toggles row detail with Space/Enter, and auto-grows near end', () => {
    const entries = Array.from({ length: 50 }, (_, i) => makeCall(i, 1_700_000_000 + i * 60))
    const key = 'ct-ux-batch'
    window.localStorage.setItem(key, JSON.stringify({ compact: true, webhooks: 'all', filters: {} }))
    const Wrapped = () => html`
      <${ConnectorTimeline}
        sources=${[source]}
        rows=${connectorCalls(source, entries)}
        renderResult=${(row: { id: string }) => html`<div data-testid="row-result">${row.id}</div>`}
        preferences=${useTimelinePreferences(key)}
      />
    `
    const view = render(html`<${Wrapped} />`)

    // Initial page renders 40 items (10 remaining).
    expect(view.container.querySelectorAll('[data-ct-nav-index]')).toHaveLength(40)
    expect(view.getByRole('button', { name: /더 보기 · 10건 남음/ })).toBeTruthy()

    // KeyJ moves cursor to index 0, then 1; KeyK moves back to 0.
    fireEvent.keyDown(window, { key: 'ㅓ', code: 'KeyJ' })
    expect(view.container.querySelector('[data-ct-nav-index="0"]')?.getAttribute('data-kbd-cursor')).toBe('true')
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    expect(view.container.querySelector('[data-ct-nav-index="1"]')?.getAttribute('data-kbd-cursor')).toBe('true')
    fireEvent.keyDown(window, { key: 'ㅏ', code: 'KeyK' })
    expect(view.container.querySelector('[data-ct-nav-index="0"]')?.getAttribute('data-kbd-cursor')).toBe('true')

    // Space toggles detail open/closed.
    const firstRow = view.container.querySelector('[data-ct-nav-index="0"]')!
    expect(view.container.querySelector('.ct-list .ct-day')).not.toBeNull()
    expect(firstRow.querySelector('.ct-day')).toBeNull()
    expect(firstRow.querySelector('[data-testid="row-result"]')).toBeNull()
    fireEvent.keyDown(window, { key: ' ', code: 'Space' })
    expect(firstRow.querySelector('[data-testid="row-result"]')).not.toBeNull()
    fireEvent.keyDown(window, { key: 'Enter', code: 'Enter' })
    expect(firstRow.querySelector('[data-testid="row-result"]')).toBeNull()

    // End jumps to end and auto-grows the batch to reveal all 50 rows.
    fireEvent.keyDown(window, { key: 'End', code: 'End' })
    expect(view.container.querySelectorAll('[data-ct-nav-index]')).toHaveLength(50)
    fireEvent.keyDown(window, { key: 'Home', code: 'Home' })
    expect(view.container.querySelector('[data-ct-nav-index="0"]')?.getAttribute('data-kbd-cursor')).toBe('true')
  })

  it('offsets --ct-controls-h and jumps both Alt+ArrowDown and Alt+ArrowUp cleanly under sticky controls', () => {
    const entries = [
      makeCall(1, 1_700_400_000),
      makeCall(2, 1_700_200_000),
      makeCall(3, 1_700_000_000),
    ]
    const view = render(html`
      <div className="ct-pane">
        <${ConnectorTimeline}
          sources=${[source]}
          rows=${connectorCalls(source, entries)}
          renderResult=${(row: { id: string }) => html`<div>${row.id}</div>`}
        />
      </div>
    `)
    const root = view.container.querySelector<HTMLElement>('.ct-view')!
    const controls = view.container.querySelector<HTMLElement>('.ct-controls')!
    const pane = view.container.querySelector<HTMLElement>('.ct-pane')!
    const days = Array.from(view.container.querySelectorAll<HTMLElement>('.ct-day'))
    expect(days).toHaveLength(3)

    const rect = (top: number, height: number) => ({
      top, bottom: top + height, left: 0, right: 800, width: 800, height, x: 0, y: top, toJSON: () => ({}),
    })
    const originalComputed = window.getComputedStyle
    vi.spyOn(window, 'getComputedStyle').mockImplementation((el, pseudo) => {
      const style = originalComputed.call(window, el, pseudo)
      if (el === controls) return { ...style, position: 'sticky' } as CSSStyleDeclaration
      return style
    })
    vi.spyOn(pane, 'getBoundingClientRect').mockReturnValue(rect(40, 800))
    vi.spyOn(controls, 'getBoundingClientRect').mockReturnValue(rect(40, 96))
    let dayTops = [136, 460, 780]
    days.forEach((day, index) => {
      vi.spyOn(day, 'getBoundingClientRect').mockImplementation(() => rect(dayTops[index]!, 28))
    })

    try {
      fireEvent(window, new Event('resize'))
      expect(root.style.getPropertyValue('--ct-controls-h')).toBe('96px')

      recordScrolls(scrolls => {
        // Day 0 sits at anchorTop (136); Alt+ArrowDown advances to Day 1.
        fireEvent.keyDown(window, { key: 'ArrowDown', code: 'ArrowDown', altKey: true })
        expect(scrolls).toEqual([days[1]])

        // After scrolling to Day 1, Day 0 rests under sticky controls (90 < 136 - 4),
        // Day 1 is stuck at anchorTop (136), and Day 2 is below (460).
        dayTops = [90, 136, 460]
        fireEvent.keyDown(window, { key: 'ArrowDown', code: 'ArrowDown', altKey: true })
        expect(scrolls).toEqual([days[1], days[2]])

        // Alt+ArrowUp finds Day 0 resting between pane.top (40) and anchorTop (136).
        fireEvent.keyDown(window, { key: 'ArrowUp', code: 'ArrowUp', altKey: true })
        expect(scrolls).toEqual([days[1], days[2], days[0]])
      })
    } finally {
      vi.restoreAllMocks()
    }
  })
})
