// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
} from '../../core/auth'
import {
  registerShortcutLayer,
  resetShortcutDispatcherForTests,
} from '../../core/shortcut-dispatcher'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import {
  makePlayerSession,
  makeSignedInSession,
} from '../../test-support/auth-session'
import { setDocumentHidden } from '../../test-support/document-hidden'
import type { Connection, Target, TerminalStatus } from '../infra/workspace-pty'
import { makeRosterKeeper } from './keeper-screens.test-fixture'
import {
  decodeDockedWorkspacePool,
  evaluateDockedPtyAvailability,
  hasTerminalTargetDrifted,
  KeeperWorkbenchTerminalPane,
  type WorkspacePtyModule,
} from './keeper-workbench-terminal-pane'

function sseStreamResponse(frames: readonly string[]): {
  readonly response: Response
  readonly cancelled: () => boolean
} {
  let isCancelled = false
  const encoder = new TextEncoder()
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const frame of frames) {
        controller.enqueue(encoder.encode(frame))
      }
    },
    cancel() {
      isCancelled = true
    },
  })
  return {
    response: new Response(body, {
      status: 200,
      headers: { 'Content-Type': 'text/event-stream' },
    }),
    cancelled: () => isCancelled,
  }
}

interface PoolFixtureOverrides {
  readonly revision?: string
  readonly terminal_revision?: string
  readonly source?: string | null
  readonly observed_at?: number | null
  readonly refreshing?: boolean
  readonly operation?: { readonly phase: 'running' | 'succeeded' | 'failed' } | null
  readonly workerNull?: boolean
  readonly workerState?: string
  readonly workerName?: string
  readonly workerCurrent?: boolean
  readonly shimSource?: string
  readonly schedulerStopping?: boolean
  readonly guestState?: 'running' | 'stopped'
  readonly guestKeeper?: string
  readonly guestGeneration?: string
  readonly guestOperatorConsole?: boolean
  readonly guestTerminal?: boolean
  readonly guestUsers?: number | undefined
  readonly omitGuests?: boolean
}

function makePoolEnvelope(overrides: PoolFixtureOverrides = {}): Response {
  const {
    revision = 'rev-1',
    terminal_revision = 'term-rev-1',
    source = 'abc/clean',
    observed_at = 1788504000,
    refreshing = false,
    operation = null,
    workerNull = false,
    workerState = 'running',
    workerName = 'linux-managed',
    workerCurrent = true,
    shimSource = 'abc/clean',
    schedulerStopping = false,
    guestState = 'running',
    guestKeeper = 'alpha',
    guestGeneration = 'gen-alpha-123456',
    guestOperatorConsole = true,
    guestTerminal = false,
    guestUsers = 1,
    omitGuests = false,
  } = overrides

  const guestRow: Record<string, unknown> = {
    id: `vm-${guestKeeper}`,
    keeper: guestKeeper,
    state: guestState,
    cpus: 1,
    memory: 512 * 1024 * 1024,
    generation: guestGeneration,
    operator_console: guestOperatorConsole,
    terminal: guestTerminal,
  }
  if (guestUsers !== undefined) guestRow.users = guestUsers

  const worker = workerNull
    ? null
    : workerState === 'running'
      ? {
          name: workerName,
          state: 'running',
          local_shim: true,
          cpus: 2,
          memory: 3 * 1024 ** 3,
          disk: 16 * 1024 ** 3,
          usage: {
            cpu_percent: 10,
            memory_total: 2048,
            memory_available: 1024,
            disk_total: 8192,
            disk_available: 4096,
            max_cpus: 2,
            max_memory_mib: 1024,
            guest_cpus: 1,
            guest_memory_mib: 512,
            idle_sec: 30,
            shim_source: shimSource,
            worker_current: workerCurrent,
            scheduler: schedulerStopping
              ? { capacity: { stopping: true }, history: null }
              : { capacity: { stopping: false }, history: null },
            guests: omitGuests ? null : [guestRow],
          },
        }
      : { state: workerState, local_shim: true, name: workerName }

  return Response.json({
    schema_version: 1,
    data: {
      selection: 'default',
      endpoint: 'managed',
      revision,
      terminal_revision,
      source,
      internet: false,
      worker_memory: { mib: 3072, linux_mib: 1024, declared: false },
      refreshing,
      observed_at,
      operation,
      worker,
    },
  })
}

