// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { render, act, fireEvent } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PopoverMenu, QuickPeekDrawer } from './index'
import type { KeyboardEvent as ReactKeyboardEvent } from 'react'

describe('PopoverMenu primitive', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
  })

  it('opens on click, navigates items with ArrowDown/ArrowUp/Home/End, selects an item, and restores focus on Escape', async () => {
    const onSelectA = vi.fn()
    const onSelectB = vi.fn()
    const onSelectC = vi.fn()

    await act(async () => {
      render(
        html`
          <div>
            <${PopoverMenu}
              triggerLabel="Actions"
              triggerTestId="pm-trigger"
              popoverTestId="pm-menu"
              align="right"
              ariaLabel="작업 메뉴"
              items=${[
                { id: 'a', label: 'Alpha', testId: 'pm-a', onSelect: onSelectA },
                { id: 'disabled', label: 'Disabled', disabled: true, testId: 'pm-disabled', onSelect: vi.fn() },
                { id: 'b', label: 'Beta', separatorBefore: true, testId: 'pm-b', onSelect: onSelectB },
                { id: 'c', label: 'Gamma', danger: true, testId: 'pm-c', onSelect: onSelectC },
              ]}
            />
            <button type="button" data-testid="outside-btn">Outside</button>
          </div>
        `,
        { container },
      )
    })

    const trigger = container.querySelector('[data-testid="pm-trigger"]') as HTMLButtonElement
    expect(trigger.getAttribute('aria-expanded')).toBe('false')
    expect(container.querySelector('[data-testid="pm-menu"]')).toBeNull()

    // ArrowDown on closed trigger opens menu and focuses first enabled item
    trigger.focus()
    await act(async () => {
      fireEvent.keyDown(trigger, { key: 'ArrowDown' })
      await Promise.resolve()
    })

    const menu = container.querySelector('[data-testid="pm-menu"]') as HTMLElement
    expect(menu).not.toBeNull()
    expect(menu.getAttribute('data-align')).toBe('right')
    expect(menu.querySelector('[role="separator"]')).not.toBeNull()
    expect(trigger.getAttribute('aria-expanded')).toBe('true')

    const itemA = container.querySelector('[data-testid="pm-a"]') as HTMLButtonElement
    const itemB = container.querySelector('[data-testid="pm-b"]') as HTMLButtonElement
    const itemC = container.querySelector('[data-testid="pm-c"]') as HTMLButtonElement
    expect(document.activeElement).toBe(itemA)

    // ArrowDown skips disabled item and lands on Beta
    await act(async () => {
      fireEvent.keyDown(menu, { key: 'ArrowDown' })
    })
    expect(document.activeElement).toBe(itemB)

    // End jumps to Gamma, Home jumps back to Alpha, ArrowUp wraps to Gamma
    await act(async () => {
      fireEvent.keyDown(menu, { key: 'End' })
    })
    expect(document.activeElement).toBe(itemC)

    await act(async () => {
      fireEvent.keyDown(menu, { key: 'Home' })
    })
    expect(document.activeElement).toBe(itemA)

    await act(async () => {
      fireEvent.keyDown(menu, { key: 'ArrowUp' })
    })
    expect(document.activeElement).toBe(itemC)

    // Escape closes menu and restores focus to trigger
    await act(async () => {
      fireEvent.keyDown(menu, { key: 'Escape' })
    })
    expect(container.querySelector('[data-testid="pm-menu"]')).toBeNull()
    expect(document.activeElement).toBe(trigger)

    // Click trigger -> select item B -> closes menu & invokes onSelectB
    await act(async () => {
      fireEvent.click(trigger)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pm-b"]') as HTMLButtonElement)
    })
    expect(onSelectB).toHaveBeenCalledTimes(1)
    expect(container.querySelector('[data-testid="pm-menu"]')).toBeNull()

    // Outside mousedown dismisses popover
    await act(async () => {
      fireEvent.click(trigger)
    })
    expect(container.querySelector('[data-testid="pm-menu"]')).not.toBeNull()
    const outsideBtn = container.querySelector('[data-testid="outside-btn"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.mouseDown(outsideBtn)
    })
    expect(container.querySelector('[data-testid="pm-menu"]')).toBeNull()
  })

  it('places native button activation on the first enabled action and respects modified keys', () => {
    const view = render(html`
      <${PopoverMenu} triggerLabel="Open" ariaLabel="Open" items=${[
        { id: 'unavailable', label: 'Unavailable', disabled: true, onSelect: vi.fn() },
        { id: 'open', label: 'Open file', onSelect: vi.fn() },
        { id: 'close', label: 'Close file', onSelect: vi.fn() },
      ]} />
    `, { container })
    const trigger = view.getByRole('button')
    trigger.focus()
    fireEvent.keyDown(trigger, { key: 'ArrowDown', altKey: true })
    expect(view.queryByRole('menu')).toBeNull()
    fireEvent.click(trigger, { detail: 0 })
    const action = view.getByRole('menuitem', { name: 'Open file' })
    expect(document.activeElement).toBe(action)
    expect(fireEvent.keyDown(action, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(action, { key: 'Enter' })).toBe(true)
    expect(fireEvent.keyDown(action, { key: 'End', ctrlKey: true })).toBe(true)
    expect(document.activeElement).toBe(action)
    fireEvent.keyDown(action, { key: 'Escape', keyCode: 229 })
    expect(view.queryByRole('menu')).not.toBeNull()
    fireEvent.keyDown(action, { key: 'Escape' })
    expect(document.activeElement).toBe(trigger)
    expect(fireEvent.keyDown(trigger, { key: 'Enter', repeat: true })).toBe(false)
    fireEvent.keyDown(trigger, { key: 'ArrowUp' })
    expect(document.activeElement).toBe(view.getByRole('menuitem', { name: 'Close file' }))
  })

  it('supports controlled open state and custom children render function', async () => {
    const onOpenChange = vi.fn()
    const renderControlled = (open: boolean) => html`
      <${PopoverMenu}
        open=${open}
        onOpenChange=${onOpenChange}
        triggerLabel="Filter"
        triggerTestId="ctrl-trigger"
        popoverTestId="ctrl-menu"
        ariaLabel="필터 메뉴"
      >
        ${({ close }: { readonly close: () => void }) => html`
          <button type="button" role="menuitem" className="pm-item" data-testid="custom-close" onClick=${close}>
            Done
          </button>
        `}
      <//>
    `

    await act(async () => {
      render(renderControlled(false), { container })
    })
    expect(container.querySelector('[data-testid="ctrl-menu"]')).toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="ctrl-trigger"]') as HTMLButtonElement)
    })
    expect(onOpenChange).toHaveBeenCalledWith(true)

    await act(async () => {
      render(renderControlled(true), { container })
    })
    expect(container.querySelector('[data-testid="ctrl-menu"]')).not.toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="custom-close"]') as HTMLButtonElement)
    })
    expect(onOpenChange).toHaveBeenLastCalledWith(false)
  })

  it('renders menuitemradio with aria-checked for selectable items and keeps plain action items as menuitem', async () => {
    await act(async () => {
      render(
        html`
          <${PopoverMenu}
            defaultOpen=${true}
            triggerLabel="Window"
            triggerTestId="radio-trigger"
            popoverTestId="radio-menu"
            ariaLabel="시간 창 메뉴"
            items=${[
              { id: '24h', label: '24h', active: true, testId: 'opt-24h', onSelect: vi.fn() },
              { id: '7d', label: '7d', active: false, testId: 'opt-7d', onSelect: vi.fn() },
              { id: 'reset', label: 'Reset', separatorBefore: true, testId: 'opt-reset', onSelect: vi.fn() },
            ]}
          />
        `,
        { container },
      )
    })

    const opt24h = container.querySelector('[data-testid="opt-24h"]') as HTMLButtonElement
    const opt7d = container.querySelector('[data-testid="opt-7d"]') as HTMLButtonElement
    const optReset = container.querySelector('[data-testid="opt-reset"]') as HTMLButtonElement

    expect(opt24h.getAttribute('role')).toBe('menuitemradio')
    expect(opt24h.getAttribute('aria-checked')).toBe('true')
    expect(opt24h.getAttribute('aria-current')).toBeNull()
    expect(opt24h.getAttribute('data-active')).toBe('true')

    expect(opt7d.getAttribute('role')).toBe('menuitemradio')
    expect(opt7d.getAttribute('aria-checked')).toBe('false')
    expect(opt7d.getAttribute('aria-current')).toBeNull()
    expect(opt7d.getAttribute('data-active')).toBeNull()

    expect(optReset.getAttribute('role')).toBe('menuitem')
    expect(optReset.getAttribute('aria-checked')).toBeNull()
    expect(optReset.getAttribute('aria-current')).toBeNull()

    // Keyboard navigation still traverses menuitemradio + menuitem entries
    const menu = container.querySelector('[data-testid="radio-menu"]') as HTMLElement
    opt24h.focus()
    await act(async () => {
      fireEvent.keyDown(menu, { key: 'ArrowDown' })
    })
    expect(document.activeElement).toBe(opt7d)
    await act(async () => {
      fireEvent.keyDown(menu, { key: 'ArrowDown' })
    })
    expect(document.activeElement).toBe(optReset)
  })

  it('stops Escape propagation before existing document listeners and underlying QuickPeekDrawer', async () => {
    const existingDocEscape = vi.fn()
    const laterCaptureEscape = vi.fn()
    const onDrawerClose = vi.fn()

    document.addEventListener('keydown', existingDocEscape)
    try {
      await act(async () => {
        render(
          html`
            <div>
              <${QuickPeekDrawer} open=${true} title="Inspector" onClose=${onDrawerClose}>
                <${PopoverMenu}
                  triggerLabel="Options"
                  triggerTestId="esc-trigger"
                  popoverTestId="esc-menu"
                  ariaLabel="옵션 메뉴"
                  items=${[
                    { id: 'one', label: 'One', active: true, testId: 'esc-one', onSelect: vi.fn() },
                  ]}
                />
              <//>
            </div>
          `,
          { container },
        )
      })

      const trigger = container.querySelector('[data-testid="esc-trigger"]') as HTMLButtonElement
      await act(async () => {
        fireEvent.click(trigger)
      })
      expect(container.querySelector('[data-testid="esc-menu"]')).not.toBeNull()

      document.addEventListener('keydown', laterCaptureEscape, true)
      // Escape dispatched on trigger/body goes through PopoverMenu's document listener
      await act(async () => {
        fireEvent.keyDown(trigger, { key: 'Escape' })
      })

      expect(container.querySelector('[data-testid="esc-menu"]')).toBeNull()
      expect(document.activeElement).toBe(trigger)
      expect(existingDocEscape).not.toHaveBeenCalled()
      expect(laterCaptureEscape).not.toHaveBeenCalled()
      expect(onDrawerClose).not.toHaveBeenCalled()

      // Once PopoverMenu is closed, a subsequent Escape reaches existing listeners and closes the drawer
      await act(async () => {
        fireEvent.keyDown(document.body, { key: 'Escape' })
      })
      expect(existingDocEscape).toHaveBeenCalledTimes(1)
      expect(onDrawerClose).toHaveBeenCalledTimes(1)
    } finally {
      document.removeEventListener('keydown', existingDocEscape)
      document.removeEventListener('keydown', laterCaptureEscape, true)
    }
  })

  it('keeps Tab from a final menu item inside an overlay drawer', () => {
    const view = render(html`
      <${QuickPeekDrawer} mode="overlay" open=${true} title="Inspector" onClose=${vi.fn()}>
        <${PopoverMenu} triggerLabel="Actions" ariaLabel="Actions" items=${[
          { id: 'one', label: 'Open file', onSelect: vi.fn() },
          { id: 'two', label: 'Save file', onSelect: vi.fn() },
        ]} />
      <//>
      <button>Outside</button>
    `, { container })
    fireEvent.click(view.getByRole('button', { name: 'Actions' }))
    fireEvent.keyDown(view.getByRole('menu'), { key: 'End' })
    const last = view.getByRole('menuitem', { name: 'Save file' })
    expect(document.activeElement).toBe(last)
    expect(fireEvent.keyDown(last, { key: 'Tab' })).toBe(false)
    expect(view.queryByRole('menu')).toBeNull()
    expect(view.getByRole('dialog').contains(document.activeElement)).toBe(true)
  })

  it('gives the focus back without scrolling the page to it, closed or chosen from', () => {
    const view = render(html`
      <${PopoverMenu} triggerLabel="Actions" ariaLabel="Actions" items=${[{ id: 'a', label: 'Alpha', onSelect: vi.fn() }]} />
    `, { container })
    const trigger = view.getByRole('button', { name: 'Actions' })
    const focus = vi.spyOn(trigger, 'focus')
    fireEvent.click(trigger)
    fireEvent.keyDown(view.getByRole('menuitem'), { key: 'Escape' })
    fireEvent.click(trigger)
    fireEvent.click(view.getByRole('menuitem'))
    expect(document.activeElement).toBe(trigger)
    expect(focus.mock.calls).toEqual([[{ preventScroll: true }], [{ preventScroll: true }]])
  })

  it('dismisses only the innermost menu on Escape', () => {
    const view = render(html`
      <${PopoverMenu} role="dialog" triggerLabel="Filters" ariaLabel="Filters">
        <${PopoverMenu} triggerLabel="Sort" ariaLabel="Sort"
          items=${[{ id: 'date', label: 'Date', onSelect: vi.fn() }]} />
      <//>
    `, { container })
    const outer = view.getByRole('button', { name: 'Filters' })
    fireEvent.click(outer)
    const trigger = view.getByRole('button', { name: 'Sort' })
    fireEvent.click(trigger)
    fireEvent.keyDown(view.getByRole('menuitem'), { key: 'Escape' })
    expect(view.queryByRole('menu')).toBeNull()
    expect(document.activeElement).toBe(trigger)
    fireEvent.keyDown(trigger, { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(outer)
  })

  it('QuickPeekDrawer styles subtitle with .qpeek-sub', async () => {
    await act(async () => {
      render(
        html`
          <${QuickPeekDrawer} open=${true} title="Inspector" subtitle="Read-Only Snapshot" onClose=${() => {}}>
            <p>Body</p>
          <//>
        `,
        { container },
      )
    })
    const sub = container.querySelector('.qpeek-sub')
    expect(sub).not.toBeNull()
    expect(sub?.textContent).toBe('Read-Only Snapshot')
  })

  it('ignores document Escape while an external aria-modal dialog is open above the popover', async () => {
    const onModalEscape = vi.fn()
    await act(async () => {
      render(
        html`
          <div>
            <${PopoverMenu}
              defaultOpen=${true}
              triggerLabel="Tools"
              triggerTestId="bg-trigger"
              popoverTestId="bg-menu"
              ariaLabel="배경 메뉴"
              items=${[{ id: 'a', label: 'A', onSelect: vi.fn() }]}
            />
            <div role="dialog" aria-modal="true" data-testid="top-modal" onKeyDown=${(e: ReactKeyboardEvent) => {
              if (e.key === 'Escape') onModalEscape()
            }}>
              <button type="button" data-testid="modal-btn">Modal</button>
            </div>
          </div>
        `,
        { container },
      )
    })

    const modalBtn = container.querySelector('[data-testid="modal-btn"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.keyDown(modalBtn, { key: 'Escape' })
    })
    expect(onModalEscape).toHaveBeenCalledTimes(1)
    expect(container.querySelector('[data-testid="bg-menu"]')).not.toBeNull()
  })

  it('allows Tab traversal between controls inside role="dialog" popovers and closes only when tabbing out', async () => {
    await act(async () => {
      render(
        html`
          <${PopoverMenu}
            defaultOpen=${true}
            role="dialog"
            triggerLabel="Auth"
            triggerTestId="dlg-trigger"
            popoverTestId="dlg-popover"
            ariaLabel="인증 폼"
          >
            ${() => html`
              <input type="text" data-testid="dlg-first" />
              <button type="button" data-testid="dlg-last">저장</button>
            `}
          <//>
        `,
        { container },
      )
    })

    const popover = container.querySelector('[data-testid="dlg-popover"]') as HTMLElement
    const first = container.querySelector('[data-testid="dlg-first"]') as HTMLInputElement
    const last = container.querySelector('[data-testid="dlg-last"]') as HTMLButtonElement

    // Tabbing from the first control stays open so focus can advance to the second control
    first.focus()
    await act(async () => {
      fireEvent.keyDown(popover, { key: 'Tab' })
    })
    expect(container.querySelector('[data-testid="dlg-popover"]')).not.toBeNull()

    // The browser can still reach a disclosure or other native tabbable.
    last.focus()
    const outside = document.createElement('button')
    container.appendChild(outside)
    await act(async () => {
      fireEvent.keyDown(popover, { key: 'Tab' })
      outside.focus()
    })
    expect(container.querySelector('[data-testid="dlg-popover"]')).toBeNull()
    expect(document.activeElement).toBe(outside)
  })

  it('moves focus inside a status dialog and dismisses on Shift+Tab back to the trigger', () => {
    const view = render(html`
      <${PopoverMenu} triggerLabel="Details" ariaLabel="Details" role="dialog">
        <details><summary>More</summary>Diagnostics</details>
      <//>
    `, { container })
    const trigger = view.getByRole('button', { name: 'Details' })
    fireEvent.click(trigger)
    const dialog = view.getByRole('dialog')
    expect(document.activeElement).toBe(dialog)
    const summary = view.getByText('More')
    act(() => { summary.focus() })
    expect(fireEvent.keyDown(summary, { key: 'ArrowDown' })).toBe(true)
    fireEvent.keyDown(summary, { key: 'Tab', shiftKey: true })
    act(() => { trigger.focus() })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(trigger)
  })
})
