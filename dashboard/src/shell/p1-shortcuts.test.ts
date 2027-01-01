// @vitest-environment jsdom
import { html } from '../lib/html'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { QuickPeekDrawer } from '../components/primitives/quick-peek-drawer'
import { DialogOverlay } from '../components/common/dialog'
import { activeWorkspaceId, authSession, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import { makePendingAsk } from '../test-support/pending-ask'
import { stillClock } from '../test-support/still-clock'
import { StudyFeedback } from '../workspaces/runtime/study-feedback'
import { readStudyRows } from '../workspaces/runtime/study-results'
import { address, rows } from '../workspaces/runtime/study.test-fixture'
import { App, cycleWorkspaceSubtab, focusCurrentSearchInput } from '../app'
import { resetRouterForTests, currentRoute } from '../routes/router'
import { useKeyboardListNav } from '../lib/use-keyboard-list-nav'
import {
  closeCommandPalette,
  closeShortcutHelp,
  commandPaletteMounted,
  commandPaletteOpen,
  mobileMoreOpen,
  openCommandPalette,
  openShortcutHelp,
  pendingApprovals,
  pendingAsks,
  resetShellStateForTests,
  shortcutHelpOpen,
  visibleInboxAsk,
} from './shell-state'
import { CommandPalette } from './command-palette'
import { FastApprovalStrip } from './fast-approval-strip'
import { ShortcutHelpModal } from './shortcut-help-modal'
import { TopBar } from './top-bar'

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
    submitMock.mockReset().mockResolvedValue(true)
    pendingApprovals.value = []
    pendingAsks.value = []
    visibleInboxAsk.value = null
    closeCommandPalette()
    closeShortcutHelp()
    mobileMoreOpen.value = false
  })

  afterEach(() => {
    cleanup()
    resetAuthStateForTests()
    pendingApprovals.value = []
    pendingAsks.value = []
    visibleInboxAsk.value = null
    closeCommandPalette()
    closeShortcutHelp()
    mobileMoreOpen.value = false
  })

  it.each([{ keeper: 'beta' }, { toolCallId: 'call-b' }])(
    'a replacement call under the same approval number rejects the previous press (%j)', async change => {
      const original = {
        approvalId: 'same', keeper: 'alpha', toolCallId: 'call-a', tool: 'read', args: '{}',
        question: 'Run?', because: 'policy', askedAt: 1_700_000_000, timeoutSec: 600,
        workspaceId: activeWorkspaceId.peek(), pushedToOperator: null, viewerCanAnswer: true, revision: 'same:1',
      }
      const clock = stillClock()
      pendingApprovals.value = [original]
      const view = render(html`<${FastApprovalStrip} />`)
      const first = view.container.querySelector<HTMLButtonElement>('.btn-primary')!
      clock.pass(1_000)
      fireEvent.pointerDown(first)
      const replacement = { ...original, ...change }
      await act(async () => { pendingApprovals.value = [replacement] })
      fireEvent.keyDown(window, { key: 'y', code: 'KeyY' })
      expect(submitMock).not.toHaveBeenCalled()
      clock.pass(1_000)
      fireEvent.click(first)
      expect(submitMock).not.toHaveBeenCalled()
      fireEvent.click(view.container.querySelector<HTMLButtonElement>('.btn-primary')!)
      expect(submitMock).toHaveBeenCalledExactlyOnceWith(replacement, 'approve')
    },
  )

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
        workspaceId: ws, pushedToOperator: null, viewerCanAnswer: true,
        revision: 'r1',
      },
    ]

    const clock = stillClock()
    const view = render(html`
      <div>
        <input data-testid="composer" />
        <${FastApprovalStrip} />
      </div>
    `)
    await act(async () => {
      await Promise.resolve()
    })
    clock.pass(1_000)

    // Shift+Y is Y.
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

  /** Three approvals wait. An answered one leaves the list, and the next one moves to the head. */
  const threeWait = () => {
    const wait = {
      keeper: 'alpha',
      toolCallId: 'tc',
      tool: 'bash',
      args: '{}',
      question: 'run command?',
      because: 'verify',
      askedAt: 1_700_000_000,
      timeoutSec: 600,
      workspaceId: activeWorkspaceId.peek(), pushedToOperator: null, viewerCanAnswer: true,
      revision: 'r1',
    }
    pendingApprovals.value = ['appr-1', 'appr-2', 'appr-3'].map((approvalId) => ({ ...wait, approvalId }))
    const answered: string[] = []
    submitMock.mockImplementation(async (row: { approvalId: string }, given: string) => {
      answered.push(`${row.approvalId} ${given}`)
      pendingApprovals.value = pendingApprovals.peek().filter((other) => other.approvalId !== row.approvalId)
      return { ok: true }
    })
    return answered
  }

  it('lets the workspace keep its shortcuts without answering an approval from the side panel', async () => {
    const clock = stillClock()
    const answered = threeWait()
    const move = vi.fn()
    const close = vi.fn()
    function Workspace() {
      useKeyboardListNav({ items: ['a', 'b'], initialIndex: 0, onActiveIndexChange: move, listenOnWindow: true })
      return html`<button>작업 목록</button>`
    }
    const screen = (content: boolean) => html`
      <div>
        <${FastApprovalStrip} />
        <${Workspace} />
        <${DialogOverlay} modal=${false} labelledBy="quiz" onClose=${close}>
          <h2 id="quiz">퀴즈</h2>${content && html`<button>복습</button>`}
        <//>
      </div>
    `
    const view = render(screen(true))
    clock.pass(1_000)
    const practice = view.getByRole('button', { name: '복습' })
    practice.focus()
    fireEvent.keyDown(practice, { key: 'y', code: 'KeyY' })
    fireEvent.keyDown(practice, { key: 'ㅜ', code: 'KeyN', shiftKey: true })
    fireEvent.keyDown(practice, { key: '¥', code: 'KeyY', altKey: true })
    fireEvent.keyDown(practice, { key: 'ArrowDown' })
    expect(answered).toEqual([])
    expect(move).not.toHaveBeenCalled()
    // A replacement reading can remove the control without a click.
    view.rerender(screen(false))
    const panel = view.getByRole('dialog')
    await waitFor(() => expect(document.activeElement).toBe(panel))
    fireEvent.keyDown(panel, { key: 'n', code: 'KeyN' })
    expect(answered).toEqual([])
    const list = view.getByRole('button', { name: '작업 목록' })
    list.focus()
    view.rerender(screen(true))
    view.rerender(screen(false))
    expect(document.activeElement).toBe(list)
    fireEvent.keyDown(list, { key: 'ArrowDown' })
    expect(move).toHaveBeenCalledWith(1)
    await act(async () => { fireEvent.keyDown(list, { key: 'y', code: 'KeyY' }) })
    expect(answered).toEqual(['appr-1 approve'])
    expect(close).not.toHaveBeenCalled()
  })

  it('keeps keys in the quiz when the last search action disappears and lets Escape close it', async () => {
    const clock = stillClock()
    const answered = threeWait()
    const close = vi.fn()
    const data = readStudyRows(rows, address)
    const view = render(html`
      <div>
        <${FastApprovalStrip} />
        <${DialogOverlay} modal=${false} labelledBy="history" onClose=${close}>
          <h2 id="history">풀이</h2>
          <${StudyFeedback} data=${data} askId=${null} onLeave=${vi.fn()} />
        <//>
      </div>
    `)
    clock.pass(1_000)
    const search = view.getByRole('searchbox', { name: '풀이 검색' })
    fireEvent.input(search, { target: { value: '기록에 없는 주제' } })
    const clear = await view.findByRole('button', { name: '조건 지우기' })
    clear.focus()
    fireEvent.click(clear)
    await waitFor(() => expect(clear.isConnected).toBe(false))
    expect(document.activeElement).toBe(search)
    fireEvent.keyDown(document.activeElement ?? document.body, { key: 'y', code: 'KeyY' })
    fireEvent.keyDown(document.activeElement ?? document.body, { key: 'n', code: 'KeyN' })
    expect(answered).toEqual([])
    fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
    expect(close).toHaveBeenCalledTimes(1)
  })

  it.each([
    ['Y', 'approve', { shiftKey: true }],
    ['N', 'deny', { altKey: true }],
  ])('answers one approval for one press of %s, however long the key is held', async (key, decision, modifier) => {
    const clock = stillClock()
    const answered = threeWait()
    render(html`<${FastApprovalStrip} />`)
    const press = async (repeat: boolean) => {
      let left = true
      await act(async () => {
        left = window.dispatchEvent(new KeyboardEvent('keydown', { key, code: `Key${key}`, repeat, bubbles: true, cancelable: true, ...modifier }))
        await Promise.resolve()
      })
      return left
    }
    clock.pass(1_000)
    await press(false)
    // The next approval has the key now, and a press this soon was aimed at the one before it.
    clock.pass(400)
    await press(false)
    const left: boolean[] = []
    for (let i = 0; i < 3; i++) {
      clock.pass(1_000)
      left.push(await press(true))
    }
    expect(answered).toEqual([`appr-1 ${decision}`])
    // The repeats are taken all the same, so that they type nothing into a field.
    expect(left).toEqual([false, false, false])
    await press(false)
    expect(answered).toEqual([`appr-1 ${decision}`, `appr-2 ${decision}`])
  })

  it.each([
    ['승인 Y', 'approve'],
    ['거절 N', 'deny'],
  ])('answers one approval for one press of the button %s', async (name, decision) => {
    const clock = stillClock()
    const answered = threeWait()
    const view = render(html`<${FastApprovalStrip} />`)
    const button = () => view.getByRole('button', { name })
    const click = () => act(async () => {
      fireEvent.click(button())
      await Promise.resolve()
    })
    clock.pass(1_000)
    await click()
    // The next approval has the button by the second click of a double one.
    clock.pass(400)
    await click()
    expect(answered).toEqual([`appr-1 ${decision}`])
    clock.pass(200)
    await click()
    expect(answered).toEqual([`appr-1 ${decision}`, `appr-2 ${decision}`])
    // Enter clicks the button. The repeats of a held one would click it for the approvals behind.
    expect(fireEvent.keyDown(button(), { key: 'Enter' })).toBe(true)
    expect(fireEvent.keyDown(button(), { key: 'Enter', repeat: true })).toBe(false)
  })

  it('hears a Korean keyboard only with Shift, and no other letter that lies where Y does', async () => {
    const clock = stillClock()
    const answered = threeWait()
    render(html`<${FastApprovalStrip} />`)
    clock.pass(1_000)
    const key = (init: KeyboardEventInit) => act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, ...init }))
      await Promise.resolve()
    })
    await key({ key: 'ㅛ', code: 'KeyY' })
    await key({ key: 'F', code: 'KeyY', shiftKey: true }) // Dvorak
    expect(answered).toEqual([])
    await key({ key: 'ㅛ', code: 'KeyY', shiftKey: true })
    expect(answered).toEqual(['appr-1 approve'])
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
    const close = controls.getByRole('button', { name: /팔레트 닫기/ })
    const scopeGroup = controls.queryByRole('group', { name: '검색 범위' })
    const scopeButtons = scopeGroup ? within(scopeGroup).getAllByRole('button') : []
    const last = scopeButtons.at(-1) ?? close
    expect(controls.getAllByRole('option').every((el) => el.tabIndex === -1)).toBe(true)
    expect(document.activeElement).toBe(input)
    close.focus()
    const enter = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    close.dispatchEvent(enter)
    expect(enter.defaultPrevented).toBe(false)
    expect(commandPaletteOpen.peek()).toBe(true)
    last.focus()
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

  it('answers a held call by button and [Y]/[N] only where the server lets the session, whatever its role', async () => {
    const wait = {
      approvalId: 'apr-rbac-1',
      keeper: 'sangsu',
      toolCallId: 'tc-1',
      tool: 'bash',
      args: '{}',
      question: 'Run command?',
      because: 'policy',
      askedAt: 1_700_000_000,
      timeoutSec: 600,
      workspaceId: activeWorkspaceId.peek(), pushedToOperator: null, viewerCanAnswer: false,
      revision: '1',
    }
    const locked = '[data-testid="fast-approval-locked"]'
    const press = (key: string) => act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }))
      await Promise.resolve()
    })

    pendingApprovals.value = [wait]
    authSession.value = makeSignedInSession({ role: 'admin', workspaceId: activeWorkspaceId.peek() })
    const refused = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(refused.container.querySelector(locked)).not.toBeNull()
    expect(refused.container.querySelectorAll('button')).toHaveLength(1) // Inbox [J] only, no Approve/Deny
    await press('y')
    await press('n')
    expect(submitMock).not.toHaveBeenCalled()
    refused.unmount()

    pendingApprovals.value = [wait, { ...wait, approvalId: 'apr-rbac-2', viewerCanAnswer: true }]
    authSession.value = makeSignedInSession({ role: 'worker', workspaceId: activeWorkspaceId.peek() })
    const clock = stillClock()
    const owner = render(html`<${FastApprovalStrip} onNavigate=${vi.fn()} />`)
    expect(owner.container.querySelector(locked)).toBeNull()
    clock.pass(1_000)
    await press('y')
    expect(submitMock).toHaveBeenCalledTimes(1)
    expect(submitMock.mock.calls[0]![0]).toMatchObject({ approvalId: 'apr-rbac-2' })
    expect(submitMock.mock.calls[0]![1]).toBe('approve')
    owner.unmount()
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

  it('opens ShortcutHelpModal with context group highlighted first, filters instantly, traps Tab, and restores focus on Esc', async () => {
    const view = render(html`
      <div>
        <${TopBar} />
        <${ShortcutHelpModal} workspace="keepers" />
      </div>
    `)
    const trigger = view.getByTestId('cmdk-trigger')
    trigger.focus()
    await act(async () => {
      openShortcutHelp()
      await Promise.resolve()
    })

    expect(shortcutHelpOpen.peek()).toBe(true)
    const dialog = view.getByTestId('shortcut-help-dialog')
    expect(dialog.getAttribute('role')).toBe('dialog')
    expect(dialog.getAttribute('aria-modal')).toBe('true')

    const filterInput = view.getByTestId('shortcut-help-filter') as HTMLInputElement
    expect(document.activeElement).toBe(filterInput)

    // Current-workspace contextual groups (`keeper`, `timeline`) appear highlighted first.
    const groups = Array.from(dialog.querySelectorAll('[data-shortcut-group]'))
    expect(groups[0]?.getAttribute('data-context-highlight')).toBe('true')
    expect(groups[0]?.getAttribute('data-shortcut-group')).toBe('keeper')

    // On Observability Pulse, Global Navigation (not Lists & Timeline) is highlighted as Current.
    view.rerender(html`
      <div>
        <${TopBar} />
        <${ShortcutHelpModal} workspace="observability" subroute="pulse" />
      </div>
    `)
    const pulseGroups = Array.from(view.getByTestId('shortcut-help-dialog').querySelectorAll('[data-shortcut-group]'))
    expect(pulseGroups[0]?.getAttribute('data-shortcut-group')).toBe('navigation')
    expect(pulseGroups[0]?.getAttribute('data-context-highlight')).toBe('true')
    expect(pulseGroups.find((g) => g.getAttribute('data-shortcut-group') === 'timeline')?.hasAttribute('data-context-highlight')).toBe(false)

    // Restore keepers workspace before continuing filter assertions.
    view.rerender(html`
      <div>
        <${TopBar} />
        <${ShortcutHelpModal} workspace="keepers" />
      </div>
    `)

    // Valid ARIA listbox/option semantics & arrow navigation from filter input while keeping j/k editable-safe.
    const listbox = view.getByTestId('shortcut-help-list')
    expect(listbox.getAttribute('role')).toBe('listbox')
    const firstOption = dialog.querySelector('[role="option"]')!
    expect(firstOption).not.toBeNull()
    fireEvent.keyDown(filterInput, { key: 'j', code: 'KeyJ' })
    expect(listbox.getAttribute('aria-activedescendant')).toBeNull()
    fireEvent.keyDown(filterInput, { key: 'ArrowDown' })
    expect(listbox.getAttribute('aria-activedescendant')).toBe(firstOption.id)
    expect(firstOption.getAttribute('aria-selected')).toBe('true')
    expect(filterInput.getAttribute('aria-activedescendant')).toBe(firstOption.id)

    // Instant filtering narrows entries across keys, labels, and descriptions.
    fireEvent.input(filterInput, { target: { value: 'Alt+B' } })
    expect(dialog.querySelectorAll('[data-shortcut-id]')).toHaveLength(1)
    expect(dialog.querySelector('[data-shortcut-id="keeper-focus"]')).not.toBeNull()

    // Esc closes the modal and restores focus to the trigger.
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
      await Promise.resolve()
    })
    expect(shortcutHelpOpen.peek()).toBe(false)
    expect(document.activeElement).toBe(trigger)

    // Reopen and close via '?' when focus is on a non-editable element inside dialog.
    await act(async () => {
      openShortcutHelp()
      await Promise.resolve()
    })
    const closeBtn = view.getByTestId('shortcut-help-close')
    closeBtn.focus()
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: '?', code: 'Slash', shiftKey: true, bubbles: true }))
      await Promise.resolve()
    })
    expect(shortcutHelpOpen.peek()).toBe(false)
  })

  it('exposes shortcut keys in ShortcutHelpModal option accessible text excluding aria-hidden subtrees', async () => {
    const getAccessibleText = (node: Node): string => {
      if (node.nodeType === Node.TEXT_NODE) return node.textContent ?? ''
      if (node.nodeType !== Node.ELEMENT_NODE) return ''
      const el = node as Element
      if (el.getAttribute('aria-hidden') === 'true') return ''
      return Array.from(el.childNodes).map(getAccessibleText).join('')
    }

    openShortcutHelp()
    const view = render(html`<${ShortcutHelpModal} workspace="keepers" />`)
    await act(async () => { await Promise.resolve() })

    const subtabs = view.container.querySelector('[data-shortcut-id="nav-subtabs"][role="option"]')!
    const search = view.container.querySelector('[data-shortcut-id="nav-search"][role="option"]')!
    const trunks = view.container.querySelector('[data-shortcut-id="nav-trunks"][role="option"]')!

    expect(subtabs.querySelector('.ap-shortcuts-keys')?.getAttribute('aria-hidden')).toBe('true')
    const subtabsText = getAccessibleText(subtabs)
    expect(subtabsText).toContain('[')
    expect(subtabsText).toContain(']')
    expect(subtabsText).not.toContain('[ + ]')

    expect(getAccessibleText(search)).toContain('/')

    const trunksText = getAccessibleText(trunks)
    expect(trunksText).toContain('1 – 6')
    expect(trunksText).not.toContain('1 + – + 6')
  })

  it('keeps ShortcutHelpModal as sole modal on Cmd/Ctrl+K in App and restores focus on Escape', async () => {
    resetShellStateForTests()
    resetRouterForTests('/lanes')
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return new Response(JSON.stringify({ version: '0.83.0' }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      return new Response(JSON.stringify({ error: 'unexpected' }), {
        status: 401,
        headers: { 'content-type': 'application/json' },
      })
    })

    try {
      let view!: ReturnType<typeof render>
      await act(async () => {
        view = render(html`<${App} />`)
        await Promise.resolve()
      })
      const trigger = view.getByTestId('cmdk-trigger')
      trigger.focus()
      expect(document.activeElement).toBe(trigger)

      await act(async () => {
        fireEvent.keyDown(trigger, { key: '?', code: 'Slash', shiftKey: true })
        await import('./shortcut-help-modal')
        await Promise.resolve()
      })
      const dialog = await waitFor(() => view.getByTestId('shortcut-help-dialog'))
      expect(shortcutHelpOpen.peek()).toBe(true)
      expect(document.querySelectorAll('[role="dialog"][aria-modal="true"]')).toHaveLength(1)
      expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBe(dialog)

      for (const mod of [{ metaKey: true }, { ctrlKey: true }]) {
        await act(async () => {
          const target = document.activeElement ?? document
          expect(fireEvent.keyDown(target, { key: 'k', ...mod })).toBe(false)
          await Promise.resolve()
        })
        expect(commandPaletteOpen.peek()).toBe(false)
        expect(commandPaletteMounted.peek()).toBe(false)
        expect(shortcutHelpOpen.peek()).toBe(true)
        const modals = document.querySelectorAll('[role="dialog"][aria-modal="true"]')
        expect(modals).toHaveLength(1)
        expect(modals[0]).toBe(dialog)
      }

      await act(async () => {
        window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
        await Promise.resolve()
      })
      expect(shortcutHelpOpen.peek()).toBe(false)
      expect(commandPaletteOpen.peek()).toBe(false)
      expect(document.querySelectorAll('[role="dialog"][aria-modal="true"]')).toHaveLength(0)
      expect(document.activeElement).toBe(trigger)

      // Programmatic openCommandPalette() closes shortcutHelpOpen for state symmetry.
      act(() => {
        openShortcutHelp()
        openCommandPalette()
      })
      expect(shortcutHelpOpen.peek()).toBe(false)
      expect(commandPaletteOpen.peek()).toBe(true)
    } finally {
      fetchSpy.mockRestore()
      cleanup()
      resetShellStateForTests()
    }
  })

  it('cycles unlocked L1 subtabs (skipping admin-locked Account tab for worker) and all 5 Keeper L1 groups', () => {
    // Admin on Observability cycles through 4 grouped tabs: pulse -> quotas -> tools -> sandboxes -> pulse
    authSession.value = makeSignedInSession({ role: 'admin', workspaceId: activeWorkspaceId.peek() })
    resetRouterForTests('/observability/pulse')
    expect(cycleWorkspaceSubtab(1)).toBe(true)
    expect(currentRoute.peek().path).toBe('/observability/quotas')
    expect(cycleWorkspaceSubtab(1)).toBe(true)
    expect(currentRoute.peek().path).toBe('/observability/tools')
    expect(cycleWorkspaceSubtab(1)).toBe(true)
    expect(currentRoute.peek().path).toBe('/observability/sandboxes')
    expect(cycleWorkspaceSubtab(1)).toBe(true)
    expect(currentRoute.peek().path).toBe('/observability/pulse')

    // Worker on Observability skips the admin-only infrastructure tab when cycling backwards.
    authSession.value = makeSignedInSession({ role: 'worker', workspaceId: activeWorkspaceId.peek() })
    expect(cycleWorkspaceSubtab(-1)).toBe(true)
    expect(currentRoute.peek().path).toBe('/observability/tools')

    // Worker on Account has only 1 unlocked L1 tab (profile), so cycling is a no-op.
    resetRouterForTests('/account/profile')
    expect(cycleWorkspaceSubtab(1)).toBe(false)

    // Keeper detail cycles through all 5 grouped tabs while preserving ?scope=personal.
    resetRouterForTests('/keepers/alpha/work-sandbox?scope=personal')
    expect(cycleWorkspaceSubtab(1)).toBe(true)
    expect(currentRoute.peek().entityTab).toBe('portrait-candle')
    expect(currentRoute.peek().query.scope).toBe('personal')
    expect(cycleWorkspaceSubtab(1)).toBe(true)
    expect(currentRoute.peek().entityTab).toBe('config')
    expect(cycleWorkspaceSubtab(-1)).toBe(true)
    expect(currentRoute.peek().entityTab).toBe('portrait-candle')
  })

  it('focusCurrentSearchInput focuses the first visible enabled search input in #main-content', () => {
    const view = render(html`
      <main id="main-content">
        <input type="search" hidden data-testid="hidden-search" />
        <input type="search" disabled data-testid="disabled-search" />
        <input type="text" data-shortcut-search="true" data-testid="shortcut-search" />
      </main>
    `)
    expect(focusCurrentSearchInput()).toBe(true)
    expect(document.activeElement).toBe(view.getByTestId('shortcut-search'))
  })

  it('keeps bare j and Korean ㅓ for list navigation when FastApprovalStrip has a pending Ask, and opens and closes it on Shift+J / Alt+J', async () => {
    // The form is a file of its own, read here so that no key below waits for it.
    await import('./ask-strip-panel')
    resetRouterForTests('/lanes')
    pendingAsks.value = [makePendingAsk({ workspaceId: activeWorkspaceId.peek() })]

    const items = ['alpha', 'beta', 'gamma'] as const
    function ListWithStripHarness() {
      const nav = useKeyboardListNav({ items, initialIndex: 0, listenOnWindow: true })
      return html`
        <div>
          <input data-testid="list-composer" />
          <${FastApprovalStrip} />
          <ul ref=${nav.containerRef} role="listbox" aria-label="Items">
            ${items.map((item, idx) => html`
              <li key=${item} role="option" ...${nav.getItemProps(idx)}>${item}</li>
            `)}
          </ul>
        </div>
      `
    }

    const view = render(html`<${ListWithStripHarness} />`)
    await act(async () => { await Promise.resolve() })
    const options = view.getAllByRole('option')
    expect(options[0]?.getAttribute('data-kbd-active')).toBe('true')
    const question = () => view.queryByRole('region', { name: /의 질문$/ })

    // Bare j and Korean ㅓ move the list cursor down and open nothing.
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    expect(options[1]?.getAttribute('data-kbd-active')).toBe('true')
    fireEvent.keyDown(window, { key: 'ㅓ', code: 'KeyJ' })
    expect(options[2]?.getAttribute('data-kbd-active')).toBe('true')
    await act(async () => { await Promise.resolve() })
    expect(question()).toBeNull()

    // Shift+J opens the question on this screen, and Korean Shift+ㅓ is the same key.
    fireEvent.keyDown(window, { key: 'J', code: 'KeyJ', shiftKey: true })
    await waitFor(() => { expect(question()).not.toBeNull() })
    fireEvent.keyDown(window, { key: 'ㅓ', code: 'KeyJ', shiftKey: true })
    expect(question()).toBeNull()

    // While typing in an input, Alt+Shift+J is ignored and Alt+J opens it.
    const input = view.getByTestId('list-composer')
    input.focus()
    fireEvent.keyDown(input, { key: 'J', code: 'KeyJ', shiftKey: true })
    fireEvent.keyDown(input, { key: 'Ô', code: 'KeyJ', altKey: true, shiftKey: true })
    await act(async () => { await Promise.resolve() })
    expect(question()).toBeNull()
    fireEvent.keyDown(input, { key: '∆', code: 'KeyJ', altKey: true })
    await waitFor(() => { expect(question()).not.toBeNull() })
    expect(currentRoute.peek().path).toBe('/lanes')
  }, 60_000)

  it('blocks FastApprovalStrip shortcuts while a native <dialog open> is open and resumes after close', async () => {
    const clock = stillClock()
    const ws = activeWorkspaceId.peek()
    pendingApprovals.value = [
      {
        approvalId: 'appr-dialog-guard',
        keeper: 'alpha',
        toolCallId: 'tc-dialog-guard',
        tool: 'bash',
        args: '{}',
        question: 'run command?',
        because: 'guard',
        askedAt: 1_700_000_000,
        timeoutSec: 600,
        workspaceId: ws,
        pushedToOperator: null,
        viewerCanAnswer: true,
        revision: 'r1',
      },
    ]

    const view = render(html`
      <div>
        <${FastApprovalStrip} />
        <dialog open=${true} data-testid="native-sheet">
          <button type="button" data-testid="native-sheet-btn">확인</button>
          <input type="text" data-testid="native-sheet-input" />
        </dialog>
      </div>
    `)
    await act(async () => { await Promise.resolve() })
    clock.pass(1_000)

    const dialogBtn = view.getByTestId('native-sheet-btn')
    const dialogInput = view.getByTestId('native-sheet-input')

    // Non-editable control inside a bare native <dialog open> must NOT decide a background approval.
    dialogBtn.focus()
    await act(async () => {
      fireEvent.keyDown(dialogBtn, { key: 'y', code: 'KeyY' })
      fireEvent.keyDown(dialogBtn, { key: 'n', code: 'KeyN' })
      fireEvent.keyDown(dialogBtn, { key: 'Y', code: 'KeyY', shiftKey: true })
      await Promise.resolve()
    })
    // Even Alt+N inside an input inside <dialog open> must NOT decide a background approval.
    dialogInput.focus()
    await act(async () => {
      fireEvent.keyDown(dialogInput, { key: 'Dead', code: 'KeyN', altKey: true })
      await Promise.resolve()
    })
    expect(submitMock).not.toHaveBeenCalled()

    // Once the native <dialog> closes, FastApprovalStrip accepts the shortcut normally.
    view.getByTestId('native-sheet').removeAttribute('open')
    document.body.focus()
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Y', code: 'KeyY', shiftKey: true, bubbles: true }))
      await Promise.resolve()
    })
    expect(submitMock).toHaveBeenCalledTimes(1)
    expect(submitMock).toHaveBeenLastCalledWith(expect.objectContaining({ approvalId: 'appr-dialog-guard' }), 'approve')
  })

  it('blocks App shell shortcuts and QuickPeekDrawer while a native <dialog open> is open', async () => {
    resetShellStateForTests()
    window.location.hash = '#/lanes'
    resetRouterForTests('/lanes')
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') {
        return new Response(JSON.stringify({ version: '0.83.0' }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      return new Response(JSON.stringify({ error: 'unexpected' }), {
        status: 401,
        headers: { 'content-type': 'application/json' },
      })
    })
    const drawerClose = vi.fn()

    try {
      let view!: ReturnType<typeof render>
      await act(async () => {
        view = render(html`
          <div>
            <${App} />
            <${QuickPeekDrawer} open=${true} mode="push" title="Inspect" onClose=${drawerClose}>
              <p>background drawer</p>
            <//>
            <dialog open=${true} data-testid="native-sheet">
              <button type="button" data-testid="native-sheet-btn">확인</button>
            </dialog>
          </div>
        `)
        await Promise.resolve()
      })

      const dialogBtn = view.getByTestId('native-sheet-btn')
      const drawer = view.getByRole('complementary', { name: 'Inspect' })
      const widthBefore = drawer.getAttribute('data-wide')

      // Bare native <dialog open> (without role/aria-modal) blocks App shortcuts and push QuickPeekDrawer.
      dialogBtn.focus()
      await act(async () => {
        fireEvent.keyDown(dialogBtn, { key: '1', code: 'Digit1' })
        fireEvent.keyDown(dialogBtn, { key: 'k', code: 'KeyK', metaKey: true })
        fireEvent.keyDown(dialogBtn, { key: 'k', code: 'KeyK', ctrlKey: true })
        fireEvent.keyDown(dialogBtn, { key: '?', code: 'Slash', shiftKey: true })
        fireEvent.keyDown(dialogBtn, { key: 'z', code: 'KeyZ' })
        fireEvent.keyDown(dialogBtn, { key: 'Escape', code: 'Escape' })
        await Promise.resolve()
      })

      expect(currentRoute.peek().path).toBe('/lanes')
      expect(commandPaletteOpen.peek()).toBe(false)
      expect(shortcutHelpOpen.peek()).toBe(false)
      expect(drawerClose).not.toHaveBeenCalled()
      expect(drawer.getAttribute('data-wide')).toBe(widthBefore)

      // Overlay QuickPeekDrawer (which is itself role="dialog" aria-modal="true") still yields
      // to a foreground <dialog open>, then self-dismisses once the <dialog> closes.
      const overlayClose = vi.fn()
      view.rerender(html`
        <div>
          <${QuickPeekDrawer} open=${true} mode="overlay" title="Inspect Overlay" onClose=${overlayClose}>
            <p>overlay drawer</p>
          <//>
          <dialog open=${true} data-testid="native-sheet">
            <button type="button" data-testid="native-sheet-btn">확인</button>
          </dialog>
        </div>
      `)
      const overlayDrawer = view.getByRole('dialog', { name: 'Inspect Overlay' })
      const overlayWidthBefore = overlayDrawer.getAttribute('data-wide')
      await act(async () => {
        fireEvent.keyDown(overlayDrawer, { key: 'z', code: 'KeyZ' })
        fireEvent.keyDown(overlayDrawer, { key: 'Escape', code: 'Escape' })
        await Promise.resolve()
      })
      expect(overlayClose).not.toHaveBeenCalled()
      expect(overlayDrawer.getAttribute('data-wide')).toBe(overlayWidthBefore)

      view.getByTestId('native-sheet').removeAttribute('open')
      await act(async () => {
        fireEvent.keyDown(overlayDrawer, { key: 'Escape', code: 'Escape' })
        await Promise.resolve()
      })
      expect(overlayClose).toHaveBeenCalledTimes(1)
    } finally {
      fetchSpy.mockRestore()
      cleanup()
      resetShellStateForTests()
    }
  })
})
