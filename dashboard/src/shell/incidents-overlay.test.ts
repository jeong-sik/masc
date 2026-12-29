// @vitest-environment happy-dom

import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../lib/html'
import { QuickPeekDrawer } from '../components/primitives/quick-peek-drawer'
import { IncidentsOverlayBody } from './incidents-overlay'
import { recordIncident, resetShellStateForTests } from './shell-state'

describe('IncidentsOverlayBody inside QuickPeekDrawer', () => {
  beforeEach(() => {
    resetShellStateForTests()
  })

  afterEach(() => {
    cleanup()
    resetShellStateForTests()
  })

  it('clears the non-empty filter on Escape without closing QuickPeekDrawer and closes on a second Escape', () => {
    recordIncident({ severity: 'error', source: 'sse', summary: 'Stream dropped' })
    const onClose = vi.fn()

    const view = render(html`
      <${QuickPeekDrawer} open=${true} mode="push" title="장애 이력" onClose=${onClose}>
        <${IncidentsOverlayBody} />
      <//>
    `)

    const input = view.getByTestId('incidents-filter-input') as HTMLInputElement
    input.focus()
    act(() => {
      fireEvent.input(input, { target: { value: 'nonexistent-query' } })
    })
    expect(view.getByTestId('incidents-empty-filter')).toBeTruthy()

    // First Escape clears the active filter and keeps QuickPeekDrawer open.
    act(() => {
      fireEvent.keyDown(input, { key: 'Escape', bubbles: true, cancelable: true })
    })
    expect(input.value).toBe('')
    expect(onClose).not.toHaveBeenCalled()
    expect(view.queryByTestId('incidents-empty-filter')).toBeNull()

    // Second Escape with empty filter closes QuickPeekDrawer.
    act(() => {
      fireEvent.keyDown(input, { key: 'Escape', bubbles: true, cancelable: true })
    })
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('clears a zero-match filter via the 1-click button and returns focus to the search input', () => {
    recordIncident({ severity: 'warn', source: 'relay', summary: 'Timeout on list read' })
    const view = render(html`<${IncidentsOverlayBody} />`)
    const input = view.getByTestId('incidents-filter-input') as HTMLInputElement

    act(() => {
      fireEvent.input(input, { target: { value: 'missing-term' } })
    })
    const clearBtn = view.getByTestId('incidents-filter-clear')
    clearBtn.focus()
    act(() => {
      fireEvent.click(clearBtn)
    })

    expect(input.value).toBe('')
    expect(document.activeElement).toBe(input)
    expect(view.getByText('Timeout on list read')).toBeTruthy()
  })

  it('keeps focus on the next surviving dismiss button and falls back to the filter input when dismissing the last card', () => {
    const first = recordIncident({ severity: 'warn', source: 'alpha', summary: 'First outage' })
    const second = recordIncident({ severity: 'error', source: 'beta', summary: 'Second outage' })

    const view = render(html`<${IncidentsOverlayBody} />`)
    const input = view.getByTestId('incidents-filter-input') as HTMLInputElement
    const dismissButtons = () => Array.from(view.container.querySelectorAll<HTMLButtonElement>('[data-incident-dismiss]'))
    const initialButtons = dismissButtons()
    expect(initialButtons).toHaveLength(2)

    const [firstBtn, secondBtn] = initialButtons as [HTMLButtonElement, HTMLButtonElement]
    expect([firstBtn.dataset.incidentDismiss, secondBtn.dataset.incidentDismiss].sort()).toEqual([first.id, second.id].sort())

    firstBtn.focus()
    act(() => {
      fireEvent.click(firstBtn)
    })
    expect(dismissButtons()).toHaveLength(1)
    expect(document.activeElement).toBe(secondBtn)

    act(() => {
      fireEvent.click(secondBtn)
    })
    expect(dismissButtons()).toHaveLength(0)
    expect(document.activeElement).toBe(input)
  })
})
