// @vitest-environment jsdom

import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../../test-support/auth-session'
import {
  canActivateSplitWall,
  clearSplitWallPins,
  EMPTY_SPLIT_WALL_STATE,
  parseSplitWallState,
  pruneSplitWallState,
  readSplitWallState,
  setSplitWallActive,
  setSplitWallLayout,
  SPLIT_WALL_MAX_PINS,
  SPLIT_WALL_MIN_PINS,
  splitWallStorageKey,
  togglePinnedKeeper,
  unpinKeeper,
  useSplitWallState,
  writeSplitWallState,
  type SplitWallController,
} from './keeper-split-wall-state'

describe('keeper-split-wall-state', () => {
  beforeEach(() => {
    sessionStorage.clear()
  })

  afterEach(() => {
    cleanup()
    sessionStorage.clear()
  })

  it('enforces bounded 2..4 pin invariants, auto-activation, layout upgrade, and refusal at limit', () => {
    expect(SPLIT_WALL_MIN_PINS).toBe(2)
    expect(SPLIT_WALL_MAX_PINS).toBe(4)

    const blank = togglePinnedKeeper(EMPTY_SPLIT_WALL_STATE, '   ')
    expect(blank.outcome).toBe('invalid')
    expect(blank.state).toBe(EMPTY_SPLIT_WALL_STATE)

    // Pin 1 -> inactive until threshold (2) is reached
    const p1 = togglePinnedKeeper(EMPTY_SPLIT_WALL_STATE, 'alpha')
    expect(p1.outcome).toBe('pinned')
    expect(p1.state).toEqual({ pinned: ['alpha'], active: false, layout: '2-pane' })
    expect(canActivateSplitWall(p1.state)).toBe(false)
    expect(setSplitWallActive(p1.state, true)).toBe(p1.state)

    // Pin 2 -> auto-activates in 2-pane layout
    const p2 = togglePinnedKeeper(p1.state, 'beta')
    expect(p2.outcome).toBe('pinned')
    expect(p2.state).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-pane' })
    expect(canActivateSplitWall(p2.state)).toBe(true)

    // Pin 3 -> upgrades layout to 2x2
    const p3 = togglePinnedKeeper(p2.state, 'gamma')
    expect(p3.outcome).toBe('pinned')
    expect(p3.state).toEqual({ pinned: ['alpha', 'beta', 'gamma'], active: true, layout: '2x2' })

    // Pin 4 -> fills max capacity
    const p4 = togglePinnedKeeper(p3.state, 'delta')
    expect(p4.outcome).toBe('pinned')
    expect(p4.state).toEqual({ pinned: ['alpha', 'beta', 'gamma', 'delta'], active: true, layout: '2x2' })

    // Pin 5 -> rejected without evicting existing pins
    const p5 = togglePinnedKeeper(p4.state, 'epsilon')
    expect(p5.outcome).toBe('limit_reached')
    expect(p5.state).toBe(p4.state)

    // Manual layout toggle stays respected
    const manual2Pane = setSplitWallLayout(p4.state, '2-pane')
    expect(manual2Pane.layout).toBe('2-pane')
    expect(setSplitWallLayout(manual2Pane, '2-pane')).toBe(manual2Pane)

    // Unpinning down to 2 resets layout to 2-pane; unpinning to 1 exits active split wall
    const u3 = unpinKeeper(p4.state, 'delta')
    expect(u3).toEqual({ pinned: ['alpha', 'beta', 'gamma'], active: true, layout: '2x2' })
    const u2 = unpinKeeper(u3, 'gamma')
    expect(u2).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-pane' })
    const u1 = togglePinnedKeeper(u2, 'beta')
    expect(u1.outcome).toBe('unpinned')
    expect(u1.state).toEqual({ pinned: ['alpha'], active: false, layout: '2-pane' })
    expect(unpinKeeper(u1.state, 'absent')).toBe(u1.state)

    // Clear resets to empty
    expect(clearSplitWallPins(p4.state)).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(clearSplitWallPins(EMPTY_SPLIT_WALL_STATE)).toBe(EMPTY_SPLIT_WALL_STATE)
  })

  it('scopes sessionStorage keys by epoch, workspace, reportedWorkspace, account, and scope (fail-closed for non-members)', () => {
    const adminA = makeSignedInSession({ accountId: 'acct-a', workspaceId: 'ws-1', role: 'admin' })
    const adminAReported = {
      ...makeSignedInSession({
        accountId: 'acct-a',
        workspaceId: 'ws-1',
        role: 'admin',
      }),
      reportedWorkspaceId: 'rep-2',
    }
    const workerB = makeSignedInSession({ accountId: 'acct-b', workspaceId: 'ws-1', role: 'worker' })
    const adminWs2 = makeSignedInSession({ accountId: 'acct-a', workspaceId: 'ws-2', role: 'admin' })

    expect(splitWallStorageKey({ kind: 'probing' }, 'operator', 1)).toBeNull()
    expect(splitWallStorageKey(makeSignedOutSession(), 'operator', 1)).toBeNull()
    expect(splitWallStorageKey(makePlayerSession(), 'operator', 1)).toBeNull()

    const k1 = splitWallStorageKey(adminA, 'operator', 1)
    const k1Epoch2 = splitWallStorageKey(adminA, 'operator', 2)
    const k1Personal = splitWallStorageKey(adminA, 'personal', 1)
    const k1Reported = splitWallStorageKey(adminAReported, 'operator', 1)
    const kWorkerB = splitWallStorageKey(workerB, 'operator', 1)
    const kWs2 = splitWallStorageKey(adminWs2, 'operator', 1)

    const all = [k1, k1Epoch2, k1Personal, k1Reported, kWorkerB, kWs2]
    expect(all.every((key) => typeof key === 'string' && key.length > 0)).toBe(true)
    expect(new Set(all).size).toBe(all.length)
  })

  it('strictly decodes sessionStorage payloads (strict_parse_no_default) and cleans empty entries on write', () => {
    const key = splitWallStorageKey(makeSignedInSession({ role: 'admin' }), 'operator', 1)
    expect(key).not.toBeNull()

    // Corrupt or unknown values fail closed to EMPTY_SPLIT_WALL_STATE
    expect(parseSplitWallState(null)).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState('{broken')).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState('[]')).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState(JSON.stringify({ pinned: ['a', 'b'], active: true, layout: '3x3' }))).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState(JSON.stringify({ pinned: [123], active: false, layout: '2-pane' }))).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(parseSplitWallState(JSON.stringify({ pinned: ['a', 'b'], active: 'yes', layout: '2-pane' }))).toEqual(EMPTY_SPLIT_WALL_STATE)

    // Deduplicates and caps at 4; forces active=false when < 2 pins
    expect(parseSplitWallState(JSON.stringify({
      pinned: ['a', 'b', 'a', 'c', 'd', 'e'],
      active: true,
      layout: '2x2',
    }))).toEqual({ pinned: ['a', 'b', 'c', 'd'], active: true, layout: '2x2' })

    expect(parseSplitWallState(JSON.stringify({
      pinned: ['only-one'],
      active: true,
      layout: '2-pane',
    }))).toEqual({ pinned: ['only-one'], active: false, layout: '2-pane' })

    // Round-trip write & read, then removal on empty
    writeSplitWallState(key, { pinned: ['alpha', 'beta'], active: true, layout: '2-pane' })
    expect(readSplitWallState(key)).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-pane' })

    writeSplitWallState(key, EMPTY_SPLIT_WALL_STATE)
    expect(sessionStorage.getItem(key!)).toBeNull()
    expect(readSplitWallState(key)).toEqual(EMPTY_SPLIT_WALL_STATE)
  })

  it('prunes absent Keepers on roster updates while preserving object identity when intact', () => {
    const state = { pinned: ['alpha', 'beta', 'gamma'], active: true, layout: '2x2' as const }
    expect(pruneSplitWallState(state, new Set(['alpha', 'beta', 'gamma', 'delta']))).toBe(state)

    const prunedToTwo = pruneSplitWallState(state, new Set(['alpha', 'gamma']))
    expect(prunedToTwo).toEqual({ pinned: ['alpha', 'gamma'], active: true, layout: '2-pane' })

    const prunedToOne = pruneSplitWallState(prunedToTwo, new Set(['alpha']))
    expect(prunedToOne).toEqual({ pinned: ['alpha'], active: false, layout: '2-pane' })
  })

  it('isolates hook state across scope/epoch changes, handles same-tick rapid pins, and auto-prunes', () => {
    const keyEpoch1 = splitWallStorageKey(makeSignedInSession({ accountId: 'acct-1', role: 'admin' }), 'operator', 1)
    const keyEpoch2 = splitWallStorageKey(makeSignedInSession({ accountId: 'acct-1', role: 'admin' }), 'operator', 2)
    let latest!: SplitWallController

    function Harness({ storageKey, present }: {
      readonly storageKey: string | null
      readonly present: ReadonlySet<string> | null
    }) {
      latest = useSplitWallState(storageKey, present)
      return html`<div data-active=${String(latest.state.active)}>${latest.state.pinned.join(',')}</div>`
    }

    const view = render(html`<${Harness} storageKey=${keyEpoch1} present=${null} />`)

    // Two synchronous pins in one tick must both land and activate Split Wall
    let firstOutcome = ''
    let secondOutcome = ''
    act(() => {
      firstOutcome = latest.togglePin('alpha')
      secondOutcome = latest.togglePin('beta')
    })
    expect(firstOutcome).toBe('pinned')
    expect(secondOutcome).toBe('pinned')
    expect(latest.state).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-pane' })
    expect(readSplitWallState(keyEpoch1)).toEqual({ pinned: ['alpha', 'beta'], active: true, layout: '2-pane' })

    // Authoritative roster drops 'beta' -> auto-pruned + exits active wall + updates sessionStorage
    view.rerender(html`<${Harness} storageKey=${keyEpoch1} present=${new Set(['alpha', 'gamma'])} />`)
    expect(latest.state).toEqual({ pinned: ['alpha'], active: false, layout: '2-pane' })
    expect(readSplitWallState(keyEpoch1)).toEqual({ pinned: ['alpha'], active: false, layout: '2-pane' })

    // Switching epoch immediately isolates state and never writes epoch 1 pins into epoch 2
    view.rerender(html`<${Harness} storageKey=${keyEpoch2} present=${new Set(['alpha', 'gamma'])} />`)
    expect(latest.state).toEqual(EMPTY_SPLIT_WALL_STATE)
    expect(sessionStorage.getItem(keyEpoch2!)).toBeNull()
    expect(readSplitWallState(keyEpoch1)).toEqual({ pinned: ['alpha'], active: false, layout: '2-pane' })
  })
})
