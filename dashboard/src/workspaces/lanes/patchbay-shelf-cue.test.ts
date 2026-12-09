// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import { countCardsPast, ShelfMoreCue, shelfCueLabel } from './patchbay-shelf-cue'

describe('countCardsPast', () => {
  const shelf = { left: 0, right: 300 }

  it('counts a card cut off at the end, including one that is only half hidden', () => {
    const cards = [
      { left: 0, right: 150 },
      { left: 160, right: 310 },
      { left: 320, right: 470 },
    ]
    expect(countCardsPast('end', shelf, cards)).toBe(2)
    expect(countCardsPast('start', shelf, cards)).toBe(0)
  })

  it('counts cards scrolled out at the start', () => {
    const cards = [
      { left: -420, right: -270 },
      { left: -260, right: -110 },
      { left: -100, right: 50 },
      { left: 60, right: 210 },
    ]
    expect(countCardsPast('start', shelf, cards)).toBe(3)
    expect(countCardsPast('end', shelf, cards)).toBe(0)
  })

  it('does not count a card that is 2px past the edge from layout rounding', () => {
    expect(countCardsPast('end', shelf, [{ left: 150, right: 302 }])).toBe(0)
    expect(countCardsPast('end', shelf, [{ left: 150, right: 303 }])).toBe(1)
  })
})

describe('shelfCueLabel', () => {
  it('points toward the cut-off cards', () => {
    expect(shelfCueLabel('end', 3)).toBe('→ 3개 더')
    expect(shelfCueLabel('start', 1)).toBe('← 1개 더')
  })
})

describe('ShelfMoreCue', () => {
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
  })

  // happy-dom has no layout: every rect is zero. The shelf and its cards get the rects of a 300px shelf
  // holding three 150px cards, so the third card and half of the second sit past the end.
  const stubRects = () => {
    const rects: Record<string, { left: number; right: number }> = {
      shelf: { left: 0, right: 300 },
      a: { left: 0, right: 150 },
      b: { left: 160, right: 310 },
      c: { left: 320, right: 470 },
    }
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const key = this.getAttribute('data-rect') ?? ''
      const rect = rects[key] ?? { left: 0, right: 0 }
      return { ...rect, top: 0, bottom: 0, width: rect.right - rect.left, height: 0, x: rect.left, y: 0, toJSON: () => ({}) }
    })
  }

  const renderShelf = () =>
    render(
      h(
        'div',
        { className: 'pb-shelf', 'data-testid': 'shelf', 'data-rect': 'shelf' },
        h(ShelfMoreCue, { edge: 'start' }),
        h('div', { className: 'pb-strip-card', 'data-rect': 'a' }),
        h('div', { className: 'pb-strip-card', 'data-rect': 'b' }),
        h('div', { className: 'pb-strip-card', 'data-rect': 'c' }),
        h(ShelfMoreCue, { edge: 'end' }),
      ),
    )

  it('names how many cards are cut off at the end and shows nothing at the start', () => {
    stubRects()
    const { container } = renderShelf()
    expect(container.querySelector('[data-testid="pb-shelf-more-end"]')?.textContent?.trim()).toBe('→ 2개 더')
    expect(container.querySelector('[data-testid="pb-shelf-more-start"]')).toBeNull()
  })

  it('scrolls the shelf toward the cut-off cards when clicked', () => {
    stubRects()
    const { container, getByTestId } = renderShelf()
    const shelf = getByTestId('shelf')
    Object.defineProperty(shelf, 'clientWidth', { value: 300 })
    const scrollBy = vi.fn()
    shelf.scrollBy = scrollBy
    act(() => {
      fireEvent.click(container.querySelector('[data-testid="pb-shelf-more-end"]') as HTMLButtonElement)
    })
    expect(scrollBy).toHaveBeenCalledWith({ left: 240 })
  })

  it('keeps its click from reaching the chassis, which would drop an armed jack', () => {
    stubRects()
    const reached = vi.fn()
    const { container } = render(
      h(
        'div',
        { className: 'pb-chassis', onClick: reached },
        h(
          'div',
          { className: 'pb-shelf', 'data-rect': 'shelf' },
          h('div', { className: 'pb-strip-card', 'data-rect': 'a' }),
          h('div', { className: 'pb-strip-card', 'data-rect': 'b' }),
          h('div', { className: 'pb-strip-card', 'data-rect': 'c' }),
          h(ShelfMoreCue, { edge: 'end' }),
        ),
      ),
    )
    const button = container.querySelector('[data-testid="pb-shelf-more-end"]') as HTMLButtonElement
    button.parentElement!.parentElement!.scrollBy = vi.fn()
    act(() => {
      fireEvent.click(button)
    })
    expect(reached).not.toHaveBeenCalled()
  })

  it('shows nothing while every card fits', () => {
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const right = this.getAttribute('data-rect') === 'shelf' ? 300 : 120
      return { left: 0, right, top: 0, bottom: 0, width: right, height: 0, x: 0, y: 0, toJSON: () => ({}) }
    })
    const { container } = renderShelf()
    expect(container.querySelector('.pb-shelf-more')).toBeNull()
  })
})
