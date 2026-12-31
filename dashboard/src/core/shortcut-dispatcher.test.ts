// @vitest-environment jsdom
/**
 * Priority-layered keyboard shortcut dispatcher unit & regression tests.
 *
 * Locks the exact priority hierarchy:
 *   Korean IME composition (`isComposing` / `keyCode === 229`, esp. Enter & Escape) — never swallowed
 *   > modal / dialog (`'modal'`)
 *   > xterm PTY / terminal capture (`'terminal'` + `.xterm` / `.fc-pty` / `[data-shortcut-terminal="true"]`)
 *   > editable input (`INPUT` / `TEXTAREA` / `SELECT` / `[contenteditable]`)
 *   > workspace (`'workspace'`)
 *   > global (`'global'`)
 */

import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../lib/html'
import { DialogOverlay } from '../components/common/dialog'
import { QuickPeekDrawer } from '../components/primitives/quick-peek-drawer'
import { CommandPalette } from '../shell/command-palette'
import { ShortcutHelpModal } from '../shell/shortcut-help-modal'
import {
  closeCommandPalette,
  closeShortcutHelp,
  commandPaletteOpen,
  openCommandPalette,
  openShortcutHelp,
  resetShellStateForTests,
  shortcutHelpOpen,
} from '../shell/shell-state'
import { activeWorkspaceId, authSession, resetAuthStateForTests } from './auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { currentRoute, resetRouterForTests } from '../routes/router'
import { App } from '../app'
import { ConnectorTimeline } from '../workspaces/keepers/connector-timeline'
import { DocumentTabs, type DocumentTabItem } from '../workspaces/knowledge/document-tabs'
import { ModuleSummaryLayer, type ModuleSummaryInput } from '../workspaces/lanes/patchbay-module-summary'
import { useRackEscape } from '../workspaces/lanes/patchbay-rack-escape'
import {
  SHORTCUT_LAYER_ORDER,
  activeShortcutHandlerCount,
  isEditableShortcutTarget,
  isTerminalCaptureTarget,
  registerShortcutLayer,
  registeredShortcutLayers,
  resetShortcutDispatcherForTests,
  useShortcutHandler,
} from './shortcut-dispatcher'

function dispatchKey(
  target: EventTarget,
  init: KeyboardEventInit,
): KeyboardEvent {
  const event = new KeyboardEvent('keydown', {
    bubbles: true,
    cancelable: true,
    ...init,
  })
  target.dispatchEvent(event)
  return event
}

