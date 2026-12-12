// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { render } from '@testing-library/react'
import { html } from '../../lib/html'
import { OverflowTabs } from './overflow-tabs'

describe('OverflowTabs', () => {
  let container: HTMLElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  it('renders tablist semantics, badges, dirty dots, and close action', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    render(
      html`<${OverflowTabs}
        ariaLabel="Documents"
        activeId="doc-1"
        onSelect=${onSelect}
        onClose=${onClose}
        tabs=${[
          { id: 'doc-1', label: 'Spec', dirty: true, badge: 3, closable: true },
          { id: 'doc-2', label: 'Notes', badge: '2' },
        ]}
      />`,
      { container },
    )

    const tablist = container.querySelector('[role="tablist"]')!
    expect(tablist.classList.contains('ap-scroll-shadow-x')).toBe(true)
    const tabs = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="tab"]'))
    expect(tabs).toHaveLength(2)
    expect(tabs[0]!.getAttribute('aria-selected')).toBe('true')
    expect(tabs[0]!.querySelector('.ap-otab-dirty')).not.toBeNull()
    expect(tabs[0]!.querySelector('.ap-otab-badge')?.textContent).toBe('3')

    const closeBtn = container.querySelector<HTMLButtonElement>('button.ap-otab-close')!
    expect(closeBtn).not.toBeNull()
    expect(tabs[0]!.contains(closeBtn)).toBe(false)
    closeBtn.click()
    expect(onClose).toHaveBeenCalledWith('doc-1')
    expect(onSelect).not.toHaveBeenCalled()

    tabs[1]!.click()
    expect(onSelect).toHaveBeenCalledWith('doc-2')
  })

  it('navigates across tabs with ArrowRight/ArrowLeft/Home/End', () => {
    const onSelect = vi.fn()
    const items = [
      { id: 'a', label: 'A' },
      { id: 'b', label: 'B', disabled: true },
      { id: 'c', label: 'C' },
    ] as const
    render(
      html`<${OverflowTabs}
        ariaLabel="Categories"
        activeId="a"
        onSelect=${onSelect}
        tabs=${items}
      />`,
      { container },
    )

    const tabs = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="tab"]'))
    tabs[0]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', altKey: true, bubbles: true }))
    expect(onSelect).not.toHaveBeenCalled()
    tabs[0]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
    expect(onSelect).toHaveBeenCalledWith('c')

    onSelect.mockClear()
    render(
      html`<${OverflowTabs}
        ariaLabel="Categories"
        activeId="c"
        onSelect=${onSelect}
        tabs=${items}
      />`,
      { container },
    )
    const updatedTabs = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="tab"]'))
    updatedTabs[2]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true }))
    expect(onSelect).toHaveBeenCalledWith('a')

    onSelect.mockClear()
    updatedTabs[2]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }))
    expect(onSelect).toHaveBeenCalledWith('a')
  })
})
