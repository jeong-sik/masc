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
})
