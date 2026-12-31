import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { VirtualList } from './virtual-list'

interface Row {
  readonly id: string
  readonly label: string
}

function makeRows(count: number, prefix = 'item'): Row[] {
  return Array.from({ length: count }, (_, index) => ({
    id: `${prefix}-${index}`,
    label: `Row ${prefix}-${index}`,
  }))
}

describe('VirtualList selectedKey auto-scroll', () => {
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
  })

  it('mounts and scrolls to an off-screen tail item when selectedKey changes, without yanking manual scroll on items updates', () => {
    const scrollCalls: number[] = []
    const scrollToSpy = vi.spyOn(Element.prototype, 'scrollTo').mockImplementation(function (
      this: Element,
      optionsOrX?: ScrollToOptions | number,
      y?: number,
    ) {
      const top = typeof optionsOrX === 'number'
        ? (y ?? 0)
        : (optionsOrX?.top ?? 0)
      scrollCalls.push(top)
      this.scrollTop = top
    })

    const initialItems = makeRows(100)
    const renderList = (items: readonly Row[], selectedKey: string | null) => html`
      <${VirtualList}
        items=${items}
        estimateSize=${50}
        height=${200}
        overscan=${2}
        getItemKey=${(item: Row) => item.id}
        selectedKey=${selectedKey}
        ariaLabel="test list"
        renderItem=${(item: Row) => html`<button type="button">${item.label}</button>`}
      />
    `

    const { container, rerender } = render(renderList(initialItems, 'item-0'))
    const scroller = container.querySelector<HTMLDivElement>('.vlist')!
    expect(scroller).not.toBeNull()
    expect(container.querySelector('[data-index="90"]')).toBeNull()
    // Give the happy-dom scroll container a realistic layout box so virtual-core's
    // maxScrollOffset (scrollHeight - clientHeight) reflects the 100 x 50px list.
    Object.defineProperty(scroller, 'clientHeight', { value: 200, configurable: true })
    Object.defineProperty(scroller, 'scrollHeight', { value: 5000, configurable: true })
    // @tanstack/virtual-core writes scrollOffset (0) once when attaching on mount;
    // our selectedKey effect must not scroll past 0 for an unchanged initial key.
    expect(scrollCalls.every((top) => top === 0)).toBe(true)
    scrollToSpy.mockClear()
    scrollCalls.length = 0

    // External selection moves to an off-screen tail item.
    rerender(renderList(initialItems, 'item-90'))
    const selectedRow = container.querySelector<HTMLDivElement>('[data-index="90"]')
    expect(selectedRow).not.toBeNull()
    expect(selectedRow?.textContent).toContain('Row item-90')
    expect(scrollCalls.length).toBeGreaterThan(0)
    const lastScrollTop = scrollCalls[scrollCalls.length - 1]!
    expect(lastScrollTop).toBeGreaterThan(4000)

    // Simulate user scrolling back up manually, then receiving an SSE items update with the same selectedKey.
    scroller.scrollTop = 120
    fireEvent.scroll(scroller)
    scrollToSpy.mockClear()
    scrollCalls.length = 0

    const sseUpdatedItems = [{ id: 'item-live', label: 'Row item-live' }, ...initialItems]
    rerender(renderList(sseUpdatedItems, 'item-90'))
    expect(scrollCalls).toHaveLength(0)
    expect(scroller.scrollTop).toBe(120)

    // The selected item stays mounted via rangeExtractor even while scrolled away.
    const movedSelectedRow = container.querySelector<HTMLDivElement>('[data-index="91"]')
    expect(movedSelectedRow?.textContent).toContain('Row item-90')

    // Clearing selectedKey to null does not trigger scrolling.
    rerender(renderList(sseUpdatedItems, null))
    expect(scrollCalls).toHaveLength(0)
    expect(scroller.scrollTop).toBe(120)
  })

  it('keeps a shared scroll parent at top when initial selection picks the first row, while still scrolling to deeper rows', () => {
    const HEAD = 165
    const viewport = vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('pane') ? 199 : 0
    })
    const scrollHeight = vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('pane') ? HEAD + 100 * 84 : 0
    })
    const rect = vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
      return this.classList.contains('vlist')
        ? new DOMRect(0, HEAD - (this.parentElement?.scrollTop ?? 0), 0, 0)
        : new DOMRect(0, 0, 0, 0)
    })
    const scrollCalls: number[] = []
    vi.spyOn(Element.prototype, 'scrollTo').mockImplementation(function (
      this: Element,
      optionsOrX?: ScrollToOptions | number,
      y?: number,
    ) {
      const top = typeof optionsOrX === 'number' ? (y ?? 0) : (optionsOrX?.top ?? 0)
      scrollCalls.push(top)
      this.scrollTop = top
    })

    const items = makeRows(100)
    const renderShared = (selectedKey: string | null) => html`
      <div className="pane" style=${{ overflowY: 'auto' }}>
        <div className="head">Search & Filters</div>
        <${VirtualList}
          items=${items}
          estimateSize=${84}
          height="100%"
          scrollParent=${true}
          getItemKey=${(item: Row) => item.id}
          selectedKey=${selectedKey}
          ariaLabel="board list"
          renderItem=${(item: Row) => html`<button type="button">${item.label}</button>`}
        />
      </div>
    `

    try {
      const { container, rerender } = render(renderShared(null))
      const pane = container.querySelector<HTMLDivElement>('.pane')!
      scrollCalls.length = 0

      // Auto-selecting row 0 on initial load must leave the search header above the list visible.
      rerender(renderShared('item-0'))
      expect(pane.scrollTop).toBe(0)
      expect(scrollCalls).toHaveLength(0)

      // Moving to an off-screen row still scrolls it into view.
      rerender(renderShared('item-90'))
      expect(pane.scrollTop).toBeGreaterThan(7000)
    } finally {
      viewport.mockRestore()
      scrollHeight.mockRestore()
      rect.mockRestore()
    }
  })

  it('exposes presentation inner wrapper, aria-setsize/aria-posinset, and pins focused rows even without keyboardNavigation', () => {
    const items = makeRows(120)
    const { container } = render(html`
      <${VirtualList}
        items=${items}
        estimateSize=${50}
        height=${200}
        overscan=${2}
        getItemKey=${(item: Row) => item.id}
        ariaLabel="accessible list"
        renderItem=${(item: Row) => html`<div><button type="button">${item.label}</button></div>`}
      />
    `)

    const scroller = container.querySelector<HTMLDivElement>('.vlist')!
    expect(scroller.getAttribute('role')).toBe('list')
    expect(scroller.querySelector('.vlist-inner')?.getAttribute('role')).toBe('presentation')

    const row0 = scroller.querySelector<HTMLElement>('[role="listitem"][data-index="0"]')!
    expect(row0.getAttribute('aria-setsize')).toBe('120')
    expect(row0.getAttribute('aria-posinset')).toBe('1')

    const row0Btn = row0.querySelector<HTMLButtonElement>('button')!
    row0Btn.focus()
    fireEvent.focus(row0Btn)

    Object.defineProperty(scroller, 'clientHeight', { value: 200, configurable: true })
    Object.defineProperty(scroller, 'scrollHeight', { value: 120 * 50, configurable: true })
    scroller.scrollTop = 90 * 50
    fireEvent.scroll(scroller)

    const row90 = scroller.querySelector<HTMLElement>('[role="listitem"][data-index="90"]')!
    expect(row90.getAttribute('aria-setsize')).toBe('120')
    expect(row90.getAttribute('aria-posinset')).toBe('91')
    // Focused row 0 stays mounted via rangeExtractor even when scrolled 90 rows away.
    expect(scroller.querySelector('[role="listitem"][data-index="0"]')).not.toBeNull()
  })
})
