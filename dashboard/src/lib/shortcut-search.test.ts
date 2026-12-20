import { html } from './html'
import { act, render } from '@testing-library/react'
import { useRef } from 'react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { focusShortcutSearchInput, useShortcutSearchTarget } from './shortcut-search'

function SearchFixture(props: { readonly children?: unknown }) {
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
  return html`<div ref=${rootRef} data-testid="shortcut-root">${props.children}</div>`
}

describe('lib/shortcut-search', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  it('focuses and selects the first enabled visible search target on unmodified "/"', () => {
    act(() => {
      render(html`
        <${SearchFixture}>
          <input type="search" data-shortcut-search="true" disabled defaultValue="disabled" />
          <input type="search" data-shortcut-search="true" aria-disabled="true" defaultValue="aria-disabled" />
          <input type="search" data-shortcut-search="true" hidden defaultValue="hidden" />
          <input type="search" data-shortcut-search="true" aria-hidden="true" defaultValue="aria-hidden" />
          <div hidden><input type="search" data-shortcut-search="true" defaultValue="ancestor-hidden" /></div>
          <div style=${{ display: 'none' }}><input type="search" data-shortcut-search="true" defaultValue="style-none" /></div>
          <input type="search" data-shortcut-search="true" data-testid="target" defaultValue="hello" />
          <input type="search" data-shortcut-search="true" data-testid="second" defaultValue="later" />
        <//>
      `, { container })
    })

    const target = container.querySelector<HTMLInputElement>('[data-testid="target"]')!
    const event = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => {
      window.dispatchEvent(event)
    })

    expect(event.defaultPrevented).toBe(true)
    expect(document.activeElement).toBe(target)
    expect(target.selectionStart).toBe(0)
    expect(target.selectionEnd).toBe('hello'.length)
  })

  it('ignores "/" inside editable inputs, IME composition, modifiers, already-prevented events, and dialogs', () => {
    act(() => {
      render(html`
        <${SearchFixture}>
          <input type="text" data-testid="other-input" />
          <input type="search" data-shortcut-search="true" data-testid="target" defaultValue="find" />
        <//>
      `, { container })
    })

    const otherInput = container.querySelector<HTMLInputElement>('[data-testid="other-input"]')!
    const target = container.querySelector<HTMLInputElement>('[data-testid="target"]')!
    otherInput.focus()

    // Focused inside editable input
    const fromInput = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => {
      otherInput.dispatchEvent(fromInput)
    })
    expect(fromInput.defaultPrevented).toBe(false)
    expect(document.activeElement).toBe(otherInput)

    otherInput.blur()
    expect(document.activeElement).not.toBe(target)

    // IME composing (modern flag)
    const composing = new KeyboardEvent('keydown', { key: '/', isComposing: true, bubbles: true, cancelable: true })
    act(() => {
      window.dispatchEvent(composing)
    })
    expect(composing.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(target)

    // IME composing (legacy keyCode 229)
    const legacyIme = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    Object.defineProperty(legacyIme, 'keyCode', { get: () => 229 })
    act(() => {
      window.dispatchEvent(legacyIme)
    })
    expect(legacyIme.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(target)

    // Modified keydown
    const modified = new KeyboardEvent('keydown', { key: '/', ctrlKey: true, bubbles: true, cancelable: true })
    act(() => {
      window.dispatchEvent(modified)
    })
    expect(modified.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(target)

    // Already prevented (composes idempotently with another global handler)
    const prevented = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    prevented.preventDefault()
    act(() => {
      window.dispatchEvent(prevented)
    })
    expect(document.activeElement).not.toBe(target)

    // Open dialog blocks shortcut
    for (const attrs of [{ role: 'dialog' }, { 'aria-modal': 'true' }] as const) {
      const dialog = document.createElement('div')
      for (const [k, v] of Object.entries(attrs)) dialog.setAttribute(k, v)
      document.body.appendChild(dialog)
      const inDialog = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
      act(() => {
        window.dispatchEvent(inDialog)
      })
      expect(inDialog.defaultPrevented).toBe(false)
      expect(document.activeElement).not.toBe(target)
      dialog.remove()
    }
  })

  it('handles null/default roots and leaves "/" unprevented when no valid target exists', () => {
    expect(focusShortcutSearchInput(null)).toBe(false)

    act(() => {
      render(html`
        <${SearchFixture}>
          <input type="search" data-shortcut-search="true" disabled />
        <//>
      `, { container })
    })

    const event = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => {
      window.dispatchEvent(event)
    })
    expect(event.defaultPrevented).toBe(false)

    const outside = document.createElement('input')
    outside.type = 'search'
    outside.setAttribute('data-shortcut-search', 'true')
    container.appendChild(outside)
    expect(focusShortcutSearchInput()).toBe(true)
    expect(document.activeElement).toBe(outside)
  })
})
