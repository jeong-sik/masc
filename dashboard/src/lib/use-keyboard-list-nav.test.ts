// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from './html'
import { isNonEditableKeyCode } from './keyboard'
import { useKeyboardListNav } from './use-keyboard-list-nav'

interface DemoItem {
  readonly id: string
  readonly label: string
}

const ITEMS: readonly DemoItem[] = [
  { id: 'a', label: 'Alpha' },
  { id: 'b', label: 'Beta' },
  { id: 'c', label: 'Gamma' },
]

function DemoList({
  wrap = false,
  onActivate = vi.fn(),
  onDismiss,
}: {
  readonly wrap?: boolean
  readonly onActivate?: (item: DemoItem, index: number) => void
  readonly onDismiss?: () => void
}) {
  const nav = useKeyboardListNav({ items: ITEMS, wrap, onActivate, onDismiss })
  return html`
    <div>
      <input data-testid="search-input" type="search" onKeyDown=${nav.onKeyDown} />
      <ul
        ref=${nav.containerRef}
        role="listbox"
        aria-activedescendant=${nav.activeDescendantId}
        tabIndex=${0}
        data-testid="demo-list"
        onKeyDown=${nav.onKeyDown}
      >
        ${ITEMS.map((item, idx) => html`
          <li key=${item.id} role="option" data-testid=${`item-${item.id}`} ...${nav.getItemProps(idx)}>
            <span>${item.label}</span>
            <button type="button" data-testid=${`btn-${item.id}`}>Open</button>
          </li>
        `)}
      </ul>
      <div data-testid="active-index">${nav.activeIndex}</div>
    </div>
  `
}

describe('isNonEditableKeyCode', () => {
  it('matches physical event.code on non-editable targets even when Korean IME emits Hangul key', () => {
    const div = document.createElement('div')
    document.body.appendChild(div)
    const input = document.createElement('input')
    document.body.appendChild(input)

    const hangulJ = new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true })
    Object.defineProperty(hangulJ, 'target', { value: div })
    expect(isNonEditableKeyCode(hangulJ, 'KeyJ')).toBe(true)

    const composing = new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', isComposing: true })
    Object.defineProperty(composing, 'target', { value: div })
    expect(isNonEditableKeyCode(composing, 'KeyJ')).toBe(false)

    const legacy229 = new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', keyCode: 229 })
    Object.defineProperty(legacy229, 'target', { value: div })
    expect(isNonEditableKeyCode(legacy229, 'KeyJ')).toBe(false)

    const insideInput = new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ' })
    Object.defineProperty(insideInput, 'target', { value: input })
    expect(isNonEditableKeyCode(insideInput, 'KeyJ')).toBe(false)

    const withShift = new KeyboardEvent('keydown', { key: 'J', code: 'KeyJ', shiftKey: true })
    Object.defineProperty(withShift, 'target', { value: div })
    expect(isNonEditableKeyCode(withShift, 'KeyJ')).toBe(false)

    div.remove()
    input.remove()
  })
})

