// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { Clamped } from './connector-clamp'

// jsdom does no layout: give the clamped box the heights a browser reports.
// jsdom keeps both getters on Element; these shadow them on HTMLElement, and
// deleting the shadows puts jsdom's own back.
function layout(scroll: number, client: number) {
  Object.defineProperty(HTMLElement.prototype, 'scrollHeight', { configurable: true, get: () => scroll })
  Object.defineProperty(HTMLElement.prototype, 'clientHeight', { configurable: true, get: () => client })
  return () => {
    Reflect.deleteProperty(HTMLElement.prototype, 'scrollHeight')
    Reflect.deleteProperty(HTMLElement.prototype, 'clientHeight')
  }
}

afterEach(() => cleanup())

describe('Clipped timeline text', () => {
  it('offers to open text the clamp cuts and lifts the clamp in place', () => {
    const undo = layout(120, 42)
    try {
      const view = render(html`<${Clamped} as="p" className="ct-message">a long message<//>`)
      const more = view.getByRole('button', { name: '더 보기' })
      expect(more.getAttribute('aria-expanded')).toBe('false')
      fireEvent.click(more)
      expect(view.getByText('a long message').getAttribute('data-open')).toBe('true')
      expect(view.getByRole('button', { name: '접기' }).getAttribute('aria-expanded')).toBe('true')
    } finally { undo() }
  })

  it('puts jsdom heights back after a test', () => {
    layout(9, 3)()
    expect(Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'scrollHeight')).toBeUndefined()
    expect(document.createElement('div').scrollHeight).toBe(0)
  })

  it('measures again when the text changes in a box of the same height', () => {
    let height = 42
    Object.defineProperty(HTMLElement.prototype, 'scrollHeight', { configurable: true, get: () => height })
    Object.defineProperty(HTMLElement.prototype, 'clientHeight', { configurable: true, get: () => 42 })
    try {
      const view = render(html`<${Clamped} className="ct-cell-text">short<//>`)
      expect(view.queryByRole('button')).toBeNull()
      height = 120
      view.rerender(html`<${Clamped} className="ct-cell-text">a much longer value<//>`)
      expect(view.getByRole('button', { name: '더 보기' })).toBeTruthy()
    } finally {
      Reflect.deleteProperty(HTMLElement.prototype, 'scrollHeight')
      Reflect.deleteProperty(HTMLElement.prototype, 'clientHeight')
    }
  })

  it('shows no toggle for text that fits', () => {
    const undo = layout(42, 42)
    try {
      const view = render(html`<${Clamped} className="ct-cell-text">short<//>`)
      expect(view.queryByRole('button')).toBeNull()
    } finally { undo() }
  })
})
