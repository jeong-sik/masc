// @vitest-environment jsdom

import { Profiler } from 'react'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { signal } from '@preact/signals-react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, sessionEpoch } from '../../core/auth'
import { startObserverStream, stopObserverStream } from '../../core/observer'
import { observedFailed, observedValue, resourceCache } from '../../core/resource-cache'
import { acquireViewStream, getActiveViewStreamKey, releaseAllViewStreams } from '../../core/view-stream-slot'
import { ok } from '../../lib/result'
import type { PatchbayCable, PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { html } from '../../lib/html'
import { navigate, resetRouterForTests } from '../../routes/router'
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
import { keeperChatDraft, keeperChatDraftScope } from './keeper-chat-draft'
import {
  KeeperSplitWall,
  resolveSplitWallSubmitMode,
  splitWallAcceptedFeedback,
  SplitWallTile,
} from './keeper-split-wall'
import { readSplitWallState, splitWallStorageKey, writeSplitWallState } from './keeper-split-wall-state'
import { WORKBENCH_PATCHBAY_CACHE_KEY } from './keeper-workbench-patchbay-pane'
import { WORKBENCH_LIVE_STREAM_CAP } from './keeper-workbench-stream-budget'
import type { TurnListItem } from './keeper-turns-relay'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'
import type { KeeperActiveTurn, KeeperActiveTurnPreview } from './types'

const mockWorkspacePty = vi.hoisted(() => ({
  attach: vi.fn(),
  dispose: vi.fn(),
  key: vi.fn(),
}))
vi.mock('../infra/workspace-pty', () => ({ attach: mockWorkspacePty.attach }))

const VALID_TURN_UUID = '0190a3e2-7b1c-4d2e-9f00-123456789abc'
const FRESH_TURN_UUID = '0190a3e2-7b1c-4d2e-9f00-999999999999'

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
    releaseAllViewStreams()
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
    let turnsFetchCount = 0

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersTurnsGqlUrl(url, init)) {
        turnsFetchCount += 1
        return Response.json(makeKeepersTurnsGqlEnvelope({
          keepers: [{
            keeper_name: 'alpha',
            status: 'ok',
            chat_control_token: 'ctrl-alpha-fresh',
            turn: {
              lane: 'autonomous',
              interrupt_token: FRESH_TURN_UUID,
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
      chat_control_token: 'ctrl-alpha-stale',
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
        layout="2-col"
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

    // 3. ⌘↵ -> ALWAYS refreshes fetchKeeperChatControl even when local/roster token exists,
    //    uses fresh control & turn tokens, and reports honest Queued server outcome (never claims interruption).
    fireEvent.input(alphaInput, { target: { value: 'Steer now' } })
    fireEvent.keyDown(alphaInput, { key: 'Enter', metaKey: true })
    await waitFor(() => expect(chatBodies).toHaveLength(2))
    expect(turnsFetchCount).toBe(1)
    expect(chatBodies[1]!.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'ctrl-alpha-fresh',
      interrupt_token: FRESH_TURN_UUID,
      operation_id: null,
    })
    await waitFor(() => {
      expect(alphaInput.value).toBe('')
      expect(within(alphaTile).getByTestId('split-tile-feedback').textContent).toBe('대기열에 접수되었습니다.')
    })

    // Verify closed-sum outcome copy helper across states
    expect(splitWallAcceptedFeedback('Running')).toEqual({ tone: 'ok', text: '전달되어 처리 중입니다.' })
    expect(splitWallAcceptedFeedback('Failed').tone).toBe('bad')
    expect(splitWallAcceptedFeedback('Cancelled').tone).toBe('warn')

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

  it('preserves text typed while a send is in flight, persists drafts in shared keeperChatDraft, and reuses operationId on unchanged retry', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const chatBodies: Record<string, unknown>[] = []
    let releaseFirst!: () => void
    const firstGate = new Promise<void>((resolve) => { releaseFirst = resolve })
    let failNext = false

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        chatBodies.push(body)
        if (chatBodies.length === 1) {
          await firstGate
        }
        if (failNext) {
          return Response.json({ error: 'transient unavailable' }, { status: 503 })
        }
        const frame = `data: ${JSON.stringify(runStarted({ operationId: String(body.request_id), state: 'Running', queuedCount: 0 }))}\n\n`
        return new Response(frame, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return Response.json({ ok: true })
    }))

    const alpha = makeRosterKeeper({ name: 'alpha' })
    const beta = makeRosterKeeper({ name: 'beta' })
    const onOpenFullChat = vi.fn()

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[alpha, beta]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-col"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${onOpenFullChat}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    const alphaInput = within(alphaTile).getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement

    // 1. Mid-send typing must NOT be wiped when the first send resolves
    fireEvent.input(alphaInput, { target: { value: 'First message' } })
    fireEvent.keyDown(alphaInput, { key: 'Enter' })
    await waitFor(() => expect(chatBodies).toHaveLength(1))

    fireEvent.input(alphaInput, { target: { value: 'Typed while first is in flight' } })
    expect(alphaInput.value).toBe('Typed while first is in flight')

    await act(async () => { releaseFirst() })
    await waitFor(() => {
      expect(within(alphaTile).getByTestId('split-tile-feedback').textContent).toBe('전달되어 처리 중입니다.')
    })
    expect(alphaInput.value).toBe('Typed while first is in flight')

    // 2. Unsent draft persists in shared keeperChatDraft across unmount / "전체 채팅 열기"
    const scope = keeperChatDraftScope(alpha, authSession.peek(), sessionEpoch.peek())
    expect(scope).not.toBeNull()
    expect(keeperChatDraft(scope).text.peek()).toBe('Typed while first is in flight')

    fireEvent.click(within(alphaTile).getByTestId('split-tile-open-chat'))
    expect(onOpenFullChat).toHaveBeenCalledWith('alpha')
    view.unmount()
    expect(keeperChatDraft(scope).text.peek()).toBe('Typed while first is in flight')

    // Remounting SplitWallTile restores the exact shared draft automatically
    const remounted = render(html`
      <${SplitWallTile}
        keeper=${alpha}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        onUnpin=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    const restoredInput = remounted.getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement
    expect(restoredInput.value).toBe('Typed while first is in flight')

    // 3. Optional P3: Retry after failure reuses the exact operationId while draft is unchanged,
    //    and mints a new operationId once the draft text is edited.
    failNext = true
    fireEvent.keyDown(restoredInput, { key: 'Enter' })
    await waitFor(() => expect(chatBodies).toHaveLength(2))
    await waitFor(() => {
      expect(remounted.getByTestId('split-tile-feedback').textContent).toContain('접수 여부를 확인할 수 없습니다')
    })

    failNext = false
    fireEvent.keyDown(restoredInput, { key: 'Enter' })
    await waitFor(() => expect(chatBodies).toHaveLength(3))
    expect(chatBodies[2]!.request_id).toBe(chatBodies[1]!.request_id)
    await waitFor(() => expect(restoredInput.value).toBe(''))

    fireEvent.input(restoredInput, { target: { value: 'Fresh message' } })
    fireEvent.keyDown(restoredInput, { key: 'Enter' })
    await waitFor(() => expect(chatBodies).toHaveLength(4))
    expect(chatBodies[3]!.request_id).not.toBe(chatBodies[2]!.request_id)
  })

  it('blocks tile quick-send when shared draft has attachments and never strips or corrupts returned state', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const fetchMock = vi.fn(async (_input: RequestInfo | URL) => Response.json({ ok: true }))
    vi.stubGlobal('fetch', fetchMock)

    const alpha = makeRosterKeeper({
      name: 'alpha',
      active_turn: makeTurn({ lane: 'autonomous', interrupt_token: VALID_TURN_UUID }),
    })
    const scope = keeperChatDraftScope(alpha, authSession.peek(), sessionEpoch.peek())
    expect(scope).not.toBeNull()
    const sharedDraft = keeperChatDraft(scope)
    sharedDraft.text.value = 'Look at this screenshot'
    sharedDraft.attachments.value = [{
      localId: 'att-1',
      filename: 'shot.png',
      mimeType: 'image/png',
      kind: 'image',
      bytes: 1024,
      width: null,
      height: null,
      file: null,
      previewUrl: null,
      status: 'ready',
      error: null,
      ref: {
        id: 'att-1',
        attachment_id: 'att-1',
        sha256: 'abc123',
        url: '/api/v1/attachments/att-1',
        kind: 'image',
        filename: 'shot.png',
        mime_type: 'image/png',
        bytes: 1024,
      },
    }]

    const view = render(html`
      <${SplitWallTile}
        keeper=${alpha}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        onUnpin=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    expect(view.getByTestId('split-tile-attachments-notice').textContent).toContain('첨부 파일 1개')
    expect((view.getByTestId('split-tile-send-queue') as HTMLButtonElement).disabled).toBe(true)
    expect((view.getByTestId('split-tile-send-steer') as HTMLButtonElement).disabled).toBe(true)

    const input = view.getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement
    fireEvent.keyDown(input, { key: 'Enter' })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    // Zero chat/stream POSTs; draft text, attachments, and returned stay completely intact
    expect(fetchMock.mock.calls.some(([u]) => String(u).includes('/api/v1/keepers/chat/stream'))).toBe(false)
    expect(sharedDraft.text.peek()).toBe('Look at this screenshot')
    expect(sharedDraft.attachments.peek()).toHaveLength(1)
    expect(sharedDraft.returned).toBeNull()
  })

  it('stamps operationId before dispatch and cleans shared draft when ack arrives after tile unmounts', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const chatBodies: Record<string, unknown>[] = []
    let observedSignal: AbortSignal | null | undefined
    let releaseAck!: () => void
    const ackGate = new Promise<void>((resolve) => { releaseAck = resolve })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers/chat/stream')) {
        observedSignal = init?.signal
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        chatBodies.push(body)
        await ackGate
        const frame = `data: ${JSON.stringify(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))}\n\n`
        return new Response(frame, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return Response.json({ ok: true })
    }))

    const alpha = makeRosterKeeper({ name: 'alpha' })
    const scope = keeperChatDraftScope(alpha, authSession.peek(), sessionEpoch.peek())
    expect(scope).not.toBeNull()
    const sharedDraft = keeperChatDraft(scope)

    const view = render(html`
      <${SplitWallTile}
        keeper=${alpha}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        onUnpin=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const input = view.getByLabelText('alpha 빠른 메시지 입력') as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Deploy before leaving wall' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => expect(chatBodies).toHaveLength(1))
    // `returned.operationId` is already stamped BEFORE ack arrives
    expect(sharedDraft.returned?.operationId).toBe(chatBodies[0]!.request_id)

    // Unmount tile while POST is still in flight (e.g. operator clicked "전체 채팅 열기")
    view.unmount()
    expect(observedSignal?.aborted).toBe(false)

    // When ack arrives after unmount, shared draft & returned clear cleanly (no duplicate re-send)
    await act(async () => { releaseAck() })
    await waitFor(() => {
      expect(sharedDraft.text.peek()).toBe('')
      expect(sharedDraft.returned).toBeNull()
    })
  })

  it('replaces history entry when ?view=wall drops below 2 pins (no Back loop) and keeps bare /keepers in normal view', async () => {
    const names = ['alpha', 'beta']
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
    const session = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-replace' })
    authSession.value = session
    const key = splitWallStorageKey(session, 'operator')
    writeSplitWallState(key, { pinned: ['alpha', 'beta'], active: true, layout: '2-col', paneKinds: {} })

    // 1. Returning to bare /keepers does NOT resurrect stale Split Wall over the normal roster
    resetRouterForTests('/keepers')
    const bareView = render(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="fleet"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)
    await waitFor(() => expect(bareView.getByTestId('keeper-split-wall-toggle')).toBeTruthy())
    expect(bareView.queryByTestId('keeper-split-wall')).toBeNull()
    bareView.unmount()

    // 2. Opening /keepers?view=wall and unpinning below 2 replaces history (no Back loop)
    resetRouterForTests('/observability/pulse')
    navigate('/keepers?view=wall')
    const pushSpy = vi.spyOn(window.history, 'pushState')
    const replaceSpy = vi.spyOn(window.history, 'replaceState')

    const wallView = render(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="fleet"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)
    const betaTile = await waitFor(() => wallView.getByTestId('split-wall-tile-beta'))
    pushSpy.mockClear()
    replaceSpy.mockClear()

    fireEvent.click(within(betaTile).getByTestId('split-tile-unpin'))

    await waitFor(() => expect(wallView.queryByTestId('keeper-split-wall')).toBeNull())
    expect(replaceSpy).toHaveBeenCalled()
    expect(pushSpy).not.toHaveBeenCalled()
    expect(window.location.hash).toBe('#/keepers')
  })

  it('shows honest stale/disconnected state ("마지막 확인", stopped open-work clock, disabled interrupt) and real turnSnapshot read failures', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)

    const runningWithOpenTool = makeRosterKeeper({
      name: 'stale-worker',
      active_turn: makeTurn({
        lane: 'autonomous',
        interrupt_token: VALID_TURN_UUID,
        preview: makePreview({
          activity: 'tool',
          open_activities: [
            { kind: 'tool', tool_use_id: 'tu-1', name: 'Execute', stage: 'executing', started_at_unix: 100, since_unix: 101, cohort: null, reach: 'sandbox' },
          ],
        }),
      }),
    })
    const runningWithoutPreview = makeRosterKeeper({
      name: 'stale-bare',
      active_turn: makeTurn({ lane: 'autonomous', interrupt_token: VALID_TURN_UUID, preview: null }),
    })

    const staleView = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['stale-worker', 'stale-bare']}
        rosterItems=${[runningWithOpenTool, runningWithoutPreview]}
        turnPreviews=${turnPreviews}
        turnsObservation=${{ observedAt: 1700000000000, stale: true }}
        layout="2-col"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const workerTile = staleView.getByTestId('split-wall-tile-stale-worker')
    expect(within(workerTile).getByTestId('split-tile-stale-label').textContent).toBe('마지막 확인')
    expect(within(workerTile).getByTestId('split-tile-doing').textContent).toContain('마지막 확인')
    expect(workerTile.querySelectorAll('.kp-open-work-elapsed')).toHaveLength(0)
    expect((within(workerTile).getByTestId('split-tile-interrupt') as HTMLButtonElement).disabled).toBe(true)

    const bareTile = staleView.getByTestId('split-wall-tile-stale-bare')
    expect(within(bareTile).getByTestId('split-tile-doing').textContent).toBe('마지막 확인')
    expect(within(bareTile).getByTestId('split-tile-doing').textContent).not.toContain('턴 실행 중')
    expect((within(bareTile).getByTestId('split-tile-interrupt') as HTMLButtonElement).disabled).toBe(true)
    staleView.unmount()

    // Failed turnSnapshot must NOT falsely report "켜져 있고 다음 일을 기다립니다."
    const idleRunning = makeRosterKeeper({ name: 'idle-alpha', phase: 'running', health: 'healthy', active_turn: null })
    const failedTurnSnapshot = observedFailed<ReadonlyMap<string, TurnListItem>>({
      kind: 'server',
      status: 503,
      code: 'turns_unavailable',
      message: 'turns read failed',
      retryable: true,
    })
    const failedView = render(html`
      <${SplitWallTile}
        keeper=${idleRunning}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        turnSnapshot=${failedTurnSnapshot}
        onUnpin=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    expect(failedView.getByTestId('split-tile-idle').textContent).toContain('지금 일하는지는 읽지 못했습니다')
    expect(failedView.getByTestId('split-tile-idle').textContent).not.toContain('다음 일을 기다립니다')
    failedView.unmount()

    // Unreported/unavailable per-keeper row in a value turnSnapshot also reports unread honestly
    const unavailableMap = new Map<string, TurnListItem>([
      ['idle-alpha', {
        keeper_name: 'idle-alpha',
        status: 'unavailable',
        chat_control_token: null,
        active: null,
        autonomous_interrupt_token: null,
        waiting: null,
      }],
    ])
    const unavailView = render(html`
      <${SplitWallTile}
        keeper=${idleRunning}
        turnPreviews=${turnPreviews}
        turnsObservation=${{ observedAt: Date.now(), stale: false }}
        turnSnapshot=${observedValue<ReadonlyMap<string, TurnListItem>>(unavailableMap, Date.now())}
        onUnpin=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    expect(unavailView.getByTestId('split-tile-idle').textContent).toContain('지금 일하는지는 읽지 못했습니다')
    expect(unavailView.getByTestId('split-tile-idle').textContent).not.toContain('다음 일을 기다립니다')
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
        layout="2-col"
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
        layout="2-col"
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

    // Pin 2 -> Split Wall opens automatically in 2-col layout and navigates to ?view=wall
    fireEvent.click(pinBeta)
    const wall = await waitFor(() => view.getByTestId('keeper-split-wall'))
    expect(wall.getAttribute('data-layout')).toBe('2-col')
    expect(onNavigate).toHaveBeenCalledWith('/keepers?view=wall')
    expect(view.getByTestId('split-wall-tile-alpha')).toBeTruthy()
    expect(view.getByTestId('split-wall-tile-beta')).toBeTruthy()

    // Keyboard focus traversal (j/k/Home/End and Tab focus across rows) must NOT close Split Wall
    const navCallsBeforeKeys = onNavigate.mock.calls.length
    const alphaRow = view.container.querySelector<HTMLElement>('.kp-roster-row[data-keeper="alpha"]')!
    const betaRow = view.container.querySelector<HTMLElement>('.kp-roster-row[data-keeper="beta"]')!
    fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'j' })
    fireEvent.keyDown(document.body, { key: 'End' })
    fireEvent.keyDown(document.body, { key: 'Home' })
    fireEvent.keyDown(alphaRow, { key: 'Tab' })
    fireEvent.focus(betaRow, { relatedTarget: alphaRow })
    expect(view.getByTestId('keeper-split-wall')).toBeTruthy()
    expect(onNavigate.mock.calls.length).toBe(navCallsBeforeKeys)

    // Pin 3 -> upgrades to 1+2; Pin 4 -> upgrades to 2x2 and disables 5th pin button
    fireEvent.click(view.getByTestId('keeper-pin-btn-gamma'))
    expect(view.getByTestId('keeper-split-wall').getAttribute('data-layout')).toBe('1+2')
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

  it('yields cleanly to URL navigation, deep links, and browser Back/Forward while Split Wall is open', async () => {
    const names = ['alpha', 'beta', 'gamma']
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
    const session = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-route' })
    authSession.value = session

    // Pre-seed active Split Wall in sessionStorage, then deep-link directly to /keepers/gamma/config
    const key = splitWallStorageKey(session, 'operator')
    writeSplitWallState(key, { pinned: ['alpha', 'beta'], active: true, layout: '2-col', paneKinds: {} })
    resetRouterForTests('/keepers/gamma/config')

    const deepLinkView = render(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="detail"
        entityId="gamma"
        entityTab="config"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(deepLinkView.container.querySelector('.kp-hero-name')?.textContent).toBe('gamma')
    })
    // Deep link MUST NOT be hidden behind Split Wall
    expect(deepLinkView.queryByTestId('keeper-split-wall')).toBeNull()
    deepLinkView.unmount()

    // Open Split Wall via /keepers?view=wall, then simulate external URL navigation to /keepers/gamma/chat and Back to /keepers
    resetRouterForTests('/keepers?view=wall')
    const wallView = render(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="fleet"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)
    await waitFor(() => expect(wallView.getByTestId('keeper-split-wall')).toBeTruthy())

    // Simulate navigating to /keepers/gamma/chat while Split Wall is open
    act(() => { navigate('/keepers/gamma/chat') })
    wallView.rerender(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="detail"
        entityId="gamma"
        entityTab="chat"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)
    await waitFor(() => expect(wallView.queryByTestId('keeper-split-wall')).toBeNull())
    expect(wallView.container.querySelector('.kp-hero-name')?.textContent).toBe('gamma')

    // Navigating back to /keepers?view=wall re-opens Split Wall with pins preserved
    act(() => { navigate('/keepers?view=wall') })
    wallView.rerender(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="fleet"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)
    await waitFor(() => expect(wallView.getByTestId('keeper-split-wall')).toBeTruthy())

    // Navigating back to bare /keepers (e.g. browser Back / mobile Back) closes Split Wall
    act(() => { navigate('/keepers') })
    wallView.rerender(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="fleet"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)
    await waitFor(() => expect(wallView.queryByTestId('keeper-split-wall')).toBeNull())
  })

  it('distinguishes loading, failed (with retry), and missing-in-truncated-roster tile states inside Split Wall', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const onRetryRoster = vi.fn()
    const onOpenFullChat = vi.fn()

    // 1. Loading state
    const loadingView = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[]}
        rosterStatus="loading"
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-col"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${onOpenFullChat}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    expect(loadingView.getByTestId('split-wall-tile-loading-alpha').textContent).toContain('읽는 중')
    loadingView.unmount()

    // 2. Failed roster state -> surfaces error alert + retry control (never stuck on loading)
    const failedView = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[]}
        rosterStatus="failed"
        rosterError="HTTP 503"
        onRetryRoster=${onRetryRoster}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-col"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${onOpenFullChat}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    expect(failedView.getByTestId('split-wall-roster-error').textContent).toContain('HTTP 503')
    expect(failedView.getByTestId('split-wall-tile-failed-alpha').textContent).toContain('읽지 못했습니다')
    fireEvent.click(failedView.getByTestId('split-wall-retry-roster'))
    expect(onRetryRoster).toHaveBeenCalledTimes(1)
    failedView.unmount()

    // 3. Truncated roster omitting a pinned Keeper -> honest "받은 명단에 없음" + full-chat jump
    const truncatedView = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beyond-page']}
        rosterItems=${[makeRosterKeeper({ name: 'alpha' })]}
        rosterStatus="value"
        rosterTruncated=${true}
        onRetryRoster=${onRetryRoster}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-col"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${onOpenFullChat}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    const missingTile = truncatedView.getByTestId('split-wall-tile-missing-beyond-page')
    expect(missingTile.textContent).toContain('받은 명단에 없음')
    expect(missingTile.textContent).not.toContain('읽는 중')
    fireEvent.click(within(missingTile).getByTestId('split-tile-open-chat'))
    expect(onOpenFullChat).toHaveBeenCalledWith('beyond-page')
  })

  it('switches among all 4 fixed-grid presets with URL replace:true sync, ?view=wall backward compat, and 0 cross-account bleed', async () => {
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
      if (url.includes('/api/v1/keepers/fleet-edges')) {
        return Response.json({
          window_s: 3600, max_edges: 200, scope_notice: '현재 권한 범위 내 협업만 표시',
          truncated: false, degraded_sources: [], nodes: ['alpha', 'epsilon'],
          edges: [{ source: 'alpha', target: 'epsilon', kind: 'delegation', weight: 2, last_at: Date.now() / 1000 }],
        })
      }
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
    const acctA = makeSignedInSession({ accountId: 'acct-a', workspaceId: 'ws-1', role: 'admin', csrfToken: 'csrf-a' })
    authSession.value = acctA
    const keyA = splitWallStorageKey(acctA, 'operator')
    writeSplitWallState(keyA, { pinned: ['alpha', 'beta', 'gamma'], active: true, layout: '1+2', paneKinds: {} })

    // 1. Legacy ?view=wall without preset preserves persisted 1+2 preset
    resetRouterForTests('/keepers?view=wall')
    const pushSpy = vi.spyOn(window.history, 'pushState')
    const replaceSpy = vi.spyOn(window.history, 'replaceState')

    const view = render(html`
      <${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute="fleet"
        onNavigate=${navigate}
        onInspect=${vi.fn()}
      />
    `)

    const wall = await waitFor(() => view.getByTestId('keeper-split-wall'))
    expect(wall.getAttribute('data-layout')).toBe('1+2')

    await view.findByTestId('split-wall-tile-beta')
    // The saved grid is 1+2, but its three chats do not match the monitor preset.
    expect(view.getByTestId('split-wall-layout-1+2').getAttribute('aria-pressed')).toBe('false')

    pushSpy.mockClear()
    replaceSpy.mockClear()

    // Switching presets updates grid layout + URL via replace:true (0 history push pollution)
    const arrangements = [
      ['1+1', ['chat', 'code_diff', 'chat']],
      ['2-col', ['chat', 'chat', 'chat']],
      ['2x2', ['chat', 'code_diff', 'collab_graph', 'patchbay_monitor']],
      ['1+2', ['chat', 'collab_graph', 'patchbay_monitor', 'chat']],
    ] as const
    for (const [preset, kinds] of arrangements) {
      fireEvent.click(view.getByTestId(`split-wall-layout-${preset}`))
      await waitFor(() => expect(view.getByTestId('keeper-split-wall').getAttribute('data-layout')).toBe(preset))
      expect(view.getByTestId('split-wall-grid').getAttribute('data-layout')).toBe(preset)
      const grid = view.getByTestId('split-wall-grid')
      expect(Array.from(grid.children, tile => tile.getAttribute('data-pane-kind'))).toEqual(kinds)
      expect(view.getByTestId(`split-wall-layout-${preset}`).getAttribute('aria-pressed')).toBe('true')
    }
    expect(replaceSpy).toHaveBeenCalled()
    expect(pushSpy).not.toHaveBeenCalled()
    expect(window.location.hash).toContain('view=wall')
    expect(window.location.hash).toContain('preset=1%2B2')
    const graph = await within(view.getByTestId('split-wall-tile-beta')).findByTestId('keeper-collab-graph')
    const alpha = await within(graph).findByRole('button', { name: 'alpha 채팅 열기' })
    fireEvent.keyDown(alpha, { key: 'Enter' })
    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    expect(alphaTile.dataset.focused).toBe('true')
    expect(alphaTile.contains(document.activeElement)).toBe(true)
    expect(readSplitWallState(keyA).paneKinds.beta).toBe('collab_graph')
    fireEvent.click(within(graph).getByRole('button', { name: 'epsilon 채팅 열기' }))
    const peer = await view.findByTestId('split-wall-tile-epsilon')
    expect(peer.dataset.paneKind).toBe('chat')
    expect(peer.contains(document.activeElement)).toBe(true)
    expect(readSplitWallState(keyA).pinned).toEqual(['alpha', 'epsilon', 'gamma', 'delta'])

    // 2. Switching to account B yields 0 cross-account bleed (wall exits cleanly, account A state intact)
    const acctB = makeSignedInSession({ accountId: 'acct-b', workspaceId: 'ws-1', role: 'admin', csrfToken: 'csrf-b' })
    const keyB = splitWallStorageKey(acctB, 'operator')
    act(() => {
      bumpSessionEpoch()
      authSession.value = acctB
    })
    await waitFor(() => expect(view.queryByTestId('keeper-split-wall')).toBeNull())
    expect(sessionStorage.getItem(keyB!)).toBeNull()
    expect(sessionStorage.getItem(keyA!)).toContain('"1+2"')
  })

  it('keeps a draft unsent when held Enter moves from a graph node into the composer', async () => {
    const alpha = makeRosterKeeper({ name: 'alpha' })
    const beta = makeRosterKeeper({ name: 'beta' })
    const draft = keeperChatDraft(keeperChatDraftScope(beta, authSession.peek(), sessionEpoch.peek()))
    draft.text.value = 'Still editing'
    const sent: Record<string, unknown>[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers/fleet-edges')) {
        return Response.json({
          window_s: 3600, max_edges: 200, scope_notice: '현재 권한 범위 내 협업만 표시',
          truncated: false, degraded_sources: [], nodes: ['alpha', 'beta'],
          edges: [{ source: 'alpha', target: 'beta', kind: 'patchbay', weight: 1, last_at: Date.now() / 1000 }],
        })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = JSON.parse(String(init?.body)) as Record<string, unknown>
        sent.push(body)
        const frame = runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 })
        return new Response(`data: ${JSON.stringify(frame)}\n\n`, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      return Response.json({ ok: true })
    }))
    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[alpha, beta]}
        paneKinds=${{ alpha: 'collab_graph' }}
        turnPreviews=${signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)}
        turnsObservation=${null}
        layout="2-col"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    const node = await view.findByRole('button', { name: 'beta 채팅 열기' })
    act(() => node.focus())
    fireEvent.keyDown(node, { key: 'Enter', repeat: true })
    expect(document.activeElement).toBe(node)
    fireEvent.keyDown(node, { key: 'Enter' })
    const composer = view.getByLabelText('beta 빠른 메시지 입력') as HTMLTextAreaElement
    expect(document.activeElement).toBe(composer)
    expect(fireEvent.keyDown(composer, { key: 'Enter', repeat: true })).toBe(false)
    expect(sent).toHaveLength(0)
    expect(draft.returned).toBeNull()
    expect(composer.value).toBe('Still editing')
    fireEvent.keyUp(composer, { key: 'Enter' })
    fireEvent.keyDown(composer, { key: 'Enter' })
    await waitFor(() => expect(composer.value).toBe(''))
    expect(sent).toEqual([expect.objectContaining({ name: 'beta', message: 'Still editing' })])
  })

  it('shares one workbench snapshot while scoping the cables, waits and current faults to each Keeper', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const cable = (
      id: string, fromJack: string, toJack: string, rowCount: number,
      overrides: Partial<PatchbayCable> = {},
    ): PatchbayCable => ({
      id, fromJack, toJack, wake: 'NOW', whenFilter: '', excludeActor: false, gate: null,
      waiting: { rowCount, oldestAt: 100 }, turns: [], undelivered: [], ...overrides,
    })
    const patch = (id: string, name: string, cables: PatchbayCable[]): PatchbayPatch => ({
      id, name, enabled: true, description: '', operatorAuthority: false, toml: '',
      utilities: [], walks: [], cables, selfRunningLoop: null,
    })
    const snapshot: PatchbaySnapshot = {
      groups: [{
        id: 'team', name: 'Team', description: '', instructions: '', goals: [], requiredIdentities: [],
        members: [{ name: 'alpha', status: 'IDLE' }, { name: 'beta', status: 'BUSY' }],
        outJacks: [], checks: [], checkRuns: null,
      }],
      refusedGroups: [],
      unresolvedKeepers: [],
      patches: [
        patch('p-ops', 'Operations Route', [
          cable('direct', 'keeper:alpha.out.turn_closed', 'keeper:beta.in.inbox', 2, {
            turns: [{ keeperName: 'beta', startedAt: 101 }],
            undelivered: [{ reason: 'keeper_absent', lastAt: 102 }],
          }),
          cable('team', 'schedule:shared.out.tick', 'group:team.in.broadcast', 3, {
            lastFiredAt: 105, undelivered: [{ reason: 'keeper_absent', lastAt: 104 }],
          }),
          cable('beta-only', 'schedule:private.out.tick', 'group:team.in.dispatch_one', 19, { members: ['beta'] }),
          cable('from-group', 'group:team.out.turn_closed', 'keeper:gamma.in.inbox', 4),
          cable('unread', 'keeper:gamma.out.turn_closed', 'keeper:alpha.in.inbox', 0, {
            waiting: null, turns: null, undelivered: null,
          }),
        ]),
        patch('p-other', 'Other Route', [
          cable('dotted', 'keeper:alpha.dev.out.turn_closed', 'keeper:gamma.in.inbox', 23),
          cable('schedule', 'schedule:alpha.out.tick', 'keeper:gamma.in.inbox', 29),
          cable('case', 'keeper:Alpha.out.turn_closed', 'keeper:gamma.in.inbox', 31),
        ]),
      ],
      refusedPatches: [],
      shutGuestPaths: [],
      templates: [],
      refusedTemplates: [],
      availableTools: [],
      availableAddons: [],
      outJacks: [],
      goalThroughput: { linkedGoalIds: [] },
      passageReadError: null,
      passageUnreadQueues: [],
      passageOldestAt: null,
      passageUnreadableLines: null,
    }
    const loadPatchbay = vi.fn(async () => ok(snapshot))

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers/fleet-edges')) {
        return Response.json({
          window_s: 3600, max_edges: 200, scope_notice: '현재 권한 범위 내 협업만 표시',
          truncated: false, degraded_sources: [], nodes: ['alpha', 'beta'],
          edges: [{ source: 'alpha', target: 'beta', kind: 'patchbay', weight: 1, last_at: Date.now() / 1000 }],
        })
      }
      if (url.includes('/api/v1/git/checkouts')) {
        return Response.json({ folders: [{ path: '.', label: 'repo', changes_count: 1 }] })
      }
      if (url.includes('/api/v1/git/changes')) {
        return Response.json({ files: [] })
      }
      return Response.json({ ok: true })
    }))

    resourceCache.invalidateKey(WORKBENCH_PATCHBAY_CACHE_KEY)
    const alpha = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })
    const beta = makeRosterKeeper({ name: 'beta', ownership: { kind: 'operator' } })
    const onNavigate = vi.fn()

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[alpha, beta]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-col"
        onNavigate=${onNavigate}
        patchbayTransport=${{ loadSnapshot: loadPatchbay }}
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    const betaTile = view.getByTestId('split-wall-tile-beta')

    fireEvent.click(within(alphaTile).getByTestId('workbench-pane-btn-collab_graph'))
    const graph = await within(alphaTile).findByTestId('keeper-collab-graph')
    const openBeta = await within(graph).findByRole('button', { name: 'beta 채팅 열기' })
    fireEvent.keyDown(openBeta, { key: 'Enter' })
    expect(betaTile.contains(document.activeElement)).toBe(true)
    expect(alphaTile.dataset.paneKind).toBe('collab_graph')
    expect(within(alphaTile).queryByTestId('split-tile-composer')).toBeNull()
    expect(view.container.querySelector('[data-pane-option="sandbox_pty"]')).toBeTruthy()

    // Switch alpha -> code_diff: embeds live KeeperCodeSidePanel
    fireEvent.click(within(alphaTile).getByTestId('workbench-pane-btn-code_diff'))
    await waitFor(() => expect(within(alphaTile).getByTestId('keeper-code-side-panel')).toBeTruthy())
    expect(alphaTile.getAttribute('data-pane-kind')).toBe('code_diff')

    // Switch beta -> patchbay_monitor: renders read-only cables, waiting rows, and undelivered fault
    fireEvent.click(within(betaTile).getByTestId('workbench-pane-btn-patchbay_monitor'))
    await waitFor(() => expect(within(betaTile).getByTestId('patchbay-monitor-patch-p-ops')).toBeTruthy())
    expect(betaTile.textContent).toContain('Operations Route')
    expect(betaTile.textContent).toContain('keeper:alpha.out.turn_closed → keeper:beta.in.inbox')
    expect(betaTile.querySelectorAll('[data-fault="true"]')).toHaveLength(1)
    expect(betaTile.querySelector('[data-fault="unknown"]')?.textContent).toContain('keeper:alpha.in.inbox')
    expect(betaTile.textContent).toContain('전달 오류 1')
    expect(loadPatchbay).toHaveBeenCalledTimes(1)

    // Switch alpha -> patchbay_monitor as well: shares the single resourceCache entry (0 duplicate fetches)
    fireEvent.click(within(alphaTile).getByTestId('workbench-pane-btn-patchbay_monitor'))
    await waitFor(() => expect(within(alphaTile).getByTestId('patchbay-monitor-patch-p-ops')).toBeTruthy())
    expect(loadPatchbay).toHaveBeenCalledTimes(1)

    const alphaScope = within(alphaTile)
    const betaScope = within(betaTile)
    fireEvent.click(alphaScope.getByTestId('patchbay-monitor-filter-keeper'))
    expect(alphaScope.queryByTestId('patchbay-monitor-patch-p-other')).toBeNull()
    expect(alphaTile.textContent).toContain('schedule:shared.out.tick')
    expect(alphaTile.textContent).toContain('group:team.out.turn_closed')
    expect(alphaTile.textContent).not.toContain('schedule:private.out.tick')
    const alphaKpis = alphaScope.getByTestId('patchbay-monitor-kpis')
    expect(alphaKpis.textContent).toContain('1/1')
    expect(alphaKpis.textContent).toContain('케이블 4')
    expect(alphaKpis.textContent).toContain('사건 9건')
    expect(alphaKpis.textContent).toContain('대기 미확인 1개')
    expect(alphaTile.querySelectorAll('[data-fault="true"]')).toHaveLength(1)

    // A second pane observes the same snapshot with an independent scope.
    expect(betaScope.getByTestId('patchbay-monitor-patch-p-other')).toBeTruthy()
    fireEvent.click(betaScope.getByTestId('patchbay-monitor-filter-keeper'))
    expect(betaScope.queryByTestId('patchbay-monitor-patch-p-other')).toBeNull()
    expect(betaTile.textContent).toContain('schedule:private.out.tick')
    expect(betaScope.getByTestId('patchbay-monitor-kpis').textContent).toContain('사건 28건')
    expect(betaTile.querySelector('[data-fault="unknown"]')).toBeNull()
    fireEvent.click(alphaScope.getByTestId('patchbay-monitor-filter-all'))
    expect(alphaKpis.textContent).toContain('2/2')
    expect(alphaKpis.textContent).toContain('사건 111건')
    expect(loadPatchbay).toHaveBeenCalledTimes(1)

    // Clicking "패치베이 열기" navigates to /lanes?view=patchbay
    fireEvent.click(within(betaTile).getByTestId('patchbay-monitor-open-rack'))
    expect(onNavigate).toHaveBeenCalledWith('/lanes?view=patchbay')
  })

  it('enforces 2-live-slot stream cap in 2x2 workbench, isolates secondary slots from live frames, preserves approvals, and backs off for view-stream-slot', () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const keepers = ['alpha', 'beta', 'gamma', 'delta'].map((name) =>
      makeRosterKeeper({
        name,
        active_turn: makeTurn({
          owner_key: `owner-${name}`,
          preview: makePreview({ text_tail: `${name} snapshot`, revision: 1 }),
        }),
      }),
    )

    // Seed an approval on secondary slot 'delta' to prove approvals are NEVER starved by stream cap
    pendingGateApprovals.value = []
    pendingApprovals.value = [{
      approvalId: 'appr-delta',
      workspaceId: 'default',
      keeper: 'delta',
      tool: 'delta_deploy_tool',
      toolCallId: 'tc-d',
      args: '{}',
      question: 'Approve delta deploy?',
      because: 'release',
      askedAt: 100,
      timeoutSec: null,
      revision: '1',
      pushedToOperator: true,
      viewerCanAnswer: true,
    }]

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta', 'gamma', 'delta']}
        rosterItems=${keepers}
        turnPreviews=${turnPreviews}
        turnsObservation=${{ observedAt: Date.now(), stale: false }}
        layout="2x2"
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    // Strict cap: 2 live (alpha, beta) + 2 shared_snapshot (gamma, delta); view-stream-slot untouched
    const wall = view.getByTestId('keeper-split-wall')
    expect(Number(wall.getAttribute('data-stream-cap'))).toBe(WORKBENCH_LIVE_STREAM_CAP)
    expect(Number(wall.getAttribute('data-live-streams'))).toBe(2)
    expect(getActiveViewStreamKey()).toBeNull()

    expect(view.getByTestId('split-wall-tile-alpha').getAttribute('data-stream-mode')).toBe('live')
    expect(view.getByTestId('split-wall-tile-beta').getAttribute('data-stream-mode')).toBe('live')
    expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-stream-mode')).toBe('shared_snapshot')
    expect(view.getByTestId('split-wall-tile-delta').getAttribute('data-stream-mode')).toBe('shared_snapshot')

    // Secondary slot 'delta' still renders live Shell HITL approvals without starvation
    expect(view.getByTestId('split-wall-tile-delta').textContent).toContain('delta_deploy_tool')

    // Emit live preview frame for 'alpha' (live) and 'gamma' (shared_snapshot):
    // 'alpha' updates immediately; 'gamma' stays on shared snapshot until promoted
    act(() => {
      turnPreviews.value = retainFleetTurnPreview(turnPreviews.peek(), 'alpha', {
        ownerKey: 'owner-alpha',
        receivedAt: Date.now(),
        live: true,
        preview: makePreview({ text_tail: 'alpha live frame 2', revision: 2 }),
      })
      turnPreviews.value = retainFleetTurnPreview(turnPreviews.peek(), 'gamma', {
        ownerKey: 'owner-gamma',
        receivedAt: Date.now(),
        live: true,
        preview: makePreview({ text_tail: 'gamma live frame 2', revision: 2 }),
      })
    })
    expect(view.getByTestId('split-wall-tile-alpha').textContent).toContain('alpha live frame 2')
    expect(view.getByTestId('split-wall-tile-gamma').textContent).toContain('gamma snapshot')
    expect(view.getByTestId('split-wall-tile-gamma').textContent).not.toContain('gamma live frame 2')

    // Clicking the calm '공유 스냅샷' badge on 'gamma' promotes it to 'live' (still capped at 2 total!)
    fireEvent.click(within(view.getByTestId('split-wall-tile-gamma')).getByTestId('workbench-slot-stream-mode'))
    expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-stream-mode')).toBe('live')
    expect(view.getByTestId('split-wall-tile-gamma').textContent).toContain('gamma live frame 2')
    expect(Number(view.getByTestId('keeper-split-wall').getAttribute('data-live-streams'))).toBe(2)
    expect(view.getByTestId('split-wall-tile-beta').getAttribute('data-stream-mode')).toBe('shared_snapshot')

    // External Layer-3 view-stream-slot acquisition dynamically caps workbench live slots to 1 without preemption
    let ext!: ReturnType<typeof acquireViewStream>
    act(() => { ext = acquireViewStream('logs:tail', () => {}) })
    expect(getActiveViewStreamKey()).toBe('logs:tail')
    expect(Number(view.getByTestId('keeper-split-wall').getAttribute('data-stream-cap'))).toBe(1)
    expect(Number(view.getByTestId('keeper-split-wall').getAttribute('data-live-streams'))).toBe(1)
    expect(view.getByTestId('workbench-stream-budget').textContent).toContain('1/1')
    act(() => { ext.release() })
    expect(Number(view.getByTestId('keeper-split-wall').getAttribute('data-stream-cap'))).toBe(2)
  })

  it('supports Alt+1..4 keyboard slot focus via shortcut-dispatcher (chains across slots, respects editable/modal/IME) and degrades cleanly to a single-slot switcher on mobile', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const keepers = ['alpha', 'beta', 'gamma', 'delta'].map((name) => makeRosterKeeper({ name }))

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta', 'gamma', 'delta']}
        rosterItems=${keepers}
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

    // Alt+2 focuses the slot 2 container itself (NOT the inner textarea), so Alt+3 chains directly from activeElement
    fireEvent.keyDown(window, { key: '2', code: 'Digit2', altKey: true })
    await waitFor(() => expect(document.activeElement).toBe(view.getByTestId('split-wall-tile-beta')))
    expect(document.activeElement?.tagName).not.toBe('TEXTAREA')
    expect(view.getByTestId('split-wall-tile-beta').getAttribute('data-focused')).toBe('true')

    // Chaining Alt+3 directly on document.activeElement promotes & focuses slot 3 ('gamma')
    fireEvent.keyDown(document.activeElement!, { key: '3', code: 'Digit3', altKey: true })
    await waitFor(() => expect(document.activeElement).toBe(view.getByTestId('split-wall-tile-gamma')))
    expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-focused')).toBe('true')
    expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-stream-mode')).toBe('live')

    // Inside a focused chat textarea, Alt+4 is NOT hijacked by slot switching
    const gammaInput = within(view.getByTestId('split-wall-tile-gamma')).getByLabelText('gamma 빠른 메시지 입력') as HTMLTextAreaElement
    gammaInput.focus()
    fireEvent.keyDown(gammaInput, { key: '4', code: 'Digit4', altKey: true })
    expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-focused')).toBe('true')
    expect(document.activeElement).toBe(gammaInput)
    gammaInput.blur()

    // IME composition must NEVER trigger Alt+4 slot switch
    fireEvent.keyDown(window, { key: '4', code: 'Digit4', altKey: true, isComposing: true })
    expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-focused')).toBe('true')

    // Open modal dialog blocks workspace Alt+4 shortcut via shortcut-dispatcher priority
    const modal = document.createElement('div')
    modal.setAttribute('role', 'dialog')
    modal.setAttribute('aria-modal', 'true')
    document.body.appendChild(modal)
    try {
      fireEvent.keyDown(modal, { key: '4', code: 'Digit4', altKey: true })
      expect(view.getByTestId('split-wall-tile-gamma').getAttribute('data-focused')).toBe('true')
    } finally {
      modal.remove()
    }

    // Mobile (viewportWidth = 390): degrades strictly to a single-slot switcher (never crushes 2x2)
    act(() => { viewportWidth.value = 390 })
    const wall = view.getByTestId('keeper-split-wall')
    expect(wall.getAttribute('data-mobile-single-slot')).toBe('true')
    expect(view.getByTestId('split-wall-grid').getAttribute('data-layout')).toBe('single')
    expect(view.queryByTestId('workbench-preset-toolbar')).toBeNull()
    expect(view.getByTestId('workbench-mobile-slot-switcher')).toBeTruthy()
    // Exactly ONE slot rendered on mobile, capped at 1 live stream
    expect(view.container.querySelectorAll('.kp-wall-tile')).toHaveLength(1)
    expect(view.getByTestId('split-wall-tile-gamma')).toBeTruthy()
    expect(view.queryByTestId('split-wall-tile-alpha')).toBeNull()
    expect(Number(wall.getAttribute('data-stream-cap'))).toBe(1)
    expect(Number(wall.getAttribute('data-live-streams'))).toBe(1)

    // Switching mobile tab shows only the newly selected slot, renders non-interactive span stream badge,
    // and supports roving tabIndex + ArrowLeft/ArrowRight/Home/End keyboard tablist navigation
    const gammaTab = view.getByTestId('workbench-mobile-slot-tab-gamma') as HTMLButtonElement
    const deltaTab = view.getByTestId('workbench-mobile-slot-tab-delta') as HTMLButtonElement
    const alphaTab = view.getByTestId('workbench-mobile-slot-tab-alpha') as HTMLButtonElement
    expect(gammaTab.tabIndex).toBe(0)
    expect(deltaTab.tabIndex).toBe(-1)
    expect(alphaTab.tabIndex).toBe(-1)
    expect(within(view.getByTestId('split-wall-tile-gamma')).getByTestId('workbench-slot-stream-mode').tagName).toBe('SPAN')

    gammaTab.focus()
    fireEvent.keyDown(gammaTab, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(deltaTab)
    expect(deltaTab.tabIndex).toBe(0)
    expect(gammaTab.tabIndex).toBe(-1)
    expect(view.container.querySelectorAll('.kp-wall-tile')).toHaveLength(1)
    expect(view.getByTestId('split-wall-tile-delta')).toBeTruthy()
    expect(view.queryByTestId('split-wall-tile-gamma')).toBeNull()

    fireEvent.keyDown(deltaTab, { key: 'Home' })
    expect(document.activeElement).toBe(alphaTab)
    expect(view.getByTestId('split-wall-tile-alpha')).toBeTruthy()

    fireEvent.keyDown(alphaTab, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(deltaTab)
    expect(view.getByTestId('split-wall-tile-delta')).toBeTruthy()

    fireEvent.keyDown(deltaTab, { key: 'End' })
    expect(document.activeElement).toBe(deltaTab)
  })

  it('coalesces an Observer patchbay refresh across two live patchbay_monitor slots into a single GraphQL read even with a deferred response', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const emptySnapshot: PatchbaySnapshot = {
      groups: [],
      refusedGroups: [],
      unresolvedKeepers: [],
      patches: [],
      refusedPatches: [],
      shutGuestPaths: [],
      templates: [],
      refusedTemplates: [],
      availableTools: [],
      availableAddons: [],
      outJacks: [],
      goalThroughput: { linkedGoalIds: [] },
      passageReadError: null,
      passageUnreadQueues: [],
      passageOldestAt: null,
      passageUnreadableLines: null,
    }

    let releaseSseRead!: () => void
    const sseReadGate = new Promise<void>((resolve) => { releaseSseRead = resolve })
    let calls = 0
    const loadPatchbay = vi.fn(async () => {
      calls += 1
      if (calls === 2) {
        await sseReadGate
      }
      return ok(emptySnapshot)
    })

    resourceCache.invalidateKey(WORKBENCH_PATCHBAY_CACHE_KEY)
    const alpha = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })
    const beta = makeRosterKeeper({ name: 'beta', ownership: { kind: 'operator' } })

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta']}
        rosterItems=${[alpha, beta]}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2-col"
        paneKinds=${{ alpha: 'patchbay_monitor', beta: 'patchbay_monitor' }}
        patchbayTransport=${{ loadSnapshot: loadPatchbay }}
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    try {
      // Wait for both live patchbay_monitor slots to mount and finish their coalesced initial read
      await waitFor(() => {
        expect(within(view.getByTestId('split-wall-tile-alpha')).getByTestId('patchbay-monitor-empty')).toBeTruthy()
        expect(within(view.getByTestId('split-wall-tile-beta')).getByTestId('patchbay-monitor-empty')).toBeTruthy()
      })
      expect(view.getByTestId('split-wall-tile-alpha').getAttribute('data-stream-mode')).toBe('live')
      expect(view.getByTestId('split-wall-tile-beta').getAttribute('data-stream-mode')).toBe('live')
      expect(loadPatchbay).toHaveBeenCalledTimes(1)

      // Deliver a single Observer patchbay invalidation frame over an open SSE stream to both live slots
      const ssePayload = new TextEncoder().encode(
        'id: 10\nevent: workspace_dataset_changed\ndata: {"type":"workspace_dataset_changed","dataset":"patchbay"}\n\n',
      )
      void startObserverStream({
        fetchImpl: async () => new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(ssePayload)
            },
          }),
          { headers: observerHeaders },
        ),
        autoReconnect: false,
      })

      // Wait for the 350ms debounced SSE refresh to enter flight (call #2)
      await waitFor(() => expect(loadPatchbay).toHaveBeenCalledTimes(2), { timeout: 1500 })
      // Allow Slot 2's 350ms timer to run while call #2 is still deferred in flight
      await new Promise((r) => setTimeout(r, 60))
      expect(loadPatchbay).toHaveBeenCalledTimes(2)

      // Resolve call #2 and verify NO queued duplicate sequential read (#3) fires afterwards
      await act(async () => { releaseSseRead() })
      await new Promise((r) => setTimeout(r, 60))
      expect(loadPatchbay).toHaveBeenCalledTimes(2)
    } finally {
      stopObserverStream()
    }
  })

  it('triggers catch-up refreshes on paused/shared -> live transition for code_diff & patchbay_monitor and keeps refresh/status controls mounted across pointerDown + focus + click', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const emptySnapshot: PatchbaySnapshot = {
      groups: [],
      refusedGroups: [],
      unresolvedKeepers: [],
      patches: [],
      refusedPatches: [],
      shutGuestPaths: [],
      templates: [],
      refusedTemplates: [],
      availableTools: [],
      availableAddons: [],
      outJacks: [],
      goalThroughput: { linkedGoalIds: [] },
      passageReadError: null,
      passageUnreadQueues: [],
      passageOldestAt: null,
      passageUnreadableLines: null,
    }

    let gammaCheckoutsFetches = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/git/checkouts') && url.includes('keeper=gamma')) {
        gammaCheckoutsFetches += 1
        return Response.json({ folders: [{ path: '.', label: 'repo', changes_count: gammaCheckoutsFetches }] })
      }
      if (url.includes('/api/v1/git/changes')) {
        return Response.json({ files: [] })
      }
      return Response.json({ ok: true })
    }))

    const loadPatchbay = vi.fn(async () => ok(emptySnapshot))
    resourceCache.invalidateKey(WORKBENCH_PATCHBAY_CACHE_KEY)

    const keepers = ['alpha', 'beta', 'gamma', 'delta'].map((name) =>
      makeRosterKeeper({ name, ownership: { kind: 'operator' } }),
    )

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta', 'gamma', 'delta']}
        rosterItems=${keepers}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2x2"
        paneKinds=${{ gamma: 'code_diff', delta: 'patchbay_monitor' }}
        patchbayTransport=${{ loadSnapshot: loadPatchbay }}
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${vi.fn()}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const gammaTile = view.getByTestId('split-wall-tile-gamma')
    const deltaTile = view.getByTestId('split-wall-tile-delta')

    // Wait for secondary slots gamma (code_diff) & delta (patchbay_monitor) to finish initial shared_snapshot reads
    await waitFor(() => {
      expect(within(gammaTile).getByTestId('code-panel-manual-refresh')).toBeTruthy()
      expect(within(deltaTile).getByTestId('patchbay-monitor-empty')).toBeTruthy()
    })
    expect(gammaTile.getAttribute('data-stream-mode')).toBe('shared_snapshot')
    expect(deltaTile.getAttribute('data-stream-mode')).toBe('shared_snapshot')
    const initialGammaFetches = gammaCheckoutsFetches
    expect(initialGammaFetches).toBeGreaterThanOrEqual(1)
    expect(loadPatchbay).toHaveBeenCalledTimes(1)

    // P2-2: pointerDown + focus + click on paused code_diff refresh button MUST keep the exact button
    // mounted/focused in the DOM (no unmount before click) and trigger refresh cleanly!
    const refreshBtn = within(gammaTile).getByTestId('code-panel-manual-refresh') as HTMLButtonElement
    fireEvent.pointerDown(refreshBtn)
    refreshBtn.focus()
    fireEvent.focus(refreshBtn)
    expect(refreshBtn.isConnected).toBe(true)
    expect(gammaTile.getAttribute('data-stream-mode')).toBe('live')
    expect(document.activeElement).toBe(refreshBtn)
    const afterPromotionGammaFetches = gammaCheckoutsFetches
    // P2-1: promoting gamma shared_snapshot -> live immediately triggers a catch-up read
    await waitFor(() => expect(gammaCheckoutsFetches).toBeGreaterThan(initialGammaFetches))
    fireEvent.click(refreshBtn)
    await waitFor(() => expect(gammaCheckoutsFetches).toBeGreaterThan(afterPromotionGammaFetches))
    expect(within(gammaTile).getByTestId('code-panel-manual-refresh')).toBe(refreshBtn)

    // P2-2 + P2-1: stream mode badge on delta stays the exact same <button> DOM node across
    // pointerDown + focus + click (no button->span swap) and triggers catch-up read on patchbay_monitor!
    const deltaBadge = within(deltaTile).getByTestId('workbench-slot-stream-mode') as HTMLButtonElement
    expect(deltaBadge.tagName).toBe('BUTTON')
    expect(deltaBadge.getAttribute('data-stream-mode')).toBe('shared_snapshot')
    fireEvent.pointerDown(deltaBadge)
    deltaBadge.focus()
    fireEvent.focus(deltaBadge)
    fireEvent.click(deltaBadge)
    expect(deltaBadge.isConnected).toBe(true)
    expect(within(deltaTile).getByTestId('workbench-slot-stream-mode')).toBe(deltaBadge)
    expect(deltaBadge.getAttribute('data-stream-mode')).toBe('live')
    expect(document.activeElement).toBe(deltaBadge)
    await waitFor(() => expect(loadPatchbay).toHaveBeenCalledTimes(2))
  })

  it('docks sandbox_pty panes under the 2+1 stream budget, protects Alt+1..4 inside PTY, and disposes PTY immediately on pane switch and unpin', async () => {
    const turnPreviews = signal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
    const sseSignalsByKeeper = new Map<string, AbortSignal[]>()

    mockWorkspacePty.dispose.mockClear()
    mockWorkspacePty.key.mockClear()
    mockWorkspacePty.attach.mockClear().mockImplementation((
      host: HTMLElement,
      _target: unknown,
      update: (status: { kind: 'connecting' | 'ready' } | { kind: 'closed'; reason: string }) => void,
    ) => {
      const xterm = document.createElement('div')
      xterm.className = 'xterm'
      const input = document.createElement('textarea')
      input.className = 'xterm-helper-textarea'
      xterm.appendChild(input)
      host.appendChild(xterm)
      update({ kind: 'ready' })
      return { dispose: mockWorkspacePty.dispose, key: mockWorkspacePty.key }
    })

    const encoder = new TextEncoder()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const sseMatch = /\/api\/v1\/dashboard\/execute-output\/([^/?]+)/.exec(url)
      if (sseMatch) {
        const keeper = decodeURIComponent(sseMatch[1]!)
        const list = sseSignalsByKeeper.get(keeper) ?? []
        if (init?.signal) list.push(init.signal)
        sseSignalsByKeeper.set(keeper, list)
        const body = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(encoder.encode(
              `data: ${JSON.stringify({ type: 'line', line: { seq: 1, stream: 'stdout', text: `sse:${keeper}` } })}\n\n`,
            ))
          },
        })
        return new Response(body, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/api/v1/infra/sandboxes/workspace-pool')) {
        return Response.json({
          schema_version: 1,
          data: {
            selection: 'default',
            endpoint: 'managed',
            revision: 'rev-w',
            terminal_revision: 'term-rev-w',
            source: 'abc/clean',
            internet: false,
            worker_memory: { mib: 3072, linux_mib: 1024, declared: false },
            refreshing: false,
            observed_at: 1788504000,
            operation: null,
            worker: {
              name: 'linux-managed',
              state: 'running',
              local_shim: true,
              cpus: 2,
              memory: 3 * 1024 ** 3,
              disk: 16 * 1024 ** 3,
              usage: {
                cpu_percent: 5,
                memory_total: 2048,
                memory_available: 1024,
                disk_total: 8192,
                disk_available: 4096,
                max_cpus: 2,
                max_memory_mib: 1024,
                guest_cpus: 1,
                guest_memory_mib: 512,
                idle_sec: 30,
                shim_source: 'abc/clean',
                worker_current: true,
                guests: [
                  {
                    id: 'vm-alpha',
                    keeper: 'alpha',
                    state: 'running',
                    cpus: 1,
                    memory: 512 * 1024 ** 2,
                    generation: 'gen-alpha-1',
                    users: 1,
                    operator_console: true,
                    terminal: false,
                  },
                ],
              },
            },
          },
        })
      }
      return Response.json({ ok: true })
    }))

    const keepers = ['alpha', 'beta', 'gamma', 'delta'].map((name) =>
      makeRosterKeeper({ name, ownership: { kind: 'operator' } }),
    )
    const onUnpin = vi.fn()

    const view = render(html`
      <${KeeperSplitWall}
        pinnedNames=${['alpha', 'beta', 'gamma', 'delta']}
        rosterItems=${keepers}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="2x2"
        paneKinds=${{ alpha: 'sandbox_pty', beta: 'sandbox_pty', gamma: 'sandbox_pty' }}
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${onUnpin}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    const alphaTile = view.getByTestId('split-wall-tile-alpha')
    const betaTile = view.getByTestId('split-wall-tile-beta')
    const gammaTile = view.getByTestId('split-wall-tile-gamma')

    // 1. Live slots alpha & beta connect read-only SSE; secondary gamma stays paused (0 SSE fetch)
    await waitFor(() => {
      expect(within(alphaTile).getByTestId('kst-viewport').textContent).toContain('sse:alpha')
      expect(within(betaTile).getByTestId('kst-viewport').textContent).toContain('sse:beta')
      expect(within(gammaTile).getByTestId('workbench-terminal-stream-paused')).toBeTruthy()
    })
    expect(sseSignalsByKeeper.get('gamma')).toBeUndefined()
    expect(mockWorkspacePty.attach).not.toHaveBeenCalled()

    // 2. External Layer-3 view-stream-slot reduces cap to 1 -> beta immediately aborts its SSE
    let ext!: ReturnType<typeof acquireViewStream>
    act(() => { ext = acquireViewStream('logs:tail', () => {}) })
    await waitFor(() => {
      expect(betaTile.getAttribute('data-stream-mode')).toBe('shared_snapshot')
      expect(sseSignalsByKeeper.get('beta')?.[0]?.aborted).toBe(true)
    })
    act(() => { ext.release() })

    // 3. Promoting gamma via inline promote button connects gamma SSE and keeps total live <= 2
    fireEvent.click(within(gammaTile).getByTestId('workbench-terminal-promote-btn'))
    await waitFor(() => {
      expect(gammaTile.getAttribute('data-stream-mode')).toBe('live')
      expect(within(gammaTile).getByTestId('kst-viewport').textContent).toContain('sse:gamma')
    })
    expect(Number(view.getByTestId('keeper-split-wall').getAttribute('data-live-streams'))).toBe(2)

    // 4. Confirm interactive PTY in alpha -> Alt+2 inside PTY MUST NOT switch slot focus!
    await waitFor(() => {
      expect((within(alphaTile).getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    fireEvent.click(within(alphaTile).getByTestId('workbench-pty-open-btn'))
    fireEvent.click(within(alphaTile).getByTestId('workbench-pty-confirm-btn'))
    await waitFor(() => {
      expect(within(alphaTile).getByTestId('workbench-pty-shell-status').textContent).toContain('직접 입력 중')
    })
    expect(mockWorkspacePty.attach).toHaveBeenCalledTimes(1)

    const ptyInput = within(alphaTile).getByTestId('workbench-pty-host').querySelector('.xterm-helper-textarea') as HTMLTextAreaElement
    ptyInput.focus()
    fireEvent.keyDown(ptyInput, { key: '2', code: 'Digit2', altKey: true })
    expect(alphaTile.getAttribute('data-focused')).toBe('true')
    expect(betaTile.getAttribute('data-focused')).toBe('false')

    // 5. Switching alpha pane kind (`sandbox_pty` -> `chat`) IMMEDIATELY disposes PTY Connection
    fireEvent.click(within(alphaTile).getByTestId('workbench-pane-btn-chat'))
    expect(mockWorkspacePty.dispose).toHaveBeenCalledTimes(1)
    expect(alphaTile.getAttribute('data-pane-kind')).toBe('chat')

    // 6. Re-open PTY in alpha, then unpin alpha (rerender without alpha) -> IMMEDIATELY disposes PTY
    fireEvent.click(within(alphaTile).getByTestId('workbench-pane-btn-sandbox_pty'))
    await waitFor(() => {
      expect((within(alphaTile).getByTestId('workbench-pty-open-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    fireEvent.click(within(alphaTile).getByTestId('workbench-pty-open-btn'))
    fireEvent.click(within(alphaTile).getByTestId('workbench-pty-confirm-btn'))
    await waitFor(() => {
      expect(mockWorkspacePty.attach).toHaveBeenCalledTimes(2)
    })
    view.rerender(html`
      <${KeeperSplitWall}
        pinnedNames=${['beta', 'gamma', 'delta']}
        rosterItems=${keepers}
        turnPreviews=${turnPreviews}
        turnsObservation=${null}
        layout="1+2"
        paneKinds=${{ beta: 'sandbox_pty', gamma: 'sandbox_pty' }}
        onLayoutChange=${vi.fn()}
        onUnpinKeeper=${onUnpin}
        onOpenFullChat=${vi.fn()}
        onExitSplitWall=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)
    expect(mockWorkspacePty.dispose).toHaveBeenCalledTimes(2)
  })
})