describe('shortcut-dispatcher core priority hierarchy', () => {
  beforeEach(() => {
    resetShortcutDispatcherForTests()
  })

  afterEach(() => {
    cleanup()
    resetShortcutDispatcherForTests()
    document.body.innerHTML = ''
    vi.restoreAllMocks()
  })

  it('dispatches in strict modal > terminal > workspace > global order regardless of registration order', () => {
    expect(SHORTCUT_LAYER_ORDER).toEqual(['modal', 'terminal', 'workspace', 'global'])

    const seen: string[] = []
    // Register in reverse/scrambled order: global first, modal last.
    const dGlobal = registerShortcutLayer('global', () => { seen.push('global') }, { id: 'g' })
    const dWorkspace = registerShortcutLayer('workspace', () => { seen.push('workspace') }, { id: 'w' })
    const dTerminal = registerShortcutLayer('terminal', () => { seen.push('terminal') }, { id: 't' })
    const dModal = registerShortcutLayer('modal', () => { seen.push('modal') }, { id: 'm' })

    expect(registeredShortcutLayers()).toEqual([
      { layer: 'modal', id: 'm' },
      { layer: 'terminal', id: 't' },
      { layer: 'workspace', id: 'w' },
      { layer: 'global', id: 'g' },
    ])

    dispatchKey(document.body, { key: 'k' })
    expect(seen).toEqual(['modal', 'terminal', 'workspace', 'global'])

    // Claiming via return true stops lower layers without requiring preventDefault.
    seen.length = 0
    const dTermClaim = registerShortcutLayer('terminal', () => {
      seen.push('terminal-claim')
      return true
    }, { id: 't-claim' })
    const ev = dispatchKey(document.body, { key: 'j' })
    expect(seen).toEqual(['modal', 'terminal-claim'])
    expect(ev.defaultPrevented).toBe(false)

    // Claiming via event.preventDefault() also stops lower layers.
    seen.length = 0
    dTermClaim()
    const dWsClaim = registerShortcutLayer('workspace', (event) => {
      seen.push('workspace-claim')
      event.preventDefault()
    }, { id: 'w-claim' })
    const ev2 = dispatchKey(document.body, { key: '/' })
    expect(seen).toEqual(['modal', 'terminal', 'workspace-claim'])
    expect(ev2.defaultPrevented).toBe(true)

    dWsClaim()
    dModal()
    dTerminal()
    dWorkspace()
    dGlobal()
    expect(activeShortcutHandlerCount()).toBe(0)
  })

  it('dispatches same-layer handlers LIFO and preserves stack order across React re-renders', () => {
    const order: string[] = []

    function StackedModals({ outerVersion }: { readonly outerVersion: number }) {
      useShortcutHandler('modal', (event) => {
        if (event.key !== 'Escape') return false
        order.push(`outer-v${outerVersion}`)
        event.preventDefault()
        return true
      }, { id: 'outer', allowInEditable: true })
      return html`<${InnerModal} />`
    }

    function InnerModal() {
      useShortcutHandler('modal', (event) => {
        if (event.key !== 'Escape') return false
        order.push('inner')
        event.preventDefault()
        return true
      }, { id: 'inner', allowInEditable: true })
      return null
    }

    // Mount two sibling modals sequentially so modal-2 sits above modal-1.
    function TwoModals({ firstVersion }: { readonly firstVersion: number }) {
      useShortcutHandler('modal', (event) => {
        if (event.key !== 'Escape') return false
        order.push(`first-v${firstVersion}`)
        event.preventDefault()
        return true
      }, { id: 'first', allowInEditable: true })
      return null
    }
    function SecondModal() {
      useShortcutHandler('modal', (event) => {
        if (event.key !== 'Escape') return false
        order.push('second')
        event.preventDefault()
        return true
      }, { id: 'second', allowInEditable: true })
      return null
    }

    const firstView = render(html`<${TwoModals} firstVersion=${1} />`)
    const secondView = render(html`<${SecondModal} />`)

    dispatchKey(document.body, { key: 'Escape' })
    expect(order).toEqual(['second'])

    // Re-rendering the earlier modal MUST NOT move it above the later modal.
    order.length = 0
    firstView.rerender(html`<${TwoModals} firstVersion=${2} />`)
    dispatchKey(document.body, { key: 'Escape' })
    expect(order).toEqual(['second'])

    // After the topmost modal unmounts, the earlier modal receives Escape with its fresh closure.
    order.length = 0
    secondView.unmount()
    dispatchKey(document.body, { key: 'Escape' })
    expect(order).toEqual(['first-v2'])

    firstView.unmount()
    const nested = render(html`<${StackedModals} outerVersion=${1} />`)
    nested.unmount()
    expect(activeShortcutHandlerCount()).toBe(0)
  })

  it('never swallows Korean IME composition Enter or Escape (isComposing and legacy keyCode 229) on ANY layer', () => {
    const called = vi.fn()
    const dModal = registerShortcutLayer('modal', called, { allowInEditable: true })
    const dTerminal = registerShortcutLayer('terminal', called, { allowInEditable: true, allowWhenModalOpen: true })
    const dWorkspace = registerShortcutLayer('workspace', called, { allowInEditable: true, allowWhenModalOpen: true })
    const dGlobal = registerShortcutLayer('global', called, { allowInEditable: true, allowWhenModalOpen: true })

    const input = document.createElement('input')
    document.body.appendChild(input)
    input.focus()

    for (const key of ['Enter', 'Escape', '한', 'k']) {
      const evStandard = dispatchKey(input, { key, isComposing: true })
      expect(evStandard.defaultPrevented).toBe(false)

      const evSafariLegacy = dispatchKey(input, { key, keyCode: 229 })
      expect(evSafariLegacy.defaultPrevented).toBe(false)

      const evModLegacy = dispatchKey(input, { key, metaKey: true, keyCode: 229 })
      expect(evModLegacy.defaultPrevented).toBe(false)
    }

    expect(called).not.toHaveBeenCalled()

    // Once composition commits, the modal handler fires normally.
    const evCommitted = dispatchKey(input, { key: 'Escape', isComposing: false })
    expect(called).toHaveBeenCalledTimes(4)
    expect(evCommitted.defaultPrevented).toBe(false)

    dModal()
    dTerminal()
    dWorkspace()
    dGlobal()
  })

  it('enforces xterm PTY / terminal capture above workspace & global while keeping modal above terminal', () => {
    const log: string[] = []

    const xtermRoot = document.createElement('div')
    xtermRoot.className = 'xterm'
    const xtermTextarea = document.createElement('textarea')
    xtermTextarea.className = 'xterm-helper-textarea'
    xtermRoot.appendChild(xtermTextarea)
    document.body.appendChild(xtermRoot)

    const ptyRoot = document.createElement('div')
    ptyRoot.className = 'fc-pty'
    const ptyButton = document.createElement('button')
    ptyRoot.appendChild(ptyButton)
    document.body.appendChild(ptyRoot)

    expect(isTerminalCaptureTarget(xtermTextarea)).toBe(true)
    expect(isTerminalCaptureTarget(ptyButton)).toBe(true)
    expect(isTerminalCaptureTarget(document.body)).toBe(false)

    const dGlobal = registerShortcutLayer('global', (event) => {
      log.push(`global:${event.key}`)
      event.preventDefault()
    }, { allowInEditable: true })
    const dWorkspace = registerShortcutLayer('workspace', (event) => {
      log.push(`workspace:${event.key}`)
      event.preventDefault()
    }, { allowInEditable: true })
    const dTerminal = registerShortcutLayer('terminal', (event) => {
      if (event.shiftKey && event.key === 'Escape') {
        log.push('terminal:shift-escape')
        event.preventDefault()
        return true
      }
      if (isTerminalCaptureTarget(event.target)) {
        log.push(`terminal:pass-${event.key}`)
        return true // absorb without preventDefault so xterm receives the keystroke
      }
      return false
    })

    // Inside .xterm helper textarea, Ctrl+K, j, and Escape stay in terminal (never workspace/global).
    xtermTextarea.focus()
    const ctrlK = dispatchKey(xtermTextarea, { key: 'k', ctrlKey: true })
    expect(ctrlK.defaultPrevented).toBe(false)
    expect(log).toEqual(['terminal:pass-k'])

    log.length = 0
    const shiftEsc = dispatchKey(xtermTextarea, { key: 'Escape', shiftKey: true })
    expect(shiftEsc.defaultPrevented).toBe(true)
    expect(log).toEqual(['terminal:shift-escape'])

    // Even WITHOUT a registered terminal handler, DOM terminal targets suppress workspace & global.
    dTerminal()
    log.length = 0
    const ptyKey = dispatchKey(ptyButton, { key: '1' })
    expect(ptyKey.defaultPrevented).toBe(false)
    expect(log).toEqual([])

    // Opening a modal dialog beats terminal capture: modal Escape closes the modal.
    const dTerminal2 = registerShortcutLayer('terminal', () => {
      log.push('terminal')
      return true
    })
    const dModal = registerShortcutLayer('modal', (event) => {
      if (event.key === 'Escape') {
        log.push('modal:close')
        event.preventDefault()
        return true
      }
      return false
    }, { allowInEditable: true })

    const modalEl = document.createElement('div')
    modalEl.setAttribute('role', 'dialog')
    modalEl.setAttribute('aria-modal', 'true')
    document.body.appendChild(modalEl)

    log.length = 0
    const modalEsc = dispatchKey(xtermTextarea, { key: 'Escape' })
    expect(modalEsc.defaultPrevented).toBe(true)
    expect(log).toEqual(['modal:close'])

    modalEl.remove()
    dModal()
    dTerminal2()
    dWorkspace()
    dGlobal()
  })

  it('protects editable inputs (input, textarea, select, contenteditable) unless explicitly opted in', () => {
    const input = document.createElement('input')
    const textarea = document.createElement('textarea')
    const select = document.createElement('select')
    const editableDiv = document.createElement('div')
    editableDiv.setAttribute('contenteditable', 'true')
    const editableChild = document.createElement('span')
    editableDiv.appendChild(editableChild)
    document.body.append(input, textarea, select, editableDiv)

    expect(isEditableShortcutTarget(input)).toBe(true)
    expect(isEditableShortcutTarget(textarea)).toBe(true)
    expect(isEditableShortcutTarget(select)).toBe(true)
    expect(isEditableShortcutTarget(editableDiv)).toBe(true)
    expect(isEditableShortcutTarget(editableChild)).toBe(true)
    expect(isEditableShortcutTarget(document.body)).toBe(false)

    const wsDefault = vi.fn()
    const globalOptIn = vi.fn()
    const dWs = registerShortcutLayer('workspace', wsDefault)
    const dGlobal = registerShortcutLayer('global', globalOptIn, {
      allowInEditable: (event) => event.key === 'Escape' || ((event.metaKey || event.ctrlKey) && event.key === 'k'),
    })

    for (const target of [input, textarea, select, editableChild]) {
      dispatchKey(target, { key: 'j' })
      dispatchKey(target, { key: '/' })
    }
    expect(wsDefault).not.toHaveBeenCalled()
    expect(globalOptIn).not.toHaveBeenCalled()

    // Opted-in Escape and Cmd+K fire in editable input (when not composing).
    dispatchKey(input, { key: 'Escape' })
    dispatchKey(input, { key: 'k', metaKey: true })
    expect(globalOptIn).toHaveBeenCalledTimes(2)
    expect(wsDefault).not.toHaveBeenCalled()

    dWs()
    dGlobal()
  })

  it('automatically suppresses lower layers on both aria-modal and native <dialog open> and supports excludeModalElement', () => {
    const modalHandler = vi.fn()
    const wsHandler = vi.fn()
    const globalHandler = vi.fn()

    const ownModal = document.createElement('div')
    ownModal.setAttribute('role', 'dialog')
    ownModal.setAttribute('aria-modal', 'true')
    document.body.appendChild(ownModal)

    const dModal = registerShortcutLayer('modal', modalHandler, {
      allowInEditable: true,
      excludeModalElement: () => ownModal,
    })
    const dWs = registerShortcutLayer('workspace', wsHandler)
    const dGlobal = registerShortcutLayer('global', globalHandler)

    // Own modal is the sole modal: modalHandler runs, workspace/global are suppressed.
    dispatchKey(document.body, { key: 'Escape' })
    expect(modalHandler).toHaveBeenCalledTimes(1)
    expect(wsHandler).not.toHaveBeenCalled()
    expect(globalHandler).not.toHaveBeenCalled()

    // Native <dialog open> opens on top: even ownModal yields via excludeModalElement.
    const nativeDialog = document.createElement('dialog')
    nativeDialog.setAttribute('open', '')
    document.body.appendChild(nativeDialog)

    dispatchKey(document.body, { key: 'Escape' })
    expect(modalHandler).toHaveBeenCalledTimes(1)
    expect(wsHandler).not.toHaveBeenCalled()
    expect(globalHandler).not.toHaveBeenCalled()

    nativeDialog.remove()
    ownModal.remove()

    // No modal open: workspace and global resume.
    dispatchKey(document.body, { key: 'j' })
    expect(wsHandler).toHaveBeenCalledTimes(1)
    expect(globalHandler).toHaveBeenCalledTimes(1)

    dModal()
    dWs()
    dGlobal()
  })

  it('attaches a single lazy window listener and removes it with zero leaks on full disposal', () => {
    const addSpy = vi.spyOn(window, 'addEventListener')
    const removeSpy = vi.spyOn(window, 'removeEventListener')

    expect(activeShortcutHandlerCount()).toBe(0)

    const d1 = registerShortcutLayer('global', () => {})
    const d2 = registerShortcutLayer('workspace', () => {})
    const d3 = registerShortcutLayer('modal', () => {})

    const keydownAdds = addSpy.mock.calls.filter(([type]) => type === 'keydown')
    expect(keydownAdds).toHaveLength(1)
    expect(activeShortcutHandlerCount()).toBe(3)

    // Idempotent double-dispose does not underflow or detach prematurely.
    d2()
    d2()
    expect(activeShortcutHandlerCount()).toBe(2)
    expect(removeSpy.mock.calls.filter(([type]) => type === 'keydown')).toHaveLength(0)

    d1()
    d3()
    expect(activeShortcutHandlerCount()).toBe(0)
    expect(removeSpy.mock.calls.filter(([type]) => type === 'keydown')).toHaveLength(1)
  })

  it('safely handles re-entrant mount and unmount during dispatch without double-firing', () => {
    const newlyMountedModal = vi.fn()
    let disposeNewModal: (() => void) | undefined

    const dGlobal = registerShortcutLayer('global', () => {
      disposeNewModal = registerShortcutLayer('modal', newlyMountedModal)
      return true
    })

    dispatchKey(document.body, { key: '?' })
    expect(newlyMountedModal).not.toHaveBeenCalled()

    // Subsequent keydown reaches the newly mounted modal.
    dispatchKey(document.body, { key: 'Escape' })
    expect(newlyMountedModal).toHaveBeenCalledTimes(1)

    disposeNewModal?.()
    dGlobal()
  })
})