describe('useKeyboardListNav', () => {
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
  })

  it('supports j/k (physical Hangul KeyJ/KeyK), arrows, Home/End, Enter activate, Escape clear, and scrollIntoView', () => {
    const scrollMock = vi.fn()
    Element.prototype.scrollIntoView = scrollMock
    const onActivate = vi.fn()
    const view = render(html`<${DemoList} onActivate=${onActivate} />`)
    const list = view.getByTestId('demo-list')

    // Korean 2-beolsik 'ㅓ' with code KeyJ selects item 0.
    fireEvent.keyDown(list, { key: 'ㅓ', code: 'KeyJ' })
    expect(view.getByTestId('active-index').textContent).toBe('0')
    expect(view.getByTestId('item-a').getAttribute('aria-selected')).toBe('true')
    expect(view.getByTestId('item-a').getAttribute('data-kbd-active')).toBe('true')
    expect(list.getAttribute('aria-activedescendant')).toBe(view.getByTestId('item-a').id)
    expect(scrollMock).toHaveBeenCalledWith({ block: 'nearest' })

    fireEvent.keyDown(list, { key: 'ArrowDown' })
    expect(view.getByTestId('active-index').textContent).toBe('1')

    // End / Home jumps
    fireEvent.keyDown(list, { key: 'End' })
    expect(view.getByTestId('active-index').textContent).toBe('2')

    // Korean 2-beolsik 'ㅏ' with code KeyK moves back.
    fireEvent.keyDown(list, { key: 'ㅏ', code: 'KeyK' })
    expect(view.getByTestId('active-index').textContent).toBe('1')

    // Enter activates current item.
    fireEvent.keyDown(list, { key: 'Enter' })
    expect(onActivate).toHaveBeenCalledWith(ITEMS[1], 1)

    // Enter on a nested native button must NOT be stolen by the list hook.
    onActivate.mockClear()
    fireEvent.keyDown(view.getByTestId('btn-b'), { key: 'Enter' })
    expect(onActivate).not.toHaveBeenCalled()

    // Home returns to 0; ArrowUp clamps at 0 when wrap=false.
    fireEvent.keyDown(list, { key: 'Home' })
    fireEvent.keyDown(list, { key: 'ArrowUp' })
    expect(view.getByTestId('active-index').textContent).toBe('0')

    // Escape clears selection when no onDismiss handler is passed.
    fireEvent.keyDown(list, { key: 'Escape' })
    expect(view.getByTestId('active-index').textContent).toBe('-1')
  })

  it('ignores keystrokes inside editable targets and while IME composing, and supports wrap + onDismiss', async () => {
    const onDismiss = vi.fn()
    const view = render(html`<${DemoList} wrap=${true} onDismiss=${onDismiss} />`)
    const search = view.getByTestId('search-input')
    const list = view.getByTestId('demo-list')

    fireEvent.keyDown(search, { key: 'j', code: 'KeyJ' })
    expect(view.getByTestId('active-index').textContent).toBe('-1')

    fireEvent.keyDown(list, { key: 'j', code: 'KeyJ', isComposing: true })
    expect(view.getByTestId('active-index').textContent).toBe('-1')

    await act(async () => {
      fireEvent.keyDown(list, { key: 'ArrowUp' })
    })
    expect(view.getByTestId('active-index').textContent).toBe('2')

    fireEvent.keyDown(list, { key: 'ArrowDown' })
    expect(view.getByTestId('active-index').textContent).toBe('0')

    fireEvent.keyDown(list, { key: 'Escape' })
    expect(onDismiss).toHaveBeenCalledTimes(1)
  })

  it('omits aria-selected in roleMode="list" and supports allowArrowsInEditable without hijacking j/k', () => {
    function PlainList() {
      const nav = useKeyboardListNav({ items: ITEMS, roleMode: 'list', allowArrowsInEditable: true })
      return html`
        <div>
          <input data-testid="plain-search" type="search" onKeyDown=${nav.onKeyDown} />
          <ul ref=${nav.containerRef} onKeyDown=${nav.onKeyDown}>
            ${ITEMS.map((item, idx) => html`
              <li key=${item.id} data-testid=${`plain-${item.id}`} ...${nav.getItemProps(idx)}>${item.label}</li>
            `)}
          </ul>
        </div>
      `
    }
    const view = render(html`<${PlainList} />`)
    const search = view.getByTestId('plain-search')
    expect(view.getByTestId('plain-a').hasAttribute('aria-selected')).toBe(false)
    fireEvent.keyDown(search, { key: 'j', code: 'KeyJ' })
    expect(view.getByTestId('plain-a').hasAttribute('data-kbd-active')).toBe(false)
    fireEvent.keyDown(search, { key: 'ArrowDown' })
    expect(view.getByTestId('plain-a').getAttribute('data-kbd-active')).toBe('true')
    expect(view.getByTestId('plain-a').hasAttribute('aria-selected')).toBe(false)
  })
})
