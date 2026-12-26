import { html } from './html'
import { act, render } from '@testing-library/react'
import { useRef } from 'react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { focusShortcutSearchInput, matchesSearchQuery, useShortcutSearchInput, useShortcutSearchTarget } from './shortcut-search'

it('filters by the supplied fields and treats an empty search as unfiltered', () => {
  expect(matchesSearchQuery('  Press ', ['ada', undefined, 'night-press'])).toBe(true)
  expect(matchesSearchQuery('   ', [null])).toBe(true)
  expect(matchesSearchQuery('null', [null, undefined])).toBe(false)
  expect(matchesSearchQuery('adapress', ['ada', 'press'])).toBe(false)
})

function SearchFixture(props: {
  readonly children?: unknown
  readonly enabled?: boolean
  readonly ignoreTargetSelector?: string
}) {
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(
    rootRef,
    props.enabled ?? true,
    props.ignoreTargetSelector ? { ignoreTargetSelector: props.ignoreTargetSelector } : undefined,
  )
  return html`<div ref=${rootRef} data-testid="shortcut-root">${props.children}</div>`
}

function InputFixture(props: {
  readonly enabled?: boolean
  readonly disabled?: boolean
  readonly ignoreTargetSelector?: string
  readonly allowShift?: boolean
  readonly dialogSelector?: string
}) {
  const inputRef = useRef<HTMLInputElement>(null)
  const options = props.ignoreTargetSelector !== undefined || props.allowShift !== undefined || props.dialogSelector !== undefined
    ? {
        ignoreTargetSelector: props.ignoreTargetSelector,
        allowShift: props.allowShift,
        dialogSelector: props.dialogSelector,
      }
    : undefined
  useShortcutSearchInput(inputRef, props.enabled ?? true, options)
  return html`
    <div>
      <div role="menu"><button type="button" data-testid="menu-item">Item</button></div>
      <input ref=${inputRef} type="search" disabled=${props.disabled} data-testid="direct-input" defaultValue="abc" />
    </div>
  `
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

  it('respects enabled transitions and ignoreTargetSelector on useShortcutSearchTarget and useShortcutSearchInput', () => {
    act(() => {
      render(html`<${SearchFixture} enabled=${false}><input type="search" data-shortcut-search="true" data-testid="gated" /><//>`, { container })
    })
    const gated = container.querySelector<HTMLInputElement>('[data-testid="gated"]')!
    const whileDisabled = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => { window.dispatchEvent(whileDisabled) })
    expect(whileDisabled.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(gated)

    act(() => {
      render(html`<${SearchFixture} enabled=${true}><input type="search" data-shortcut-search="true" data-testid="gated" /><//>`, { container })
    })
    const afterEnable = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => { window.dispatchEvent(afterEnable) })
    expect(afterEnable.defaultPrevented).toBe(true)
    expect(document.activeElement).toBe(gated)

    act(() => {
      render(html`<${InputFixture} enabled=${true} ignoreTargetSelector="[role='menu']" />`, { container })
    })
    const menuItem = container.querySelector<HTMLButtonElement>('[data-testid="menu-item"]')!
    const directInput = container.querySelector<HTMLInputElement>('[data-testid="direct-input"]')!
    menuItem.focus()
    const inMenu = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => { menuItem.dispatchEvent(inMenu) })
    expect(inMenu.defaultPrevented).toBe(false)
    expect(document.activeElement).toBe(menuItem)

    menuItem.blur()
    const direct = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => { window.dispatchEvent(direct) })
    expect(direct.defaultPrevented).toBe(true)
    expect(document.activeElement).toBe(directInput)

    // Disabled input ref does not consume "/"
    act(() => {
      render(html`<${InputFixture} enabled=${true} disabled=${true} />`, { container })
    })
    const onDisabledInput = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    act(() => { window.dispatchEvent(onDisabledInput) })
    expect(onDisabledInput.defaultPrevented).toBe(false)
  })

  it('supports allowShift and custom dialogSelector options without altering default guards', () => {
    // Default ignores Shift+/ and blocks on plain [role="dialog"]
    act(() => {
      render(html`<${InputFixture} enabled=${true} />`, { container })
    })
    const directInput = container.querySelector<HTMLInputElement>('[data-testid="direct-input"]')!
    const shiftDefault = new KeyboardEvent('keydown', { key: '/', shiftKey: true, bubbles: true, cancelable: true })
    act(() => { window.dispatchEvent(shiftDefault) })
    expect(shiftDefault.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(directInput)

    // With allowShift: true and modal-only dialogSelector, Shift+/ focuses even when non-modal role="dialog" exists
    const plainDialog = document.createElement('div')
    plainDialog.setAttribute('role', 'dialog')
    document.body.appendChild(plainDialog)
    try {
      act(() => {
        render(html`<${InputFixture} enabled=${true} allowShift=${true} dialogSelector="[aria-modal='true'], dialog[open]" />`, { container })
      })
      const shiftAllowed = new KeyboardEvent('keydown', { key: '/', shiftKey: true, bubbles: true, cancelable: true })
      act(() => { window.dispatchEvent(shiftAllowed) })
      expect(shiftAllowed.defaultPrevented).toBe(true)
      expect(document.activeElement).toBe(directInput)
    } finally {
      plainDialog.remove()
    }
  })
})