describe('shortcut-dispatcher screen-level priority regression locks', () => {
  beforeEach(() => {
    resetShortcutDispatcherForTests()
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRouterForTests('/lanes')
    authSession.value = makeSignedInSession({
      role: 'admin',
      workspaceId: activeWorkspaceId.peek(),
    })
  })

  afterEach(() => {
    cleanup()
    resetShortcutDispatcherForTests()
    resetShellStateForTests()
    resetAuthStateForTests()
    resetRouterForTests()
    document.body.innerHTML = ''
    vi.restoreAllMocks()
  })

  it('lets DialogOverlay modal claim Escape before Patchbay ModuleSummaryLayer tooltip (fixes capture hijack)', () => {
    const onModalClose = vi.fn()
    const onTooltipDismiss = vi.fn()
    const anchorEl = document.createElement('button')
    document.body.appendChild(anchorEl)

    const modules = new Map<string, ModuleSummaryInput>([
      [
        'mod-1',
        {
          kicker: 'Add-on',
          title: 'wkbl',
          description: 'summary',
          outPorts: [],
          inPorts: [],
          outJacks: [],
        },
      ],
    ])
    const ctx = {
      cables: [],
      states: new Map(),
      groupNameById: new Map<string, string>(),
      utilById: new Map(),
    }

    render(html`
      <div>
        <${ModuleSummaryLayer}
          shown=${{ key: 'mod-1', shelf: 'top', el: anchorEl }}
          modules=${modules}
          ctx=${ctx}
          onDismiss=${onTooltipDismiss}
        />
        <${DialogOverlay} labelledBy="modal-title" onClose=${onModalClose}>
          <h2 id="modal-title">Confirm</h2>
          <button type="button">OK</button>
        <//>
      </div>
    `)

    fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
    expect(onModalClose).toHaveBeenCalledTimes(1)
    expect(onTooltipDismiss).not.toHaveBeenCalled()
  })

  it('keeps ConnectorTimeline filter panel open when a modal dialog handles Escape', () => {
    const onModalClose = vi.fn()
    const view = render(html`
      <div>
        <${ConnectorTimeline}
          sources=${[
            { name: 'alpha', connections: [{ providerId: 'slack', providerLabel: 'Slack', state: { kind: 'on' } }] },
          ]}
          rows=${[]}
          sourcesReady=${true}
          renderResult=${() => null}
        />
      </div>
    `)

    fireEvent.click(view.getByRole('button', { name: 'Keeper' }))
    expect(view.container.querySelector('.ct-panel')).not.toBeNull()

    // Simulate a modal dialog open in the DOM (registered on the 'modal' layer) without firing focusin.
    const modalEl = document.createElement('div')
    modalEl.setAttribute('role', 'dialog')
    modalEl.setAttribute('aria-modal', 'true')
    document.body.appendChild(modalEl)
    const disposeModal = registerShortcutLayer('modal', (event) => {
      if (event.key !== 'Escape') return false
      event.preventDefault()
      onModalClose()
      return true
    }, { id: 'test-modal', allowInEditable: true })

    try {
      expect(view.container.querySelector('.ct-panel')).not.toBeNull()
      fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
      expect(onModalClose).toHaveBeenCalledTimes(1)
      expect(view.container.querySelector('.ct-panel')).not.toBeNull()
    } finally {
      disposeModal()
      modalEl.remove()
    }

    // Once the modal closes, Escape closes the ConnectorTimeline filter panel normally.
    fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
    expect(view.container.querySelector('.ct-panel')).toBeNull()
  })

  it('never swallows Korean IME composing Enter or Escape inside CommandPalette, ShortcutHelpModal, or QuickPeekDrawer', async () => {
    const onDrawerClose = vi.fn()
    const view = render(html`
      <div>
        <${QuickPeekDrawer} open=${true} mode="push" title="Inspector" onClose=${onDrawerClose}>
          <div>details</div>
        <//>
        <${CommandPalette} />
        <${ShortcutHelpModal} workspace="keepers" />
      </div>
    `)

    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    const cmdInput = view.getByRole('combobox', { name: '명령 검색' })
    cmdInput.focus()

    // Hangul composition Enter and Escape (standard + legacy keyCode 229) must NOT execute or close.
    for (const init of [
      { key: 'Enter', isComposing: true },
      { key: 'Enter', keyCode: 229 },
      { key: 'Escape', isComposing: true },
      { key: 'Escape', keyCode: 229 },
    ]) {
      const ev = dispatchKey(cmdInput, init)
      expect(ev.defaultPrevented).toBe(false)
      expect(commandPaletteOpen.peek()).toBe(true)
      expect(onDrawerClose).not.toHaveBeenCalled()
    }

    await act(async () => {
      closeCommandPalette()
      openShortcutHelp()
      await Promise.resolve()
    })
    const helpInput = view.getByTestId('shortcut-help-filter')
    helpInput.focus()

    for (const init of [
      { key: 'Enter', isComposing: true },
      { key: 'Enter', keyCode: 229 },
      { key: 'Escape', isComposing: true },
      { key: 'Escape', keyCode: 229 },
    ]) {
      const ev = dispatchKey(helpInput, init)
      expect(ev.defaultPrevented).toBe(false)
      expect(shortcutHelpOpen.peek()).toBe(true)
      expect(onDrawerClose).not.toHaveBeenCalled()
    }

    await act(async () => {
      closeShortcutHelp()
      await Promise.resolve()
    })

    // QuickPeekDrawer alone also respects Hangul composing Escape.
    for (const init of [
      { key: 'Escape', isComposing: true },
      { key: 'Escape', keyCode: 229 },
    ]) {
      const ev = dispatchKey(document.body, init)
      expect(ev.defaultPrevented).toBe(false)
      expect(onDrawerClose).not.toHaveBeenCalled()
    }

    // Committed Escape closes QuickPeekDrawer cleanly.
    fireEvent.keyDown(document.body, { key: 'Escape' })
    expect(onDrawerClose).toHaveBeenCalledTimes(1)
  })

  it('blocks DocumentTabs Alt+[/]/W and App global shortcuts while focus is inside xterm PTY capture', async () => {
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

    const onSelect = vi.fn()
    const onClose = vi.fn()
    const tabs: readonly DocumentTabItem[] = [
      { id: 'doc-1', kind: 'wiki', title: 'Alpha' },
      { id: 'doc-2', kind: 'wiki', title: 'Beta' },
    ]

    try {
      let view!: ReturnType<typeof render>
      await act(async () => {
        view = render(html`
          <div>
            <${App} />
            <${DocumentTabs} tabs=${tabs} activeId="doc-1" onSelect=${onSelect} onClose=${onClose} />
            <div className="xterm">
              <textarea className="xterm-helper-textarea" data-testid="xterm-input" />
            </div>
          </div>
        `)
        await Promise.resolve()
      })

      const xtermInput = view.getByTestId('xterm-input')
      xtermInput.focus()

      // Terminal capture prevents App global shortcuts (Cmd/Ctrl+K, Cmd/Ctrl+T, 1-6, ?, b, i)
      // AND workspace shortcuts (Alt+[, Alt+], Alt+W) from hijacking PTY keystrokes.
      await act(async () => {
        expect(dispatchKey(xtermInput, { key: 'k', ctrlKey: true }).defaultPrevented).toBe(false)
        expect(dispatchKey(xtermInput, { key: 'k', metaKey: true }).defaultPrevented).toBe(false)
        expect(dispatchKey(xtermInput, { key: 't', ctrlKey: true }).defaultPrevented).toBe(false)
        expect(dispatchKey(xtermInput, { key: '2', code: 'Digit2' }).defaultPrevented).toBe(false)
        expect(dispatchKey(xtermInput, { key: '?', code: 'Slash', shiftKey: true }).defaultPrevented).toBe(false)
        expect(dispatchKey(xtermInput, { key: ']', code: 'BracketRight', altKey: true }).defaultPrevented).toBe(false)
        expect(dispatchKey(xtermInput, { key: 'w', code: 'KeyW', altKey: true }).defaultPrevented).toBe(false)
        await Promise.resolve()
      })

      expect(commandPaletteOpen.peek()).toBe(false)
      expect(shortcutHelpOpen.peek()).toBe(false)
      expect(currentRoute.peek().path).toBe('/lanes')
      expect(onSelect).not.toHaveBeenCalled()
      expect(onClose).not.toHaveBeenCalled()

      // Outside xterm, DocumentTabs Alt+] and Alt+W work normally.
      document.body.focus()
      fireEvent.keyDown(document.body, { key: ']', code: 'BracketRight', altKey: true })
      expect(onSelect).toHaveBeenCalledWith('doc-2')
      fireEvent.keyDown(document.body, { key: 'w', code: 'KeyW', altKey: true })
      expect(onClose).toHaveBeenCalledWith('doc-1')
    } finally {
      fetchSpy.mockRestore()
    }
  })

  it('unstacks QuickPeekDrawer mode="overlay" + CommandPalette / ShortcutHelpModal LIFO on Escape and blocks z behind foreground modal', async () => {
    const onDrawerClose = vi.fn()
    const view = render(html`
      <div>
        <${QuickPeekDrawer} open=${true} mode="overlay" title="Overlay Inspector" onClose=${onDrawerClose}>
          <div>details</div>
        <//>
        <${CommandPalette} />
        <${ShortcutHelpModal} workspace="keepers" />
      </div>
    `)

    const drawer = view.getByRole('dialog', { name: 'Overlay Inspector' })
    const widthBefore = drawer.getAttribute('data-wide')

    // Open CommandPalette over overlay QuickPeekDrawer: first Escape closes CommandPalette,
    // `z` does NOT widen the background drawer, and second Escape closes QuickPeekDrawer.
    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(true)

    fireEvent.keyDown(document.body, { key: 'z', code: 'KeyZ' })
    expect(drawer.getAttribute('data-wide')).toBe(widthBefore)

    await act(async () => {
      fireEvent.keyDown(document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(false)
    expect(onDrawerClose).not.toHaveBeenCalled()

    // Open ShortcutHelpModal over overlay QuickPeekDrawer: `?` and Escape close ShortcutHelpModal first.
    await act(async () => {
      openShortcutHelp()
      await Promise.resolve()
    })
    expect(shortcutHelpOpen.peek()).toBe(true)

    await act(async () => {
      fireEvent.keyDown(document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(shortcutHelpOpen.peek()).toBe(false)
    expect(onDrawerClose).not.toHaveBeenCalled()

    // Now QuickPeekDrawer overlay is topmost: Escape closes it cleanly.
    await act(async () => {
      fireEvent.keyDown(document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(onDrawerClose).toHaveBeenCalledTimes(1)
  })

  it('unstacks DialogOverlay underneath a foreground excludeModalElement modal cleanly on sequential Escape', async () => {
    const onBaseClose = vi.fn()
    render(html`
      <div>
        <${DialogOverlay} labelledBy="base-modal-title" onClose=${onBaseClose}>
          <h2 id="base-modal-title">Base Dialog</h2>
          <button type="button">Base Action</button>
        <//>
        <${CommandPalette} />
      </div>
    `)

    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(true)

    // First Escape closes foreground CommandPalette while keeping base DialogOverlay open.
    await act(async () => {
      fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(false)
    expect(onBaseClose).not.toHaveBeenCalled()

    // Second Escape closes the now-topmost DialogOverlay.
    await act(async () => {
      fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(onBaseClose).toHaveBeenCalledTimes(1)
  })

  it('closes foreground CommandPalette before background Patchbay preset sheet on Escape', async () => {
    const onSheetClose = vi.fn()
    const panelRef = { current: null as HTMLDivElement | null }

    function PresetSheetHarness() {
      useRackEscape({
        yields: false,
        presetSheet: {
          opened: true,
          goalChoices: new Map(),
          selectGoal: vi.fn(),
          mode: 'overwrite',
          setMode: vi.fn(),
          choices: new Map(),
          setChoices: vi.fn(),
          progress: null,
          setProgress: vi.fn(),
          error: null,
          setError: vi.fn(),
          panelRef,
          open: vi.fn(),
          close: onSheetClose,
          reset: vi.fn(),
        },
        keeperCard: { id: 'kc', open: false, close: vi.fn() },
        focus: {
          armedOutJack: null,
          dropCable: vi.fn(),
          selectedCableId: null,
          pinnedFlowId: null,
        } as unknown as Parameters<typeof useRackEscape>[0]['focus'],
        dismissCableSettings: vi.fn(),
        desk: { confirmsDelete: false, dropDelete: vi.fn() } as unknown as Parameters<typeof useRackEscape>[0]['desk'],
        forms: {
          rename: null,
          newPatch: null,
          newGroup: null,
          setNewPatch: vi.fn(),
          closeRename: vi.fn(),
          closeNewGroup: vi.fn(),
          closeWalk: vi.fn(),
        } as unknown as Parameters<typeof useRackEscape>[0]['forms'],
        walkFormOpen: false,
        practising: false,
        leaveSandbox: null,
        fullscreen: false,
        closeFullscreen: vi.fn(),
      })
      return html`
        <dialog open=${true} role="dialog" aria-modal="true" aria-label="Preset Sheet">
          <div ref=${panelRef}>Preset Body</div>
        </dialog>
      `
    }

    render(html`
      <div>
        <${PresetSheetHarness} />
        <${CommandPalette} />
      </div>
    `)

    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(true)

    // First Escape closes foreground CommandPalette, NOT the background Patchbay preset sheet.
    await act(async () => {
      fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(false)
    expect(onSheetClose).not.toHaveBeenCalled()

    // Second Escape closes the now-topmost Patchbay preset sheet.
    await act(async () => {
      fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(onSheetClose).toHaveBeenCalledTimes(1)
  })

  it('still yields stacked foreground modal + QuickPeekDrawer mode="overlay" to an unregistered native <dialog open>', async () => {
    const onDrawerClose = vi.fn()
    const view = render(html`
      <div>
        <${QuickPeekDrawer} open=${true} mode="overlay" title="Overlay Drawer" onClose=${onDrawerClose}>
          <div>drawer body</div>
        <//>
        <${CommandPalette} />
        <dialog open=${true} data-testid="unregistered-native-dialog">
          <button type="button" data-testid="native-ok">OK</button>
        </dialog>
      </div>
    `)

    await act(async () => {
      openCommandPalette()
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(true)

    // While unregistered native <dialog open> is present, both CommandPalette and QuickPeekDrawer yield.
    await act(async () => {
      fireEvent.keyDown(view.getByTestId('native-ok'), { key: 'Escape' })
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(true)
    expect(onDrawerClose).not.toHaveBeenCalled()

    // Once native <dialog> closes, Escape unstacks CommandPalette first, then QuickPeekDrawer.
    view.getByTestId('unregistered-native-dialog').removeAttribute('open')
    await act(async () => {
      fireEvent.keyDown(document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(commandPaletteOpen.peek()).toBe(false)
    expect(onDrawerClose).not.toHaveBeenCalled()

    await act(async () => {
      fireEvent.keyDown(document.body, { key: 'Escape' })
      await Promise.resolve()
    })
    expect(onDrawerClose).toHaveBeenCalledTimes(1)
  })
})
