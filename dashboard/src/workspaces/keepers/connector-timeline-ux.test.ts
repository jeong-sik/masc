// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { viewportWidth } from '../../shell/shell-state'
import { ConnectorTimeline } from './connector-timeline'
import { connectorCalls, type TimelineSource } from './connector-timeline-model'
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
})
