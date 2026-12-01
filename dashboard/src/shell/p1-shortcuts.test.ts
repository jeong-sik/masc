// @vitest-environment jsdom
import { html } from 'htm/preact'
import { act, cleanup, render } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { QuickPeekDrawer } from '../components/primitives/quick-peek-drawer'
import { activeWorkspaceId, authSession, resetAuthStateForTests } from '../core/auth'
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
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenAdmin: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: activeWorkspaceId.peek(),
    }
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
        workspaceId: ws,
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
    const tabbables = Array.from(dialog.querySelectorAll<HTMLElement>('input, button:not([disabled])'))
    expect(tabbables.length).toBeGreaterThan(1)

    const last = tabbables[tabbables.length - 1]!
    last.focus()
    await act(async () => {
      last.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }))
      await Promise.resolve()
    })
    expect(document.activeElement).toBe(tabbables[0])

    tabbables[0]!.focus()
    await act(async () => {
      tabbables[0]!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', shiftKey: true, bubbles: true, cancelable: true }))
      await Promise.resolve()
    })
    expect(document.activeElement).toBe(last)
  })

  it('blocks FastApprovalStrip [Y]/[N] hotkeys and buttons for non-admin workers and multi-account sessions', async () => {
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
        workspaceId: activeWorkspaceId.peek(),
        revision: '1',
      },
    ]

    // 1. Single-user worker cannot approve via strip or [Y] hotkey
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'worker',
      canTokenAdmin: false,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: activeWorkspaceId.peek(),
    }
    const { container, unmount } = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(container.querySelector('[data-testid="fast-approval-admin-locked"]')).not.toBeNull()
    expect(container.querySelectorAll('button')).toHaveLength(1) // Inbox [J] only, no Approve/Deny
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'y', bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).not.toHaveBeenCalled()
    unmount()

    // 2. Multi-account admin also cannot hit unbridged /api/v1/keepers/tool-approval
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'admin-1',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-1',
      authMethods: { google: true, github: false, dev_token: false },
      workspaceId: activeWorkspaceId.peek(),
      readsSharedSource: false,
    }
    const maView = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(maView.container.querySelector('[data-testid="fast-approval-admin-locked"]')).not.toBeNull()
    expect(maView.container.querySelectorAll('button')).toHaveLength(1)
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'n', bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).not.toHaveBeenCalled()
    maView.unmount()

    // 3. Single-user loopback with auth_enabled=false (role='admin', canTokenAdmin=false) matches Tool_actor CanAdmin
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: false,
      role: 'admin',
      canTokenAdmin: false,
      canTokenRead: false,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: activeWorkspaceId.peek(),
    }
    const localDisabledView = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(localDisabledView.container.querySelector('[data-testid="fast-approval-admin-locked"]')).toBeNull()
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'y', bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(1)
    expect(submitMock.mock.calls[0]![1]).toBe('approve')
    localDisabledView.unmount()
  })

  it('hides authenticated Command Palette diagnostic actions when signed out', () => {
    authSession.value = {
      kind: 'multi_account_signed_out',
      mode: 'multi_account',
      authMethods: { google: true, github: false, dev_token: false },
    }
    openCommandPalette()
    const { container } = render(html`<${CommandPalette} />`)
    const text = container.textContent ?? ''
    expect(text).not.toContain('Operator Digest')
    expect(text).not.toContain('Runtime Defaults')
    expect(text).not.toContain('Reconnect Observer')
  })
})
