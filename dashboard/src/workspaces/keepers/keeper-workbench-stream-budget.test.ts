// @vitest-environment jsdom

import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { markStreamGap, resetObserverStateForTests } from '../../core/observer'
import { acquireViewStream, getActiveViewStreamKey, releaseAllViewStreams } from '../../core/view-stream-slot'
import { html } from '../../lib/html'
import { setDocumentHidden } from '../../test-support/document-hidden'
import {
  computeWorkbenchStreamPlan,
  HTTP1_ORIGIN_CONNECTION_CEILING,
  slotStreamModeLabel,
  useWorkbenchStreamPlan,
  WORKBENCH_LIVE_STREAM_CAP,
  type WorkbenchStreamPlan,
} from './keeper-workbench-stream-budget'

describe('keeper-workbench-stream-budget (HTTP/1.1 6-conn & 2+1 SSE protection)', () => {
  beforeEach(() => {
    releaseAllViewStreams()
    resetObserverStateForTests()
    setDocumentHidden(false)
  })

  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    resetObserverStateForTests()
    setDocumentHidden(false)
  })

  it('caps a 4-slot 2x2 workbench to at most 2 live slots prioritized by focus + recency and leaves >= 3 HTTP/1.1 connections free', () => {
    expect(HTTP1_ORIGIN_CONNECTION_CEILING).toBe(6)
    expect(WORKBENCH_LIVE_STREAM_CAP).toBe(2)

    const initial = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'beta', 'gamma', 'delta'],
      focusedSlotId: 'alpha',
      recencyOrder: ['alpha', 'beta'],
      mobile: false,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: null,
    })

    expect(initial.effectiveCap).toBe(2)
    expect(initial.liveCount).toBe(2)
    expect(initial.sharedSnapshotCount).toBe(2)
    expect(initial.modes.get('alpha')).toBe('live')
    expect(initial.modes.get('beta')).toBe('live')
    expect(initial.modes.get('gamma')).toBe('shared_snapshot')
    expect(initial.modes.get('delta')).toBe('shared_snapshot')

    // Focusing slot 4 ('delta') promotes 'delta' + keeps previous focused 'alpha' live, demoting 'beta'
    const promoted = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'beta', 'gamma', 'delta'],
      focusedSlotId: 'delta',
      recencyOrder: ['delta', 'alpha', 'beta'],
      mobile: false,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: null,
    })
    expect(promoted.liveCount).toBe(2)
    expect(promoted.modes.get('delta')).toBe('live')
    expect(promoted.modes.get('alpha')).toBe('live')
    expect(promoted.modes.get('beta')).toBe('shared_snapshot')
    expect(promoted.modes.get('gamma')).toBe('shared_snapshot')
  })

  it('dynamically reduces cap to 1 when Layer-3 view-stream-slot is occupied externally, and enforces mobile single-slot cap = 1', () => {
    const backedOff = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'beta', 'gamma', 'delta'],
      focusedSlotId: 'gamma',
      recencyOrder: ['gamma', 'alpha'],
      mobile: false,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: 'logs:tail',
    })
    expect(backedOff.viewStreamOccupied).toBe(true)
    expect(backedOff.effectiveCap).toBe(1)
    expect(backedOff.liveCount).toBe(1)
    expect(backedOff.sharedSnapshotCount).toBe(3)
    expect(backedOff.modes.get('gamma')).toBe('live')
    expect(backedOff.modes.get('alpha')).toBe('shared_snapshot')

    const mobilePlan = computeWorkbenchStreamPlan({
      slotIds: ['beta'],
      focusedSlotId: 'beta',
      recencyOrder: ['beta', 'alpha'],
      mobile: true,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: null,
    })
    expect(mobilePlan.effectiveCap).toBe(1)
    expect(mobilePlan.liveCount).toBe(1)
    expect(mobilePlan.modes.get('beta')).toBe('live')
  })

  it('pauses all slots when document.hidden is true and marks disconnected on Observer stream loss', () => {
    const hidden = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'beta'],
      focusedSlotId: 'alpha',
      recencyOrder: ['alpha'],
      mobile: false,
      documentHidden: true,
      observerLive: true,
      activeViewStreamKey: null,
    })
    expect(hidden.liveCount).toBe(0)
    expect(hidden.modes.get('alpha')).toBe('paused_hidden')
    expect(hidden.modes.get('beta')).toBe('paused_hidden')

    const offline = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'beta'],
      focusedSlotId: 'alpha',
      recencyOrder: ['alpha'],
      mobile: false,
      documentHidden: false,
      observerLive: false,
      activeViewStreamKey: null,
    })
    expect(offline.liveCount).toBe(0)
    expect(offline.modes.get('alpha')).toBe('disconnected')
    expect(offline.modes.get('beta')).toBe('disconnected')

    expect(slotStreamModeLabel('live')).toBe('실시간')
    expect(slotStreamModeLabel('shared_snapshot')).toBe('공유 스냅샷')
    expect(slotStreamModeLabel('paused_hidden')).toBe('일시정지')
    expect(slotStreamModeLabel('disconnected')).toBe('연결 끊김')
  })

  it('reacts live in useWorkbenchStreamPlan to view-stream-slot acquisition, visibilitychange, and Observer outage without touching view-stream-slot', () => {
    let latest!: WorkbenchStreamPlan

    function Probe() {
      latest = useWorkbenchStreamPlan({
        visibleSlotIds: ['alpha', 'beta', 'gamma', 'delta'],
        focusedSlotId: 'alpha',
        recencyOrder: ['alpha', 'beta'],
        mobile: false,
      })
      return html`<div data-live=${latest.liveCount} data-cap=${latest.effectiveCap} />`
    }

    render(html`<${Probe} />`)
    expect(latest.effectiveCap).toBe(2)
    expect(latest.liveCount).toBe(2)
    expect(getActiveViewStreamKey()).toBeNull()

    // External view acquires Layer-3 view-stream-slot -> workbench backs off to cap 1 without preempting it
    let external!: ReturnType<typeof acquireViewStream>
    act(() => { external = acquireViewStream('logs:tail', () => {}) })
    expect(getActiveViewStreamKey()).toBe('logs:tail')
    expect(latest.effectiveCap).toBe(1)
    expect(latest.liveCount).toBe(1)
    expect(latest.modes.get('alpha')).toBe('live')
    expect(latest.modes.get('beta')).toBe('shared_snapshot')

    // Tab hidden -> all slots pause (0 live)
    act(() => { setDocumentHidden(true) })
    expect(latest.liveCount).toBe(0)
    expect(latest.modes.get('alpha')).toBe('paused_hidden')

    act(() => { setDocumentHidden(false) })
    expect(latest.liveCount).toBe(1)

    // External view releases -> workbench recovers cap 2
    act(() => { external.release() })
    expect(latest.effectiveCap).toBe(2)
    expect(latest.liveCount).toBe(2)

    // Observer stream lost -> honest disconnected mode
    act(() => { markStreamGap('observer_disconnected') })
    expect(latest.liveCount).toBe(0)
    expect(latest.modes.get('alpha')).toBe('disconnected')
  })

  it('includes docked sandbox_pty slots inside WORKBENCH_LIVE_STREAM_CAP = 2 and backs off to 1 on view-stream-slot or mobile so Observer SSE & approvals never starve', () => {
    // 2x2 workbench mixing chat + two sandbox_pty slots + code_diff:
    // At most 2 slots (1 chat + 1 sandbox_pty) may stay live simultaneously;
    // the second sandbox_pty slot must stay paused in `shared_snapshot` until promoted.
    const mixed = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'pty-1', 'pty-2', 'delta'],
      focusedSlotId: 'pty-1',
      recencyOrder: ['pty-1', 'alpha', 'pty-2'],
      mobile: false,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: null,
    })
    expect(mixed.effectiveCap).toBe(2)
    expect(mixed.liveCount).toBe(2)
    expect(mixed.modes.get('pty-1')).toBe('live')
    expect(mixed.modes.get('alpha')).toBe('live')
    expect(mixed.modes.get('pty-2')).toBe('shared_snapshot')
    expect(mixed.modes.get('delta')).toBe('shared_snapshot')

    // Promoting pty-2 grants it live while demoting alpha so live count stays strictly <= 2
    const promoted = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'pty-1', 'pty-2', 'delta'],
      focusedSlotId: 'pty-2',
      recencyOrder: ['pty-2', 'pty-1', 'alpha'],
      mobile: false,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: null,
    })
    expect(promoted.liveCount).toBe(2)
    expect(promoted.modes.get('pty-2')).toBe('live')
    expect(promoted.modes.get('pty-1')).toBe('live')
    expect(promoted.modes.get('alpha')).toBe('shared_snapshot')

    // External view-stream-slot active -> cap drops to 1 so pty-1 immediately yields to shared_snapshot
    const backedOff = computeWorkbenchStreamPlan({
      slotIds: ['alpha', 'pty-1', 'pty-2', 'delta'],
      focusedSlotId: 'pty-2',
      recencyOrder: ['pty-2', 'pty-1', 'alpha'],
      mobile: false,
      documentHidden: false,
      observerLive: true,
      activeViewStreamKey: 'keeper-chat:alpha',
    })
    expect(backedOff.effectiveCap).toBe(1)
    expect(backedOff.liveCount).toBe(1)
    expect(backedOff.modes.get('pty-2')).toBe('live')
    expect(backedOff.modes.get('pty-1')).toBe('shared_snapshot')
  })
})
