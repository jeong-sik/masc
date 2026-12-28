// @vitest-environment happy-dom
//
// Behavior tests for DialogOverlay. Locks the user-observable contract
// independent of focus-trap implementation choice (inline vs.
// useFocusScope migration #11827). Each test exercises one
// observable: open render, ESC closes, click-outside closes, click-
// inside does NOT close, body scroll lock, focus restoration on
// unmount.
//
// These tests run on the current main DialogOverlay AND must still
// pass once #11827 lands (the migration is behavior-preserving by
// definition).
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { DialogOverlay } from './dialog'
import { ChatPreviewModal } from '../primitives/chat-preview-modal'

// Macrotask turns with the microtask queue drained between them, rather than a
// fixed window. A render scheduled from an effect scheduled from a render has
// landed by then, and none of it is a bet on how much CPU this worker got --
// which is what the fixed window was, and what lost one run in three under the
// full parallel suite (#35032).
//
// Three, because two is what these files need: measured over the seven files
// this shape appears in, one turn leaves two cases failing and two turns pass
// all 202. The third is the margin.
const flushUi = (): Promise<void> =>
  (async () => {
    for (let turn = 0; turn < 3; turn += 1) {
      await new Promise((resolve) => { setTimeout(resolve, 0) })
    }
  })()


