import { fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorTimeline } from './connector-timeline'

describe('ConnectorTimeline Escape behavior', () => {
  let container: HTMLDivElement | null = null

  const mountTimeline = () => {
    container = document.createElement('div')
    document.body.appendChild(container)
    return render(
      html`<${ConnectorTimeline}
        sources=${[
          { name: 'alpha', connections: [{ providerId: 'slack', providerLabel: 'Slack', state: { kind: 'on' } }] },
          { name: 'beta', connections: [{ providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }] },
        ]}
        rows=${[]}
        sourcesReady=${true}
        renderResult=${() => null}
      />`,
      { container },
    )
  }

  afterEach(() => {
    if (container) {
      render(null, { container })
      container.remove()
      container = null
    }
    vi.restoreAllMocks()
  })

  it('uses IME-safe 2-step Escape on the primary search input without closing an open filter panel on clear', () => {
    const view = mountTimeline()
    const search = view.container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"]')!
    expect(search).not.toBeNull()

    const keeperButton = view.getByRole('button', { name: 'Keeper' })
    fireEvent.click(keeperButton)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    search.focus()
    expect(document.activeElement).toBe(search)
    fireEvent.change(search, { target: { value: 'alpha' } })
    expect(search.value).toBe('alpha')

    // Active IME composition (standard flag and legacy keyCode 229) keeps query, focus, and panel.
    fireEvent.keyDown(search, { key: 'Escape', isComposing: true })
    expect(search.value).toBe('alpha')
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    fireEvent.keyDown(search, { key: 'Escape', keyCode: 229 })
    expect(search.value).toBe('alpha')
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    // First committed Escape clears query and preserves focus and open panel.
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    // Second committed Escape blurs the empty search input.
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)
  })

  it('uses popover-safe IME-safe 2-step Escape on 필터 내 검색 and restores opener focus on close', () => {
    const view = mountTimeline()
    const keeperButton = view.getByRole('button', { name: 'Keeper' })
    fireEvent.click(keeperButton)

    const filterSearch = view.getByRole('searchbox', { name: '필터 내 검색' }) as HTMLInputElement
    filterSearch.focus()
    expect(document.activeElement).toBe(filterSearch)
    fireEvent.change(filterSearch, { target: { value: 'alp' } })
    expect(filterSearch.value).toBe('alp')

    // IME composing Escape must not clear needle or close the panel.
    fireEvent.keyDown(filterSearch, { key: 'Escape', isComposing: true })
    expect(filterSearch.value).toBe('alp')
    expect(document.activeElement).toBe(filterSearch)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    fireEvent.keyDown(filterSearch, { key: 'Escape', keyCode: 229 })
    expect(filterSearch.value).toBe('alp')
    expect(document.activeElement).toBe(filterSearch)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    // First committed Escape clears needle while keeping the filter panel open and focused.
    fireEvent.keyDown(filterSearch, { key: 'Escape' })
    expect(filterSearch.value).toBe('')
    expect(document.activeElement).toBe(filterSearch)
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    // Second committed Escape bubbles to close the panel and restore focus to the opener button.
    fireEvent.keyDown(filterSearch, { key: 'Escape' })
    expect(view.container.querySelector('.ct-panel')).toBeNull()
    expect(document.activeElement).toBe(keeperButton)
  })
})