function makeFakePtyLoader() {
  const dispose = vi.fn()
  const key = vi.fn()
  const attach = vi.fn(
    (
      host: HTMLElement,
      _target: Target,
      update: (status: TerminalStatus) => void,
    ): Connection => {
      // Simulate xterm attaching its `.xterm` DOM subtree inside the host
      const xtermEl = document.createElement('div')
      xtermEl.className = 'xterm'
      const textarea = document.createElement('textarea')
      textarea.className = 'xterm-helper-textarea'
      xtermEl.appendChild(textarea)
      host.appendChild(xtermEl)
      update({ kind: 'ready' })
      return { dispose, key }
    },
  )
  const loadWorkspacePty = vi.fn(async (): Promise<WorkspacePtyModule> => ({ attach }))
  return { loadWorkspacePty, attach, dispose, key }
}

describe('KeeperWorkbenchTerminalPane (dual-mode read-only SSE + confirmed lazy xterm PTY)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resetShortcutDispatcherForTests()
    setDocumentHidden(false)
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resetShortcutDispatcherForTests()
    resetAuthStateForTests()
    resetShellStateForTests()
    setDocumentHidden(false)
  })

  it('defaults to read-only SSE when streamMode is live without importing workspace-pty, and cleanly pauses/aborts SSE on non-live streamModes', async () => {
    const sseSignals: AbortSignal[] = []
    let poolCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/execute-output/')) {
        if (init?.signal) sseSignals.push(init.signal)
        return sseStreamResponse([
          `data: ${JSON.stringify({
            type: 'line',
            line: { seq: 1, stream: 'stdout', text: 'hello from sandbox sse' },
          })}\n\n`,
        ]).response
      }
      if (url.includes('/api/v1/infra/sandboxes/workspace-pool')) {
        poolCalls += 1
        return makePoolEnvelope()
      }
      return Response.json({}, { status: 404 })
    }))

    const pty = makeFakePtyLoader()
    const onPromoteLive = vi.fn()
    const keeper = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })

    // 1. Mounting in `shared_snapshot` opens ZERO SSE streams & ZERO pool fetches
    const view = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${keeper}
        streamMode="shared_snapshot"
        onPromoteLive=${onPromoteLive}
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    expect(view.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    expect(view.getByTestId('workbench-terminal-pane').getAttribute('data-sse-active')).toBe('false')
    expect(view.getByTestId('workbench-terminal-stream-paused')).toBeTruthy()
    expect(sseSignals).toHaveLength(0)
    expect(poolCalls).toBe(0)
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()

    // Click-to-promote calls onPromoteLive cleanly
    fireEvent.click(view.getByTestId('workbench-terminal-promote-btn'))
    expect(onPromoteLive).toHaveBeenCalledTimes(1)

    // 2. Promoting to `live` connects read-only SSE and displays output (still 0 workspace-pty imports)
    view.rerender(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${keeper}
        streamMode="live"
        onPromoteLive=${onPromoteLive}
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    await waitFor(() => {
      expect(view.getByTestId('kst-viewport').textContent).toContain('hello from sandbox sse')
    })
    expect(sseSignals).toHaveLength(1)
    expect(sseSignals[0]!.aborted).toBe(false)
    expect(poolCalls).toBe(1)
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()

    // 3. Demoting to `paused_hidden` IMMEDIATELY aborts SSE while retaining already-received lines
    view.rerender(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${keeper}
        streamMode="paused_hidden"
        onPromoteLive=${onPromoteLive}
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    expect(sseSignals[0]!.aborted).toBe(true)
    expect(view.getByTestId('workbench-terminal-pane').getAttribute('data-sse-active')).toBe('false')
    expect(view.getByTestId('workbench-terminal-stream-paused').textContent).toContain('비활성화')
    expect(view.getByTestId('kst-viewport').textContent).toContain('hello from sandbox sse')

    // 4. `disconnected` keeps SSE paused with honest disconnected banner
    view.rerender(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${keeper}
        streamMode="disconnected"
        onPromoteLive=${onPromoteLive}
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    expect(sseSignals).toHaveLength(1)
    expect(view.getByTestId('workbench-terminal-stream-paused').textContent).toContain('Observer')
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()
  })

  it('refuses interactive PTY without importing workspace-pty for non-admin, Person/unknown Keeper, stopped VM, operator_console=false, or unconfirmed cancel', async () => {
    const requestedUrls: string[] = []
    let poolResponse: () => Response = () => makePoolEnvelope()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url.includes('/api/v1/dashboard/execute-output/')) {
        return sseStreamResponse([`data: ${JSON.stringify({ type: 'no_task' })}\n\n`]).response
      }
      if (url.includes('/api/v1/infra/sandboxes/workspace-pool')) {
        return poolResponse()
      }
      return Response.json({}, { status: 404 })
    }))

    const pty = makeFakePtyLoader()
    const operatorKeeper = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })

    // 1. Worker (non-admin) on Operator Keeper: read-only SSE allowed, ZERO workspace-pool fetch, NO interactive button
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-worker' })
    const workerView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${operatorKeeper}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    await waitFor(() => {
      expect(requestedUrls.some((u) => u.includes('/execute-output/alpha'))).toBe(true)
    })
    expect(requestedUrls.some((u) => u.includes('/workspace-pool'))).toBe(false)
    expect(workerView.queryByTestId('workbench-pty-open-btn')).toBeNull()
    expect(workerView.getByTestId('workbench-terminal-readonly-badge')).toBeTruthy()
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()
    workerView.unmount()

    // 2. Player / non-owner Worker on Person Keeper / unknown ownership: fail closed, ZERO fetches
    requestedUrls.length = 0
    authSession.value = makePlayerSession()
    const playerView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${operatorKeeper}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    expect(playerView.getByTestId('workbench-terminal-locked')).toBeTruthy()
    expect(requestedUrls).toHaveLength(0)
    playerView.unmount()

    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-bob' })
    const personKeeper = makeRosterKeeper({
      name: 'alice-bot',
      ownership: { kind: 'person', ownerAccountId: 'acct-alice' },
    })
    const personLockedView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${personKeeper}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    expect(personLockedView.getByTestId('workbench-terminal-locked')).toBeTruthy()
    expect(requestedUrls).toHaveLength(0)
    personLockedView.unmount()

    // 3. Admin on stopped VM or operator_console=false: `직접 입력` stays disabled, 0 workspace-pty imports
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin' })
    for (const overrides of [
      { guestState: 'stopped' as const },
      { guestOperatorConsole: false },
      { workerCurrent: false },
      { guestTerminal: true },
      { workerState: 'stopped' },
    ]) {
      poolResponse = () => makePoolEnvelope(overrides)
      const blockedView = render(html`
        <${KeeperWorkbenchTerminalPane}
          keeper=${operatorKeeper}
          streamMode="live"
          loadWorkspacePty=${pty.loadWorkspacePty}
        />
      `)
      await waitFor(() => {
        expect(blockedView.getByTestId('workbench-terminal-check-vm-btn').getAttribute('aria-busy')).toBe('false')
      })
      const openBtn = blockedView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement
      expect(openBtn.disabled).toBe(true)
      fireEvent.click(openBtn)
      expect(blockedView.queryByTestId('workbench-pty-review')).toBeNull()
      expect(pty.loadWorkspacePty).not.toHaveBeenCalled()
      blockedView.unmount()
    }

    // 4. Pool HTTP 500 error shows honest error ONCE without retry storm
    let errCalls = 0
    poolResponse = () => {
      errCalls += 1
      return Response.json({ error: 'pool unavailable' }, { status: 500 })
    }
    const errView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${operatorKeeper}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    await waitFor(() => {
      expect(errView.getByTestId('workbench-terminal-check-vm-btn').getAttribute('aria-busy')).toBe('false')
    })
    await new Promise((r) => setTimeout(r, 40))
    expect(errCalls).toBe(1)
    expect((errView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(true)
    errView.unmount()

    // 5. Valid managed running guest: review -> cancel NEVER imports workspace-pty
    poolResponse = () => makePoolEnvelope()
    const okView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${operatorKeeper}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
      />
    `)
    await waitFor(() => {
      expect((okView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    fireEvent.click(okView.getByTestId('workbench-pty-open-btn'))
    expect(okView.getByTestId('workbench-pty-review')).toBeTruthy()
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()

    fireEvent.click(okView.getByTestId('workbench-pty-cancel-btn'))
    expect(okView.queryByTestId('workbench-pty-review')).toBeNull()
    expect(okView.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()
  })

  it('lazily imports workspace-pty ONLY after explicit confirmation, protects terminal shortcuts, and immediately disposes PTY on unmount, Keeper switch, pagehide, sessionEpoch, permission downgrade, and revision drift', async () => {
    let poolOverrides: PoolFixtureOverrides = {}
    const sseSignals: AbortSignal[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/execute-output/')) {
        if (init?.signal) sseSignals.push(init.signal)
        return sseStreamResponse([`data: ${JSON.stringify({ type: 'no_task' })}\n\n`]).response
      }
      if (url.includes('/api/v1/infra/sandboxes/workspace-pool')) {
        return makePoolEnvelope(poolOverrides)
      }
      return Response.json({}, { status: 404 })
    }))

    const pty = makeFakePtyLoader()
    const alpha = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })
    const beta = makeRosterKeeper({ name: 'beta', ownership: { kind: 'operator' } })

    const openConfirmedShell = async (
      view: ReturnType<typeof render>,
    ) => {
      await waitFor(() => {
        expect((view.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
      })
      fireEvent.click(view.getByTestId('workbench-pty-open-btn'))
      expect(view.getByTestId('workbench-pty-review')).toBeTruthy()
      fireEvent.click(view.getByTestId('workbench-pty-confirm-btn'))
      await waitFor(() => {
        expect(view.getByTestId('workbench-pty-shell-status').textContent).toContain('직접 입력 중')
      })
    }

    // Scenario A: Explicit confirmation -> lazy import -> shortcut protection -> unmount teardown
    const workspaceShortcut = vi.fn(() => true)
    const globalShortcut = vi.fn(() => true)
    const terminalShortcut = vi.fn(() => false)
    const disposeWs = registerShortcutLayer('workspace', workspaceShortcut, { id: 'test:alt-slot' })
    const disposeGlobal = registerShortcutLayer('global', globalShortcut, { id: 'test:cmd-k' })
    const disposeTerm = registerShortcutLayer('terminal', terminalShortcut, { id: 'test:term' })
    try {
      const viewA = render(html`
        <${KeeperWorkbenchTerminalPane}
          keeper=${alpha}
          streamMode="live"
          loadWorkspacePty=${pty.loadWorkspacePty}
          poolPollIntervalMs=${60_000}
        />
      `)
      expect(pty.loadWorkspacePty).not.toHaveBeenCalled()
      await openConfirmedShell(viewA)

      expect(pty.loadWorkspacePty).toHaveBeenCalledTimes(1)
      expect(pty.attach).toHaveBeenCalledWith(
        expect.any(HTMLElement),
        {
          keeper: 'alpha',
          worker: 'linux-managed',
          generation: 'gen-alpha-123456',
          revision: 'term-rev-1',
        },
        expect.any(Function),
      )
      // Read-only SSE was aborted cleanly when entering shell
      expect(sseSignals.every((s) => s.aborted)).toBe(true)

      // Terminal host carries .fc-pty + data-shortcut-terminal="true" + .xterm child:
      // Alt+2 (workspace) and Cmd+K (global) must NEVER hijack PTY typing!
      const host = viewA.getByTestId('workbench-pty-host')
      expect(host.getAttribute('data-shortcut-terminal')).toBe('true')
      const xtermInput = host.querySelector('.xterm-helper-textarea') as HTMLTextAreaElement
      expect(xtermInput).toBeTruthy()
      xtermInput.focus()
      fireEvent.keyDown(xtermInput, { key: '2', code: 'Digit2', altKey: true })
      fireEvent.keyDown(xtermInput, { key: 'k', code: 'KeyK', metaKey: true })
      expect(workspaceShortcut).not.toHaveBeenCalled()
      expect(globalShortcut).not.toHaveBeenCalled()

      // Shift+Esc escapes focus to the disconnect button cleanly
      fireEvent.keyDown(xtermInput, { key: 'Escape', shiftKey: true })
      expect(document.activeElement).toBe(viewA.getByTestId('workbench-pty-leave-btn'))

      // Special key Ctrl+C forwards '\x03' to the active Connection
      fireEvent.click(viewA.getByRole('button', { name: 'Ctrl+C' }))
      expect(pty.key).toHaveBeenCalledWith('\x03')

      // Unmount (pane switch / unpin / clear) immediately disposes Connection
      viewA.unmount()
      expect(pty.dispose).toHaveBeenCalledTimes(1)
    } finally {
      disposeWs()
      disposeGlobal()
      disposeTerm()
    }

    // Scenario B: Keeper prop change immediately disposes Connection & never mounts stale PTY for beta
    const viewB = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)
    await openConfirmedShell(viewB)
    expect(pty.loadWorkspacePty).toHaveBeenCalledTimes(2)
    viewB.rerender(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${beta}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)
    expect(pty.dispose).toHaveBeenCalledTimes(2)
    expect(pty.loadWorkspacePty).toHaveBeenCalledTimes(2)
    expect(viewB.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    viewB.unmount()

    // Scenario C: `pagehide` immediately disposes Connection
    const viewC = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)
    await openConfirmedShell(viewC)
    act(() => { window.dispatchEvent(new Event('pagehide')) })
    expect(pty.dispose).toHaveBeenCalledTimes(3)
    expect(viewC.getByTestId('workbench-pty-closed-reason').textContent).toContain('화면을 벗어나')
    viewC.unmount()

    // Scenario D: `sessionEpoch` bump immediately disposes Connection & exits shell
    const viewD = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)
    await openConfirmedShell(viewD)
    act(() => { bumpSessionEpoch() })
    expect(pty.dispose).toHaveBeenCalledTimes(4)
    expect(viewD.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    viewD.unmount()

    // Scenario E: Mid-session permission downgrade (Admin -> Worker) immediately disposes Connection
    const viewE = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)
    await openConfirmedShell(viewE)
    act(() => {
      authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-admin' })
    })
    expect(pty.dispose).toHaveBeenCalledTimes(5)
    expect(viewE.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    viewE.unmount()

    // Scenario E2: Mid-session account switch (Admin A -> Admin B) immediately disposes Connection
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin' })
    const viewE2 = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)
    await openConfirmedShell(viewE2)
    act(() => {
      authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin-2' })
    })
    expect(pty.dispose).toHaveBeenCalledTimes(6)
    expect(viewE2.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    viewE2.unmount()

    // Scenario F: Drift poll preserves own active session (`guestTerminal: true`) AND
    // absent measurement (`{ worker: null, refreshing: true }` during verify/probe or
    // omitted guest row), then IMMEDIATELY disposes Connection when `terminal_revision` drifts!
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin' })
    poolOverrides = {}
    const viewF = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${35}
      />
    `)
    await openConfirmedShell(viewF)
    // Next poll shows our own terminal active (`guestTerminal: true`) -> must NOT tear down!
    poolOverrides = { guestTerminal: true }
    await act(async () => { await new Promise((r) => setTimeout(r, 70)) })
    expect(pty.dispose).toHaveBeenCalledTimes(6)
    expect(viewF.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('shell')

    // Subsequent poll during worker `verify` / `probe` returns `{ worker: null, refreshing: true }`
    // -> absent measurement cannot establish that the VM ended, so shell MUST stay connected!
    poolOverrides = { workerNull: true, refreshing: true, observed_at: null }
    await act(async () => { await new Promise((r) => setTimeout(r, 70)) })
    expect(pty.dispose).toHaveBeenCalledTimes(6)
    expect(viewF.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('shell')

    // Now revision drifts -> MUST dispose immediately and exit to watch with honest notice!
    poolOverrides = { terminal_revision: 'term-rev-2', guestTerminal: true }
    await waitFor(() => {
      expect(pty.dispose).toHaveBeenCalledTimes(7)
    })
    expect(viewF.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    expect(viewF.getByTestId('workbench-terminal-teardown-notice').textContent).toContain('변경되어')
    viewF.unmount()
  })

  it('strictly decodes workspace-pool payloads and detects worker, generation, revision, and operator_console drift', () => {
    expect(() => decodeDockedWorkspacePool(null)).toThrow()
    expect(() => decodeDockedWorkspacePool({ selection: 'bogus', revision: 'r1' })).toThrow()

    const baseRaw = {
      selection: 'default',
      revision: 'r1',
      terminal_revision: 'tr1',
      source: 's1',
      observed_at: 100,
      refreshing: false,
      operation: null,
      worker: {
        state: 'running',
        name: 'worker-a',
        local_shim: true,
        usage: {
          shim_source: 's1',
          worker_current: true,
          guests: [
            {
              keeper: 'alpha',
              state: 'running',
              id: 'vm-1',
              generation: 'gen-1',
              users: 1,
              operator_console: true,
              terminal: false,
            },
          ],
        },
      },
    }
    const snap = decodeDockedWorkspacePool(baseRaw)
    const avail = evaluateDockedPtyAvailability('alpha', snap, null)
    expect(avail).toEqual({
      kind: 'ready',
      guestId: 'vm-1',
      target: { keeper: 'alpha', worker: 'worker-a', generation: 'gen-1', revision: 'tr1' },
    })
    if (avail.kind !== 'ready') throw new Error('expected ready')

    expect(hasTerminalTargetDrifted(avail.target, snap)).toBe(false)
    // Revision drift
    expect(hasTerminalTargetDrifted(avail.target, { ...snap, terminalRevision: 'tr2' })).toBe(true)
    // Worker rename drift
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: { ...snap.worker!, name: 'worker-b' },
    })).toBe(true)
    // Worker stopped drift
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: { ...snap.worker!, state: 'stopped' },
    })).toBe(true)
    // Generation drift
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: {
        ...snap.worker!,
        guests: [{ ...snap.worker!.guests![0]!, generation: 'gen-2' }],
      },
    })).toBe(true)
    // operator_console revoked
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: {
        ...snap.worker!,
        guests: [{ ...snap.worker!.guests![0]!, operatorConsole: false }],
      },
    })).toBe(true)
    // Explicit stopped row for the pinned generation -> drifts immediately
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: {
        ...snap.worker!,
        guests: [{ ...snap.worker!.guests![0]!, state: 'stopped' }],
      },
    })).toBe(true)
    // Absent measurement (`worker: null` during verify/probe, `unavailable`, or omitted guest row)
    // does NOT falsely tear down a healthy open shell!
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      refreshing: true,
      observedAt: null,
      worker: null,
    })).toBe(false)
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: { ...snap.worker!, guests: [] },
    })).toBe(false)
    expect(hasTerminalTargetDrifted(avail.target, {
      ...snap,
      worker: { ...snap.worker!, state: 'unavailable', guests: null },
    })).toBe(false)
  })

  it('follows up async workspace-pool probes on cold open and after shell disconnect, and recovers cleanly from non-controller AbortError', async () => {
    const poolUrls: string[] = []
    let poolStep = 0
    let poolResponder: (url: string, step: number) => Promise<Response> | Response = () => makePoolEnvelope()

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/execute-output/')) {
        return sseStreamResponse([`data: ${JSON.stringify({ type: 'no_task' })}\n\n`]).response
      }
      if (url.includes('/api/v1/infra/sandboxes/workspace-pool')) {
        poolUrls.push(url)
        poolStep += 1
        return poolResponder(url, poolStep)
      }
      return Response.json({}, { status: 404 })
    }))

    const pty = makeFakePtyLoader()
    const alpha = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })

    // 1. Cold open: server returns `{ refreshing: true, worker: null, observed_at: null }` first,
    //    must show honest in-progress message (NOT false "no running worker"), then follow up and settle ready.
    let releaseColdFollowUp!: () => void
    const coldFollowUpGate = new Promise<void>((resolve) => { releaseColdFollowUp = resolve })
    poolResponder = async (_url, step) => {
      if (step === 1) {
        return makePoolEnvelope({ refreshing: true, workerNull: true, observed_at: null })
      }
      await coldFollowUpGate
      return makePoolEnvelope({ refreshing: false, observed_at: 1788504100 })
    }

    const coldView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
        poolProbePollIntervalMs=${25}
      />
    `)

    await waitFor(() => {
      expect(coldView.getByTestId('workbench-terminal-pane').textContent).toContain('워커 상태를 확인하고 있습니다.')
    })
    expect(coldView.getByTestId('workbench-terminal-pane').textContent).not.toContain('실행 중인 관리 Firecracker 워커가 없습니다.')
    expect((coldView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(true)

    await waitFor(() => expect(poolUrls).toHaveLength(2))
    expect(poolUrls[1]).not.toContain('refresh=1')
    await act(async () => { releaseColdFollowUp() })

    await waitFor(() => {
      expect((coldView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    // Once settled (`refreshing: false`), probe polling MUST stop
    await act(async () => { await new Promise((r) => setTimeout(r, 70)) })
    expect(poolUrls).toHaveLength(2)

    // 2. Post-shell `연결 종료`: `?refresh=1` returns stale `{ refreshing: true, observed_at: 1788504100, guestTerminal: true }`
    //    -> must automatically poll until settled `{ refreshing: false, observed_at: 1788504200, guestTerminal: false }`
    //    and re-enable `직접 입력` without requiring a manual second click!
    fireEvent.click(coldView.getByTestId('workbench-pty-open-btn'))
    fireEvent.click(coldView.getByTestId('workbench-pty-confirm-btn'))
    await waitFor(() => {
      expect(coldView.getByTestId('workbench-pty-shell-status').textContent).toContain('직접 입력 중')
    })

    let releaseLeaveFollowUp!: () => void
    const leaveFollowUpGate = new Promise<void>((resolve) => { releaseLeaveFollowUp = resolve })
    poolResponder = async (url, step) => {
      if (url.includes('refresh=1') || step === 3) {
        return makePoolEnvelope({ refreshing: true, observed_at: 1788504100, guestTerminal: true })
      }
      await leaveFollowUpGate
      return makePoolEnvelope({ refreshing: false, observed_at: 1788504200, guestTerminal: false })
    }

    fireEvent.click(coldView.getByTestId('workbench-pty-leave-btn'))
    expect(pty.dispose).toHaveBeenCalledTimes(1)

    await waitFor(() => {
      expect(coldView.getByTestId('workbench-terminal-pane').textContent).toContain('연결 종료 후 워커 상태를 다시 확인하고 있습니다.')
      expect((coldView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(true)
    })

    await waitFor(() => expect(poolUrls).toHaveLength(4))
    expect(poolUrls[2]).toContain('refresh=1')
    expect(poolUrls[3]).not.toContain('refresh=1')

    await act(async () => { releaseLeaveFollowUp() })
    await waitFor(() => {
      expect((coldView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    await act(async () => { await new Promise((r) => setTimeout(r, 70)) })
    expect(poolUrls).toHaveLength(4)
    coldView.unmount()

    // 3. Non-controller AbortError on `workspace-pool`: must clear `loading: false`,
    //    surface honest error, and keep `VM 상태 확인` enabled for manual retry!
    poolUrls.length = 0
    poolStep = 0
    poolResponder = (_url, step) => {
      if (step === 1) {
        return Promise.reject(new DOMException('transport aborted externally', 'AbortError'))
      }
      return makePoolEnvelope({ refreshing: false, observed_at: 1788504300 })
    }

    const abortView = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${alpha}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
        poolProbePollIntervalMs=${25}
      />
    `)

    await waitFor(() => {
      const checkBtn = abortView.getByTestId('workbench-terminal-check-vm-btn') as HTMLButtonElement
      expect(checkBtn.disabled).toBe(false)
      expect(checkBtn.getAttribute('aria-busy')).toBe('false')
      expect(abortView.getByTestId('workbench-terminal-pane').textContent).toContain('워커 상태를 읽지 못했습니다.')
    })

    // Manual retry via `VM 상태 확인` recovers cleanly!
    fireEvent.click(abortView.getByTestId('workbench-terminal-check-vm-btn'))
    await waitFor(() => {
      expect((abortView.getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    expect(poolUrls).toHaveLength(2)
    abortView.unmount()
  })

  it('cancels the review card on Escape restoring focus to start button, ignores IME Escape, and renders one unified bar in shell mode', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/dashboard/execute-output/')) {
        return sseStreamResponse([`data: ${JSON.stringify({ type: 'no_task' })}\n\n`]).response
      }
      if (url.includes('/api/v1/infra/sandboxes/workspace-pool')) {
        return makePoolEnvelope()
      }
      return Response.json({}, { status: 404 })
    }))

    const pty = makeFakePtyLoader()
    const keeper = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })
    const view = render(html`
      <${KeeperWorkbenchTerminalPane}
        keeper=${keeper}
        streamMode="live"
        loadWorkspacePty=${pty.loadWorkspacePty}
        poolPollIntervalMs=${60_000}
      />
    `)

    const openBtn = await waitFor(() => {
      const btn = view.getByTestId('workbench-pty-open-btn') as HTMLButtonElement
      expect(btn.disabled).toBe(false)
      return btn
    })

    // Open review -> IME Escape does NOT cancel
    fireEvent.click(openBtn)
    const review = view.getByTestId('workbench-pty-review')
    expect(document.activeElement).toBe(view.getByTestId('workbench-pty-cancel-btn'))
    fireEvent.keyDown(review, { key: 'Escape', isComposing: true })
    expect(view.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('review')

    // Real Escape cancels review -> returns to watch and restores focus to startBtnRef
    fireEvent.keyDown(review, { key: 'Escape' })
    expect(view.getByTestId('workbench-terminal-pane').getAttribute('data-screen')).toBe('watch')
    expect(document.activeElement).toBe(view.getByTestId('workbench-pty-open-btn'))
    expect(pty.loadWorkspacePty).not.toHaveBeenCalled()

    // Confirm into shell -> renders a single consolidated .kp-wb-term-bar with both path and leave action
    fireEvent.click(view.getByTestId('workbench-pty-open-btn'))
    fireEvent.click(view.getByTestId('workbench-pty-confirm-btn'))
    await waitFor(() => {
      expect(view.getByTestId('workbench-pty-shell-status').textContent).toContain('직접 입력 중')
    })
    const bars = view.container.querySelectorAll('.kp-wb-term-bar')
    expect(bars).toHaveLength(1)
    expect(bars[0]!.getAttribute('data-testid')).toBe('workbench-pty-target-bar')
    expect(bars[0]!.textContent).toContain('linux-managed')
    expect(bars[0]!.querySelector('[data-testid="workbench-pty-leave-btn"]')).not.toBeNull()
  })
})
