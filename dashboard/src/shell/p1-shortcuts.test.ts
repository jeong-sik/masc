// @vitest-environment jsdom
import { html } from '../lib/html'
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { QuickPeekDrawer } from '../components/primitives/quick-peek-drawer'
import { activeWorkspaceId, authSession, resetAuthStateForTests } from '../core/auth'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import {
  closeCommandPalette,
  commandPaletteOpen,
  mobileMoreOpen,
  openCommandPalette,
  pendingApprovals,
} from './shell-state'
import { CommandPalette } from './command-palette'
import { FastApprovalStrip } from './fast-approval-strip'

const submitMock = vi.fn().mockResolvedValue(true)

vi.mock('./shell-state', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./shell-state')>()
  return {
    ...actual,
    submitFastToolApproval: (...args: unknown[]) => submitMock(...args),
  }
})

describe('P1 Dashboard shortcut & modal layering regressions', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({
      role: 'admin',
      workspaceId: activeWorkspaceId.peek(),
    })
    submitMock.mockClear()
    pendingApprovals.value = []
    closeCommandPalette()
    mobileMoreOpen.value = false
  })

  afterEach(() => {
    cleanup()
    resetAuthStateForTests()
    pendingApprovals.value = []
    closeCommandPalette()
    mobileMoreOpen.value = false
  })

  it('FastApprovalStrip accepts Shift+Y/N and macOS Option+Y/N via event.code while typing', async () => {
    const ws = activeWorkspaceId.peek()
    pendingApprovals.value = [
      {
        approvalId: 'appr-1',
        keeper: 'alpha',
        toolCallId: 'tc-1',
        tool: 'bash',
        args: '{}',
        question: 'run command?',
        because: 'verify',
        askedAt: 1_700_000_000,
        timeoutSec: 600,
        workspaceId: ws, pushedToOperator: null,
        revision: 'r1',
      },
    ]

    const view = render(html`
      <div>
        <input data-testid="composer" />
        <${FastApprovalStrip} />
      </div>
    `)
    await act(async () => {
      await Promise.resolve()
    })

    // Shift+Y works when not typing (matches uppercase <kbd>Y</kbd> and TUI).
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Y', code: 'KeyY', shiftKey: true, bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(1)
    expect(submitMock).toHaveBeenLastCalledWith(expect.objectContaining({ approvalId: 'appr-1' }), 'approve')

    // macOS Option+N emits key='Dead' with code='KeyN' while typing in an input.
    const input = view.getByTestId('composer')
    input.focus()
    await act(async () => {
      input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Dead', code: 'KeyN', altKey: true, bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(2)
    expect(submitMock).toHaveBeenLastCalledWith(expect.objectContaining({ approvalId: 'appr-1' }), 'deny')

    // macOS Option+Y emits key='¥' with code='KeyY' while typing in an input.
    await act(async () => {
      input.dispatchEvent(new KeyboardEvent('keydown', { key: '¥', code: 'KeyY', altKey: true, bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(3)
    expect(submitMock).toHaveBeenLastCalledWith(expect.objectContaining({ approvalId: 'appr-1' }), 'approve')

    // Option+Shift+Y while typing must NOT fire approve (macOS special character typing)
    await act(async () => {
      input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Á', code: 'KeyY', altKey: true, shiftKey: true, bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(3)
  })

  it('QuickPeekDrawer yields Escape to foreground aria-modal dialogs and CommandPalette closes via window Escape', async () => {
    const onDrawerClose = vi.fn()
    render(html`
      <div>
        <${QuickPeekDrawer} open=${true} mode="push" title="Inspector" onClose=${onDrawerClose}>
          <div>details</div>
        <//>
        <${CommandPalette} />
      </div>
    `)

    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(true)

    // Simulate focus escaping outside .ap-cmdk-dialog (e.g. via Tab).
    document.body.focus()
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
      await Promise.resolve()
    })

    // Foreground CommandPalette closes first; background QuickPeekDrawer remains open.
    expect(commandPaletteOpen.peek()).toBe(false)
    expect(onDrawerClose).not.toHaveBeenCalled()

    // Second Escape closes the now-topmost QuickPeekDrawer.
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
      await Promise.resolve()
    })
    expect(onDrawerClose).toHaveBeenCalledTimes(1)
  })

  it('traps Tab focus inside CommandPalette dialog', async () => {
    render(html`
      <div>
        <button data-testid="outside-btn">Outside</button>
        <${CommandPalette} />
      </div>
    `)
    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    const dialog = document.querySelector('.ap-cmdk-dialog') as HTMLElement
    expect(dialog).not.toBeNull()
    const controls = within(dialog)
    const input = controls.getByRole('combobox', { name: '명령 검색' })
    const last = controls.getByRole('button', { name: /팔레트 닫기/ })
    expect(controls.getAllByRole('option').every((el) => el.tabIndex === -1)).toBe(true)
    expect(document.activeElement).toBe(input)
    last.focus()
    const enter = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    last.dispatchEvent(enter)
    expect(enter.defaultPrevented).toBe(false)
    expect(commandPaletteOpen.peek()).toBe(true)
    await act(async () => {
      last.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }))
      await Promise.resolve()
    })
    expect(document.activeElement).toBe(input)

    await act(async () => {
      input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', shiftKey: true, bubbles: true, cancelable: true }))
      await Promise.resolve()
    })
    expect(document.activeElement).toBe(last)
  })

  it.each(['close', 'shift-close', 'command'])('contains held Enter after the palette returns focus via %s', async (action) => {
    const view = render(html`<div><button>Origin</button><${CommandPalette} /></div>`)
    const origin = view.getByRole('button', { name: 'Origin' })
    origin.focus()
    await act(async () => { openCommandPalette() })
    const input = view.getByRole('combobox', { name: '명령 검색' })
    if (action !== 'command') {
      const close = view.getByRole('button', { name: /팔레트 닫기/ })
      close.focus()
      expect(fireEvent.keyDown(close, { key: 'Enter', shiftKey: action === 'shift-close' })).toBe(true)
      fireEvent.click(close)
    } else {
      fireEvent.input(input, { target: { value: 'Toggle Navigation Rail' } })
      expect(fireEvent.keyDown(input, { key: 'Enter' })).toBe(false)
    }
    expect(document.activeElement).toBe(origin)
    expect(fireEvent.keyDown(origin, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(origin, { key: 'Enter', repeat: true, shiftKey: true })).toBe(false)
    expect(fireEvent.keyDown(origin, { key: 'Enter', repeat: true, ctrlKey: true })).toBe(false)
    expect(fireEvent.keyDown(origin, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
    expect(fireEvent.keyDown(origin, { key: 'Enter', repeat: true, keyCode: 229 })).toBe(true)
    fireEvent.keyUp(origin, { key: 'Enter' })
    expect(fireEvent.keyDown(origin, { key: 'Enter' })).toBe(true)
    expect(fireEvent.keyDown(origin, { key: 'Enter', repeat: true })).toBe(true)
  })

  it('blocks FastApprovalStrip [Y]/[N] hotkeys and buttons for Worker and Player sessions, while allowing Admin', async () => {
    pendingApprovals.value = [
      {
        approvalId: 'apr-rbac-1',
        keeper: 'sangsu',
        toolCallId: 'tc-1',
        tool: 'bash',
        args: '{}',
        question: 'Run command?',
        because: 'policy',
        askedAt: 1_700_000_000,
        timeoutSec: 600,
        workspaceId: activeWorkspaceId.peek(), pushedToOperator: null,
        revision: '1',
      },
    ]

    // 1. Worker cannot approve via strip or [Y] hotkey
    authSession.value = makeSignedInSession({
      role: 'worker',
      workspaceId: activeWorkspaceId.peek(),
    })
    const { container, unmount } = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(container.querySelector('[data-testid="fast-approval-admin-locked"]')).not.toBeNull()
    expect(container.querySelectorAll('button')).toHaveLength(1) // Inbox [J] only, no Approve/Deny
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'y', bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).not.toHaveBeenCalled()
    unmount()

    // 2. Player cannot approve via strip or [N] hotkey
    authSession.value = makePlayerSession()
    const playerView = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(playerView.container.querySelector('[data-testid="fast-approval-admin-locked"]')).not.toBeNull()
    expect(playerView.container.querySelectorAll('button')).toHaveLength(1)
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'n', bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).not.toHaveBeenCalled()
    playerView.unmount()

    // 3. Admin approves via unified cookie + CSRF session
    authSession.value = makeSignedInSession({
      role: 'admin',
      workspaceId: activeWorkspaceId.peek(),
    })
    const adminView = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(adminView.container.querySelector('[data-testid="fast-approval-admin-locked"]')).toBeNull()
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'y', bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(1)
    expect(submitMock.mock.calls[0]![1]).toBe('approve')
    adminView.unmount()
  })

  it('hides authenticated Command Palette diagnostic actions when signed out', () => {
    authSession.value = makeSignedOutSession({ google: true, github: false, local_operator: false })
    openCommandPalette()
    const { container } = render(html`<${CommandPalette} />`)
    const text = container.textContent ?? ''
    expect(text).not.toContain('Operator Digest')
    expect(text).not.toContain('Runtime Defaults')
    expect(text).not.toContain('Reconnect Observer')
  })
})