describe('DialogOverlay behavior', () => {
  let container: HTMLElement
  let outsideButton: HTMLButtonElement

  beforeEach(() => {
    document.body.innerHTML = ''
    document.body.style.overflow = ''
    outsideButton = document.createElement('button')
    outsideButton.id = 'outside'
    outsideButton.textContent = 'outside'
    document.body.appendChild(outsideButton)

    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    document.body.innerHTML = ''
    document.body.style.overflow = ''
  })

  it('renders the panel with the supplied labelledBy / aria-modal wiring', () => {
    render(
      html`<${DialogOverlay}
        labelledBy="t1"
        onClose=${() => {}}
        panelClass="panel"
      >
        <h2 id="t1">Hello</h2>
      <//>`,
      { container },
    )
    const panel = container.querySelector('[role="dialog"]')!
    expect(panel.getAttribute('aria-modal')).toBe('true')
    expect(panel.getAttribute('aria-labelledby')).toBe('t1')
    expect(panel.classList.contains('panel')).toBe(true)
  })

  it.each([{ isComposing: true }, { keyCode: 229 }, { consumed: true }])('preserves the dialog when Escape belongs to the input (%o)', async (flags) => {
    const onClose = vi.fn()
    render(html`<${DialogOverlay} labelledBy="owned-escape" onClose=${onClose}>
      <input aria-label="Draft" />
    <//>`, { container })
    await flushUi()
    const input = container.querySelector('input')!
    const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true, ...flags })
    if ('consumed' in flags) event.preventDefault()
    input.dispatchEvent(event)
    expect(onClose).not.toHaveBeenCalled()
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('Escape key invokes onClose', async () => {
    const onClose = vi.fn()
    render(
      html`<${DialogOverlay}
        labelledBy="t2"
        onClose=${onClose}
      >
        <h2 id="t2">Title</h2>
      <//>`,
      { container },
    )
    await flushUi()
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }),
    )
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('closes on a press beside the panel, and not on a text selection that ends there', async () => {
    const onClose = vi.fn()
    render(
      html`<${DialogOverlay}
        labelledBy="t3"
        onClose=${onClose}
        overlayClass="overlay"
      >
        <h2 id="t3">Title</h2>
      <//>`,
      { container },
    )
    await flushUi()
    const overlay = container.querySelector('.overlay') as HTMLElement
    // The browser clicks the element that holds both ends of a selection.
    expect(fireEvent.pointerDown(container.querySelector('h2')!)).toBe(true)
    overlay.click()
    expect(onClose).not.toHaveBeenCalled()
    // The owner may refuse to close (for example during a save). Do not
    // blur a control on the earlier pointerdown, even if the click is lost.
    expect(fireEvent.pointerDown(overlay)).toBe(false)
    expect(onClose).not.toHaveBeenCalled()
    overlay.click()
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('click inside the panel does NOT invoke onClose', async () => {
    const onClose = vi.fn()
    render(
      html`<${DialogOverlay}
        labelledBy="t4"
        onClose=${onClose}
        overlayClass="overlay"
        panelClass="panel"
      >
        <h2 id="t4">Title</h2>
        <button id="inside">Inside</button>
      <//>`,
      { container },
    )
    await flushUi()
    const inside = container.querySelector('#inside') as HTMLButtonElement
    inside.click()
    expect(onClose).not.toHaveBeenCalled()
  })

  it('locks body overflow on mount and restores on unmount', async () => {
    document.body.style.overflow = 'auto' // arbitrary prior value
    render(
      html`<${DialogOverlay}
        labelledBy="t5"
        onClose=${() => {}}
      >
        <h2 id="t5">Title</h2>
      <//>`,
      { container },
    )
    await flushUi()
    expect(document.body.style.overflow).toBe('hidden')
    render(null, { container })
    expect(document.body.style.overflow).toBe('auto')
  })

  it('keeps body locked while a nested dialog is still open', async () => {
    document.body.style.overflow = 'auto'
    outsideButton.focus()
    const inner = document.createElement('div')
    document.body.appendChild(inner)
    render(
      html`<${DialogOverlay} labelledBy="outer" onClose=${() => {}}><h2 id="outer">Outer</h2><//>`,
      { container },
    )
    render(
      html`<${DialogOverlay} labelledBy="inner" onClose=${() => {}}><h2 id="inner">Inner</h2><//>`,
      { container: inner },
    )
    await flushUi()
    expect(document.body.style.overflow).toBe('hidden')

    // Outer closes first: page stays locked because the inner dialog lives.
    render(null, { container })
    expect(document.body.style.overflow).toBe('hidden')
    expect(inner.contains(document.activeElement)).toBe(true)

    render(null, { container: inner })
    expect(document.body.style.overflow).toBe('auto')
    expect(document.activeElement).toBe(outsideButton)
    inner.remove()
  })

  it('does not move a resized side panel above an independent picker', () => {
    const closePanel = vi.fn()
    const closePicker = vi.fn()
    const side = (modal: boolean) => html`
      <${DialogOverlay} modal=${modal} labelledBy="side" onClose=${closePanel}>
        <h2 id="side">Study</h2><textarea aria-label="Draft" />
      <//>
    `
    outsideButton.focus()
    const view = render(side(false), { container })
    const draft = view.getByLabelText('Draft')
    outsideButton.focus()
    const picker = render(html`
      <${DialogOverlay} labelledBy="look" onClose=${closePicker}>
        <h2 id="look">Picture</h2><button>Ink</button>
      <//>
    `)
    const ink = picker.getByRole('button', { name: 'Ink' })
    ink.focus()
    view.rerender(side(true))
    expect(document.activeElement).toBe(ink)
    fireEvent.keyDown(ink, { key: 'Escape' })
    expect(closePicker).toHaveBeenCalledTimes(1)
    expect(closePanel).not.toHaveBeenCalled()
    picker.unmount()
    expect(view.getByRole('dialog').contains(document.activeElement)).toBe(true)
    expect(document.body.style.overflow).toBe('hidden')
    draft.focus()
    view.rerender(side(false))
    expect(document.body.style.overflow).toBe('')
    expect(document.activeElement).toBe(draft)
    fireEvent.keyDown(draft, { key: 'Escape' })
    expect(closePanel).toHaveBeenCalledTimes(1)
    view.rerender(null)
    expect(document.activeElement).toBe(outsideButton)
  })

  it('dismisses only the newest dialog even when its parent receives new props', async () => {
    const oldClose = vi.fn()
    const newClose = vi.fn()
    const innerClose = vi.fn()
    const outer = (close: () => void) => html`
      <${DialogOverlay} labelledBy="outer" onClose=${close}>
        <h2 id="outer">Outer</h2><button id="child-trigger">Preview</button>
      <//>
    `
    const view = render(outer(oldClose), { container })
    const trigger = container.querySelector<HTMLElement>('#child-trigger')!
    trigger.focus()
    const inner = render(html`
      <${DialogOverlay} labelledBy="inner" onClose=${innerClose}>
        <h2 id="inner">Inner</h2><button id="inner-action">Copy</button>
      <//>
    `)
    const escape = (target: EventTarget, repeat = false) => target.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true, repeat }),
    )
    const action = inner.container.querySelector<HTMLElement>('#inner-action')!
    action.focus()
    escape(action)
    expect(innerClose).toHaveBeenCalledTimes(1)
    expect(oldClose).not.toHaveBeenCalled()
    view.rerender(outer(newClose))
    escape(document)
    expect(innerClose).toHaveBeenCalledTimes(2)
    expect(newClose).not.toHaveBeenCalled()
    inner.unmount()
    expect(document.activeElement).toBe(trigger)
    escape(trigger, true)
    expect(newClose).not.toHaveBeenCalled()
    escape(trigger)
    expect(newClose).toHaveBeenCalledTimes(1)
  })

  it('gives a portal mounted with its parent first focus and the first Escape', () => {
    const outer = vi.fn()
    const inner = vi.fn()
    const primary = { current: null as HTMLButtonElement | null }
    const dialogs = (preview: boolean) => html`
      <${DialogOverlay} labelledBy="outer" onClose=${outer} initialFocusRef=${primary}>
        <h2 id="outer">Outer</h2>
        <button ref=${primary}>Preview</button>
        ${preview && html`<${ChatPreviewModal} title="Diagram" onClose=${inner}>Image<//>`}
      <//>
    `
    document.body.style.overflow = 'auto'
    outsideButton.focus()
    const view = render(dialogs(true), { container, baseElement: document.body })
    const escape = () => document.activeElement!.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }),
    )
    expect(document.activeElement).toBe(view.getByRole('button', { name: '닫기' }))
    escape()
    expect(inner).toHaveBeenCalledTimes(1)
    expect(outer).not.toHaveBeenCalled()
    view.rerender(dialogs(false))
    expect(document.body.style.overflow).toBe('hidden')
    expect(document.activeElement).toBe(primary.current)
    escape()
    expect(outer).toHaveBeenCalledTimes(1)
    view.rerender(null)
    expect(document.activeElement).toBe(outsideButton)
    expect(document.body.style.overflow).toBe('auto')
  })

  it('allows a control in a chat preview to handle Escape before the dialog', () => {
    const close = vi.fn()
    outsideButton.focus()
    const view = render(html`
      <${ChatPreviewModal} title="Diagram" onClose=${close}>
        <input aria-label="Find" onKeyDown=${(event: KeyboardEvent) => event.preventDefault()} />
      <//>
    `, { container, baseElement: document.body })
    const input = view.getByRole('textbox')
    input.focus()
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    expect(close).not.toHaveBeenCalled()
    const button = view.getByRole('button', { name: '닫기' })
    button.focus()
    button.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    expect(close).toHaveBeenCalledTimes(1)
    view.rerender(null)
    expect(document.activeElement).toBe(outsideButton)
  })

  it('initialFocusRef target is focused on mount', async () => {
    const focusRef = { current: null as HTMLElement | null }
    function Probe(): unknown {
      return html`<${DialogOverlay}
        labelledBy="t6"
        onClose=${() => {}}
        initialFocusRef=${focusRef}
      >
        <h2 id="t6">Title</h2>
        <button
          ref=${(el: HTMLButtonElement | null) => {
            focusRef.current = el
          }}
          id="primary"
        >Primary</button>
        <button id="secondary">Secondary</button>
      <//>`
    }
    render(html`<${Probe} />`, { container })
    await flushUi()
    expect(document.activeElement?.id).toBe('primary')
  })

  it('focus does not stay on the outside button after mount (focus moves into panel)', async () => {
    outsideButton.focus()
    expect(document.activeElement?.id).toBe('outside')
    render(
      html`<${DialogOverlay}
        labelledBy="t7"
        onClose=${() => {}}
      >
        <h2 id="t7">Title</h2>
        <button id="inside">Inside</button>
      <//>`,
      { container },
    )
    await flushUi()
    expect(document.activeElement?.id).not.toBe('outside')
  })
})
