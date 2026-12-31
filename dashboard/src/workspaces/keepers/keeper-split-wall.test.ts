// @vitest-environment jsdom

import { Profiler } from 'react'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { signal } from '@preact/signals-react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { getActiveViewStreamKey } from '../../core/view-stream-slot'
import { html } from '../../lib/html'
import { resetRouterForTests } from '../../routes/router'
import { pendingApprovals, pendingGateApprovals, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { runStarted } from '../../test-support/keeper-run-frames'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import {
  NO_FLEET_TURN_PREVIEWS,
  retainFleetTurnPreview,
  type FleetTurnPreviews,
} from './fleet-turn-previews'
import { KeepersWorkspace } from './index'
import {
  KeeperSplitWall,
  resolveSplitWallSubmitMode,
  SplitWallTile,
} from './keeper-split-wall'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'
import type { KeeperActiveTurn, KeeperActiveTurnPreview } from './types'

const VALID_TURN_UUID = '0190a3e2-7b1c-4d2e-9f00-123456789abc'

function makePreview(overrides: Partial<KeeperActiveTurnPreview> = {}): KeeperActiveTurnPreview {
  return {
    status_text: 'streaming response',
    activity: 'streaming',
    open_activities: [{ kind: 'response', channel: 'text', started_at_unix: 100, since_unix: 101 }],
    preparation: null,
    work_context: null,
    text_tail: 'Initial live tail',
    last_tool: null,
    last_failure: null,
    runtime_id: 'claude-code',
    updated_at_unix: 105,
    revision: 1,
    ...overrides,
  }
}

function makeTurn(overrides: Partial<KeeperActiveTurn> = {}): KeeperActiveTurn {
  return {
    lane: 'autonomous',
    interrupt_token: VALID_TURN_UUID,
    owner_key: 'owner-1',
    started_at_unix: 100,
    preview_observed_through: 1,
    preview: makePreview(),
    ...overrides,
  }
}

describe('KeeperSplitWall & SplitWallTile', () => {
  setUpKeeperScreens()

  beforeEach(() => {
    sessionStorage.clear()
    localStorage.clear()
    viewportWidth.value = 1440
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(260)
  })

  afterEach(() => {
    cleanup()
    sessionStorage.clear()
    localStorage.clear()
    resetRouterForTests()
  })

  it('resolves submit modes cleanly for queue, autonomous steer, maintenance refusal, and unconfirmed token refusal', () => {
    expect(resolveSplitWallSubmitMode({
      intent: 'queue',
      activeTurn: makeTurn({ lane: 'maintenance' }),
      controlToken: null,
    })).toEqual({ kind: 'send', mode: { kind: 'queue' } })

    expect(resolveSplitWallSubmitMode({
      intent: 'steer',
      activeTurn: makeTurn({ lane: 'autonomous', interrupt_token: VALID_TURN_UUID }),
      controlToken: 'ctrl-1',
    })).toEqual({
      kind: 'send',
      mode: {
        kind: 'steer',
        controlToken: 'ctrl-1',
        target: { kind: 'autonomous_turn', interruptToken: VALID_TURN_UUID },
      },
    })

    expect(resolveSplitWallSubmitMode({
      intent: 'steer',
      activeTurn: makeTurn({ lane: 'maintenance', interrupt_token: VALID_TURN_UUID }),
      controlToken: 'ctrl-1',
    }).kind).toBe('refuse')

    expect(resolveSplitWallSubmitMode({
      intent: 'steer',
      activeTurn: makeTurn({ lane: 'autonomous', interrupt_token: 'not-a-uuid' }),
      controlToken: 'ctrl-1',
    }).kind).toBe('refuse')

    expect(resolveSplitWallSubmitMode({
      intent: 'steer',
      activeTurn: makeTurn({ lane: 'autonomous', interrupt_token: VALID_TURN_UUID }),
      controlToken: null,
    }).kind).toBe('refuse')

    // Idle Keeper queues cleanly even on ⌘↵
    expect(resolveSplitWallSubmitMode({
      intent: 'steer',
      activeTurn: null,
      controlToken: 'ctrl-1',
    })).toEqual({ kind: 'send', mode: { kind: 'queue' } })
  })

  it('isolates per-tile turn preview subscriptions via useComputed so frames for Keeper A never re-render tiles B–D', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const keepers = ['alpha', 'beta', 'gamma', 'delta'].map((name) =>
      makeRosterKeeper({
        name,
        active_turn: makeTurn({ owner_key: `owner-${name}`, preview: makePreview({ text_tail: `${name} initial`, revision: 1 }) }),
      }),
    )
    const renderCounts = new Map<string, number>()
    const onUnpin = vi.fn()
    const onOpenFullChat = vi.fn()
    const onMutated = vi.fn()

    const view = render(html`
      <div>
        ${keepers.map((k) => html`
          <${Profiler}
            key=${k.name}
            id=${k.name}
            onRender=${(id: string) => {
              renderCounts.set(id, (renderCounts.get(id) ?? 0) + 1)
            }}
          >
            <${SplitWallTile}
              keeper=${k}
              turnPreviews=${turnPreviews}
              turnsObservation=${{ observedAt: Date.now(), stale: false }}
              onUnpin=${onUnpin}
              onOpenFullChat=${onOpenFullChat}
              onMutated=${onMutated}
            />
          <//>
        `)}
      </div>
    `)

    expect(view.getByTestId('split-wall-tile-alpha').textContent).toContain('alpha initial')
    expect(view.getByTestId('split-wall-tile-beta').textContent).toContain('beta initial')
    const baseline = new Map(renderCounts)

    // Emit 2 live preview frames strictly for 'alpha'
    act(() => {
      turnPreviews.value = retainFleetTurnPreview(turnPreviews.peek(), 'alpha', {
        ownerKey: 'owner-alpha',
        receivedAt: Date.now(),
        live: true,
        preview: makePreview({
          text_tail: 'alpha frame 2',
          last_tool: 'Read',
          revision: 2,
        }),
      })
    })
    act(() => {
      turnPreviews.value = retainFleetTurnPreview(turnPreviews.peek(), 'alpha', {
        ownerKey: 'owner-alpha',
        receivedAt: Date.now(),
        live: true,
        preview: makePreview({
          text_tail: 'alpha frame 3',
          last_tool: 'Grep',
          revision: 3,
        }),
      })
    })

    expect(view.getByTestId('split-wall-tile-alpha').textContent).toContain('alpha frame 3')
    expect(view.getByTestId('split-wall-tile-alpha').textContent).toContain('Grep')
    expect(renderCounts.get('alpha')!).toBeGreaterThan(baseline.get('alpha')!)
    expect(renderCounts.get('beta')).toBe(baseline.get('beta'))
    expect(renderCounts.get('gamma')).toBe(baseline.get('gamma'))
    expect(renderCounts.get('delta')).toBe(baseline.get('delta'))
  })

  it('enforces fail-closed RBAC and declaration-only honesty by hiding tail, approvals, interrupt, and steer controls', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const fetchMock = vi.fn(() => {
      throw new Error('Unauthorized / declaration tile must emit zero fetches')
    })
    vi.stubGlobal('fetch', fetchMock)

    // Non-owner Admin viewing another person's Keeper, an unknown-ownership Keeper, and a declaration-only Keeper
    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin', csrfToken: 'csrf-a' })
    pendingApprovals.value = [
      {
        approvalId: 'appr-secret',
        workspaceId: 'default',
        keeper: 'alice-personal',
        tool: 'secret_tool',
        toolCallId: 'tc-1',
        args: '{"secret":"hidden"}',
        question: 'Run secret_tool?',
        because: 'private',
        askedAt: 100,
        timeoutSec: null,
        revision: '1',
        pushedToOperator: null,
        viewerCanAnswer: false,
      },
    ]

    const aliceKeeper = makeRosterKeeper({
      name: 'alice-personal',
      ownership: { kind: 'person', ownerAccountId: 'acct-alice' },
      active_turn: makeTurn({ preview: makePreview({ text_tail: 'PRIVATE_PERSON_TAIL', last_tool: 'PrivateTool' }) }),
    })
    const unknownKeeper = makeRosterKeeper({
      name: 'mystery-keeper',
      ownership: { kind: 'unknown' },
      active_turn: makeTurn({ preview: makePreview({ text_tail: 'UNKNOWN_OWNER_TAIL' }) }),
    })
    const declaredKeeper = makeRosterKeeper({
      name: 'unbooted-keeper',
      ownership: { kind: 'operator' },
      declaration: { requirements: ['runtime_check_required'] },
      keepalive_running: false,
      phase: 'offline',
      health: 'unknown',
      context_ratio: null,
      active_turn: null,
    })

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alice-personal', 'mystery-keeper', 'unbooted-keeper']}
        rosterItems=${[aliceKeeper, unknownKeeper, declaredKeeper]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2x2"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const aliceTile = view.getByTestId('split-wall-tile-alice-personal')
    expect(within(aliceTile).getByTestId('split-tile-owner-only')).toBeTruthy()
    expect(aliceTile.textContent).not.toContain('PRIVATE_PERSON_TAIL')
    expect(aliceTile.textContent).not.toContain('PrivateTool')
    expect(aliceTile.textContent).not.toContain('secret_tool')
    expect(within(aliceTile).queryByTestId('split-tile-composer')).toBeNull()
    expect(within(aliceTile).queryByTestId('split-tile-interrupt')).toBeNull()

    const mysteryTile = view.getByTestId('split-wall-tile-mystery-keeper')
    expect(within(mysteryTile).getByTestId('split-tile-access-denied')).toBeTruthy()
    expect(mysteryTile.textContent).not.toContain('UNKNOWN_OWNER_TAIL')
    expect(within(mysteryTile).queryByTestId('split-tile-composer')).toBeNull()
    expect(within(mysteryTile).queryByTestId('split-tile-interrupt')).toBeNull()

    const declaredTile = view.getByTestId('split-wall-tile-unbooted-keeper')
    expect(within(declaredTile).getByTestId('split-tile-declaration')).toBeTruthy()
    expect(within(declaredTile).queryByTestId('split-tile-composer')).toBeNull()
    expect(declaredTile.querySelector('[data-ctx="true"]')).toBeNull()

    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('dispatches Enter (queue) and ⌘↵ (steer) via enqueueKeeperChat without preempting view-stream-slot, guards IME & maintenance, and stops turns', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const chatBodies: Record<string, unknown>[] = []
    const interruptBodies: Record<string, unknown>[] = []

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        chatBodies.push(body)
        const frame = `data: ${JSON.stringify(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))}\n\n`
        return new Response(frame, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/api/v1/keepers/turn/interrupt')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        interruptBodies.push(body)
        return Response.json({ ok: true, action: 'interrupt', name: body.name, signalled: true })
      }
      return Response.json({ ok: true })
    }))

    const onMutated = vi.fn()
    const alpha = makeRosterKeeper({
      name: 'alpha',
      chat_control_token: 'ctrl-alpha',
      active_turn: makeTurn({ lane: 'autonomous', interrupt_token: VALID_TURN_UUID }),
    })
    const maint = makeRosterKeeper({
      name: 'maint',
      chat_control_token: 'ctrl-maint',
      active_turn: makeTurn({ lane: 'maintenance', interrupt_token: VALID_TURN_UUID }),
    })

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'maint']}
        rosterItems=${[alpha, maint]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-pane"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${onMutated}
      />
    `)

    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    const alphaInput = within(alphaTile).getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement

    // 1. IME composition Enter and ⌘↵ (both isComposing and Safari keyCode 229) must NOT submit
    fireEvent.input(alphaInput, { target: { value: '한글 조합중' } })
    fireEvent.keyDown(alphaInput, { key: 'Enter', isComposing: true })
    fireEvent.keyDown(alphaInput, { key: 'Enter', metaKey: true, keyCode: 229 })
    fireEvent.keyDown(alphaInput, { key: 'Enter', shiftKey: true })
    expect(chatBodies).toHaveLength(0)

    // 2. Plain Enter -> mode: queue (no admission_intent), zero view-stream-slot touch
    fireEvent.input(alphaInput, { target: { value: 'Queue message' } })
    fireEvent.keyDown(alphaInput, { key: 'Enter' })
    await waitFor(() => expect(chatBodies).toHaveLength(1))
    expect(chatBodies[0]).toMatchObject({ name: 'alpha', message: 'Queue message' })
    expect('admission_intent' in chatBodies[0]!).toBe(false)
    expect(getActiveViewStreamKey()).toBeNull()
    await waitFor(() => expect(alphaInput.value).toBe(''))

    // 3. ⌘↵ -> mode: steer targeting autonomous turn UUID interrupt_token
    fireEvent.input(alphaInput, { target: { value: 'Steer now' } })
    fireEvent.keyDown(alphaInput, { key: 'Enter', metaKey: true })
    await waitFor(() => expect(chatBodies).toHaveLength(2))
    expect(chatBodies[1]!.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'ctrl-alpha',
      interrupt_token: VALID_TURN_UUID,
      operation_id: null,
    })
    await waitFor(() => expect(alphaInput.value).toBe(''))

    // 4. Maintenance tile: steer button disabled, ⌘↵ refused inline keeping draft, interrupt disabled
    const maintTile = view.getByTestId('split-wall-tile-maint')
    const maintInput = within(maintTile).getByLabelText('maint 빠른 메시지 입력') as HTMLTextAreaElement
    expect((within(maintTile).getByTestId('split-tile-interrupt') as HTMLButtonElement).disabled).toBe(true)
    fireEvent.input(maintInput, { target: { value: 'Cannot steer maint' } })
    expect((within(maintTile).getByTestId('split-tile-send-steer') as HTMLButtonElement).disabled).toBe(true)
    fireEvent.keyDown(maintInput, { key: 'Enter', metaKey: true })
    await waitFor(() => {
      expect(within(maintTile).getByTestId('split-tile-feedback').textContent).toContain('유지보수')
    })
    expect(maintInput.value).toBe('Cannot steer maint')
    expect(chatBodies).toHaveLength(2)

    // 5. Stop turn button on alpha calls interruptKeeperTurnAction with exact UUID token
    fireEvent.click(within(alphaTile).getByTestId('split-tile-interrupt'))
    await waitFor(() => expect(interruptBodies).toHaveLength(1))
    expect(interruptBodies[0]).toEqual({ name: 'alpha', interrupt_token: VALID_TURN_UUID })
    expect(onMutated).toHaveBeenCalled()
  })

  it('fetches missing chat_control_token on steer fallback and disables writes on shared read-only sessions', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const chatBodies: Record<string, unknown>[] = []
    let turnsReadCount = 0

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersTurnsGqlUrl(url, init)) {
        turnsReadCount += 1
        return Response.json(makeKeepersTurnsGqlEnvelope({
          keepers: [{
            keeper_name: 'alpha',
            status: 'ok',
            chat_control_token: 'fetched-ctrl-tok',
            turn: {
              lane: 'autonomous',
              interrupt_token: VALID_TURN_UUID,
              owner_key: 'owner-alpha',
              started_at_unix: 100,
            },
          }],
        }))
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        chatBodies.push(body)
        const frame = `data: ${JSON.stringify(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))}\n\n`
        return new Response(frame, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return Response.json({ ok: true })
    }))

    const alphaNoToken = makeRosterKeeper({
      name: 'alpha',
      chat_control_token: null,
      active_turn: makeTurn({ lane: 'autonomous', interrupt_token: VALID_TURN_UUID }),
    })

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[alphaNoToken, makeRosterKeeper({ name: 'beta' })]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-pane"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    const alphaInput = within(alphaTile).getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement
    fireEvent.input(alphaInput, { target: { value: 'Fetch control then steer' } })
    fireEvent.keyDown(alphaInput, { key: 'Enter', metaKey: true })

    await waitFor(() => expect(chatBodies).toHaveLength(1))
    expect(turnsReadCount).toBe(1)
    expect(chatBodies[0]!.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'fetched-ctrl-tok',
      interrupt_token: VALID_TURN_UUID,
      operation_id: null,
    })

    // Shared read-only session disables textarea, queue/steer buttons, and turn interrupt
    act(() => {
      authSession.value = {
        ...makeSignedInSession({ role: 'worker', csrfToken: 'csrf-ro' }),
        contentAccess: 'shared_read_only',
      }
    })
    await waitFor(() => {
      expect((within(alphaTile).getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement).disabled).toBe(true)
      expect((within(alphaTile).getByTestId('split-tile-interrupt') as HTMLButtonElement).disabled).toBe(true)
      expect((within(alphaTile).getByTestId('split-tile-send-queue') as HTMLButtonElement).disabled).toBe(true)
    })
  })

  it('shows inline approvals scoped per tile without cross-tile leakage', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    pendingGateApprovals.value = []
    pendingApprovals.value = [
      {
        approvalId: 'appr-alpha',
        workspaceId: 'default',
        keeper: 'alpha',
        tool: 'alpha_shell_tool',
        toolCallId: 'tc-a',
        args: '{"cmd":"ls"}',
        question: 'Run alpha_shell_tool?',
        because: 'inspect',
        askedAt: 100,
        timeoutSec: null,
        revision: '1',
        pushedToOperator: true,
        viewerCanAnswer: true,
      },
      {
        approvalId: 'appr-beta',
        workspaceId: 'default',
        keeper: 'beta',
        tool: 'beta_git_tool',
        toolCallId: 'tc-b',
        args: '{"cmd":"status"}',
        question: 'Run beta_git_tool?',
        because: 'check',
        askedAt: 101,
        timeoutSec: null,
        revision: '1',
        pushedToOperator: true,
        viewerCanAnswer: true,
      },
    ]

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[makeRosterKeeper({ name: 'alpha' }), makeRosterKeeper({ name: 'beta' })]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-pane"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    const betaTile = view.getByTestId('split-wall-tile-beta')
    expect(alphaTile.textContent).toContain('alpha_shell_tool')
    expect(alphaTile.textContent).not.toContain('beta_git_tool')
    expect(betaTile.textContent).toContain('beta_git_tool')
    expect(betaTile.textContent).not.toContain('alpha_shell_tool')
  })

  it('wires KeepersWorkspace pin-to-split with sibling Pin buttons (zero nested buttons), full-chat navigation preserving pins, exit toggle, and mobile stacked pane', async () => {
    const names = ['alpha', 'beta', 'gamma', 'delta', 'epsilon']
    const rosterPayload = {
      keepers: names.map((name) => ({
        name,
        phase: 'running',
        status: 'running',
        health: 'healthy',
        paused: false,
        keepalive_running: true,
        ownership: { kind: 'operator' },
        runtime_id: 'claude-code',
        activation_mode: 'autonomous',
        active_turn: null,
        attention: { state: 'clear' },
      })),
    }

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url, init)) {
        return Response.json(makeKeepersRosterGqlEnvelope(rosterPayload))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({
          keepers: names.map((name) => ({ keeper_name: name, status: 'ok', turn: null, chat_control_token: `tok-${name}` })),
        }))
      }
      return Response.json({ data: {}, messages: [], operations: [], has_more: false, next_cursor: null })
    }))

    resourceCache.clearAll()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-wall' })
    resetRouterForTests('/keepers')
    const onNavigate = vi.fn()

    const view = render(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />
    `)

    const pinAlpha = await waitFor(() => view.getByTestId('keeper-pin-btn-alpha'))
    const pinBeta = view.getByTestId('keeper-pin-btn-beta')

    // A11y invariant: ZERO <button> nested inside <button>
    for (const name of names) {
      const pinBtn = view.getByTestId(`keeper-pin-btn-${name}`)
      expect(pinBtn.tagName).toBe('BUTTON')
      expect(pinBtn.parentElement?.closest('button')).toBeNull()
      const row = pinBtn.closest('.vlist-row')
      expect(row?.querySelector('.kp-roster-row')?.tagName).toBe('BUTTON')
      expect(row?.querySelector('.kp-roster-row button')).toBeNull()
    }

    // Pin 1 -> single-Keeper view remains, bar shows 1/4
    fireEvent.click(pinAlpha)
    expect(view.queryByTestId('keeper-split-wall')).toBeNull()
    expect(view.getByTestId('keeper-split-wall-bar').textContent).toContain('1/4')

    // Pin 2 -> Split Wall opens automatically in 2-pane layout
    fireEvent.click(pinBeta)
    const wall = await waitFor(() => view.getByTestId('keeper-split-wall'))
    expect(wall.getAttribute('data-layout')).toBe('2-pane')
    expect(view.getByTestId('split-wall-tile-alpha')).toBeTruthy()
    expect(view.getByTestId('split-wall-tile-beta')).toBeTruthy()

    // Pin 3 & 4 -> upgrades to 2x2 and disables 5th pin button
    fireEvent.click(view.getByTestId('keeper-pin-btn-gamma'))
    fireEvent.click(view.getByTestId('keeper-pin-btn-delta'))
    expect(view.getByTestId('keeper-split-wall').getAttribute('data-layout')).toBe('2x2')
    expect((view.getByTestId('keeper-pin-btn-epsilon') as HTMLButtonElement).disabled).toBe(true)

    // "전체 채팅 열기" switches to single-Keeper chat WITHOUT clearing pins
    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    fireEvent.click(within(alphaTile).getByTestId('split-tile-open-chat'))
    expect(onNavigate).toHaveBeenCalledWith('/keepers/alpha/chat')
    expect(view.queryByTestId('keeper-split-wall')).toBeNull()
    expect(view.getByTestId('keeper-split-wall-toggle').textContent).toContain('4')

    // Re-open Split Wall via roster toggle, then exit cleanly via "분할 월 종료"
    fireEvent.click(view.getByTestId('keeper-split-wall-toggle'))
    expect(view.getByTestId('keeper-split-wall')).toBeTruthy()

    // Mobile check: data-keeper-pane switches to 'detail' while Split Wall is active
    act(() => { viewportWidth.value = 390 })
    const shell = view.container.querySelector('.kp-workspace-shell')
    expect(shell?.getAttribute('data-keeper-pane')).toBe('detail')

    fireEvent.click(view.getByTestId('split-wall-exit-btn'))
    expect(view.queryByTestId('keeper-split-wall')).toBeNull()
    expect(shell?.getAttribute('data-keeper-pane')).toBe('list')
    // Pins are still preserved after exiting Split Wall
    expect(view.getByTestId('keeper-split-wall-toggle').textContent).toContain('4')
  })
})
